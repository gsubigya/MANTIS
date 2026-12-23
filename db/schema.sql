-- MANTIS PostgreSQL schema (å•ä¸€æ•°æ®æº)
-- å¹‚ç­‰ï¼šå¯é‡å¤æ‰§è¡Œï¼ˆIF NOT EXISTS / OR REPLACE / DROP TRIGGER IF EXISTSï¼‰ã€‚

-- =====================================================================
-- 0. é€šç”¨ï¼šupdated_at è§¦å‘å™¨
-- =====================================================================
CREATE OR REPLACE FUNCTION set_updated_at() RETURNS trigger AS $$
BEGIN NEW.updated_at = now(); RETURN NEW; END;
$$ LANGUAGE plpgsql;

-- å®‰å…¨çš„ textâ†’inet è½¬æ¢ï¼šéžæ³•å€¼è¿”å›ž NULL è€Œä¸æ˜¯æŠ› 22P02ã€‚assets.ip æ˜¯è‡ªç”±æ–‡æœ¬
-- (Agent / èµ„äº§ API å¯èƒ½å†™è¿›ä¸»æœºå)ï¼Œè£¸è½¬ a.ip::inet ä¼šè®©å•ç‹¬ä¸€è¡Œè„æ•°æ®æŠŠæ•´æ¡
-- ä¼ä¸šå½’å±žé‡ç®—è¯­å¥æ‰“æŒ‚ã€‚è°ƒç”¨æ–¹ç”¨ try_inet(...) IS NULL æ‰¾å‡ºè¿™äº›è¡Œå¹¶å‘Šè­¦ã€‚
-- ä¸ç”¨ pg_input_is_valid æ˜¯å› ä¸ºé‚£è¦ PG16+ï¼Œè¿™é‡Œè¦å…¼å®¹æ›´è€çš„å­˜é‡åº“ã€‚
CREATE OR REPLACE FUNCTION try_inet(value text) RETURNS inet AS $$
BEGIN
    RETURN value::inet;
EXCEPTION WHEN others THEN
    RETURN NULL;
END;
$$ LANGUAGE plpgsql IMMUTABLE STRICT;

-- =====================================================================
-- A. èµ„äº§å±‚ï¼šcompanies / assets / company_scope
-- =====================================================================

