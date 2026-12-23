<p align="center">
  <img src="logo.png" alt="MANTIS logo" width="140" />
</p>

<h1 align="center">MANTIS</h1>

<p align="center"><strong>Autonomous penetration testing, powered by AI.</strong></p>

<p align="center">Self-hosted web console &middot; multi-agent engine &middot; asset graph &middot; traffic recording &middot; MCP integrations</p>

---

**MANTIS** is a self-hosted, AI-driven penetration-testing platform. It gives you a web console,
an autonomous multi-agent engine, a shared asset graph, traffic recording, findings management
and reporting - plus optional integrations with ScopeSentry, opencode and Burp Suite through MCP.

Everything runs locally on your own machine. No cloud account is required.

---

## How it works (the short version)

1. You create a **task** with a target and a goal.
2. The **Planner** reads the current situation and creates **intents** - small, concrete next steps.
3. **Workers** claim one intent each and execute it with real tools (shell, HTTP, MCP tools).
4. Whatever they learn is written back into two graphs:
   - the **exploration graph** - what was tried, what was found, and how it connects (per task);
   - the **asset graph** - the real inventory of domains, IPs, services, apps and endpoints (shared by all tasks).
5. New graph data wakes the Planner again, and the loop continues until the goal is achieved.

You can watch everything, jump in through the **Chat**, approve or block tool calls, and export findings.
**Skills** teach an agent a workflow, **MCP servers** give it extra tools, and **custom tools** let you add your own commands or scripts.

---

## Requirements

| Software | Version | Why |
| --- | --- | --- |
| Windows 10/11 **or** Linux (Kali/Debian/Ubuntu) | PowerShell 5.1+ / bash | installer and control scripts |
| Python | 3.9+ | supervisor and installer (standard library only) |
| Go | 1.24+ | builds MANTIS and ScopeSentry |
| Node.js | 20+ | builds the web UI |
| Git | any | fetches the optional integrations |

