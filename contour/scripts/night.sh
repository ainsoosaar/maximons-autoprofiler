#!/usr/bin/env bash
# Ночной режим: smart-auto -> локальная qwen-night через Ollama (офлайн).
# «Вечер» из рутины «Вечер -> Ночь -> Утро»: остановите дневной прокси
# (./scripts/stop.sh) и запустите этот скрипт. Клиенты не перенастраиваются:
# endpoint и имя модели smart-auto те же.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec "$SCRIPT_DIR/start-proxy.sh" night "$@"
