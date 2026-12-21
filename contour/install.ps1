# LLM+ Hybrid Contour - installer and first start (Windows).
#
# Steps, with your consent before every download:
#   1. Check Python 3.10+
#   2. Create contour\.venv and install litellm[proxy] into it
#   3. Create contour\.env from .env.example, generate a local master
#      key, offer to enter provider API keys (all optional)
#   4. Check Ollama and offer to download the local model (shows the
#      size; downloads nothing without your "yes"), create the
#      qwen-night alias with num_ctx=4096
#   5. Offer to install Jcode and register the contour provider
#      (optional, only with your consent)
#   6. Start the proxy at http://127.0.0.1:4000, check health,
#      print the endpoint and next steps
#
# Options:
#   -Mode day|night  first-start mode (default day)
#   -SkipKeys        do not ask for provider API keys
#   -SkipModel       do not offer the local model download
#   -SkipJcode       do not offer Jcode install and setup
#   -NoStart         install only, do not start the proxy
#   -NoWait          start the proxy in the background and return
#   -Yes             answer "yes" to download questions
#                    (your explicit consent to download packages/model)
param(
    [ValidateSet("day", "night")]
    [string]$Mode = "day",
    [switch]$SkipKeys,
    [switch]$SkipModel,
    [switch]$SkipJcode,
    [switch]$NoStart,
    [switch]$NoWait,
    [switch]$Yes
)

$ErrorActionPreference = "Stop"
$ContourDir = $PSScriptRoot
Set-Location $ContourDir

function Ask-Yes([string]$Prompt) {
    if ($Yes) {
        Write-Host "$Prompt [yes: -Yes]"
        return $true
    }
    $answer = Read-Host "$Prompt [y/N]"
    return $answer -match '^(y|yes)$'
}

Write-Host "=============================================================="
Write-Host " LLM+ Hybrid Contour - installer"
Write-Host " LiteLLM Proxy + free providers by day + local model by night"
Write-Host "=============================================================="
Write-Host ""

# --- 1. Python -------------------------------------------------------------
$PythonCmd = $null
foreach ($candidate in @(@("py", "-3"), @("python"), @("python3"))) {
    $exe = $candidate[0]
    $exeArgs = if ($candidate.Length -gt 1) { @($candidate[1..($candidate.Length - 1)]) } else { @() }
    if (Get-Command $exe -ErrorAction SilentlyContinue) {
        & $exe @exeArgs -c "import sys; sys.exit(0 if sys.version_info >= (3, 10) else 1)" 2>$null
        if ($LASTEXITCODE -eq 0) {
            $PythonCmd = $candidate
            break
        }
    }
}
if (-not $PythonCmd) {
    Write-Host "Python 3.10 or newer was not found."
    Write-Host "Install Python from https://www.python.org/downloads/"
    Write-Host "(tick 'Add python.exe to PATH'), then run START-HERE.bat again."
    exit 1
}
$PythonExe = $PythonCmd[0]
$PythonArgs = if ($PythonCmd.Length -gt 1) { @($PythonCmd[1..($PythonCmd.Length - 1)]) } else { @() }
$PythonVersion = & $PythonExe @PythonArgs --version
Write-Host "[1/6] Python: $PythonVersion"

# --- 2. venv + LiteLLM -------------------------------------------------------
$VenvPython = Join-Path $ContourDir ".venv\Scripts\python.exe"
$LitellmBin = Join-Path $ContourDir ".venv\Scripts\litellm.exe"
if (-not (Test-Path $VenvPython)) {
    Write-Host "[2/6] Creating local environment contour\.venv ..."
    & $PythonExe @PythonArgs -m venv (Join-Path $ContourDir ".venv")
    if ($LASTEXITCODE -ne 0) { throw "Failed to create the virtual environment." }
} else {
    Write-Host "[2/6] Environment contour\.venv already exists."
}

if (Test-Path $LitellmBin) {
    Write-Host "      LiteLLM is already installed in .venv, skipping packages."
} else {
    Write-Host "      The proxy needs the litellm[proxy] Python packages"
    Write-Host "      (tens of MB from PyPI, into the local .venv only)."
    Write-Host "      Versions 1.82.7 and 1.82.8 are excluded: they were"
    Write-Host "      compromised on PyPI in March 2026. Once you verified a"
    Write-Host "      version works for you, pin it (see contour\README.md)."
    if (Ask-Yes "Download and install litellm[proxy] into contour\.venv?") {
        & $VenvPython -m pip install --upgrade pip
        & $VenvPython -m pip install "litellm[proxy]!=1.82.7,!=1.82.8"
        if ($LASTEXITCODE -ne 0) { throw "pip install litellm[proxy] failed." }
    } else {
        Write-Host "Package installation skipped. The proxy cannot start"
        Write-Host "without LiteLLM; run START-HERE.bat again when ready."
        exit 1
    }
}

# --- 3. .env and keys ---------------------------------------------------------
Write-Host "[3/6] Local configuration and keys..."
& $VenvPython (Join-Path $ContourDir "scripts\env_tool.py") init
if ($LASTEXITCODE -ne 0) { throw "env_tool.py init failed." }
if (-not $SkipKeys) {
    & $VenvPython (Join-Path $ContourDir "scripts\env_tool.py") prompt
} else {
    Write-Host "      Key prompts skipped (-SkipKeys). Add keys later"
    Write-Host "      directly in contour\.env."
}

# --- 4. Ollama and the local model -------------------------------------------
Write-Host "[4/6] Local night model (Ollama)..."
$OllamaModel = (& $VenvPython (Join-Path $ContourDir "scripts\env_tool.py") get OLLAMA_MODEL).Trim()
if (-not $OllamaModel) { $OllamaModel = "qwen2.5-coder:3b" }

