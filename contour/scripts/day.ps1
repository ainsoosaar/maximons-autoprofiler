# Day mode: smart-auto -> free cloud providers with cascade fallback.
# "Morning" step of the Evening -> Night -> Morning routine.
param([switch]$NoWait)
& (Join-Path $PSScriptRoot "start-proxy.ps1") -Mode day -NoWait:$NoWait