Optional: [opencode](https://opencode.ai) CLI, Burp Suite with the MCP Server extension.

On Linux you also want `build-essential` if Redis has to be compiled.

---

## Setup (one command)

**Windows**

1. Download the release zip and extract it anywhere (a fast disk is nice).
2. Open PowerShell in that folder and run:

```powershell
powershell -ExecutionPolicy Bypass -File install.ps1
```

**Linux (Kali / Debian / Ubuntu)**

1. Extract the `mantis-linux` zip.
2. Install the prerequisites if they are missing:

```bash
sudo apt install python3 golang nodejs npm git
```

3. Run the installer as a normal user (**not root** - PostgreSQL refuses to run as root):

```bash
bash install.sh
```

The Linux installer also checks the offensive toolchain (nmap, sqlmap, dig, whois,
ffuf, nuclei, subfinder, httpx, ...), offers to install what is missing, links
SecLists for wordlists and smoke-tests every tool.

Both installers ask a few questions:

- **Install ScopeSentry?** - asset management + scanning (default yes).
- **Enable the opencode MCP bridge?** - only if the opencode CLI is found.
- At the end: **LLM API base URL, API key and model id** - you can skip this and add it later.

When it finishes, open **http://127.0.0.1:8787**.

The admin password is generated during install and saved to `secrets/mantis-admin-password.txt`.
The username is `mantis`.

> Re-running the installer is safe - it repairs and updates an existing installation.

---

## Start, stop and check status

**Windows** - the easiest way is the menu:

```powershell
.\mantis.cmd
```

**Linux** - the same menu:

```bash
bash mantis.sh
```

Or use commands directly:

| Goal | Windows | Linux |
| --- | --- | --- |
| Start everything | `mantis.cmd start` | `bash mantis.sh start` |
| Stop everything | `mantis.cmd stop` | `bash mantis.sh stop` |
| Restart | `mantis.cmd restart` | `bash mantis.sh restart` |
| See what is running | `mantis.cmd status` | `bash mantis.sh status` |
| Show the log | `mantis.cmd logs` | `bash mantis.sh logs` |

The same commands work without the wrapper on both systems:

```bash
python3 mantis-keeper.py start
python3 mantis-keeper.py stop
python3 mantis-keeper.py status
```

The keeper runs in the background (a few MB of RAM) and starts every service in the right order.
All services are tied to the keeper: on Windows through a Job Object with *kill on close*, on Linux
through parent-death signals. If the keeper is stopped or killed, the whole stack goes down with it -
nothing keeps running silently.

---

## Changing the AI model or API

You can change the LLM at any time, in three ways.

**1. The guided script (recommended)**

```powershell
powershell -ExecutionPolicy Bypass -File configure-llm.ps1     # Windows
```

```bash
bash configure-llm.sh                                          # Linux
```

It asks for the base URL, the API key (hidden input) and the model id, saves them, applies them and
runs a real validation request.

Non-interactive:

```powershell
powershell -ExecutionPolicy Bypass -File configure-llm.ps1 -Url https://api.example.com/v1 -Key sk-... -Model my-model
```

```bash
bash configure-llm.sh https://api.example.com/v1 sk-... my-model
```

**2. The config file**

`secrets/llm-config.json`:

```json
{
  "name": "Primary LLM",
  "base_url": "https://api.example.com/v1",
  "model": "my-model",
  "api_key": "sk-...",
  "session_header_key": "x-opencode-session",
  "context_window_k": 200
}
```

The keeper reads this file on every start: it creates or updates the LLM profile, activates it and
validates it. Whatever is stored there is what the AI uses - no manual UI work.

The simplest option is `secrets/subq-api-key.txt`, which contains only the key; the SubQ defaults
(`https://opencode.ai/inference/openai/v1`, model `subq-savant-1.4-free`) are filled in automatically.

**3. The web UI**

Open **System -> LLM**, create or edit a profile (provider, base URL, API key, model, context size,
rate limits), activate it, and use **Test** to validate. In **System -> Agent** you can bind a
different model profile to individual agents.

> The endpoint must be OpenAI-compatible (Chat Completions) or Anthropic-compatible.
> For OpenAI-style APIs the base URL usually ends with `/v1`.

---

## What gets installed

| Component | Role | Default port |
| --- | --- | --- |
| MANTIS | Web console, API and agent engine | 8787 |
| MANTIS traffic proxy | Records HTTP(S) traffic | 8788 |
| PostgreSQL | Main database | 5433 |
| MongoDB | ScopeSentry database | 27017 |
| Redis | ScopeSentry queue/cache | 6379 |
| ScopeSentry | Asset management and scanning | 8082 |
| ScopeSentry scan node | Scanner worker | - |
| opencode server | AI bridge exposed as MCP | 4096 |
| Burp MCP | Burp Suite integration (manual) | 9876 |

No Docker, no admin rights, no system-wide services. All data stays inside the install folder.
Ports can be changed in `stack.json`.

---

## Folder layout

```
<install dir>/
  mantis.exe / mantis      the app binary
  config.json, stack.json
  mantis-keeper.py        stack supervisor
  mantis.cmd / mantis.sh  control menu (Windows / Linux)
  install.ps1 / install.sh installer (Windows / Linux)
  configure-llm.ps1 / .sh change the AI model / API
  secrets/                generated passwords, API keys, LLM config
  services/               PostgreSQL, MongoDB, Redis, ScopeSentry, scan node, opencode-mcp
  downloads/              cached installers
  logs/                   service logs
  temp/                   temporary files of all managed processes
  web/ server/ agent/ ... source code
```

`ENDPOINTS.txt` maps every service and secret file.

---

## Updating

1. Replace the folder contents with the new version (keep `secrets/`, `services/` and `stack.json`), or `git pull`.
2. Run the installer again (`install.ps1` / `install.sh`) - it only rebuilds what changed.
3. `mantis.cmd restart` / `bash mantis.sh restart`.

Database migrations run automatically on start.

---

## Troubleshooting

- **"install.ps1 cannot be loaded"** - run it with
  `powershell -ExecutionPolicy Bypass -File install.ps1`.
- **Linux: "Permission denied"** - run the scripts with `bash install.sh` / `bash mantis.sh`,
  or `chmod +x install.sh mantis.sh configure-llm.sh`.
- **Linux: PostgreSQL refuses to start** - you are running as root. Use a normal user.
- **A port is already in use** - the keeper leaves an already-listening port to its owner.
  Change the port in `stack.json` or stop the other program.
- **LLM validation fails** - check the base URL, the key, and that the stack is running
  (`mantis.cmd status`). The UI test under System -> LLM shows the exact provider error.
- **ScopeSentry page does not load** - the first start seeds its database; give it a minute and
  check `logs/scopesentry.log`.
- **Nothing starts** - read `logs/mantis-keeper.log` or run `mantis.cmd logs`.

---

## Security notes

- Secrets are stored in plain text in `secrets/` - protect that folder.
- All services bind to `127.0.0.1` by default. Do not expose them without TLS and authentication.
- Only test systems you own or have written authorization to test.

---

## License

MANTIS is released under the **AGPL-3.0** - see `LICENSE`.
Third-party components (ScopeSentry, opencode, the optional arsenal kit) keep their own licenses.