if ($SkipModel) {
    Write-Host "      Model download skipped (-SkipModel)."
} elseif (-not (Get-Command ollama -ErrorAction SilentlyContinue)) {
    Write-Host "      Ollama was not found. It is needed for the offline"
    Write-Host "      night mode. Install it yourself from"
    Write-Host "      https://ollama.com/download (this installer does not"
    Write-Host "      install other programs without asking), then run"
    Write-Host "      START-HERE.bat again and it will offer the model."
    Write-Host "      Day mode works without Ollama if API keys are set."
} else {
    $ollamaUp = $false
    try {
        $r = Invoke-WebRequest -Uri "http://127.0.0.1:11434/api/tags" -TimeoutSec 3 -UseBasicParsing
        $ollamaUp = $r.StatusCode -eq 200
    } catch { $ollamaUp = $false }

    if (-not $ollamaUp) {
        Write-Host "      Ollama is installed but its server does not answer"
        Write-Host "      on :11434. Try running: ollama serve (separate window)."
        Write-Host "      Continuing without the local model."
    } elseif ((ollama list) -match 'qwen-night') {
        Write-Host "      The qwen-night alias already exists in Ollama."
    } else {
        $sizeHint = if ($OllamaModel -match ':7b') { "about 4.7 GB" }
                    elseif ($OllamaModel -match ':3b') { "about 2 GB" }
                    else { "Ollama will show the size" }
        Write-Host "      Local model: $OllamaModel ($sizeHint download)."
        Write-Host "      A qwen-night alias with num_ctx=4096 will be created"
        Write-Host "      from it - the night model for weak hardware"
        Write-Host "      (example: GTX 1050 Ti 4 GB)."
        if (Ask-Yes "Download $OllamaModel via Ollama?") {
            ollama pull $OllamaModel
            if ($LASTEXITCODE -ne 0) { throw "ollama pull $OllamaModel failed." }
            $LocalDir = Join-Path $ContourDir ".local"
            New-Item -ItemType Directory -Force -Path $LocalDir | Out-Null
            $Modelfile = Join-Path $LocalDir "Modelfile.qwen-night"
            Set-Content -Path $Modelfile -Encoding ascii -Value @(
                "FROM $OllamaModel",
                "PARAMETER num_ctx 4096"
            )
            ollama create qwen-night -f $Modelfile
            if ($LASTEXITCODE -ne 0) { throw "ollama create qwen-night failed." }
            Write-Host "      qwen-night alias created."
        } else {
            Write-Host "      Model download skipped. Night mode will work after:"
            Write-Host "        ollama pull $OllamaModel"
            Write-Host "      and running START-HERE.bat again."
        }
    }
}


# --- 5. Jcode (optional) --------------------------------------------------------
Write-Host "[5/6] Jcode - lightweight swarm agent harness (optional)..."
if ($SkipJcode) {
    Write-Host "      Jcode skipped (-SkipJcode)."
} else {
    $JcodeReady = $false
    if (Get-Command jcode -ErrorAction SilentlyContinue) {
        Write-Host "      Jcode is already installed."
        $JcodeReady = $true
    } elseif (Ask-Yes "Download and install Jcode (official jcode.sh installer)?") {
        try {
            Invoke-RestMethod https://jcode.sh/install.ps1 | Invoke-Expression
            if (Get-Command jcode -ErrorAction SilentlyContinue) {
                $JcodeReady = $true
            } else {
                Write-Host "      Jcode installed but not on PATH in this window."
                Write-Host "      Open a new terminal and register the provider"
                Write-Host "      manually (command in docs\jcode-integration.md)."
            }
        } catch {
            Write-Host "      Jcode installation failed, continuing without it."
        }
    } else {
        Write-Host "      Jcode installation skipped. Later: https://jcode.sh"
    }
    if ($JcodeReady) {
        $MasterKey = (& $VenvPython (Join-Path $ContourDir "scripts\env_tool.py") get LITELLM_MASTER_KEY).Trim()
        if ($MasterKey -and (Ask-Yes "Register the llm-plus provider in Jcode (smart-auto on the local contour)?")) {
            $MasterKey | jcode provider add llm-plus --base-url http://127.0.0.1:4000/v1 --model smart-auto --api-key-stdin --set-default
            if ($LASTEXITCODE -eq 0) {
                Write-Host "      llm-plus provider registered. Run: jcode --provider-profile llm-plus"
                Write-Host "      After the proxy starts, check: jcode --provider-profile llm-plus auth-test"
            } else {
                Write-Host "      Could not register the provider (profile may already exist)."
                Write-Host "      Manual command: docs\jcode-integration.md"
            }
        }
    }
}

# --- 6. Start ------------------------------------------------------------------
Write-Host "[6/6] Starting the contour..."
if ($NoStart) {
    Write-Host "Installation finished, start skipped (-NoStart)."
    Write-Host "Day start:   powershell -File scripts\day.ps1"
    Write-Host "Night start: powershell -File scripts\night.ps1"
    exit 0
}

Write-Host "Next steps:"
Write-Host "  - clients (Jcode/Cline/OpenCode/Claude Code) connect to the endpoint"
Write-Host "    below, model smart-auto, key = LITELLM_MASTER_KEY from .env;"
Write-Host "  - evening: scripts\stop.ps1, then scripts\night.ps1 (offline);"
Write-Host "  - morning: scripts\stop.ps1, then scripts\day.ps1 (online);"
Write-Host "  - check:   powershell -File scripts\smoke-test.ps1"
Write-Host ""

& (Join-Path $ContourDir "scripts\start-proxy.ps1") -Mode $Mode -NoWait:$NoWait
exit $LASTEXITCODE
