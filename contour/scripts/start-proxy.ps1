# Start the LLM+ contour LiteLLM Proxy in day or night mode.
# Usage: start-proxy.ps1 [-Mode day|night] [-NoWait]
#   -NoWait  return the terminal; the proxy keeps running in the
#            background (log and pid in contour\logs and contour\.local),
#            stop it with scripts\stop.ps1
param(
    [ValidateSet("day", "night")]
    [string]$Mode = "day",
    [switch]$NoWait
)

$ErrorActionPreference = "Stop"
$ContourDir = Split-Path -Parent $PSScriptRoot
$Config = Join-Path $ContourDir "config\litellm.$Mode.yaml"
$LitellmBin = Join-Path $ContourDir ".venv\Scripts\litellm.exe"
$VenvPython = Join-Path $ContourDir ".venv\Scripts\python.exe"

if (-not (Test-Path $LitellmBin)) {
    Write-Host "LiteLLM is not installed yet. Run the installer first: START-HERE.bat"
    exit 1
}
if (-not (Test-Path (Join-Path $ContourDir ".env"))) {
    Write-Host "contour\.env is missing. Run the installer first: START-HERE.bat"
    exit 1
}

# Load keys from the local .env into this process environment.
$exportLines = & $VenvPython (Join-Path $ContourDir "scripts\env_tool.py") export --powershell
foreach ($line in $exportLines) { Invoke-Expression $line }

$Host_ = if ($env:CONTOUR_HOST) { $env:CONTOUR_HOST } else { "127.0.0.1" }
$Port = if ($env:CONTOUR_PORT) { $env:CONTOUR_PORT } else { "4000" }
$Base = "http://${Host_}:$Port"

function Test-Health {
    try {
        $r = Invoke-WebRequest -Uri "$Base/health/liveliness" -TimeoutSec 3 -UseBasicParsing
        return $r.StatusCode -eq 200
    } catch {
        return $false
    }
}

if (Test-Health) {
    Write-Host "The proxy already answers at $Base - not starting a second copy."
    Write-Host "To switch day/night mode, stop it first:"
    Write-Host "  powershell -File scripts\stop.ps1"
    Write-Host "  powershell -File scripts\$Mode.ps1"
    exit 0
}

$LogDir = Join-Path $ContourDir "logs"
$LocalDir = Join-Path $ContourDir ".local"
New-Item -ItemType Directory -Force -Path $LogDir, $LocalDir | Out-Null
$LogFile = Join-Path $LogDir "litellm-$Mode.log"
$ErrFile = Join-Path $LogDir "litellm-$Mode.err.log"
$PidFile = Join-Path $LocalDir "litellm.pid"

Write-Host "Starting LLM+ contour ($Mode) at $Base ..."
Write-Host "Config: config\litellm.$Mode.yaml, log: logs\litellm-$Mode.log"
$proc = Start-Process -FilePath $LitellmBin `
    -ArgumentList @("--config", $Config, "--host", $Host_, "--port", $Port) `
    -WorkingDirectory $ContourDir `
    -RedirectStandardOutput $LogFile -RedirectStandardError $ErrFile `
    -NoNewWindow -PassThru
Set-Content -Path $PidFile -Value $proc.Id

for ($i = 0; $i -lt 60; $i++) {
    if (Test-Health) {
        Write-Host ""
        Write-Host "Ready. Contour is running in mode: $Mode"
        Write-Host "  OpenAI-compatible endpoint: $Base/v1"
        Write-Host "  Model name for clients:     smart-auto"
        Write-Host "  API key for clients:        LITELLM_MASTER_KEY from contour\.env"
        Write-Host "  Check:                      powershell -File scripts\smoke-test.ps1"
        Write-Host "  Stop:                       Ctrl+C here or scripts\stop.ps1"
        if (-not $NoWait) {
            Write-Host ""
            Write-Host "The proxy is running in this window. Ctrl+C stops it."
            try {
                Wait-Process -Id $proc.Id
            } catch {
                # Ctrl+C lands here on some hosts; stop the proxy cleanly.
                Stop-Process -Id $proc.Id -ErrorAction SilentlyContinue
            }
        }
        exit 0
    }
    if ($proc.HasExited) {
        Write-Host "The proxy exited during startup. Last log lines:"
        if (Test-Path $ErrFile) { Get-Content $ErrFile -Tail 30 }
        if (Test-Path $LogFile) { Get-Content $LogFile -Tail 30 }
        exit 1
    }
    Start-Sleep -Seconds 1
}

Write-Host "The proxy did not answer within 60 seconds. See the log: $LogFile"
if (Test-Path $ErrFile) { Get-Content $ErrFile -Tail 30 }
exit 1
