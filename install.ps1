#requires -Version 5.1
<#
  install.ps1 - one-shot installer for the MANTIS platform.

  What it does (idempotent - safe to re-run):
    * checks the prerequisites (Python, Go, Node/npm, Git)
    * downloads and unpacks PostgreSQL, MongoDB and Redis into .\services
    * optionally builds ScopeSentry (server + scan node) from source
    * builds the MANTIS web UI and Go binary
    * initializes the PostgreSQL cluster/database and writes config.json
    * starts the whole stack through mantis-keeper.py
    * creates the admin password, registers the optional MCP integrations
    * asks for the LLM API URL/key and validates them

  Usage:
    powershell -ExecutionPolicy Bypass -File install.ps1
    powershell -ExecutionPolicy Bypass -File install.ps1 -WithScopeSentry -LLMUrl https://... -LLMKey sk-...
#>
param(
  [switch]$WithScopeSentry,
  [switch]$WithoutScopeSentry,
  [switch]$WithArsenalKit,
  [switch]$RebuildMantis,
  [string]$LLMUrl = '',
  [string]$LLMKey = '',
  [string]$LLMModel = '',
  [switch]$NonInteractive
)

$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$ProgressPreference = 'SilentlyContinue'

$Root = $PSScriptRoot
$Services = Join-Path $Root 'services'
$Secrets = Join-Path $Root 'secrets'
$Downloads = Join-Path $Root 'downloads'
$Logs = Join-Path $Root 'logs'
$Bin = Join-Path $Root 'bin'
$ThirdParty = Join-Path $Root 'third_party'
$Cache = Join-Path $Root '.cache'

$PgPort = 5433
$MongoPort = 27017
$RedisPort = 6379
$MantisPort = 8787
$SsPort = 8082
$OcPort = 4096
$UI = "http://127.0.0.1:$MantisPort"

function Step($msg) { Write-Host "`n==> $msg" -ForegroundColor Cyan }
function Ok($msg) { Write-Host "  [ok] $msg" -ForegroundColor Green }
function Warn($msg) { Write-Host "  [!] $msg" -ForegroundColor Yellow }
function Die($msg) { Write-Host "  [x] $msg" -ForegroundColor Red; exit 1 }

function Test-Cmd($name) { (Get-Command $name -ErrorAction SilentlyContinue).Source }

function Download($url, $outFile) {
  if (Test-Path $outFile) { Ok "cached $(Split-Path -Leaf $outFile)"; return }
  New-Item -ItemType Directory -Force (Split-Path -Parent $outFile) | Out-Null
  Write-Host "  downloading $url"
  Invoke-WebRequest -Uri $url -OutFile $outFile -UseBasicParsing -TimeoutSec 1200
  Ok "saved $(Split-Path -Leaf $outFile)"
}

function Expand-Zip($zip, $dest) {
  New-Item -ItemType Directory -Force $dest | Out-Null
  Expand-Archive -Path $zip -DestinationPath $dest -Force
}

function New-RandomPassword([int]$len = 24) {
  $chars = 'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789-_'
  -join (1..$len | ForEach-Object { $chars[(Get-Random -Maximum $chars.Length)] })
}

function Ensure-Secret($name, [int]$len = 24) {
  $p = Join-Path $Secrets $name
  if (-not (Test-Path $p)) {
    [IO.File]::WriteAllText($p, (New-RandomPassword $len), (New-Object Text.UTF8Encoding($false)))
  }
  return ([string](Get-Content $p -Raw)).Trim()
}

function Read-Secret($name) {
  $p = Join-Path $Secrets $name
  if (Test-Path $p) { return ([string](Get-Content $p -Raw)).Trim() }
  return ''
}

function Wait-Port([int]$port, [int]$seconds = 60) {
  $deadline = (Get-Date).AddSeconds($seconds)
  while ((Get-Date) -lt $deadline) {
    $c = New-Object Net.Sockets.TcpClient
    try {
      $r = $c.BeginConnect('127.0.0.1', $port, $null, $null)
      if ($r.AsyncWaitHandle.WaitOne(500)) { $c.EndConnect($r); return $true }
    } catch { } finally { $c.Close() }
    Start-Sleep -Milliseconds 500
  }
  return $false
}

