#requires -Version 5.1
<#
  configure-llm.ps1 - change the API base URL / key / model used by MANTIS.

  Examples:
    powershell -ExecutionPolicy Bypass -File configure-llm.ps1
    powershell -ExecutionPolicy Bypass -File configure-llm.ps1 -Url https://api.example.com/v1 -Key sk-... -Model my-model

  The values are stored in secrets\llm-config.json. The keeper re-applies them on every
  start ("mantis-keeper.py llm" validates them immediately against the running app).
#>
param(
  [string]$Url,
  [string]$Key,
  [string]$Model,
  [string]$Name
)
$ErrorActionPreference = 'Stop'
$Base = Split-Path -Parent $MyInvocation.MyCommand.Path
$Secrets = Join-Path $Base 'secrets'
$ConfigFile = Join-Path $Secrets 'llm-config.json'
New-Item -ItemType Directory -Force $Secrets | Out-Null

$current = @{}
if (Test-Path $ConfigFile) {
  try { (Get-Content $ConfigFile -Raw | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $current[$_.Name] = $_.Value } } catch { }
}

if (-not $Url)   { $Url = Read-Host ("API base URL [{0}]" -f ($(if($current['base_url']){$current['base_url']}else{'https://opencode.ai/inference/openai/v1'}))) }
if (-not $Url)   { $Url = if ($current['base_url']) { $current['base_url'] } else { 'https://opencode.ai/inference/openai/v1' } }

if (-not $Key) {
  $secure = Read-Host 'API key (input hidden)' -AsSecureString
  $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
  try { $Key = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) } finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
}
if (-not $Key -and $current['api_key']) { $Key = $current['api_key'] }
if (-not $Key) { throw 'An API key is required.' }

if (-not $Model) {
  $defaultModel = if ($current['model']) { $current['model'] } else { 'subq-savant-1.4-free' }
  $Model = Read-Host "Model id [$defaultModel]"
  if (-not $Model) { $Model = $defaultModel }
}
if (-not $Name) { $Name = if ($current['name']) { $current['name'] } else { 'SubQ Savant 1.4 Free' } }

$cfg = [ordered]@{
  name                = $Name
  base_url            = $Url.TrimEnd('/')
  model               = $Model
  api_key             = $Key
  session_header_key  = if ($current['session_header_key']) { $current['session_header_key'] } else { 'x-opencode-session' }
  context_window_k    = if ($current['context_window_k']) { $current['context_window_k'] } else { 200 }
}
[IO.File]::WriteAllText($ConfigFile, ($cfg | ConvertTo-Json -Depth 4), (New-Object Text.UTF8Encoding($false)))
Write-Host "Saved $ConfigFile" -ForegroundColor Green

Write-Host 'Applying and validating against the running MANTIS ...'
& python (Join-Path $Base 'mantis-keeper.py') llm
if ($LASTEXITCODE -ne 0) { Write-Host 'Validation failed - check the URL/key and that the stack is running.' -ForegroundColor Yellow; exit 2 }
Write-Host 'LLM configured and validated.' -ForegroundColor Green
