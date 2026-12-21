# Night mode: smart-auto -> local qwen-night via Ollama (offline).
# "Evening" step: stop the day proxy (scripts\stop.ps1), then run this.
# Clients need no changes: same endpoint, same model name smart-auto.
param([switch]$NoWait)
& (Join-Path $PSScriptRoot "start-proxy.ps1") -Mode night -NoWait:$NoWait
