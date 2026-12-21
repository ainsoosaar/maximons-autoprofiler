# Stop the contour proxy started by day/night/START-HERE scripts.
$ContourDir = Split-Path -Parent $PSScriptRoot
$PidFile = Join-Path $ContourDir ".local\litellm.pid"

if (-not (Test-Path $PidFile)) {
    Write-Host "No pid file: the proxy was probably not started by these scripts."
    exit 0
}
$ProxyPid = (Get-Content $PidFile -Raw).Trim()
$proc = Get-Process -Id $ProxyPid -ErrorAction SilentlyContinue
if ($proc) {
    Stop-Process -Id $ProxyPid
    Write-Host "Proxy stopped (pid $ProxyPid)."
} else {
    Write-Host "Process $ProxyPid is no longer running."
}
Remove-Item $PidFile -ErrorAction SilentlyContinue