function Port-Open([int]$port) {
  $c = New-Object Net.Sockets.TcpClient
  try {
    $r = $c.BeginConnect('127.0.0.1', $port, $null, $null)
    if ($r.AsyncWaitHandle.WaitOne(400)) { $c.EndConnect($r); return $true }
    return $false
  } catch { return $false } finally { $c.Close() }
}

# ---------------------------------------------------------------- prerequisites
Step 'Checking prerequisites'
$py = Test-Cmd 'python'
$go = Test-Cmd 'go'
$node = Test-Cmd 'node'
$npm = Test-Cmd 'npm.cmd'; if (-not $npm) { $npm = Test-Cmd 'npm' }
$git = Test-Cmd 'git'
$missing = @()
if (-not $py) { $missing += 'Python 3.9+  https://www.python.org/downloads/' }
if (-not $go) { $missing += 'Go 1.24+     https://go.dev/dl/' }
if (-not $node) { $missing += 'Node.js 20+  https://nodejs.org/' }
if (-not $npm) { $missing += 'npm (bundled with Node.js)' }
if (-not $git) { $missing += 'Git          https://git-scm.com/download/win' }
if ($missing.Count -gt 0) {
  $missing | ForEach-Object { Warn "missing: $_" }
  Die 'Install the prerequisites above (winget can help: winget install OpenJS.NodeJS.LTS GoLang.Go Python.Python.3.12 Git.Git) and re-run.'
}
Ok "Python $((& python --version 2>&1) -replace 'Python ','')"
Ok "Go $((& go version) -split ' ' | Select-Object -Index 2)"
Ok "Node $(& node --version)"
Ok "Git $((& git --version) -replace 'git version ','')"

New-Item -ItemType Directory -Force $Services, $Secrets, $Downloads, $Logs, $Bin, $ThirdParty, $Cache | Out-Null
$env:GOPATH = Join-Path $Cache 'go'
$env:GOMODCACHE = Join-Path $Cache 'go\modcache'
$env:GOCACHE = Join-Path $Cache 'go\cache'
$env:GOBIN = $Bin
$env:CGO_ENABLED = '0'
$env:npm_config_cache = Join-Path $Cache 'npm'
$env:GOTOOLCHAIN = 'auto'

# ---------------------------------------------------------------- secrets
Step 'Generating local secrets (stored in .\secrets)'
$PgPass = Ensure-Secret 'postgres-password.txt' 28
$RedisPass = Ensure-Secret 'redis-password.txt' 24
$OcPass = Ensure-Secret 'opencode-server-password.txt' 24
$AdminPass = Ensure-Secret 'mantis-admin-password.txt' 24
Ok 'passwords ready (postgres, redis, opencode, MANTIS admin)'

# ---------------------------------------------------------------- PostgreSQL
Step 'PostgreSQL'
$Pg = Join-Path $Services 'pgsql'
$PgData = Join-Path $Services 'pgsql-data'
if (-not (Test-Path (Join-Path $Pg 'bin\postgres.exe'))) {
  $zip = Join-Path $Downloads 'pgsql17.zip'
  Download 'https://get.enterprisedb.com/postgresql/postgresql-17.5-1-windows-x64-binaries.zip' $zip
  Expand-Zip $zip $Services
}
Ok 'PostgreSQL binaries present'
if (-not (Test-Path (Join-Path $PgData 'PG_VERSION'))) {
  $pwFile = Join-Path $Downloads '.pgpw'
  [IO.File]::WriteAllText($pwFile, $PgPass, (New-Object Text.UTF8Encoding($false)))
  try {
    & (Join-Path $Pg 'bin\initdb.exe') -D $PgData -U mantis -A scram-sha-256 --pwfile=$pwFile -E UTF8 --locale=C | Select-Object -Last 2
  } finally { Remove-Item $pwFile -Force -ErrorAction SilentlyContinue }
  Add-Content (Join-Path $PgData 'postgresql.conf') "`nport = $PgPort`nlisten_addresses = '127.0.0.1'`n"
  Ok 'database cluster initialized'
} else { Ok 'database cluster already initialized' }

