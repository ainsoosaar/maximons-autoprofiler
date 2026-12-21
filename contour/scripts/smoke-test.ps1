# Smoke test: health + model list + one test request
# (if a master key is set; pass --no-chat to skip the request).
$ContourDir = Split-Path -Parent $PSScriptRoot
$VenvPython = Join-Path $ContourDir ".venv\Scripts\python.exe"
if (-not (Test-Path $VenvPython)) { $VenvPython = "python" }
& $VenvPython (Join-Path $ContourDir "scripts\smoke_test.py") @args
exit $LASTEXITCODE