CREATE TABLE IF NOT EXISTS companies (
    id         BIGSERIAL PRIMARY KEY,
    name       TEXT NOT NULL,
    nkey       TEXT NOT NULL UNIQUE,
    logo       TEXT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_companies_nkey ON companies(nkey);
DROP TRIGGER IF EXISTS trg_companies_upd ON companies;
CREATE TRIGGER trg_companies_upd BEFORE UPDATE ON companies
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();

CREATE TABLE IF NOT EXISTS assets (
    id              BIGSERIAL PRIMARY KEY,
    type            TEXT NOT NULL CHECK (type IN (
                        'root_domain','ip','subdomain','app','service','endpoint'
                    )),
    company_id      BIGINT REFERENCES companies(id) ON DELETE SET NULL,
    -- explicit: caller/user selected the company; scope: derived from company_scope.
    -- Existing installations are conservatively migrated as explicit so a scope
    -- rebuild can never erase a historical manual association.
    company_source  TEXT NOT NULL DEFAULT 'explicit'
                    CHECK (company_source IN ('explicit','scope')),
    task_ids        BIGINT[] NOT NULL DEFAULT '{}',
    domain          TEXT,
    root_domain     TEXT,
    ip              TEXT,
    c_segment       CIDR,
    port            INTEGER CHECK (port BETWEEN 1 AND 65535),
    icp             TEXT,
    bound_domains   TEXT[]  NOT NULL DEFAULT '{}',
    open_ports      JSONB[] NOT NULL DEFAULT '{}',
    record_type     TEXT,
    record_value    TEXT[],
    bundle_id       TEXT,
    app_name        TEXT,
    category        TEXT,
    app_description TEXT,
    app_icp         TEXT,
    url             TEXT,
    service_type    TEXT CHECK (service_type IN ('http','other')),
    service_name    TEXT,
    favicon_mmh3    TEXT,
    status_code     INTEGER,
    content_length  BIGINT,
    page_title      TEXT,
    technologies    TEXT[]  NOT NULL DEFAULT '{}',
    auth            JSONB[] NOT NULL DEFAULT '{}',
    method          TEXT,
    params          JSONB[] NOT NULL DEFAULT '{}',
    extra           JSONB   NOT NULL DEFAULT '{}',
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    last_seen       TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS uq_av2_root_domain  ON assets(domain) WHERE type = 'root_domain';
CREATE UNIQUE INDEX IF NOT EXISTS uq_av2_ip           ON assets(ip)     WHERE type = 'ip';
CREATE UNIQUE INDEX IF NOT EXISTS uq_av2_subdomain    ON assets(domain, COALESCE(record_type,'')) WHERE type = 'subdomain';
CREATE UNIQUE INDEX IF NOT EXISTS uq_av2_app_bundle   ON assets(bundle_id) WHERE type = 'app' AND bundle_id IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS uq_av2_app_name     ON assets(app_name)  WHERE type = 'app' AND bundle_id IS NULL;
CREATE UNIQUE INDEX IF NOT EXISTS uq_av2_service_http ON assets(url) WHERE type = 'service' AND service_type = 'http';
CREATE UNIQUE INDEX IF NOT EXISTS uq_av2_service_other
    ON assets(COALESCE(domain,''), COALESCE(ip,''), port, service_name) WHERE type = 'service' AND service_type = 'other';
CREATE UNIQUE INDEX IF NOT EXISTS uq_av2_endpoint     ON assets(url, method) WHERE type = 'endpoint';
CREATE INDEX IF NOT EXISTS idx_av2_company      ON assets(company_id)       WHERE company_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_av2_company_type ON assets(company_id, type) WHERE company_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_av2_task_ids     ON assets USING GIN(task_ids);
CREATE INDEX IF NOT EXISTS idx_av2_domain       ON assets(domain)      WHERE domain IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_av2_root_domain  ON assets(root_domain) WHERE root_domain IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_av2_ip           ON assets(ip)          WHERE ip IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_av2_c_segment    ON assets USING GIST(c_segment inet_ops) WHERE c_segment IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_av2_technologies ON assets USING GIN(technologies) WHERE type = 'service';
CREATE INDEX IF NOT EXISTS idx_av2_bound_domains ON assets USING GIN(bound_domains) WHERE type = 'ip';
CREATE INDEX IF NOT EXISTS idx_av2_open_ports   ON assets USING GIN(open_ports)    WHERE type = 'ip';
CREATE INDEX IF NOT EXISTS idx_av2_last_seen    ON assets(last_seen DESC);
CREATE INDEX IF NOT EXISTS idx_av2_type_seen    ON assets(type, last_seen DESC);
ALTER TABLE assets ADD COLUMN IF NOT EXISTS company_source TEXT;
UPDATE assets SET company_source = 'explicit' WHERE company_source IS NULL;
ALTER TABLE assets ALTER COLUMN company_source SET DEFAULT 'explicit';
ALTER TABLE assets ALTER COLUMN company_source SET NOT NULL;
ALTER TABLE assets DROP CONSTRAINT IF EXISTS assets_company_source_check;
ALTER TABLE assets ADD CONSTRAINT assets_company_source_check
    CHECK (company_source IN ('explicit','scope'));
DROP TRIGGER IF EXISTS trg_av2_upd ON assets;
CREATE TRIGGER trg_av2_upd BEFORE UPDATE ON assets
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();

CREATE TABLE IF NOT EXISTS company_scope (
    id         BIGSERIAL PRIMARY KEY,
    company_id BIGINT NOT NULL REFERENCES companies(id) ON DELETE CASCADE,
    kind       TEXT NOT NULL CHECK (kind IN ('domain','ip','cidr','icp','keyword')),
    domain     TEXT,
    net        CIDR,
    value      TEXT,
    raw        TEXT NOT NULL,
    reason     TEXT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    CONSTRAINT uq_sv2_domain UNIQUE (company_id, domain),
    CONSTRAINT uq_sv2_net    UNIQUE (company_id, net),
    CONSTRAINT ck_company_scope_payload CHECK (
        (kind = 'domain' AND domain IS NOT NULL AND net IS NULL AND value IS NULL)
        OR (kind IN ('ip','cidr') AND domain IS NULL AND net IS NOT NULL AND value IS NULL)
        OR (kind IN ('icp','keyword') AND domain IS NULL AND net IS NULL AND value IS NOT NULL)
    )
);
-- Existing installations need the new text payload and expanded kind check.
ALTER TABLE company_scope ADD COLUMN IF NOT EXISTS value TEXT;
ALTER TABLE company_scope DROP CONSTRAINT IF EXISTS company_scope_kind_check;
ALTER TABLE company_scope ADD CONSTRAINT company_scope_kind_check
    CHECK (kind IN ('domain','ip','cidr','icp','keyword'));
ALTER TABLE company_scope DROP CONSTRAINT IF EXISTS ck_company_scope_payload;
ALTER TABLE company_scope ADD CONSTRAINT ck_company_scope_payload CHECK (
    (kind = 'domain' AND domain IS NOT NULL AND net IS NULL AND value IS NULL)
    OR (kind IN ('ip','cidr') AND domain IS NULL AND net IS NOT NULL AND value IS NULL)
    OR (kind IN ('icp','keyword') AND domain IS NULL AND net IS NULL AND value IS NOT NULL)
);
CREATE INDEX IF NOT EXISTS idx_sv2_domain  ON company_scope(domain)   WHERE kind = 'domain';
CREATE INDEX IF NOT EXISTS idx_sv2_net     ON company_scope USING GIST(net inet_ops) WHERE kind IN ('ip','cidr');
CREATE UNIQUE INDEX IF NOT EXISTS uq_sv2_value ON company_scope(company_id, kind, value) WHERE kind IN ('icp','keyword');
CREATE INDEX IF NOT EXISTS idx_sv2_icp ON company_scope(value) WHERE kind = 'icp';
CREATE INDEX IF NOT EXISTS idx_sv2_company ON company_scope(company_id);

-- =====================================================================
-- B. æŽ¨ç†æŽ¢ç´¢å±‚
-- =====================================================================
CREATE TABLE IF NOT EXISTS explorations (
    id          BIGSERIAL PRIMARY KEY,
    description TEXT,
    goal        TEXT NOT NULL,
    status      TEXT NOT NULL DEFAULT 'open'
                  CHECK (status IN ('open','achieved','failed')),
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
-- cold-digest (Â§2.3): per-task planner round counter â€” bumped once each time the
-- planner wakes and processes a round. Drives the â‰¥R cold-node debounce (measured in
-- this exploration's own rounds, not global node ids or wall-clock).
ALTER TABLE explorations ADD COLUMN IF NOT EXISTS round_no BIGINT NOT NULL DEFAULT 0;
DROP TRIGGER IF EXISTS trg_exp_upd ON explorations;
CREATE TRIGGER trg_exp_upd BEFORE UPDATE ON explorations
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();

CREATE TABLE IF NOT EXISTS exploration_nodes (
    id             BIGSERIAL PRIMARY KEY,
    exploration_id BIGINT NOT NULL REFERENCES explorations(id) ON DELETE CASCADE,
    kind           TEXT NOT NULL,
    payload        JSONB NOT NULL DEFAULT '{}',
    priority       INT  NOT NULL DEFAULT 0,
    state          TEXT NOT NULL DEFAULT 'open',
    origin         TEXT,
    owner          TEXT,
    blocked_reason TEXT,
    delete_reason  TEXT,
    created_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
    completed_at   TIMESTAMPTZ,
    CONSTRAINT ck_node_kind CHECK (kind IN ('begin','goal','intent','fact','finding','hint','digest')),
    CONSTRAINT ck_node_state CHECK (
        (kind='begin'   AND state IN ('open')) OR
        (kind='intent'  AND state IN ('open','running','paused','done','blocked','exhausted','stopped','deleted')) OR
        (kind='goal'    AND state IN ('open','met','abandoned')) OR
        (kind='fact'    AND state IN ('confirmed','dismissed','origin')) OR
        (kind='finding' AND state IN ('confirmed','dismissed')) OR
        (kind='hint'    AND state IN ('active','consumed')) OR
        (kind='digest'  AND state IN ('active','superseded'))
    )
);
ALTER TABLE exploration_nodes ADD COLUMN IF NOT EXISTS blocked_reason TEXT;
-- æ„å›¾å‡åˆ é™¤(soft delete):state='deleted' æ—¶,delete_reason è®°ç”¨æˆ·å¡«å†™çš„åˆ é™¤åŽŸå› ã€‚
ALTER TABLE exploration_nodes ADD COLUMN IF NOT EXISTS delete_reason TEXT;
-- cold-digest (Â§2.3/Â§5.3): content_version bumps on any change that could alter a
-- digest body (summary/state/confidence); cold_since_round stamps the planner round
-- a node most recently went from "has a live downstream branch" to none (NULL = hot).
ALTER TABLE exploration_nodes ADD COLUMN IF NOT EXISTS content_version  INT    NOT NULL DEFAULT 0;
ALTER TABLE exploration_nodes ADD COLUMN IF NOT EXISTS cold_since_round BIGINT;
-- ck_node_kind: existing installs predate the 'digest' kind â€” recreate to allow it.
DO $$
BEGIN
    IF EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE conrelid='exploration_nodes'::regclass
          AND conname='ck_node_kind'
          AND pg_get_constraintdef(oid) NOT LIKE '%digest%'
    ) THEN
        ALTER TABLE exploration_nodes DROP CONSTRAINT ck_node_kind;
        ALTER TABLE exploration_nodes ADD CONSTRAINT ck_node_kind
            CHECK (kind IN ('begin','goal','intent','fact','finding','hint','digest'));
    END IF;
END $$;
-- ck_node_state: recreate when it lacks the 'paused' (older), 'superseded' (digest rev),
-- or 'deleted' (intent soft-delete rev) branches.
DO $$
BEGIN
    IF EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE conrelid='exploration_nodes'::regclass
          AND conname='ck_node_state'
          AND (pg_get_constraintdef(oid) NOT LIKE '%paused%'
               OR pg_get_constraintdef(oid) NOT LIKE '%superseded%'
               OR pg_get_constraintdef(oid) NOT LIKE '%deleted%')
    ) THEN
        ALTER TABLE exploration_nodes DROP CONSTRAINT ck_node_state;
        ALTER TABLE exploration_nodes ADD CONSTRAINT ck_node_state CHECK (
            (kind='begin'   AND state IN ('open')) OR
            (kind='intent'  AND state IN ('open','running','paused','done','blocked','exhausted','stopped','deleted')) OR
            (kind='goal'    AND state IN ('open','met','abandoned')) OR
            (kind='fact'    AND state IN ('confirmed','dismissed','origin')) OR
            (kind='finding' AND state IN ('confirmed','dismissed')) OR
            (kind='hint'    AND state IN ('active','consumed')) OR
            (kind='digest'  AND state IN ('active','superseded'))
        );
    END IF;
END $$;
CREATE INDEX IF NOT EXISTS idx_expnodes_part     ON exploration_nodes(exploration_id, kind);
CREATE INDEX IF NOT EXISTS idx_expnodes_frontier ON exploration_nodes(exploration_id, priority DESC)
    WHERE kind='intent' AND state='open';
DROP TRIGGER IF EXISTS trg_expnodes_upd ON exploration_nodes;
CREATE TRIGGER trg_expnodes_upd BEFORE UPDATE ON exploration_nodes
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();

CREATE TABLE IF NOT EXISTS exploration_edges (
    exploration_id BIGINT NOT NULL REFERENCES explorations(id) ON DELETE CASCADE,
    src_id         BIGINT NOT NULL REFERENCES exploration_nodes(id) ON DELETE CASCADE,
    dst_id         BIGINT NOT NULL REFERENCES exploration_nodes(id) ON DELETE CASCADE,
    rel            TEXT NOT NULL,
    created_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (exploration_id, src_id, rel, dst_id),
    CONSTRAINT ck_edge_noself CHECK (src_id <> dst_id),
    CONSTRAINT ck_edge_rel CHECK (rel IN ('spawns','derived_from','yields','proves','covers'))
);
CREATE INDEX IF NOT EXISTS idx_expedges_src ON exploration_edges(src_id, rel);
CREATE INDEX IF NOT EXISTS idx_expedges_dst ON exploration_edges(dst_id, rel);
-- cold-digest (Â§1): the 'covers' relation (digestâ†’member) postdates shipped installs,
-- whose rel CHECK is an inline auto-named constraint. Find and recreate it as ck_edge_rel.
DO $$
DECLARE cname text;
BEGIN
    SELECT conname INTO cname FROM pg_constraint
     WHERE conrelid='exploration_edges'::regclass AND contype='c'
       AND pg_get_constraintdef(oid) LIKE '%rel%'
       AND pg_get_constraintdef(oid) NOT LIKE '%covers%';
    IF cname IS NOT NULL THEN
        EXECUTE 'ALTER TABLE exploration_edges DROP CONSTRAINT '||quote_ident(cname);
        ALTER TABLE exploration_edges ADD CONSTRAINT ck_edge_rel
            CHECK (rel IN ('spawns','derived_from','yields','proves','covers'));
    END IF;
END $$;

CREATE TABLE IF NOT EXISTS exploration_anchors (
    node_id   BIGINT NOT NULL REFERENCES exploration_nodes(id) ON DELETE CASCADE,
    asset_id  BIGINT NOT NULL REFERENCES assets(id) ON DELETE CASCADE,
    PRIMARY KEY (node_id, asset_id)
);
CREATE INDEX IF NOT EXISTS idx_anchor_asset ON exploration_anchors(asset_id);

-- task_constraints: operator-authored operation constraints (allow/deny) for a task.
-- Extracted by the goals decomposer at round 0 (from goal/description), editable at
-- runtime by the main agent + æ€»è§ˆã€Œçº¦æŸç®¡ç†ã€. Injected into the planner/worker system
-- prompt each round (config-gated) to keep exploration within the operator's boundary.
CREATE TABLE IF NOT EXISTS task_constraints (
    id             BIGSERIAL PRIMARY KEY,
    exploration_id BIGINT NOT NULL REFERENCES explorations(id) ON DELETE CASCADE,
    kind           TEXT NOT NULL CHECK (kind IN ('allow','deny')),
    text           TEXT NOT NULL,
    origin         TEXT,
    created_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at     TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_task_constraints_exp ON task_constraints(exploration_id);

CREATE TABLE IF NOT EXISTS activity (
    id                 BIGSERIAL PRIMARY KEY,
    exploration_id     BIGINT NOT NULL REFERENCES explorations(id) ON DELETE CASCADE,
    node_id            BIGINT REFERENCES exploration_nodes(id) ON DELETE SET NULL,
    worker             TEXT,
    kind               TEXT,
    tool               TEXT,
    tool_use_id        TEXT,
    is_error           BOOLEAN NOT NULL DEFAULT false,
    summary            TEXT,
    detail             TEXT,
    metadata           JSONB NOT NULL DEFAULT '{}',
    input_tokens       INTEGER,
    output_tokens      INTEGER,
    cache_read_tokens  INTEGER,
    cache_write_tokens INTEGER,
    created_at         TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE activity ADD COLUMN IF NOT EXISTS metadata JSONB NOT NULL DEFAULT '{}';
-- main_seg segments the main-agent session into resettable conversations: a new
-- main session bumps the segment so its transcript + activity start clean while the
-- task's graph/assets/goal are untouched. NULL == legacy rows == segment 0 (the
-- original session). Only worker='mainagent' rows carry it.
ALTER TABLE activity ADD COLUMN IF NOT EXISTS main_seg INTEGER;
CREATE INDEX IF NOT EXISTS idx_act_node  ON activity(exploration_id, node_id, id);
CREATE INDEX IF NOT EXISTS idx_act_since ON activity(exploration_id, id);
CREATE INDEX IF NOT EXISTS idx_act_tool_call ON activity(exploration_id, tool_use_id, id)
  WHERE kind IN ('tool_use', 'tool_result');
-- Main/Plan history pages filter by worker (both carry NULL node_id, so idx_act_node
-- can't distinguish them); this covers reverse pagination of those sessions.
CREATE INDEX IF NOT EXISTS idx_act_worker ON activity(exploration_id, worker, id);
-- Main-session pages filter by segment on top of worker='mainagent'; this partial
-- index covers reverse pagination within one segment.
CREATE INDEX IF NOT EXISTS idx_act_main_seg ON activity(exploration_id, main_seg, id)
    WHERE worker='mainagent';
-- Task-list polls aggregate result usage and find the latest event repeatedly.
-- Cover the token columns for index-only aggregation and the timestamp order for
-- per-exploration latest-activity lookups.
CREATE INDEX IF NOT EXISTS idx_act_result_usage ON activity(exploration_id)
    INCLUDE (input_tokens, output_tokens, cache_read_tokens, cache_write_tokens)
    WHERE kind='result';
CREATE INDEX IF NOT EXISTS idx_act_latest ON activity(exploration_id, created_at DESC);

-- main_sessions records the resettable main-agent conversation segments of a task.
-- Segment 0 (the original session) is implicit and never stored; this table holds
-- only the extra segments created by "æ–°å»ºä¼šè¯" (seq >= 1). The current segment is
-- MAX(seq) or 0. Each segment gets its own transcript file + activity slice; the
-- task's exploration graph/assets/goal are shared and never reset.
CREATE TABLE IF NOT EXISTS main_sessions (
    exploration_id BIGINT NOT NULL REFERENCES explorations(id) ON DELETE CASCADE,
    seq            INTEGER NOT NULL,
    created_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (exploration_id, seq)
);

-- =====================================================================
-- C. LLM profiles
-- =====================================================================
CREATE TABLE IF NOT EXISTS settings (
    key        TEXT PRIMARY KEY,
    value      TEXT NOT NULL,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS llm_profiles (
    id               BIGSERIAL PRIMARY KEY,
    name             TEXT NOT NULL UNIQUE,
    format           TEXT NOT NULL CHECK (format IN ('openai','anthropic','openai-responses')),
    base_url         TEXT,
    proxy            TEXT,
    model            TEXT NOT NULL,
    api_key          TEXT,
    api_key_hint     TEXT,
    rate_per_second  DOUBLE PRECISION NOT NULL DEFAULT 0,
    rate_per_minute  DOUBLE PRECISION NOT NULL DEFAULT 0,
    context_window_k INTEGER NOT NULL DEFAULT 0,
    -- æ€è€ƒå‚æ•°æ‹†æˆä¸¤ä¸ªç‹¬ç«‹å­—æ®µï¼šthinking_type=æ€è€ƒå¼€å…³(''/disabled/enabled)ï¼Œ
    -- reasoning_effort=æ€è€ƒå¼ºåº¦(''/low/medium/high/xhigh/max)ï¼Œäº’ä¸ç‰µè¿žã€‚
    reasoning_effort TEXT NOT NULL DEFAULT '',
    thinking_type    TEXT NOT NULL DEFAULT '',
    is_default       BOOLEAN NOT NULL DEFAULT false,
    -- è½®è¯¢(æ•…éšœè½¬ç§»)å‚æ•°ï¼Œè§ docs/LLMè½®è¯¢è®¾è®¡.mdï¼š
    --   priority     é¡ºä½ï¼Œè¶Šå¤§è¶Šå…ˆè¢«é€‰ä¸­ï¼›æ¿€æ´»é…ç½®(is_default)æ°¸è¿œæŽ’é“¾é¦–ï¼Œä¸Žæœ¬å€¼æ— å…³ã€‚
    --   pool_exclude true=ä¸ä½œä¸ºæ•…éšœè½¬ç§»ç›®æ ‡(ä»å¯è¢« agent/ä»»åŠ¡æ˜¾å¼ç»‘å®šä½¿ç”¨)ã€‚
    priority         INTEGER NOT NULL DEFAULT 0,
    pool_exclude     BOOLEAN NOT NULL DEFAULT false,
    -- streaming=true(é»˜è®¤)èµ°æµå¼ SSEï¼›false èµ°çœŸÂ·éžæµå¼(stream:falseï¼Œä¸€æ¬¡æ€§ JSON)ã€‚
    streaming        BOOLEAN NOT NULL DEFAULT true,
    -- å•æ¬¡å›žå¤çš„è¾“å‡ºä¸Šé™(token)ã€‚0=ä¸å‘é€è¯¥å­—æ®µï¼Œç”±æœåŠ¡ç«¯é»˜è®¤å€¼å†³å®šâ€”â€”ä¿æŒæ—¢æœ‰è¡Œä¸ºã€‚
    -- ä¸Ž context_window_k(æ¨¡åž‹æ€»å®¹é‡ï¼Œä»…æœ¬åœ°ç”¨äºŽåŽ‹ç¼©é˜ˆå€¼)æ˜¯ä¸¤å›žäº‹ï¼šæœ¬å€¼ä¼šéšè¯·æ±‚å‘å‡ºã€‚
    max_tokens       INTEGER NOT NULL DEFAULT 0,
    -- è¾“å‡ºä¸Šé™ç”¨å“ªä¸ªè¯·æ±‚å­—æ®µåï¼Œä»…å¯¹ format='openai' ç”Ÿæ•ˆï¼š
    --   ''                      = max_tokens(é»˜è®¤ï¼Œå…¼å®¹ç»å¤§å¤šæ•°ç½‘å…³)
    --   'max_completion_tokens' = æ–°å­—æ®µï¼›OpenAI æŽ¨ç†æ¨¡åž‹(o ç³»åˆ—/GPT-5)åªè®¤å®ƒï¼Œ
    --                             å‘ max_tokens ä¼šè¢« unsupported_parameter æ‹’ç»ã€‚
    -- anthropic(max_tokens å¿…å¡«)ä¸Ž openai-responses(max_output_tokens)è‡ªå¸¦å­—æ®µåï¼Œä¸å—æ­¤å€¼å½±å“ã€‚
    max_tokens_field TEXT NOT NULL DEFAULT '',
    -- è‡ªå®šä¹‰ä¼šè¯å¤´ï¼šéžç©ºæ—¶æ¯æ¬¡è¯·æ±‚å¸¦ä¸€ä¸ªè¯¥åå­—çš„ HTTP å¤´ï¼Œå¤´å€¼=å½“å‰è¿è¡Œçš„ session id
    -- (chat ä¼šè¯/worker æ„å›¾)ã€‚ç”¨äºŽæŸäº›æŒ‰ session-id å¤´åšæç¤ºç¼“å­˜/ç²˜æ€§è·¯ç”±çš„ç½‘å…³ã€‚''=ä¸å‘é€ã€‚
    session_header_key TEXT NOT NULL DEFAULT '',
    -- é‡è¯•è¦†ç›–ï¼šæ¬¡æ•° 0=ç”¨å…¨å±€é»˜è®¤/-1=å…³é—­/>0=è¯¥å€¼ï¼›é—´éš” 0=ç”¨é»˜è®¤æŒ‡æ•°é€€é¿/>0=å›ºå®šæ¯«ç§’ã€‚
    -- ä¸‰ç»„åˆ†åˆ«å¯¹åº”å»ºè¿žé‡è¯•ã€ç©ºå“åº”é‡è¯•ã€åŒ provider å®‰å…¨çª—å£é‡è¯•ï¼Œè¯¦è§ä¸‹æ–¹ ALTER å¤„æ³¨é‡Šã€‚
    retry_connect_attempts    INTEGER NOT NULL DEFAULT 0,
    retry_connect_interval_ms INTEGER NOT NULL DEFAULT 0,
    retry_empty_attempts      INTEGER NOT NULL DEFAULT 0,
    retry_empty_interval_ms   INTEGER NOT NULL DEFAULT 0,
    retry_stream_attempts     INTEGER NOT NULL DEFAULT 0,
    retry_stream_interval_ms  INTEGER NOT NULL DEFAULT 0,
    created_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at       TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS uq_llm_one_default ON llm_profiles(is_default) WHERE is_default;
DROP TRIGGER IF EXISTS trg_llm_upd ON llm_profiles;
CREATE TRIGGER trg_llm_upd BEFORE UPDATE ON llm_profiles
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();
-- è½®è¯¢é¡ºä½/æŽ’é™¤æ ‡è®°ï¼›è¡¥æ—§åº“ã€‚é»˜è®¤ 0 / false = å…¨éƒ¨é…ç½®éƒ½å‚ä¸Žè½®è¯¢ã€‚
ALTER TABLE llm_profiles ADD COLUMN IF NOT EXISTS priority     INTEGER NOT NULL DEFAULT 0;
ALTER TABLE llm_profiles ADD COLUMN IF NOT EXISTS pool_exclude BOOLEAN NOT NULL DEFAULT false;
-- æµå¼å¼€å…³ï¼›è¡¥æ—§åº“ã€‚é»˜è®¤ true = ä¿æŒæ—¢æœ‰çš„æµå¼è¡Œä¸ºï¼Œæ—§é…ç½®æ— æ„Ÿå‡çº§ã€‚
ALTER TABLE llm_profiles ADD COLUMN IF NOT EXISTS streaming    BOOLEAN NOT NULL DEFAULT true;
-- æ”¾å¼€ format çº¦æŸä»¥å®¹çº³ openai-responses(OpenAI Responses API)ï¼›è¡¥æ—§åº“ã€‚
-- æ¯æ¬¡å¯åŠ¨æ‰§è¡Œ,å¹‚ç­‰:å…ˆåˆ æ—§ CHECK å†å»ºå«ä¸‰å€¼çš„æ–° CHECKã€‚
ALTER TABLE llm_profiles DROP CONSTRAINT IF EXISTS llm_profiles_format_check;
ALTER TABLE llm_profiles ADD  CONSTRAINT llm_profiles_format_check
    CHECK (format IN ('openai','anthropic','openai-responses'));

-- è¾“å‡ºä¸Šé™åŠå…¶å­—æ®µåï¼›è¡¥æ—§åº“ã€‚é»˜è®¤ 0 / '' = ä¸å‘é€ä¸Šé™ã€æ²¿ç”¨ max_tokens å­—æ®µåï¼Œ
-- æ—§é…ç½®è¡Œä¸ºå®Œå…¨ä¸å˜ã€‚
ALTER TABLE llm_profiles ADD COLUMN IF NOT EXISTS max_tokens       INTEGER NOT NULL DEFAULT 0;
ALTER TABLE llm_profiles ADD COLUMN IF NOT EXISTS max_tokens_field TEXT    NOT NULL DEFAULT '';
-- åŒ formatï¼šå…ˆåˆ å†å»ºï¼Œä¿è¯æ¯æ¬¡å¯åŠ¨å¹‚ç­‰ã€‚
ALTER TABLE llm_profiles DROP CONSTRAINT IF EXISTS llm_profiles_max_tokens_field_check;
ALTER TABLE llm_profiles ADD  CONSTRAINT llm_profiles_max_tokens_field_check
    CHECK (max_tokens_field IN ('','max_completion_tokens'));
ALTER TABLE llm_profiles DROP CONSTRAINT IF EXISTS llm_profiles_max_tokens_check;
ALTER TABLE llm_profiles ADD  CONSTRAINT llm_profiles_max_tokens_check
    CHECK (max_tokens >= 0);
-- è‡ªå®šä¹‰ä¼šè¯å¤´åï¼›è¡¥æ—§åº“ã€‚é»˜è®¤ '' = ä¸å‘é€ï¼Œæ—§é…ç½®è¡Œä¸ºä¸å˜ã€‚
ALTER TABLE llm_profiles ADD COLUMN IF NOT EXISTS session_header_key TEXT NOT NULL DEFAULT '';

-- å•é…ç½®çš„é‡è¯•è¦†ç›–ï¼ˆè§ docs/LLMé‡è¯•è®¾è®¡.mdï¼‰ã€‚ä¸‰ç»„å„è‡ªä¸€å¯¹ã€Œæ¬¡æ•° + å›ºå®šé—´éš”ã€ï¼Œ
-- è¯­ä¹‰ç»Ÿä¸€ï¼šæ¬¡æ•° 0=æ²¿ç”¨å…¨å±€é»˜è®¤ã€-1=å…³é—­è¯¥å±‚é‡è¯•ã€>0=ç”¨è¯¥å€¼ï¼›é—´éš” 0=æ²¿ç”¨è¯¥å±‚çš„
-- é»˜è®¤æŒ‡æ•°é€€é¿ã€>0=æ”¹ç”¨è¿™ä¸ªå›ºå®šæ¯«ç§’æ•°ã€‚å…¨éƒ¨é»˜è®¤ 0ï¼Œæ‰€ä»¥æ—§åº“/æ—§é…ç½®è¡Œä¸ºä¸å˜ã€‚
--   connect = å»ºè¿žé‡è¯•ï¼ˆSDK doStreamï¼šè¿žæŽ¥é‡ç½®/è¶…æ—¶/429/5xxï¼Œæµå¼€å§‹å‰ï¼‰
--   empty   = ç©ºå“åº”é‡è¯•ï¼ˆSDKï¼šå®Œæˆä½†æ²¡æœ‰ä»»ä½• content blockï¼Œä»… openai æ ¼å¼ï¼‰
--   stream  = åŒ provider å®‰å…¨çª—å£é‡è¯•ï¼ˆæœ¬é¡¹ç›® task_llmï¼šæœªäº¤ä»˜è¾“å‡ºå‰çš„æ–­æµé‡æ”¾ï¼‰
ALTER TABLE llm_profiles ADD COLUMN IF NOT EXISTS retry_connect_attempts    INTEGER NOT NULL DEFAULT 0;
ALTER TABLE llm_profiles ADD COLUMN IF NOT EXISTS retry_connect_interval_ms INTEGER NOT NULL DEFAULT 0;
ALTER TABLE llm_profiles ADD COLUMN IF NOT EXISTS retry_empty_attempts      INTEGER NOT NULL DEFAULT 0;
ALTER TABLE llm_profiles ADD COLUMN IF NOT EXISTS retry_empty_interval_ms   INTEGER NOT NULL DEFAULT 0;
ALTER TABLE llm_profiles ADD COLUMN IF NOT EXISTS retry_stream_attempts     INTEGER NOT NULL DEFAULT 0;
ALTER TABLE llm_profiles ADD COLUMN IF NOT EXISTS retry_stream_interval_ms  INTEGER NOT NULL DEFAULT 0;
-- åŒ formatï¼šå…ˆåˆ å†å»ºï¼Œä¿è¯æ¯æ¬¡å¯åŠ¨å¹‚ç­‰ã€‚æ¬¡æ•°ä¸‹é™ -1(å…³é—­)ï¼Œé—´éš”ä¸èƒ½ä¸ºè´Ÿã€‚
ALTER TABLE llm_profiles DROP CONSTRAINT IF EXISTS llm_profiles_retry_check;
ALTER TABLE llm_profiles ADD  CONSTRAINT llm_profiles_retry_check CHECK (
    retry_connect_attempts >= -1 AND retry_empty_attempts >= -1 AND retry_stream_attempts >= -1
    AND retry_connect_interval_ms >= 0 AND retry_empty_interval_ms >= 0 AND retry_stream_interval_ms >= 0);

-- æ€è€ƒå¼€å…³å­—æ®µ thinking_typeï¼Œä»Žæ—§çš„å•ä¸€ reasoning_effort è¯­ä¹‰ä¸€æ¬¡æ€§æ‹†åˆ†è€Œæ¥ã€‚
-- schema.sql æ¯æ¬¡å¯åŠ¨éƒ½æ‰§è¡Œï¼Œæ•…è¿ç§»å¿…é¡»åªè·‘ä¸€æ¬¡ï¼šä»…å½“è¯¥åˆ—å°šä¸å­˜åœ¨æ—¶æ‰å›žå¡«ï¼Œ
-- å¦åˆ™æ¯æ¬¡å¯åŠ¨éƒ½ä¼šæŠŠç”¨æˆ·åŽæ¥æ‰‹åŠ¨è®¾çš„ç»„åˆè¦†ç›–å›žåŽ»ã€‚æ—§ reasoning_effort è¯­ä¹‰ï¼š
--   'off'                    â†’ æ˜¾å¼å…³é—­  â†’ thinking_type='disabled'ï¼Œå¼ºåº¦æ¸…ç©º
--   'low/medium/high/max'    â†’ å¼€å¯+å¼ºåº¦ â†’ thinking_type='enabled'ï¼Œå¼ºåº¦ä¿ç•™
--   ''                       â†’ ä¸å‘é€    â†’ ä¸¤è€…çš†ç©º(é»˜è®¤)
DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_name = 'llm_profiles' AND column_name = 'thinking_type'
    ) THEN
        ALTER TABLE llm_profiles ADD COLUMN thinking_type TEXT NOT NULL DEFAULT '';
        UPDATE llm_profiles SET thinking_type = 'enabled'
            WHERE reasoning_effort IN ('low','medium','high','max');
        UPDATE llm_profiles SET thinking_type = 'disabled', reasoning_effort = ''
            WHERE reasoning_effort = 'off';
    END IF;
END $$;

-- LLM è½®è¯¢ç†”æ–­çŠ¶æ€ï¼šæŸä¸ªé…ç½®è¿žç»­å¤±è´¥(ä½™é¢ä¸è¶³/key å¤±æ•ˆ/é™æµ)åŽè¿›å…¥å†·å´ï¼Œå†·å´æœŸå†…
-- è½®è¯¢ç›´æŽ¥è·³è¿‡å®ƒã€‚å†…å­˜æ€ä¸ºå‡†ï¼Œè¿™é‡Œè½åº“åªä¸ºé‡å¯åŽä¸ä¸¢å†·å´çª—å£â€”â€”åŠ è½½æ—¶åªå–å°šæœª
-- åˆ°æœŸçš„è¡Œ(open_until > now)ï¼Œå·²åˆ°æœŸçš„è‡ªç„¶å›žåˆ°"æ­£å¸¸"ï¼Œç­‰ä¸‹ä¸€æ¬¡è°ƒç”¨åŠå¼€è¯•æŽ¢ã€‚
CREATE TABLE IF NOT EXISTS llm_profile_health (
    profile_id  BIGINT PRIMARY KEY REFERENCES llm_profiles(id) ON DELETE CASCADE,
    fails       INTEGER NOT NULL DEFAULT 0,  -- å½“å‰è¿žç»­å¤±è´¥æ¬¡æ•°(æˆåŠŸå³æ¸…é›¶)
    trips       INTEGER NOT NULL DEFAULT 0,  -- ç´¯è®¡ç†”æ–­æ¬¡æ•°,ç”¨äºŽå†·å´æ—¶é—´æŒ‡æ•°é€€é¿
    open_until  TIMESTAMPTZ,                 -- å†·å´æˆªæ­¢;NULL/è¿‡æœŸ = æœªç†”æ–­
    last_error  TEXT NOT NULL DEFAULT '',
    last_at     TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- =====================================================================
-- D. ä»»åŠ¡å±‚
-- =====================================================================
-- Global task categories are intentionally independent from task templates.
-- Deleting a category only moves its tasks back to the uncategorized bucket.
CREATE TABLE IF NOT EXISTS task_categories (
    id         BIGSERIAL PRIMARY KEY,
    name       TEXT NOT NULL,
    nkey       TEXT NOT NULL UNIQUE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_task_categories_name ON task_categories(name, id);
DROP TRIGGER IF EXISTS trg_task_categories_upd ON task_categories;
CREATE TRIGGER trg_task_categories_upd BEFORE UPDATE ON task_categories
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();

CREATE TABLE IF NOT EXISTS tasks (
    id             BIGSERIAL PRIMARY KEY,
    name           TEXT NOT NULL DEFAULT '',
    category_id    BIGINT REFERENCES task_categories(id) ON DELETE SET NULL,
    description    TEXT NOT NULL,
    goal           TEXT NOT NULL,
    exploration_id BIGINT NOT NULL UNIQUE
                     REFERENCES explorations(id) ON DELETE RESTRICT,
    status         TEXT NOT NULL DEFAULT 'created'
                     CHECK (status IN ('created','running','paused','done','failed','timeout')),
    paused         BOOLEAN NOT NULL DEFAULT false,
    queued         BOOLEAN NOT NULL DEFAULT false,
    queued_at      TIMESTAMPTZ,
    queue_mode     TEXT NOT NULL DEFAULT '',
    llm_profile_id BIGINT REFERENCES llm_profiles(id) ON DELETE SET NULL,
    active_llm_profile_id BIGINT REFERENCES llm_profiles(id) ON DELETE SET NULL,
    llm_chain_revision BIGINT NOT NULL DEFAULT 0,
    company_id     BIGINT REFERENCES companies(id) ON DELETE SET NULL,
    parent_ref     TEXT,
    timeout_seconds INTEGER NOT NULL DEFAULT 0,
    plan_heartbeat_seconds INTEGER NOT NULL DEFAULT 300,
    coverage_enabled BOOLEAN NOT NULL DEFAULT true,
    pinned_at      TIMESTAMPTZ,
    first_run_at   TIMESTAMPTZ,
    deadline_at    TIMESTAMPTZ,
    archived_at    TIMESTAMPTZ,
    deleted_at     TIMESTAMPTZ,
    completed_at   TIMESTAMPTZ,
    created_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at     TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_tasks_alive  ON tasks(created_at DESC) WHERE deleted_at IS NULL;
CREATE INDEX IF NOT EXISTS idx_tasks_status ON tasks(status)          WHERE deleted_at IS NULL;
DROP TRIGGER IF EXISTS trg_tasks_upd ON tasks;
CREATE TRIGGER trg_tasks_upd BEFORE UPDATE ON tasks
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();
-- planner å¿ƒè·³è§¦å‘é—´éš”(ç§’);è¡¥æ—§åº“ã€‚é»˜è®¤ 300s(5min)ã€‚è§ docs/planner-trigger-impl-plan.md
ALTER TABLE tasks ADD COLUMN IF NOT EXISTS plan_heartbeat_seconds INTEGER NOT NULL DEFAULT 300;
-- å¹¶å‘ä¸Šé™æŒ‚èµ·æ€;è¡¥æ—§åº“ã€‚true=å› å¹¶å‘ä¸Šé™æŽ’é˜Ÿã€ç­‰å¾…ç©ºä½è‡ªåŠ¨å¯åŠ¨ã€‚
ALTER TABLE tasks ADD COLUMN IF NOT EXISTS queued BOOLEAN NOT NULL DEFAULT false;
-- èµ„äº§è¦†ç›–åº¦åŠŸèƒ½å¼€å…³;è¡¥æ—§åº“ã€‚true(é»˜è®¤)=è®¡ç®—/å±•ç¤ºæµ‹è¯•è¦†ç›–åº¦ã€è‡ªåŠ¨ç´¯ç§¯æµ‹è¯•èŒƒå›´ã€
-- ç»™ agent å¼€æ”¾ add_task_scope/list_untested_assets;false=å…¨éƒ¨å…³é—­(è§ task_scope.go)ã€‚
-- å­˜é‡ä»»åŠ¡é»˜è®¤ true ä¿æŒåŽŸè¡Œä¸º;company å…³è”(task_scope kind=company)ä¸å—æ­¤å¼€å…³å½±å“ã€‚
ALTER TABLE tasks ADD COLUMN IF NOT EXISTS coverage_enabled BOOLEAN NOT NULL DEFAULT true;
-- queued_at makes admission FIFO reflect the actual enqueue order rather than the
-- task creation order. queue_mode distinguishes first bootstrap from resuming an
-- exploration that already owns goals/history.
ALTER TABLE tasks ADD COLUMN IF NOT EXISTS queued_at TIMESTAMPTZ;
ALTER TABLE tasks ADD COLUMN IF NOT EXISTS queue_mode TEXT NOT NULL DEFAULT '';
-- å¯é€‰çš„ä»»åŠ¡åç§°;è¡¥æ—§åº“ã€‚ç©ºä¸²=æœªå‘½å,å‰ç«¯å±•ç¤ºæ—¶å›žé€€åˆ°æè¿°ã€‚
ALTER TABLE tasks ADD COLUMN IF NOT EXISTS name TEXT NOT NULL DEFAULT '';
ALTER TABLE tasks ADD COLUMN IF NOT EXISTS category_id BIGINT REFERENCES task_categories(id) ON DELETE SET NULL;
ALTER TABLE tasks ADD COLUMN IF NOT EXISTS pinned_at TIMESTAMPTZ;
ALTER TABLE tasks ADD COLUMN IF NOT EXISTS active_llm_profile_id BIGINT REFERENCES llm_profiles(id) ON DELETE SET NULL;
ALTER TABLE tasks ADD COLUMN IF NOT EXISTS llm_chain_revision BIGINT NOT NULL DEFAULT 0;
ALTER TABLE tasks ADD COLUMN IF NOT EXISTS archived_at TIMESTAMPTZ;
CREATE INDEX IF NOT EXISTS idx_tasks_category ON tasks(category_id, created_at DESC)
    WHERE deleted_at IS NULL AND category_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_tasks_pinned ON tasks(pinned_at DESC)
    WHERE deleted_at IS NULL AND pinned_at IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_tasks_archived ON tasks(archived_at DESC)
    WHERE archived_at IS NOT NULL;

-- Cold task archives retain only compact metadata in PostgreSQL. The complete
-- task payload lives in a versioned .tar.zst package under data/archives/tasks.
-- task_id stays unique so an operation can be retried safely after a restart.
CREATE TABLE IF NOT EXISTS task_archives (
    id                         BIGSERIAL PRIMARY KEY,
    task_id                    BIGINT NOT NULL UNIQUE REFERENCES tasks(id) ON DELETE CASCADE,
    state                      TEXT NOT NULL DEFAULT 'archive_queued' CHECK (state IN (
                                   'archive_queued','archiving','archive_failed','ready',
                                   'restore_queued','restoring','restore_failed',
                                   'delete_queued','deleting','delete_failed'
                               )),
    phase                      TEXT NOT NULL DEFAULT 'queued',
    progress                   INTEGER NOT NULL DEFAULT 0 CHECK (progress BETWEEN 0 AND 100),
    error                      TEXT NOT NULL DEFAULT '',
    warnings                   JSONB NOT NULL DEFAULT '[]',
    format_version             INTEGER NOT NULL DEFAULT 2,
    archive_path               TEXT NOT NULL DEFAULT '',
    sha256                     TEXT NOT NULL DEFAULT '',
    original_size              BIGINT NOT NULL DEFAULT 0,
    compressed_size            BIGINT NOT NULL DEFAULT 0,
    task_name                  TEXT NOT NULL DEFAULT '',
    task_description           TEXT NOT NULL DEFAULT '',
    task_goal                  TEXT NOT NULL DEFAULT '',
    original_status            TEXT NOT NULL DEFAULT '',
    category_id_snapshot       BIGINT,
    category_name_snapshot     TEXT NOT NULL DEFAULT '',
    source_task_ids            BIGINT[] NOT NULL DEFAULT '{}',
    remaining_timeout_seconds  BIGINT NOT NULL DEFAULT 0,
    data_counts                JSONB NOT NULL DEFAULT '{}',
    aggregate_stats            JSONB NOT NULL DEFAULT '{}',
    archived_at                TIMESTAMPTZ,
    requested_at               TIMESTAMPTZ NOT NULL DEFAULT now(),
    created_at                 TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at                 TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE task_archives ALTER COLUMN format_version SET DEFAULT 2;
CREATE INDEX IF NOT EXISTS idx_task_archives_state ON task_archives(state, requested_at, id);
CREATE INDEX IF NOT EXISTS idx_task_archives_archived ON task_archives(archived_at DESC, id DESC);
CREATE INDEX IF NOT EXISTS idx_task_archives_sources ON task_archives USING GIN(source_task_ids);
DROP TRIGGER IF EXISTS trg_task_archives_upd ON task_archives;
CREATE TRIGGER trg_task_archives_upd BEFORE UPDATE ON task_archives
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- Reusable task description/goal presets. nkey is the normalized, case-insensitive
-- identity used to reject visually equivalent duplicate names.
CREATE TABLE IF NOT EXISTS task_templates (
    id          BIGSERIAL PRIMARY KEY,
    name        TEXT NOT NULL,
    nkey        TEXT NOT NULL UNIQUE,
    description TEXT NOT NULL,
    goal        TEXT NOT NULL,
    -- é¢„è®¾çš„ä»»åŠ¡åˆ†ç±»ï¼›åˆ†ç±»åˆ é™¤æ—¶ç½®ç©ºï¼ˆä¸Ž tasks.category_id ä¸€è‡´ï¼Œä¸é˜»æ–­ï¼‰ã€‚
    category_id     BIGINT REFERENCES task_categories(id) ON DELETE SET NULL,
    -- é¢„è®¾çš„ä»»åŠ¡çº§æ‹¦æˆª/å…è®¸è§„åˆ™å¿«ç…§(AssetInterceptRuleInput æ•°ç»„)ï¼›åº”ç”¨æ¨¡æ¿æ—¶çŒè¿›æ–°ä»»åŠ¡ã€‚
    intercept_rules JSONB NOT NULL DEFAULT '[]',
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
-- è¡¥æ—§åº“(å·²å‘ç‰ˆ,åŠ åˆ—å¸¦ IF NOT EXISTS)ã€‚
ALTER TABLE task_templates ADD COLUMN IF NOT EXISTS category_id BIGINT REFERENCES task_categories(id) ON DELETE SET NULL;
ALTER TABLE task_templates ADD COLUMN IF NOT EXISTS intercept_rules JSONB NOT NULL DEFAULT '[]';
CREATE INDEX IF NOT EXISTS idx_task_templates_updated ON task_templates(updated_at DESC, id DESC);
DROP TRIGGER IF EXISTS trg_task_templates_upd ON task_templates;
CREATE TRIGGER trg_task_templates_upd BEFORE UPDATE ON task_templates
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- Direct, read-only task context inheritance. Relations are intentionally not
-- recursive: a task sees only the source tasks explicitly chosen at creation.
CREATE TABLE IF NOT EXISTS task_relations (
    task_id        BIGINT NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
    source_task_id BIGINT NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
    created_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (task_id, source_task_id),
    CONSTRAINT ck_task_relation_not_self CHECK (task_id <> source_task_id)
);
CREATE INDEX IF NOT EXISTS idx_task_relations_source ON task_relations(source_task_id);

-- Task/asset provenance supplements the legacy assets.task_ids association. The
-- array remains the compatibility source for existing query and cleanup paths;
-- this relation records how each association was obtained for operator review.
CREATE TABLE IF NOT EXISTS task_asset_links (
    task_id        BIGINT NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
    asset_id       BIGINT NOT NULL REFERENCES assets(id) ON DELETE CASCADE,
    source         TEXT NOT NULL DEFAULT 'system',
    source_summary TEXT NOT NULL DEFAULT '',
    source_node_id BIGINT REFERENCES exploration_nodes(id) ON DELETE SET NULL,
    created_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (task_id, asset_id)
);
CREATE INDEX IF NOT EXISTS idx_task_asset_links_asset ON task_asset_links(asset_id, task_id);
CREATE INDEX IF NOT EXISTS idx_task_asset_links_node ON task_asset_links(source_node_id)
    WHERE source_node_id IS NOT NULL;
DROP TRIGGER IF EXISTS trg_task_asset_links_upd ON task_asset_links;
CREATE TRIGGER trg_task_asset_links_upd BEFORE UPDATE ON task_asset_links
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- Keep provenance rows synchronized when existing asset upsert paths append or
-- remove task ids. Detailed callers overwrite the generic source after upsert.
CREATE OR REPLACE FUNCTION sync_task_asset_links() RETURNS trigger AS $$
BEGIN
    INSERT INTO task_asset_links(task_id, asset_id, source, source_summary)
    SELECT task.id, NEW.id, 'system', 'ä»»åŠ¡æ‰§è¡ŒæœŸé—´è‡ªåŠ¨å…³è”'
    FROM unnest(NEW.task_ids) AS requested(task_id)
    JOIN tasks task ON task.id=requested.task_id AND task.deleted_at IS NULL
    ON CONFLICT (task_id, asset_id) DO NOTHING;

    DELETE FROM task_asset_links link
    WHERE link.asset_id=NEW.id
      AND NOT (link.task_id=ANY(NEW.task_ids));
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;
DROP TRIGGER IF EXISTS trg_assets_task_links ON assets;
CREATE TRIGGER trg_assets_task_links AFTER INSERT OR UPDATE OF task_ids ON assets
    FOR EACH ROW EXECUTE FUNCTION sync_task_asset_links();

-- Existing installations receive an auditable legacy source without rewriting
-- task_ids. Ignore stale array ids that no longer resolve to a live task.
INSERT INTO task_asset_links(task_id, asset_id, source, source_summary)
SELECT task.id, asset.id, 'legacy', 'ç”±åŽ†å²ä»»åŠ¡èµ„äº§å…³è”è¿ç§»'
FROM assets asset
CROSS JOIN LATERAL unnest(asset.task_ids) AS requested(task_id)
JOIN tasks task ON task.id=requested.task_id AND task.deleted_at IS NULL
ON CONFLICT (task_id, asset_id) DO NOTHING;

-- Ordered task-level LLM failover chain. A quota-exhausted entry is skipped
-- until the user saves/resets the chain, which clears all failure state.
CREATE TABLE IF NOT EXISTS task_llm_profiles (
    task_id          BIGINT NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
    profile_id       BIGINT NOT NULL REFERENCES llm_profiles(id) ON DELETE CASCADE,
    position         INTEGER NOT NULL CHECK (position >= 0),
    status           TEXT NOT NULL DEFAULT 'ready'
                       CHECK (status IN ('ready','quota_exhausted')),
    last_error       TEXT,
    exhausted_at     TIMESTAMPTZ,
    created_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (task_id, profile_id),
    UNIQUE (task_id, position)
);
CREATE INDEX IF NOT EXISTS idx_task_llm_profiles_order ON task_llm_profiles(task_id, position);
CREATE INDEX IF NOT EXISTS idx_task_llm_profiles_profile ON task_llm_profiles(profile_id, task_id);
CREATE INDEX IF NOT EXISTS idx_tasks_llm_profile ON tasks(llm_profile_id) WHERE llm_profile_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_tasks_active_llm_profile ON tasks(active_llm_profile_id) WHERE active_llm_profile_id IS NOT NULL;
DROP TRIGGER IF EXISTS trg_task_llm_profiles_upd ON task_llm_profiles;
CREATE TRIGGER trg_task_llm_profiles_upd BEFORE UPDATE ON task_llm_profiles
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- One-time-compatible backfill: old pinned tasks become one-entry chains. A user
-- can still clear the chain later because the update path also clears the legacy
-- llm_profile_id column, preventing this block from re-adding it on restart.
INSERT INTO task_llm_profiles(task_id, profile_id, position)
SELECT t.id, t.llm_profile_id, 0
FROM tasks t
WHERE t.llm_profile_id IS NOT NULL
  AND NOT EXISTS (SELECT 1 FROM task_llm_profiles x WHERE x.task_id=t.id)
ON CONFLICT DO NOTHING;
UPDATE tasks t
SET active_llm_profile_id = t.llm_profile_id
WHERE t.active_llm_profile_id IS NULL
  AND t.llm_profile_id IS NOT NULL
  AND EXISTS (SELECT 1 FROM task_llm_profiles x WHERE x.task_id=t.id AND x.profile_id=t.llm_profile_id);

-- ä»»åŠ¡æµ‹è¯•èŒƒå›´ï¼ˆèµ„äº§è¦†ç›–åº¦çš„åˆ†æ¯ + æŽˆæƒè¾¹ç•Œï¼‰ã€‚
--   è‡ªåŠ¨å¡«(source='auto')ï¼šinsertAssets é¡¶å±‚æŒ‰ worker æ˜¾å¼æ’å…¥çš„èµ„äº§ç±»åž‹åŠ ä¿å®ˆèŒƒå›´
--     ï¼ˆroot_domainâ†’root_domainï¼Œsubdomain/service/endpointâ†’subdomain(host)ï¼Œipâ†’ipï¼‰ï¼›
--     side-effect æ´¾ç”Ÿçš„èµ„äº§ä¸å…¥èŒƒå›´ï¼ˆé’©å­åœ¨ handler é¡¶å±‚ï¼Œæ´¾ç”Ÿåœ¨ db å±‚å†…éƒ¨ï¼‰ã€‚
--   agent å¡«(source='agent')ï¼šadd_task_scope åŠ  company/root_domain/subdomain/ipã€‚
-- è¦†ç›–åº¦ = åŒ¹é… active è¡Œçš„ assetsï¼ˆåˆ†æ¯ï¼‰ä¸­ï¼Œè¢« fact èŠ‚ç‚¹é”šå®šè¿‡çš„å æ¯”ï¼ˆåˆ†å­ï¼‰ã€‚
CREATE TABLE IF NOT EXISTS task_scope (
    id          BIGSERIAL PRIMARY KEY,
    task_id     BIGINT NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
    kind        TEXT NOT NULL CHECK (kind IN ('company','root_domain','subdomain','ip','cidr','icp','keyword')),
    company_id  BIGINT REFERENCES companies(id) ON DELETE CASCADE,  -- kind='company'
    domain      TEXT,          -- root_domain / subdomain
    net         CIDR,          -- ip / cidr
    value       TEXT,          -- icp / keyword
    source      TEXT NOT NULL DEFAULT 'auto' CHECK (source IN ('auto','agent','manual')),
    reason      TEXT,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
-- æ—§åº“å‡çº§ï¼šæ‰©å±•ä»»åŠ¡èŒƒå›´ï¼Œä½¿å…¶ä¸Žä¼ä¸šèŒƒå›´çš„å•æ–‡æœ¬æ¡†è¯†åˆ«èƒ½åŠ›ä¸€è‡´ã€‚
ALTER TABLE task_scope ADD COLUMN IF NOT EXISTS value TEXT;
ALTER TABLE task_scope DROP CONSTRAINT IF EXISTS task_scope_kind_check;
ALTER TABLE task_scope ADD CONSTRAINT task_scope_kind_check
    CHECK (kind IN ('company','root_domain','subdomain','ip','cidr','icp','keyword'));
-- åŽ»é‡ï¼šåŒä¸€ task çš„åŒä¸€æ¡èŒƒå›´åªå­˜ä¸€æ¬¡ï¼ˆè‡ªåŠ¨å¡«æ‰¹é‡æ’å…¥é å®ƒå¹‚ç­‰ï¼‰ã€‚
DROP INDEX IF EXISTS uq_task_scope;
CREATE UNIQUE INDEX IF NOT EXISTS uq_task_scope_v2 ON task_scope(
    task_id, kind, COALESCE(domain,''), COALESCE(net::text,''), COALESCE(company_id,0), COALESCE(value,''));
CREATE INDEX IF NOT EXISTS idx_ts_domain  ON task_scope(domain) WHERE kind IN ('root_domain','subdomain');
CREATE INDEX IF NOT EXISTS idx_ts_net     ON task_scope USING GIST(net inet_ops) WHERE kind IN ('ip','cidr');
CREATE INDEX IF NOT EXISTS idx_ts_company ON task_scope(company_id) WHERE kind = 'company';

-- =====================================================================
-- E. Agents / æç¤ºè¯æ¨¡æ¿ / å˜é‡ç›®å½•
-- =====================================================================
CREATE TABLE IF NOT EXISTS agents (
    id                BIGSERIAL PRIMARY KEY,
    key               TEXT NOT NULL UNIQUE CHECK (key ~ '^[a-z][a-z0-9_]*$'),
    name              TEXT NOT NULL,
    description       TEXT,
    role              TEXT NOT NULL,
    builtin           BOOLEAN NOT NULL DEFAULT true,
    enabled           BOOLEAN NOT NULL DEFAULT true,
    llm_profile_id    BIGINT REFERENCES llm_profiles(id) ON DELETE SET NULL,
    current_prompt_id BIGINT,
    max_turns         INTEGER NOT NULL DEFAULT 0,
    run_seconds       INTEGER NOT NULL DEFAULT 1200,
    web_search        BOOLEAN NOT NULL DEFAULT false,
    interactive_shell BOOLEAN NOT NULL DEFAULT false,
    wrapup_prompt     TEXT NOT NULL DEFAULT '',
    wrapup_max_turns  INTEGER NOT NULL DEFAULT 0,
    task_timeout_wrapup_prompt    TEXT NOT NULL DEFAULT '',
    task_timeout_wrapup_max_turns INTEGER NOT NULL DEFAULT 0,
    trigger_run_mode     TEXT    NOT NULL DEFAULT 'serial'  CHECK (trigger_run_mode IN ('serial','parallel')),
    trigger_merge_mode   TEXT    NOT NULL DEFAULT 'all' CHECK (trigger_merge_mode IN ('by_task','all','none')),
    trigger_max_parallel INTEGER NOT NULL DEFAULT 5,
    created_at        TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at        TIMESTAMPTZ NOT NULL DEFAULT now(),
    CONSTRAINT agents_role_ck CHECK (role IN ('goals','main','planner','worker','assistant'))
);
-- åŠ åˆ—è¿ç§»(å·²å‘ç‰ˆ,æ—§åº“å‡çº§è¡¥åˆ—;æ–°åº“ CREATE å·²å«ã€‚è¿ç§»ä¸å¸¦ CHECK:æ—§åº“å­˜é‡å®‰å…¨ + åŽç«¯å†™å…¥ç™½åå•å…œåº•)ã€‚
ALTER TABLE agents ADD COLUMN IF NOT EXISTS trigger_run_mode     TEXT    NOT NULL DEFAULT 'serial';
ALTER TABLE agents ADD COLUMN IF NOT EXISTS trigger_merge_mode   TEXT    NOT NULL DEFAULT 'all';
ALTER TABLE agents ADD COLUMN IF NOT EXISTS trigger_max_parallel INTEGER NOT NULL DEFAULT 5;
-- per-agent LLM ç»‘å®š(agent çº§é»˜è®¤æ¨¡åž‹):åˆ—è‡ªåˆç‰ˆå³åœ¨ä¸Šæ–¹ CREATE ä¸­,æ­¤ ALTER ä»…ä¸ºæžæ—§åº“å…œåº•(å¹‚ç­‰)ã€‚
ALTER TABLE agents ADD COLUMN IF NOT EXISTS llm_profile_id BIGINT REFERENCES llm_profiles(id) ON DELETE SET NULL;
-- run_seconds å•æ¬¡ run å¢™é’Ÿé»˜è®¤ 600â†’1200:åªæ”¹åˆ—é»˜è®¤(å½±å“å°†æ¥æ–°æ’å…¥çš„è¡Œ),ä¸åŠ¨æ—§åº“å­˜é‡è¡Œã€‚
ALTER TABLE agents ALTER COLUMN run_seconds SET DEFAULT 1200;
CREATE INDEX IF NOT EXISTS idx_agents_llm_profile ON agents(llm_profile_id) WHERE llm_profile_id IS NOT NULL;
DROP TRIGGER IF EXISTS trg_agents_upd ON agents;
CREATE TRIGGER trg_agents_upd BEFORE UPDATE ON agents
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();

CREATE TABLE IF NOT EXISTS agent_prompts (
    id            BIGSERIAL PRIMARY KEY,
    agent_id      BIGINT NOT NULL REFERENCES agents(id) ON DELETE CASCADE,
    version       INT NOT NULL,
    template_text TEXT NOT NULL,
    note          TEXT,
    updated_by    TEXT,
    created_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (agent_id, version)
);
-- å¾ªçŽ¯å¤–é”®ï¼šagents.current_prompt_id â†’ agent_prompts.idï¼ˆéœ€åœ¨ä¸¤è¡¨åˆ›å»ºåŽåŠ ï¼‰
DO $$ BEGIN
    ALTER TABLE agents ADD CONSTRAINT fk_agents_curprompt
        FOREIGN KEY (current_prompt_id) REFERENCES agent_prompts(id) ON DELETE SET NULL;
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

CREATE TABLE IF NOT EXISTS agent_prompt_vars (
    id          BIGSERIAL PRIMARY KEY,
    agent_id    BIGINT NOT NULL REFERENCES agents(id) ON DELETE CASCADE,
    var_name    TEXT NOT NULL,
    description TEXT,
    example     TEXT,
    source      TEXT NOT NULL CHECK (source IN ('exploration','runtime','distilled')),
    UNIQUE (agent_id, var_name)
);

-- =====================================================================
-- F. MCP æœåŠ¡
-- =====================================================================
CREATE TABLE IF NOT EXISTS mcp_servers (
    id          BIGSERIAL PRIMARY KEY,
    name        TEXT NOT NULL UNIQUE,
    transport   TEXT NOT NULL CHECK (transport IN ('stdio','http','sse')),
    command     TEXT,
    args        JSONB NOT NULL DEFAULT '[]',
    env         JSONB NOT NULL DEFAULT '{}',
    url         TEXT,
    enabled     BOOLEAN NOT NULL DEFAULT true,
    insecure    BOOLEAN NOT NULL DEFAULT false,  -- http: è·³è¿‡ TLS è¯ä¹¦æ ¡éªŒ(è‡ªç­¾è¯ä¹¦åœºæ™¯, issue #108)
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Allow legacy MCP SSE servers on databases created before SSE support.
ALTER TABLE mcp_servers DROP CONSTRAINT IF EXISTS mcp_servers_transport_check;
ALTER TABLE mcp_servers ADD CONSTRAINT mcp_servers_transport_check
    CHECK (transport IN ('stdio','http','sse'));
-- æ—§åº“è¡¥åˆ—(schema.sql æ¯æ¬¡å¯åŠ¨éƒ½ä¼š Exec)ã€‚
ALTER TABLE mcp_servers ADD COLUMN IF NOT EXISTS insecure BOOLEAN NOT NULL DEFAULT false;
DROP TRIGGER IF EXISTS trg_mcp_upd ON mcp_servers;
CREATE TRIGGER trg_mcp_upd BEFORE UPDATE ON mcp_servers
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- é»˜è®¤æ•°æ®æºå ä½ï¼šScopeSentry èµ„äº§åŒæ­¥ MCPï¼ˆåœ°å€ä¸Žè®¤è¯å‡ç•™ç©ºã€æœªå¯ç”¨ï¼‰ã€‚
-- ä¾›ã€Œèµ„äº§åŒæ­¥ã€é¡µæ£€æµ‹æ•°æ®æºæ˜¯å¦å·²é…ç½®ï¼›ç”¨æˆ·åœ¨é¡µé¢å¡«å…¥ url ä¸Ž X-API-Key åŽå†å¯ç”¨ã€‚
-- ä»…åœ¨ç¼ºå¤±æ—¶æ’å…¥ï¼Œç»ä¸è¦†ç›–ç”¨æˆ·å·²é…ç½®/å·²å¯ç”¨çš„æœåŠ¡å™¨ï¼ˆschema.sql æ¯æ¬¡å¯åŠ¨éƒ½ä¼š Execï¼‰ã€‚
INSERT INTO mcp_servers (name, transport, url, env, enabled)
VALUES ('ScopeSentry', 'http', NULL, '{"X-API-Key":""}', false)
ON CONFLICT (name) DO NOTHING;

CREATE TABLE IF NOT EXISTS mcp_tools_cache (
    id            BIGSERIAL PRIMARY KEY,
    server_id     BIGINT NOT NULL REFERENCES mcp_servers(id) ON DELETE CASCADE,
    tool_name     TEXT NOT NULL,
    description   TEXT,
    schema        JSONB,
    discovered_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (server_id, tool_name)
);

-- =====================================================================
-- G. å¯è§æ€§ï¼šagent Ã— mcp / skill
-- =====================================================================
CREATE TABLE IF NOT EXISTS agent_visibility (
    agent_id      BIGINT NOT NULL REFERENCES agents(id) ON DELETE CASCADE,
    resource_kind TEXT   NOT NULL CHECK (resource_kind IN ('mcp')),
    resource_id   BIGINT NOT NULL,
    mcp_tool_name TEXT   NOT NULL DEFAULT '',
    enabled       BOOLEAN NOT NULL DEFAULT true,
    created_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (agent_id, resource_kind, resource_id, mcp_tool_name)
);
CREATE INDEX IF NOT EXISTS idx_vis_resource ON agent_visibility(resource_kind, resource_id);

CREATE TABLE IF NOT EXISTS agent_skill_visibility (
    agent_id   BIGINT NOT NULL REFERENCES agents(id) ON DELETE CASCADE,
    skill_name TEXT   NOT NULL,
    enabled    BOOLEAN NOT NULL DEFAULT true,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (agent_id, skill_name)
);
CREATE INDEX IF NOT EXISTS idx_askv_skill ON agent_skill_visibility(skill_name);

-- Skill è°ƒç”¨è´¦æœ¬ï¼ˆè§ db/skill_usage.goï¼‰ã€‚ä¸€æ¬¡ Skill() è°ƒç”¨ä¸€è¡Œï¼Œåªè®°ç»´åº¦ä¸è®°æ­£æ–‡ã€‚
-- åˆ»æ„ä¸è®¾å¤–é”®ï¼šä»»åŠ¡/ä¼šè¯åˆ é™¤åŽç»Ÿè®¡ä»è¦ä¿ç•™ï¼ˆä¸Ž llm_usage åŒç†ï¼‰ï¼Œskill æœ¬èº«ä¹Ÿåªæ˜¯
-- æ–‡ä»¶ç³»ç»Ÿä¸Šçš„ç›®å½•åï¼Œæ²¡æœ‰å¯¹åº”çš„è¡¨ã€‚
CREATE TABLE IF NOT EXISTS skill_usage (
    id             BIGSERIAL PRIMARY KEY,
    ts             TIMESTAMPTZ NOT NULL DEFAULT now(),
    skill          TEXT NOT NULL,
    agent_key      TEXT,
    task_id        BIGINT,
    exploration_id BIGINT,
    intent_id      BIGINT,
    session_id     TEXT,
    args_len       INTEGER NOT NULL DEFAULT 0,
    -- false = æ¨¡åž‹ç‚¹åäº†ä¸€ä¸ªä¸å­˜åœ¨çš„ skill(æœªå‘½ä¸­)ã€‚è¿™ç±»è¡ŒåŒæ ·ä¿ç•™ï¼šå®ƒåæ˜ "æƒ³ç”¨ä½†æ²¡æœ‰"
    -- çš„ç¼ºå£ï¼Œæ˜¯è¡¥ skill çš„ä¾æ®ã€‚
    found          BOOLEAN NOT NULL DEFAULT true
);
CREATE INDEX IF NOT EXISTS idx_skill_usage_skill ON skill_usage(skill, ts DESC);
CREATE INDEX IF NOT EXISTS idx_skill_usage_task  ON skill_usage(task_id);

-- å·¥å…·è°ƒç”¨è´¦æœ¬ï¼ˆè§ db/tool_usage.goï¼‰ã€‚ä¸€æ¬¡å®žé™… CoreTool.Call ä¸€è¡Œï¼Œåªè®°å½’å±žç»´åº¦ï¼Œ
-- ä¸ä¿å­˜å·¥å…·å‚æ•°æˆ–è¿”å›žå†…å®¹ã€‚åˆ»æ„ä¸è®¾å¤–é”®ï¼Œä»»åŠ¡ã€ä¼šè¯æˆ–è‡ªå®šä¹‰å·¥å…·åˆ é™¤åŽä»ä¿ç•™ç»Ÿè®¡ã€‚
CREATE TABLE IF NOT EXISTS tool_usage (
    id             BIGSERIAL PRIMARY KEY,
    ts             TIMESTAMPTZ NOT NULL DEFAULT now(),
    tool_key       TEXT NOT NULL,
    agent_key      TEXT,
    task_id        BIGINT,
    exploration_id BIGINT,
    intent_id      BIGINT,
    session_id     TEXT
);
CREATE INDEX IF NOT EXISTS idx_tool_usage_tool ON tool_usage(tool_key, ts DESC);
CREATE INDEX IF NOT EXISTS idx_tool_usage_task ON tool_usage(task_id);

-- =====================================================================
-- H. å†…ç½®å·¥å…·ç›®å½•
-- =====================================================================
CREATE TABLE IF NOT EXISTS tools (
    key         TEXT PRIMARY KEY,
    system      BOOLEAN NOT NULL DEFAULT true,
    description TEXT    NOT NULL DEFAULT '',
    schema      JSONB   NOT NULL DEFAULT '{}',
    agents      JSONB   NOT NULL DEFAULT '[]',
    enabled     BOOLEAN NOT NULL DEFAULT true,
    kind        TEXT    NOT NULL DEFAULT 'builtin',
    exec        JSONB   NOT NULL DEFAULT '{}',
    deferred    BOOLEAN NOT NULL DEFAULT false,
    updated_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
DROP TRIGGER IF EXISTS trg_tools_upd ON tools;
CREATE TRIGGER trg_tools_upd BEFORE UPDATE ON tools
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- =====================================================================
-- I. ä¼šè¯ï¼ˆå¯¹è¯é¡µï¼‰
-- =====================================================================
CREATE TABLE IF NOT EXISTS conversations (
    id             BIGSERIAL PRIMARY KEY,
    agent_key      TEXT NOT NULL,
    title          TEXT NOT NULL DEFAULT '',
    llm_profile_id BIGINT REFERENCES llm_profiles(id) ON DELETE SET NULL,
    pinned_at      TIMESTAMPTZ,
    created_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at     TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE conversations ADD COLUMN IF NOT EXISTS pinned_at TIMESTAMPTZ;
CREATE INDEX IF NOT EXISTS idx_conversations_llm_profile ON conversations(llm_profile_id) WHERE llm_profile_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_conversations_pinned ON conversations(pinned_at DESC) WHERE pinned_at IS NOT NULL;
DROP TRIGGER IF EXISTS trg_conversations_upd ON conversations;
CREATE TRIGGER trg_conversations_upd BEFORE UPDATE ON conversations
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();

CREATE TABLE IF NOT EXISTS conversation_activities (
    id                 BIGSERIAL PRIMARY KEY,
    conversation_id    BIGINT NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
    worker             TEXT,
    kind               TEXT,
    tool               TEXT,
    tool_use_id        TEXT,
    is_error           BOOLEAN NOT NULL DEFAULT false,
    summary            TEXT,
    detail             TEXT,
    input_tokens       INTEGER,
    output_tokens      INTEGER,
    cache_read_tokens  INTEGER,
    cache_write_tokens INTEGER,
    created_at         TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_conv_act ON conversation_activities(conversation_id, id);
CREATE INDEX IF NOT EXISTS idx_conv_act_tool_call ON conversation_activities(conversation_id, tool_use_id, id)
  WHERE kind IN ('tool_use', 'tool_result');

-- =====================================================================
-- J. Agent è§¦å‘å™¨
-- =====================================================================
CREATE TABLE IF NOT EXISTS agent_triggers (
    id                          BIGSERIAL PRIMARY KEY,
    agent_key                   TEXT NOT NULL,
    enabled                     BOOLEAN NOT NULL DEFAULT true,
    interval_sec                INTEGER NOT NULL DEFAULT 0,
    on_finding                  BOOLEAN NOT NULL DEFAULT false,
    on_goal_met                 BOOLEAN NOT NULL DEFAULT false,
    on_task_timeout             BOOLEAN NOT NULL DEFAULT false,
    on_tool_call                BOOLEAN NOT NULL DEFAULT false,
    on_task_create              BOOLEAN NOT NULL DEFAULT false,
    interval_message            TEXT NOT NULL DEFAULT '',
    finding_message             TEXT NOT NULL DEFAULT '',
    goal_message                TEXT NOT NULL DEFAULT '',
    task_timeout_message        TEXT NOT NULL DEFAULT '',
    tool_call_message           TEXT NOT NULL DEFAULT '',
    task_create_message         TEXT NOT NULL DEFAULT '',
    tool_names                  TEXT NOT NULL DEFAULT '',
    last_fire                   TIMESTAMPTZ,
    created_at                  TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at                  TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_agent_triggers_agent ON agent_triggers(agent_key);
-- åŠ åˆ—è¿ç§»(å·²å‘ç‰ˆ,æ—§åº“å‡çº§è¡¥åˆ—;æ–°åº“ CREATE å·²å«è¿™äº›åˆ—,ALTER ä¸º no-op)ã€‚å¹‚ç­‰,æ¯æ¬¡å¯åŠ¨å¯é‡å¤æ‰§è¡Œã€‚
ALTER TABLE agent_triggers ADD COLUMN IF NOT EXISTS on_tool_call        BOOLEAN NOT NULL DEFAULT false;
ALTER TABLE agent_triggers ADD COLUMN IF NOT EXISTS tool_call_message   TEXT    NOT NULL DEFAULT '';
ALTER TABLE agent_triggers ADD COLUMN IF NOT EXISTS tool_names          TEXT    NOT NULL DEFAULT '';
ALTER TABLE agent_triggers ADD COLUMN IF NOT EXISTS on_task_create      BOOLEAN NOT NULL DEFAULT false;
ALTER TABLE agent_triggers ADD COLUMN IF NOT EXISTS task_create_message TEXT    NOT NULL DEFAULT '';
DROP TRIGGER IF EXISTS trg_agent_triggers_upd ON agent_triggers;
CREATE TRIGGER trg_agent_triggers_upd BEFORE UPDATE ON agent_triggers
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();

CREATE TABLE IF NOT EXISTS scheduler_state (
    key   TEXT PRIMARY KEY,
    value TEXT NOT NULL DEFAULT ''
);

-- =====================================================================
-- K. æ‹¦æˆªè§„åˆ™
-- =====================================================================
CREATE TABLE IF NOT EXISTS intercept_rules (
    id              BIGSERIAL PRIMARY KEY,
    name            TEXT NOT NULL,
    enabled         BOOLEAN NOT NULL DEFAULT true,
    priority        INTEGER NOT NULL DEFAULT 0,
    match_target    TEXT NOT NULL CHECK (match_target IN ('tool_name', 'tool_input')),
    match_type      TEXT NOT NULL CHECK (match_type IN ('string', 'regex')),
    pattern         TEXT NOT NULL,
    action          TEXT NOT NULL CHECK (action IN ('allow', 'deny', 'ask')),
    message         TEXT NOT NULL DEFAULT '',
    timeout_enabled BOOLEAN NOT NULL DEFAULT true,
    timeout_seconds INTEGER NOT NULL DEFAULT 60,
    timeout_action  TEXT    NOT NULL DEFAULT 'deny',
    created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
DROP TRIGGER IF EXISTS trg_intercept_rules_upd ON intercept_rules;
CREATE TRIGGER trg_intercept_rules_upd BEFORE UPDATE ON intercept_rules
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();

CREATE TABLE IF NOT EXISTS intercept_pending (
    id              BIGSERIAL PRIMARY KEY,
    rule_id         BIGINT REFERENCES intercept_rules(id) ON DELETE SET NULL,
    conversation_id BIGINT REFERENCES conversations(id) ON DELETE CASCADE,
    task_id         TEXT,
    agent_name      TEXT NOT NULL DEFAULT '',
    tool_name       TEXT NOT NULL,
    tool_input      JSONB NOT NULL DEFAULT '{}',
    status          TEXT NOT NULL DEFAULT 'pending'
                        CHECK (status IN ('pending', 'allowed', 'denied', 'timeout')),
    -- åˆ¤å®šç†ç”±:è§„åˆ™å‘½ä¸­æ—¶ä¸ºè§„åˆ™ message;LLM å…œåº•åˆ¤å®šæ—¶ä¸ºæ¨¡åž‹ç»™çš„ç®€çŸ­ç†ç”±(å‰ç¼€ [æ¨¡åž‹])ã€‚
    reason          TEXT NOT NULL DEFAULT '',
    decided_at      TIMESTAMPTZ,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE INDEX IF NOT EXISTS idx_intercept_pending_status ON intercept_pending(status, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_intercept_pending_task   ON intercept_pending(task_id, created_at DESC);
-- è¡¥æ—§åº“:reason åˆ—(å·²å‘ç‰ˆ,åŠ åˆ—è¦å¸¦ IF NOT EXISTS)ã€‚
ALTER TABLE intercept_pending ADD COLUMN IF NOT EXISTS reason TEXT NOT NULL DEFAULT '';
-- Detail payloads are lazy-loaded; NULL preserves the meaning of legacy history.
ALTER TABLE intercept_pending ADD COLUMN IF NOT EXISTS audit JSONB;
ALTER TABLE intercept_pending ADD COLUMN IF NOT EXISTS decision_source TEXT NOT NULL DEFAULT '';
UPDATE intercept_pending SET decision_source=CASE WHEN rule_id IS NOT NULL THEN 'rule'
 WHEN reason LIKE '[æ¨¡åž‹]%' THEN 'model' ELSE 'unknown' END WHERE decision_source='';

-- =====================================================================
-- L. æ¼æ´žå‘çŽ°æŒä¹…åŒ–
-- =====================================================================
CREATE TABLE IF NOT EXISTS findings (
    id          BIGSERIAL PRIMARY KEY,
    task_id     BIGINT REFERENCES tasks(id) ON DELETE SET NULL,
    node_id     BIGINT REFERENCES exploration_nodes(id) ON DELETE SET NULL,
    vulnclass   TEXT NOT NULL DEFAULT '',
    -- æ¼æ´žåç§°(å¯è¯»æ ‡é¢˜)ï¼›ä¸ºç©ºæ—¶å‰ç«¯å›žé€€å±•ç¤º vulnclassã€‚severity å–å€¼ï¼š
    -- critical ä¸¥é‡ / high é«˜ / medium ä¸­ / low ä½Žï¼ˆä¸åŠ  CHECKï¼Œä¸Ž status ä¸€è‡´ç”± server ç™½åå•æ ¡éªŒï¼‰ã€‚
    name        TEXT NOT NULL DEFAULT '',
    severity    TEXT NOT NULL DEFAULT '',
    summary     TEXT NOT NULL DEFAULT '',
    evidence    TEXT NOT NULL DEFAULT '',
    worker      TEXT NOT NULL DEFAULT '',
    asset_ids   JSONB NOT NULL DEFAULT '[]',
    -- å¤„ç½®çŠ¶æ€ï¼špending å¾…å¤„ç† / in_progress å¤„ç†ä¸­ / confirmed å·²ç¡®è®¤ / resolved å·²å¤„ç† / fixed å·²ä¿®å¤ /
    -- false_positive è¯¯æŠ¥ / ignored å¿½ç•¥ / duplicate é‡å¤ / risk_accepted é£Žé™©æŽ¥å—ã€‚
    -- å–å€¼ä¸åŠ  CHECKï¼šæ—§åº“é ä¸‹é¢çš„ ALTER è¡¥åˆ—,CHECK æ— æ³•å›žå¡«,ç»Ÿä¸€ç”± server ä¾§ç™½åå•æ ¡éªŒã€‚
    status      TEXT NOT NULL DEFAULT 'pending',
    -- æ¼æ´žè¯¦ç»†æŠ¥å‘Š(Markdown)ï¼›é»˜è®¤ç©º,ä»…è¯¦æƒ…é¡µè¯»å–/å±•ç¤º,ä¸è¿›åˆ—è¡¨æŽ¥å£ä»¥å… payload è†¨èƒ€ã€‚
    report      TEXT NOT NULL DEFAULT '',
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE findings ADD COLUMN IF NOT EXISTS status TEXT NOT NULL DEFAULT 'pending';
ALTER TABLE findings ADD COLUMN IF NOT EXISTS name   TEXT NOT NULL DEFAULT '';
ALTER TABLE findings ADD COLUMN IF NOT EXISTS report TEXT NOT NULL DEFAULT '';
CREATE INDEX IF NOT EXISTS idx_findings_task ON findings(task_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_findings_time ON findings(created_at DESC);
CREATE INDEX IF NOT EXISTS idx_findings_status ON findings(status, created_at DESC);
-- ã€ŒæŒ‰èµ„äº§ã€è§†å›¾é  asset_ids @> '[<id>]' åæŸ¥å‘çŽ°,æ²¡æœ‰è¿™ä¸ª GIN ç´¢å¼•å°±æ˜¯å…¨è¡¨æ‰«ã€‚
CREATE INDEX IF NOT EXISTS idx_findings_asset_ids ON findings USING GIN(asset_ids jsonb_path_ops);

-- æ‰‹åŠ¨å¤æµ‹å±žäºŽç‹¬ç«‹ä¼šè¯ï¼›ç»“è®ºä¸ŽåŽŸæ¼æ´žå¤„ç½®çŠ¶æ€åˆ†å¼€ä¿å­˜ã€‚
CREATE TABLE IF NOT EXISTS finding_retests (
    id BIGSERIAL PRIMARY KEY,
    finding_id BIGINT NOT NULL REFERENCES findings(id) ON DELETE CASCADE,
    conversation_id BIGINT UNIQUE REFERENCES conversations(id) ON DELETE SET NULL,
    status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending','running','completed','failed','stopped')),
    verdict TEXT NOT NULL DEFAULT '' CHECK (verdict IN ('','reproduced','fixed','inconclusive')),
    notes TEXT NOT NULL DEFAULT '',
    snapshot JSONB NOT NULL,
    summary TEXT NOT NULL DEFAULT '',
    evidence TEXT NOT NULL DEFAULT '',
    error TEXT NOT NULL DEFAULT '',
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    started_at TIMESTAMPTZ,
    finished_at TIMESTAMPTZ
);
CREATE INDEX IF NOT EXISTS idx_finding_retests_history ON finding_retests(finding_id, id DESC);
CREATE UNIQUE INDEX IF NOT EXISTS idx_finding_retests_active ON finding_retests(finding_id)
    WHERE status IN ('pending','running');

-- åˆ é™¤ä¼šè¯ä¿ç•™å¤æµ‹è®°å½•ï¼ŒåŒæ—¶è§£é™¤å°šæœªç»“æŸçš„å¤æµ‹å ç”¨ã€‚
CREATE OR REPLACE FUNCTION stop_deleted_conversation_retest() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    UPDATE finding_retests SET status='stopped', error='å¤æµ‹ä¼šè¯å·²åˆ é™¤', finished_at=now()
    WHERE conversation_id=OLD.id AND status IN ('pending','running');
    RETURN OLD;
END;
$$;
DROP TRIGGER IF EXISTS trg_conversation_retest_delete ON conversations;
CREATE TRIGGER trg_conversation_retest_delete BEFORE DELETE ON conversations
    FOR EACH ROW EXECUTE FUNCTION stop_deleted_conversation_retest();

ALTER TABLE findings ADD COLUMN IF NOT EXISTS evidence_version BIGINT NOT NULL DEFAULT 0;
ALTER TABLE findings ADD COLUMN IF NOT EXISTS report_evidence_version BIGINT NOT NULL DEFAULT 0;

CREATE TABLE IF NOT EXISTS traffic_evidence_snapshots (
    id TEXT PRIMARY KEY,
    source_traffic_id TEXT NOT NULL,
    captured_at BIGINT NOT NULL,
    url TEXT NOT NULL,
    method TEXT NOT NULL,
    status INTEGER NOT NULL,
    content_type TEXT NOT NULL DEFAULT '',
    req_head TEXT NOT NULL,
    resp_head TEXT NOT NULL,
    req_hash TEXT NOT NULL,
    resp_hash TEXT NOT NULL,
    req_len BIGINT NOT NULL,
    resp_len BIGINT NOT NULL,
    unreferenced_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS finding_traffic_bindings (
    id BIGSERIAL PRIMARY KEY,
    finding_id BIGINT NOT NULL REFERENCES findings(id) ON DELETE CASCADE,
    snapshot_id TEXT NOT NULL REFERENCES traffic_evidence_snapshots(id),
    role TEXT NOT NULL DEFAULT 'supporting',
    note TEXT NOT NULL DEFAULT '',
    position INTEGER NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE(finding_id, snapshot_id)
);
CREATE INDEX IF NOT EXISTS idx_finding_traffic_order ON finding_traffic_bindings(finding_id, position, id);
CREATE INDEX IF NOT EXISTS idx_finding_traffic_snapshot ON finding_traffic_bindings(snapshot_id);

-- =====================================================================
-- M. åŽç«¯æ—¥å¿—æŒä¹…åŒ–
-- =====================================================================
CREATE TABLE IF NOT EXISTS server_logs (
    id         BIGSERIAL PRIMARY KEY,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    level      TEXT NOT NULL DEFAULT 'info',
    tag        TEXT NOT NULL DEFAULT '',
    text       TEXT NOT NULL DEFAULT ''
);
CREATE INDEX IF NOT EXISTS idx_server_logs_id ON server_logs(id DESC);

-- Independent /btw history and the latest provider-ready main checkpoint.
CREATE TABLE IF NOT EXISTS side_question_sessions (
    session_key TEXT PRIMARY KEY,
    conversation_id BIGINT REFERENCES conversations(id) ON DELETE CASCADE,
    task_id BIGINT REFERENCES tasks(id) ON DELETE CASCADE,
    exploration_id BIGINT REFERENCES explorations(id) ON DELETE CASCADE,
    intent_id BIGINT REFERENCES exploration_nodes(id) ON DELETE CASCADE,
    run_id BIGINT NOT NULL,
    version BIGINT NOT NULL,
    snapshot JSONB NOT NULL,
    generation BIGINT NOT NULL DEFAULT 0,
    CHECK ((conversation_id IS NOT NULL AND task_id IS NULL AND exploration_id IS NULL AND intent_id IS NULL)
        OR (conversation_id IS NULL AND task_id IS NOT NULL AND exploration_id IS NOT NULL))
);
CREATE INDEX IF NOT EXISTS idx_side_sessions_conv ON side_question_sessions(conversation_id);
CREATE INDEX IF NOT EXISTS idx_side_sessions_task ON side_question_sessions(task_id);
CREATE INDEX IF NOT EXISTS idx_side_sessions_exp ON side_question_sessions(exploration_id);
CREATE INDEX IF NOT EXISTS idx_side_sessions_intent ON side_question_sessions(intent_id);

CREATE TABLE IF NOT EXISTS side_question_requests (
    id TEXT PRIMARY KEY,
    ordinal BIGSERIAL UNIQUE,
    session_key TEXT NOT NULL REFERENCES side_question_sessions(session_key) ON DELETE CASCADE,
    generation BIGINT NOT NULL,
    client_id TEXT NOT NULL,
    question TEXT NOT NULL,
    answer TEXT NOT NULL DEFAULT '',
    status TEXT NOT NULL CHECK(status IN ('running','completed','failed','cancelled','interrupted')),
    error TEXT NOT NULL DEFAULT '',
    model JSONB NOT NULL,
    snapshot_at TIMESTAMPTZ NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    sequence BIGINT NOT NULL DEFAULT 0,
    usage JSONB NOT NULL DEFAULT '{}',
    UNIQUE(session_key,generation,client_id)
);
CREATE UNIQUE INDEX IF NOT EXISTS idx_side_request_running ON side_question_requests(session_key) WHERE status='running';
CREATE INDEX IF NOT EXISTS idx_side_requests_history ON side_question_requests(session_key,ordinal DESC);

-- Additive v3 archive fields; old archives restore these as empty objects.
ALTER TABLE side_question_sessions ADD COLUMN IF NOT EXISTS memory JSONB NOT NULL DEFAULT '{}';
ALTER TABLE side_question_requests ADD COLUMN IF NOT EXISTS context_info JSONB NOT NULL DEFAULT '{}';

-- =====================================================================
-- èµ„äº§æ‹¦æˆªè§„åˆ™ï¼ˆå…¨å±€é»‘åå•ï¼‰
-- ç‹¬ç«‹äºŽ Â§K å‘½ä»¤æ‹¦æˆª(intercept_rules)ï¼šintercept_rules åŒ¹é…å·¥å…·å/å…¥å‚æ–‡æœ¬ï¼Œ
-- è¿™å¼ è¡¨åŒ¹é…ã€Œç›®æ ‡èµ„äº§ã€â€”â€”å…¨ç­‰/æ¨¡ç³Šçš„åŸŸåÂ·IPÂ·URL ä»¥åŠ CIDR ç½‘æ®µã€‚
-- ä»…å­˜è§„åˆ™ï¼›å…·ä½“çš„åŒ¹é…/æ‹¦æˆªé€»è¾‘åœ¨åˆ«å¤„å®žçŽ°ã€‚
-- kind ä¸ƒç§ï¼š
--   exact_domain / exact_ip / exact_url  â€”â€” å…¨ç­‰åŒ¹é…
--   fuzzy_domain / fuzzy_ip / fuzzy_url  â€”â€” æ¨¡ç³ŠåŒ¹é…
--   cidr                                 â€”â€” CIDR ç½‘æ®µ
-- =====================================================================
CREATE TABLE IF NOT EXISTS asset_intercept_rules (
    id          BIGSERIAL PRIMARY KEY,
    enabled     BOOLEAN NOT NULL DEFAULT true,
    kind        TEXT NOT NULL CHECK (kind IN (
                    'exact_domain', 'exact_ip', 'exact_url',
                    'fuzzy_domain', 'fuzzy_ip', 'fuzzy_url',
                    'cidr')),
    pattern     TEXT NOT NULL,
    note        TEXT NOT NULL DEFAULT '',
    builtin     BOOLEAN NOT NULL DEFAULT false,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at  TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE INDEX IF NOT EXISTS idx_asset_intercept_enabled ON asset_intercept_rules(enabled);
DROP TRIGGER IF EXISTS trg_asset_intercept_rules_upd ON asset_intercept_rules;
CREATE TRIGGER trg_asset_intercept_rules_upd BEFORE UPDATE ON asset_intercept_rules
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- =====================================================================
-- ä»»åŠ¡çº§èµ„äº§æ‹¦æˆª/å…è®¸è§„åˆ™
-- ä¸Žå…¨å±€ asset_intercept_rules åŒæž„ï¼ˆkind/pattern/note/enabledï¼‰ï¼Œä½†æŒ‰ task_id
-- å…³è”ã€éšä»»åŠ¡çº§è”åˆ é™¤ï¼›åˆ›å»ºä»»åŠ¡æ—¶å½•å…¥ã€ä»»åŠ¡è¯¦æƒ…é‡Œå¯ç¼–è¾‘ã€‚
-- action: 'block'=æ‹¦æˆª(ç¦æ­¢æµ‹è¯•)  'allow'=å…è®¸(ç™½åå•)ã€‚
-- æ‰§è¡Œåˆ¤å®šï¼šå…ˆæŒ‰ æ‹¦æˆªè§„åˆ™(å…¨å±€ âˆª ä»»åŠ¡block) åŒ¹é…ï¼Œå‘½ä¸­å³ç¦æ­¢ï¼›æœªå‘½ä¸­ä¸”è¯¥ä»»åŠ¡å­˜åœ¨
-- å¯ç”¨çš„ allow è§„åˆ™æ—¶ï¼Œé¡»å‘½ä¸­æŸæ¡ allow æ‰æ”¾è¡Œï¼Œå¦åˆ™ã€Œä¸å…è®¸æµ‹è¯•ã€ã€‚
-- =====================================================================
CREATE TABLE IF NOT EXISTS task_intercept_rules (
    id          BIGSERIAL PRIMARY KEY,
    task_id     BIGINT NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
    enabled     BOOLEAN NOT NULL DEFAULT true,
    action      TEXT NOT NULL DEFAULT 'block' CHECK (action IN ('block','allow')),
    kind        TEXT NOT NULL CHECK (kind IN (
                    'exact_domain', 'exact_ip', 'exact_url',
                    'fuzzy_domain', 'fuzzy_ip', 'fuzzy_url',
                    'cidr')),
    pattern     TEXT NOT NULL,
    note        TEXT NOT NULL DEFAULT '',
    created_at  TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at  TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE INDEX IF NOT EXISTS idx_task_intercept_task ON task_intercept_rules(task_id);
-- è¡¥æ—§åº“(æœ¬ä¼šè¯æ—©å‰å»ºè¿‡è¯¥è¡¨ã€æ—  action åˆ—)ï¼šåŠ åˆ—(å¸¦ IF NOT EXISTS)ã€‚
ALTER TABLE task_intercept_rules ADD COLUMN IF NOT EXISTS action TEXT NOT NULL DEFAULT 'block';
DROP TRIGGER IF EXISTS trg_task_intercept_rules_upd ON task_intercept_rules;
CREATE TRIGGER trg_task_intercept_rules_upd BEFORE UPDATE ON task_intercept_rules
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- =====================================================================
-- M. æ¼æ´ž IM æŽ¨é€
--
-- ä¸‰å¼ è¡¨åˆ»æ„åˆ†å¼€ï¼Œæ ¸å¿ƒæ˜¯**çˆ†ç‚¸åŠå¾„**ï¼šå†™æ¼æ´žçš„é‚£ä¸ªäº‹åŠ¡(RecordFindingTxï¼Œ
-- æŒä»»åŠ¡è¡Œé”)åªå…è®¸åšä¸€æ¬¡ç›² INSERTï¼Œä¸è¯»æ¸ é“è¡¨ã€ä¸è·‘ç”¨æˆ·çš„è¿‡æ»¤è§„åˆ™ã€‚å¦åˆ™
-- ä¸€æ¡é…é”™çš„ webhook è¿‡æ»¤æ¡ä»¶å°±èƒ½æ±¡æŸ“/ä¸­æ­¢äº‹åŠ¡ï¼Œå¯¼è‡´æ¼æ´žå­˜ä¸è¿›åŽ»ã€‚
--
--   notification_channels   æ¸ é“å®žä¾‹é…ç½®(å¯å˜ã€å«å‡­æ®ã€UI ç®¡ç†)
--   notification_events     äº‹ä»¶äº‹å®ž(å†™æ¼æ´žäº‹åŠ¡å†…ç›²æ’ï¼Œå«æ¸²æŸ“å¿«ç…§)
--   notification_deliveries æŠ•é€’ä»»åŠ¡(äº‹åŠ¡å¤– fan-out äº§ç”Ÿï¼Œæ‰¿è½½çŠ¶æ€/é‡è¯•/æ‰¹æ¬¡)
-- =====================================================================

-- æ¸ é“å®žä¾‹ï¼šåŒä¸€ kind å¯é…ä»»æ„å¤šä¸ª(å¦‚ã€Œåº”æ€¥ç¾¤ã€ã€Œæ—¥å¸¸ç¾¤ã€å„ä¸€ä¸ªé’‰é’‰æœºå™¨äºº)ã€‚
-- kind å–å€¼ç”± server ä¾§ç™½åå•æ ¡éªŒï¼Œä¸åŠ  CHECKï¼šä¸Ž findings.status åŒç†ï¼Œ
-- åŽç»­åŠ æ¸ é“ä¸åº”è¦æ±‚æ”¹è¡¨ç»“æž„ã€‚
CREATE TABLE IF NOT EXISTS notification_channels (
    id           BIGSERIAL PRIMARY KEY,
    name         TEXT NOT NULL,
    -- dingtalk é’‰é’‰ / feishu é£žä¹¦ / wecom ä¼ä¸šå¾®ä¿¡ / webhook é€šç”¨ / telegram / email
    kind         TEXT NOT NULL,
    enabled      BOOLEAN NOT NULL DEFAULT true,
    -- å‡­æ®(æ˜Žæ–‡å­˜å‚¨ï¼ŒUI æŽ©ç å›žæ˜¾ï¼›è§ server ä¾§ maskChannelSecrets)ã€‚å…­ç§æ¸ é“å­—æ®µå·®å¼‚æžå¤§ï¼Œ
    -- ç»Ÿä¸€ JSONB + Go ä¾§æŒ‰ kind ä¸¥æ ¼æ ¡éªŒï¼Œé¿å…ä¸ºæ¯æ¸ é“åŠ ä¸€å † NULL åˆ—ï¼š
    --   dingtalk {webhook,secret}
    --   feishu   {webhook,secret}
    --   wecom    {webhook}
    --   webhook  {url,method,content_type,headers{},body_template}
    --   telegram {bot_token,chat_id,base_url}
    --   email    {host,port,username,password,from,to[],tls}
    config       JSONB NOT NULL DEFAULT '{}',
    -- æŽ¨é€æ—¶æœºï¼šrealtime å‘½ä¸­å³æŽ¨ / digest è¿›æ‰¹æ¬¡æŒ‰å…¨å±€å‘¨æœŸæ±‡æ€»æˆä¸€æ¡ã€‚
    mode         TEXT NOT NULL DEFAULT 'realtime',
    -- è¿‡æ»¤æ¡ä»¶ï¼Œå­—æ®µå…¨éƒ¨å¯é€‰(ç¼ºçœ=ä¸è¿‡æ»¤)ï¼š
    --   min_severity       ''|low|medium|high|critical
    --   task_ids/asset_ids ç©ºæ•°ç»„=ä¸é™ï¼›éžç©ºåˆ™é¡»äº¤é›†éžç©º
    --   vulnclass_include/exclude å…³é”®è¯æ•°ç»„(å¤§å°å†™ä¸æ•æ„Ÿå­ä¸²)ï¼›include ç©º=å…¨æ”¶
    --   on_status_change   boolï¼Œä»… realtime æ¨¡å¼æœ‰æ„ä¹‰
    filter       JSONB NOT NULL DEFAULT '{}',
    -- æ¯åˆ†é’ŸæŠ•é€’ä¸Šé™ï¼›0=ä¸é™æµã€‚é»˜è®¤ 20 å¯¹é½é’‰é’‰/ä¼å¾®å®˜æ–¹ç¡¬é™ã€‚
    -- è¶…é™ä¸ä¸¢æ¶ˆæ¯ï¼ŒåªæŠŠæŠ•é€’æŽ¨è¿Ÿåˆ°ä¸‹ä¸€ä¸ª tickã€‚
    rate_per_min INTEGER NOT NULL DEFAULT 20,
    created_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at   TIMESTAMPTZ NOT NULL DEFAULT now()
);
DROP TRIGGER IF EXISTS trg_notification_channels_upd ON notification_channels;
CREATE TRIGGER trg_notification_channels_upd BEFORE UPDATE ON notification_channels
    FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- äº‹ä»¶äº‹å®žã€‚ç”± RecordFindingTx / çŠ¶æ€å˜æ›´äº‹åŠ¡**åŒäº‹åŠ¡**å†™å…¥ï¼Œä¿è¯ã€Œæ¼æ´žè½åº“ã€
-- ä¸Žã€ŒæŽ¨é€ä»»åŠ¡å­˜åœ¨ã€åŽŸå­ä¸€è‡´â€”â€”ä¸å­˜åœ¨æäº¤æˆåŠŸä½†æ²¡å…¥é˜Ÿã€æ¶ˆæ¯æ°¸ä¹…ä¸¢å¤±çš„çª—å£ã€‚
-- snapshot åˆ»æ„å†—ä½™ï¼šæ¼æ´žäº‹åŽä¼šè¢«æ”¹å/æ”¹çº§åˆ«/æ”¹çŠ¶æ€ï¼ŒæŽ¨é€å†…å®¹åº”åæ˜ ã€Œäº‹å‘å½“æ—¶ã€ï¼Œ
-- ä¸” fan-out ä¸Žæ¸²æŸ“ä¸å¿…å›žæŸ¥ findings/tasks/assets å¤šå¼ è¡¨ã€‚
-- finding åˆ é™¤åŽäº‹ä»¶ä¸çº§è”åˆ é™¤ï¼šä¸Ž findings è¡¨ã€Œä»»åŠ¡åˆ é™¤ä»ç‹¬ç«‹ç•™å­˜ã€çš„è¯­ä¹‰ä¸€è‡´ã€‚
CREATE TABLE IF NOT EXISTS notification_events (
    id         BIGSERIAL PRIMARY KEY,
    -- finding_created | finding_status_changed
    kind       TEXT NOT NULL,
    finding_id BIGINT NOT NULL,
    snapshot   JSONB NOT NULL,
    -- fan-out å¹‚ç­‰æ ‡è®°ï¼šdispatcher æŒ‰æ­¤åˆ—å–å¾…åˆ†æ´¾äº‹ä»¶ï¼Œå¤„ç†å®Œç½® trueã€‚
    -- ç”¨åˆ—è€Œéžåˆ è¡Œï¼Œä»¥ä¾¿æŠ•é€’åŽ†å²èƒ½å›žæº¯åˆ°äº‹ä»¶ã€‚
    fanned_out BOOLEAN NOT NULL DEFAULT false,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_notification_events_pending
    ON notification_events(id) WHERE NOT fanned_out;

-- æŠ•é€’ä»»åŠ¡ï¼šä¸€æ¡äº‹ä»¶ Ã— ä¸€ä¸ªå¯ç”¨æ¸ é“ = ä¸€è¡Œã€‚fan-out åœ¨äº‹åŠ¡å¤–åšï¼Œæ‰€ä»¥æ¸ é“
-- åŽå¼€ä¸ä¼šè¡¥åŽ†å²(ä¸Ž agent_triggers çš„ã€Œè¿Ÿå¼€ trigger ä¸è¡¥åŽ†å²ã€è¯­ä¹‰ä¸€è‡´ï¼Œ
-- é¿å…å¯ç”¨æ¸ é“æ—¶ä¸€æ¬¡æ€§åˆ·å±åŽ†å²ç§¯åŽ‹)ã€‚
-- channel_id çº§è”åˆ é™¤ï¼šæ¸ é“é…ç½®éƒ½æ²¡äº†ï¼Œå…¶æŠ•é€’åŽ†å²æ— æ„ä¹‰ã€‚
CREATE TABLE IF NOT EXISTS notification_deliveries (
    id          BIGSERIAL PRIMARY KEY,
    event_id    BIGINT NOT NULL REFERENCES notification_events(id) ON DELETE CASCADE,
    channel_id  BIGINT NOT NULL REFERENCES notification_channels(id) ON DELETE CASCADE,
    -- pending å¾…å‘ / sent å·²å‘ / failed é‡è¯•è€—å°½(å¯æ‰‹åŠ¨é‡å‘) / skipped æ¸ é“åœç”¨æˆ–æ‰¹æ¬¡å–æ¶ˆ
    -- pending å¾…å‘ / sending å·²è¢«æŸ dispatcher é¢†å–(ç§Ÿçº¦æœªåˆ°æœŸ) / sent å·²å‘ /
    -- failed é‡è¯•è€—å°½æˆ–æ°¸ä¹…å¤±è´¥(å¯æ‰‹åŠ¨é‡å‘) / skipped æ¸ é“åœç”¨ã€‚å–å€¼ä¸åŠ  CHECKï¼Œ
    -- ä¸Ž findings.status åŒç†ï¼Œç”± server ä¾§ç™½åå•æ ¡éªŒã€‚
    state       TEXT NOT NULL DEFAULT 'pending',
    attempts    INTEGER NOT NULL DEFAULT 0,
    -- å…¼ä½œã€Œä¸‹æ¬¡å¯é¢†å–æ—¶é—´ã€ä¸Žã€Œç§Ÿçº¦åˆ°æœŸæ—¶é—´ã€ï¼šé¢†å–æ—¶æŠŠå®ƒæŽ¨åˆ°æœªæ¥å³æž„æˆç§Ÿçº¦ï¼Œ
    -- äºŽæ˜¯ã€Œç§Ÿçº¦æœªåˆ°æœŸã€ä¸Žã€Œæœªåˆ°é‡è¯•æ—¶é—´ã€å…±ç”¨åŒä¸€ä¸ªæ¡ä»¶è¡¨è¾¾ï¼Œä¸éœ€è¦é¢å¤–çš„
    -- lease_until åˆ—ã€‚è¿›ç¨‹å´©æºƒç•™ä¸‹çš„ sending è¡Œä¼šå› ç§Ÿçº¦åˆ°æœŸè¢«ä¸‹ä¸€è½®é‡æ–°é¢†å–ã€‚
    next_attempt_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    last_error  TEXT NOT NULL DEFAULT '',
    -- digest æ¨¡å¼åŒæ‰¹æ¬¡å…±äº«ï¼›realtime æ’ä¸º NULLã€‚æ•´æ‰¹æ¸²æŸ“æˆä¸€æ¡æ¶ˆæ¯åŽä¸€èµ·ç½® sentã€‚
    batch_id    BIGINT,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    sent_at     TIMESTAMPTZ
);
CREATE INDEX IF NOT EXISTS idx_notification_deliveries_due
    ON notification_deliveries(next_attempt_at) WHERE state='pending';
CREATE INDEX IF NOT EXISTS idx_notification_deliveries_history
    ON notification_deliveries(id DESC);
CREATE INDEX IF NOT EXISTS idx_notification_deliveries_batch
    ON notification_deliveries(batch_id) WHERE batch_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_notification_deliveries_channel
    ON notification_deliveries(channel_id, id DESC);