# ---------------------------------------------------------------- MongoDB + Redis
Step 'MongoDB'
if (-not (Test-Path (Join-Path $Services 'mongodb\bin\mongod.exe'))) {
  $zip = Join-Path $Downloads 'mongodb.zip'
  Download 'https://fastdl.mongodb.org/windows/mongodb-windows-x86_64-7.0.28.zip' $zip
  Expand-Zip $zip $Services
  $extracted = Get-ChildItem $Services -Directory | Where-Object Name -like 'mongodb-win32*' | Select-Object -First 1
  if ($extracted) { Rename-Item $extracted.FullName 'mongodb' }
}
New-Item -ItemType Directory -Force (Join-Path $Services 'mongodb-data'), (Join-Path $Services 'mongodb\logs') | Out-Null
Ok 'MongoDB present'

Step 'Redis'
if (-not (Test-Path (Join-Path $Services 'redis\redis-server.exe'))) {
  $zip = Join-Path $Downloads 'redis.zip'
  Download 'https://github.com/tporadowski/redis/releases/download/v5.0.14.1/Redis-x64-5.0.14.1.zip' $zip
  Expand-Zip $zip (Join-Path $Services 'redis')
}
New-Item -ItemType Directory -Force (Join-Path $Services 'redis-data') | Out-Null
Ok 'Redis present'

# ---------------------------------------------------------------- ScopeSentry (optional)
$installScope = -not $WithoutScopeSentry
if (-not $WithScopeSentry -and -not $WithoutScopeSentry) {
  if ($NonInteractive) { $installScope = $false } else {
    $answer = Read-Host 'Install ScopeSentry (asset management + MCP integration)? [Y/n]'
    $installScope = ($answer -notmatch '^[nN]')
  }
}
if ($installScope) {
  Step 'ScopeSentry (server + scan node from source)'
  $SsSrc = Join-Path $ThirdParty 'ScopeSentry'
  $ScanSrc = Join-Path $ThirdParty 'ScopeSentry-Scan'
  if (-not (Test-Path $SsSrc)) { & git clone --depth 1 https://github.com/Autumn-27/ScopeSentry $SsSrc 2>&1 | Select-Object -Last 1 }
  if (-not (Test-Path $ScanSrc)) { & git clone --depth 1 https://github.com/Autumn-27/ScopeSentry-Scan $ScanSrc 2>&1 | Select-Object -Last 1 }

  # local fixes for running without MongoDB authentication
  $mgo = Join-Path $SsSrc 'internal\database\mongodb\mongodb.go'
  if (Test-Path $mgo) {
    $c = Get-Content $mgo -Raw
    $old = 'uri := config.GlobalConfig.MongoDB.IP + ":" + strconv.Itoa(config.GlobalConfig.MongoDB.Port)'
    if ($c.Contains($old)) {
      $c = $c.Replace($old, 'uri := "mongodb://" + config.GlobalConfig.MongoDB.IP + ":" + strconv.Itoa(config.GlobalConfig.MongoDB.Port)')
      [IO.File]::WriteAllText($mgo, $c, (New-Object Text.UTF8Encoding($false)))
    }
  }
  $basic = Join-Path $SsSrc 'cmd\main\basic_usage.go'
  if (Test-Path $basic) { Rename-Item $basic 'basic_usage.go.example' }

  $scanMgo = Join-Path $ScanSrc 'internal\mongodb\mongodb.go'
  if (Test-Path $scanMgo) {
    $c = Get-Content $scanMgo -Raw
    $old = 'connectionURI := fmt.Sprintf("mongodb://%s:%s@%s:%s/?maxPoolSize=50", global.AppConfig.MongoDB.User, encodedPassword, global.AppConfig.MongoDB.IP, global.AppConfig.MongoDB.Port)'
    if ($c.Contains($old)) {
      $new = 'connectionURI := fmt.Sprintf("mongodb://%s:%s/?maxPoolSize=50", global.AppConfig.MongoDB.IP, global.AppConfig.MongoDB.Port)
	if global.AppConfig.MongoDB.User != "" {
		connectionURI = fmt.Sprintf("mongodb://%s:%s@%s:%s/?maxPoolSize=50", global.AppConfig.MongoDB.User, encodedPassword, global.AppConfig.MongoDB.IP, global.AppConfig.MongoDB.Port)
	}'
      [IO.File]::WriteAllText($scanMgo, $c.Replace($old, $new), (New-Object Text.UTF8Encoding($false)))
    }
  }
  foreach ($n in 'restructure_cmd.go', 'test_yaegi.go') {
    $p = Join-Path $ScanSrc "cmd\ScopeSentry\$n"
    if (Test-Path $p) { Rename-Item $p "$n.example" }
  }

  New-Item -ItemType Directory -Force (Join-Path $Services 'scopesentry'), (Join-Path $Services 'scopesentry-scan') | Out-Null
  Push-Location $SsSrc
  & go build -trimpath -o (Join-Path $Services 'scopesentry\ScopeSentry.exe') ./cmd/main
  Pop-Location
  if ($LASTEXITCODE -ne 0) { Warn 'ScopeSentry server build failed' } else { Ok 'ScopeSentry server built' }

  $env:GOTOOLCHAIN = 'go1.24.6'
  Push-Location $ScanSrc
  & go build -trimpath -o (Join-Path $Services 'scopesentry-scan\ScopeSentryScan.exe') ./cmd/ScopeSentry
  Pop-Location
  $env:GOTOOLCHAIN = 'auto'
  if ($LASTEXITCODE -ne 0) { Warn 'ScopeSentry scan node build failed' } else { Ok 'ScopeSentry scan node built' }
} else { Ok 'ScopeSentry skipped' }

# ---------------------------------------------------------------- opencode (optional)
Step 'opencode MCP bridge'
$OcCli = ''
foreach ($cand in @((Join-Path $env:LOCALAPPDATA 'Programs\ai.opencode.desktop\opencode-cli.exe'),
                    (Join-Path $env:LOCALAPPDATA 'Programs\opencode\opencode.exe'),
                    (Test-Cmd 'opencode'))) {
  if ($cand -and (Test-Path $cand)) { $OcCli = $cand; break }
}
$useOc = $false
if ($OcCli) {
  if ($NonInteractive) { $useOc = $true } else {
    $answer = Read-Host "Found opencode at $OcCli - enable the opencode MCP bridge? [Y/n]"
    $useOc = ($answer -notmatch '^[nN]')
  }
} else { Warn 'opencode CLI not found - MCP bridge disabled (install from https://opencode.ai)' }

# ---------------------------------------------------------------- MANTIS build
Step 'Building MANTIS (web UI + Go binary)'
$MantisExe = Join-Path $Root 'mantis.exe'
if ($RebuildMantis -or -not (Test-Path $MantisExe)) {
  Push-Location (Join-Path $Root 'web')
  $lockHash = (Get-FileHash 'package-lock.json' -Algorithm SHA256).Hash
  $marker = Join-Path $Root 'web\node_modules\.mantis-lock'
  $installed = (Test-Path $marker) -and ((([string](Get-Content $marker -Raw)).Trim()) -eq $lockHash)
  if ($installed) { Ok 'npm dependencies already installed' } else {
    & $npm ci --ignore-scripts --no-audit --no-fund | Select-Object -Last 2
    if ($LASTEXITCODE -ne 0) { Pop-Location; Die 'npm ci failed' }
    [IO.File]::WriteAllText($marker, $lockHash, (New-Object Text.UTF8Encoding($false)))
  }
  $env:NEXT_EXPORT = '1'
  & node 'node_modules\next\dist\bin\next' build | Select-Object -Last 4
  if ($LASTEXITCODE -ne 0) { Pop-Location; Die 'frontend build failed' }
  Pop-Location

  $dist = Join-Path $Root 'server\webui\dist'
  if (Test-Path $dist) { Remove-Item $dist -Recurse -Force }
  New-Item -ItemType Directory -Force $dist | Out-Null
  Copy-Item (Join-Path $Root 'web\out\*') $dist -Recurse -Force
  Push-Location $Root
  & go build -tags embedui -trimpath -o $MantisExe ./cmd/mantis
  Pop-Location
  if ($LASTEXITCODE -ne 0) { Die 'MANTIS Go build failed' }
}
Ok 'MANTIS binary present'

# ---------------------------------------------------------------- database init
Step 'Initializing database and config'
$PgRunning = Port-Open $PgPort
if (-not $PgRunning) {
  $pgProc = Start-Process -FilePath (Join-Path $Pg 'bin\postgres.exe') -ArgumentList @('-D', $PgData) `
    -WorkingDirectory (Join-Path $Pg 'bin') -RedirectStandardOutput (Join-Path $Logs 'postgres.out.log') `
    -RedirectStandardError (Join-Path $Logs 'postgres.log') -PassThru -WindowStyle Hidden
  if (-not (Wait-Port $PgPort 40)) { Die 'PostgreSQL did not start' }
for ($i = 0; $i -lt 60; $i++) {
  & (Join-Path $Pg 'bin\pg_isready.exe') -h 127.0.0.1 -p $PgPort *> $null
  if ($LASTEXITCODE -eq 0) { break }
  Start-Sleep -Seconds 1
}
}
$env:PGPASSWORD = $PgPass
$psql = Join-Path $Pg 'bin\psql.exe'
$oldEA = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
$exists = ''
for ($i = 0; $i -lt 30; $i++) {
  $out = & $psql -h 127.0.0.1 -p $PgPort -U mantis -d postgres -w -tAc "SELECT 1 FROM pg_database WHERE datname='mantis';" 2>&1
  if ($LASTEXITCODE -eq 0) { $exists = ([string](@($out) | Select-Object -Last 1)).Trim(); break }
  Start-Sleep -Seconds 1
}
$ErrorActionPreference = $oldEA
if ($LASTEXITCODE -ne 0) { Die 'PostgreSQL did not accept connections' }
if ($exists -ne '1') { & (Join-Path $Pg 'bin\createdb.exe') -h 127.0.0.1 -p $PgPort -U mantis -w mantis }
Ok 'database "mantis" ready'

$cfg = [ordered]@{
  database = [ordered]@{ host = '127.0.0.1'; port = $PgPort; user = 'mantis'; password = $PgPass; dbname = 'mantis'; sslmode = 'disable' }
  skill_dir = (Join-Path $Root 'skills') -replace '\\', '/'
}
[IO.File]::WriteAllText((Join-Path $Root 'config.json'), ($cfg | ConvertTo-Json -Depth 5), (New-Object Text.UTF8Encoding($false)))
Ok 'config.json written'

if (-not $PgRunning) {
  & (Join-Path $Pg 'bin\pg_ctl.exe') -D $PgData stop -m fast -w *> (Join-Path $Logs 'pgsetup-stop.log')
  Ok 'temporary PostgreSQL stopped (the keeper will own it)'
}

# ---------------------------------------------------------------- stack.json
Step 'Writing stack.json'
$stack = [ordered]@{
  mantis_url   = $UI
  opencode_cli = $OcCli
  node_name    = 'node-1'
  ports        = [ordered]@{ mantis = $MantisPort; postgres = $PgPort; mongodb = $MongoPort; redis = $RedisPort; opencode = $OcPort; scopesentry = $SsPort }
  paths        = [ordered]@{ app = '.'; services = 'services'; secrets = 'secrets'; logs = 'logs'; temp = 'temp' }
  enable       = [ordered]@{ opencode = $useOc; scopesentry = $installScope; scopesentry_scan = $installScope }
}
[IO.File]::WriteAllText((Join-Path $Root 'stack.json'), ($stack | ConvertTo-Json -Depth 5), (New-Object Text.UTF8Encoding($false)))
Ok 'stack.json written'

# ---------------------------------------------------------------- start
Step 'Starting the stack'
& python (Join-Path $Root 'mantis-keeper.py') start
if ($LASTEXITCODE -ne 0) { Die 'stack failed to start - see logs\mantis-keeper.log' }

# ---------------------------------------------------------------- admin login
Step 'Initializing MANTIS admin'
$deadline = (Get-Date).AddSeconds(120)
while ((Get-Date) -lt $deadline) {
  try { $null = Invoke-RestMethod "$UI/api/health" -TimeoutSec 5; break } catch { Start-Sleep -Seconds 2 }
}
$token = ''
try {
  $status = Invoke-RestMethod "$UI/api/auth/status" -TimeoutSec 20
  if (-not $status.initialized) {
    $r = Invoke-RestMethod "$UI/api/auth/init" -Method Post -ContentType 'application/json' -Body (@{ password = $AdminPass } | ConvertTo-Json) -TimeoutSec 30
    $token = $r.token
  } else {
    $r = Invoke-RestMethod "$UI/api/auth/login" -Method Post -ContentType 'application/json' -Body (@{ username = 'mantis'; password = $AdminPass } | ConvertTo-Json) -TimeoutSec 30
    $token = $r.token
  }
} catch { Warn "admin init/login failed: $($_.Exception.Message)" }
if ($token) {
  [IO.File]::WriteAllText((Join-Path $Secrets 'mantis-token.txt'), $token, (New-Object Text.UTF8Encoding($false)))
  Ok 'admin ready'
}

function Auth-Headers { @{ Authorization = "Bearer $token" } }

function Add-McpVisibility([int]$mcpId) {
  if (-not $token) { return }
  foreach ($agent in 'worker', 'pentest', 'mainagent') {
    try {
      $v = Invoke-RestMethod "$UI/api/agents/$agent/visibility" -Headers (Auth-Headers) -TimeoutSec 20
      $mcp = @($v.mcp | Where-Object { $_ -ne $null -and $_ -ne 0 })
      if ($mcp -notcontains $mcpId) { $mcp += $mcpId }
      $body = @{ mcp = $mcp; skill = @($v.skill) } | ConvertTo-Json -Depth 5
      $null = Invoke-RestMethod "$UI/api/agents/$agent/visibility" -Method Put -Headers (Auth-Headers) -ContentType 'application/json' -Body $body -TimeoutSec 30
    } catch { Warn "visibility update failed for ${agent}: $($_.Exception.Message)" }
  }
}

# ---------------------------------------------------------------- opencode MCP registration
if ($useOc -and $token) {
  Step 'Registering opencode as an MCP server'
  try {
    $ocDir = Join-Path $Services 'opencode-mcp'
    New-Item -ItemType Directory -Force $ocDir | Out-Null
    Push-Location $ocDir
    & $npm init -y | Out-Null
    & $npm install opencode-mcp --no-audit --no-fund | Select-Object -Last 1
    Pop-Location
    $entry = Join-Path $ocDir 'node_modules\opencode-mcp\dist\index.js'
    if (Test-Path $entry) {
      $existing = (Invoke-RestMethod "$UI/api/mcp" -Headers (Auth-Headers) -TimeoutSec 30).servers | Where-Object { $_.name -eq 'opencode' }
      $body = @{
        name = 'opencode'; transport = 'stdio'; command = $node; args = @($entry -replace '\\', '/')
        env = @{ OPENCODE_BASE_URL = "http://127.0.0.1:$OcPort"; OPENCODE_SERVER_PASSWORD = $OcPass }
        enabled = $true; insecure = $false
      }
      if ($existing) { $body['id'] = $existing.id }
      $saved = Invoke-RestMethod "$UI/api/mcp" -Method Post -Headers (Auth-Headers) -ContentType 'application/json' -Body ($body | ConvertTo-Json -Depth 6) -TimeoutSec 120
      Add-McpVisibility ([int]$saved.id)
      Ok 'opencode MCP registered'
    } else { Warn 'opencode-mcp package entry not found' }
  } catch { Warn "opencode MCP setup failed: $($_.Exception.Message)" }
}

# ---------------------------------------------------------------- ScopeSentry MCP registration
if ($installScope -and $token) {
  Step 'Registering ScopeSentry MCP + API key'
  try {
    $ssPassFile = Join-Path $Services 'scopesentry\PASSWORD'
    $deadline = (Get-Date).AddSeconds(180)
    while (-not (Test-Path $ssPassFile) -and (Get-Date) -lt $deadline) { Start-Sleep -Seconds 3 }
    if (Test-Path $ssPassFile) {
      $ssPass = ([string](Get-Content $ssPassFile -Raw)).Trim() -replace '^ScopeSentry/', ''
      $login = Invoke-RestMethod "http://127.0.0.1:$SsPort/api/user/login" -Method Post -ContentType 'application/json' -Body (@{ username = 'ScopeSentry'; password = $ssPass } | ConvertTo-Json) -TimeoutSec 30
      $ssJwt = $login.data.access_token
      if (-not $ssJwt) { $ssJwt = $login.access_token }
      $created = Invoke-RestMethod "http://127.0.0.1:$SsPort/api/apikey/create" -Method Post -Headers @{ Authorization = "Bearer $ssJwt" } -ContentType 'application/json' -Body (@{ name = 'mantis' } | ConvertTo-Json) -TimeoutSec 30
      $apiKey = $created.data.key
      if (-not $apiKey) { $apiKey = $created.data.api_key }
      if ($apiKey) {
        [IO.File]::WriteAllText((Join-Path $Secrets 'scopesentry-api-key.txt'), $apiKey, (New-Object Text.UTF8Encoding($false)))
        $srv = (Invoke-RestMethod "$UI/api/mcp" -Headers (Auth-Headers) -TimeoutSec 30).servers | Where-Object { $_.name -eq 'ScopeSentry' } | Select-Object -First 1
        if ($srv) {
          $body = @{ id = $srv.id; name = 'ScopeSentry'; transport = 'http'; url = "http://127.0.0.1:$SsPort/mcp"; args = @(); env = @{ 'X-API-Key' = $apiKey }; enabled = $true; insecure = $false }
          $null = Invoke-RestMethod "$UI/api/mcp" -Method Post -Headers (Auth-Headers) -ContentType 'application/json' -Body ($body | ConvertTo-Json -Depth 6) -TimeoutSec 60
          Add-McpVisibility ([int]$srv.id)
          Ok 'ScopeSentry MCP registered'
        }
      } else { Warn 'ScopeSentry API key creation returned no key' }
    } else { Warn 'ScopeSentry did not create its PASSWORD file in time' }
  } catch { Warn "ScopeSentry MCP setup failed: $($_.Exception.Message)" }
}

# ---------------------------------------------------------------- arsenal kit (optional)
if ($WithArsenalKit -and $token) {
  Step 'Installing the arsenal kit'
  try {
    $kit = Join-Path $ThirdParty 'arsenal-kit'
    if (-not (Test-Path $kit)) { & git clone --depth 1 https://github.com/JoasASantos/artex-arsenal-kit $kit 2>&1 | Select-Object -Last 1 }
    Push-Location $kit
    & python 'scripts\artex_kit.py' install --artex-dir $Root --no-env --api-url $UI --token $token | Select-Object -Last 8
    Pop-Location
  } catch { Warn "arsenal kit install failed: $($_.Exception.Message)" }
}

# ---------------------------------------------------------------- LLM
Step 'Configuring the LLM'
$llmCfgFile = Join-Path $Secrets 'llm-config.json'
if (-not $LLMKey -and -not $NonInteractive) {
  if ($LLMUrl) { $urlPrompt = $LLMUrl } else {
    $urlPrompt = Read-Host 'LLM API base URL [https://opencode.ai/inference/openai/v1]'
    if (-not $urlPrompt) { $urlPrompt = 'https://opencode.ai/inference/openai/v1' }
  }
  $secure = Read-Host 'LLM API key (hidden, Enter to skip)' -AsSecureString
  $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
  try { $LLMKey = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) } finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
  $LLMUrl = $urlPrompt
}
if (-not $LLMModel) {
  if ($NonInteractive) { $LLMModel = 'subq-savant-1.4-free' } else {
    $LLMModel = Read-Host 'Model id [subq-savant-1.4-free]'
    if (-not $LLMModel) { $LLMModel = 'subq-savant-1.4-free' }
  }
}
if ($LLMKey) {
  if (-not $LLMUrl) { $LLMUrl = 'https://opencode.ai/inference/openai/v1' }
  $llmCfg = [ordered]@{ name = 'Primary LLM'; base_url = $LLMUrl; model = $LLMModel; api_key = $LLMKey; session_header_key = 'x-opencode-session'; context_window_k = 200 }
  [IO.File]::WriteAllText($llmCfgFile, ($llmCfg | ConvertTo-Json -Depth 4), (New-Object Text.UTF8Encoding($false)))
  & python (Join-Path $Root 'mantis-keeper.py') llm
  if ($LASTEXITCODE -eq 0) { Ok 'LLM configured and validated' } else { Warn 'LLM validation failed - change it later with configure-llm.ps1' }
} else {
  Warn 'No LLM key given. Add it later with: powershell -ExecutionPolicy Bypass -File configure-llm.ps1'
}

# ---------------------------------------------------------------- summary
Step 'Done'
Write-Host @"

  MANTIS UI ......... $UI
  ScopeSentry UI .... http://127.0.0.1:$SsPort
  Admin password .... $Secrets\mantis-admin-password.txt
  Secrets ........... $Secrets
  Endpoint map ...... ENDPOINTS.txt

  Control the stack:
    mantis.cmd start | stop | restart | status | logs
    python mantis-keeper.py <command>
"@ -ForegroundColor Green
