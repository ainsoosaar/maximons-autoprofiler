#!/usr/bin/env bash
# Дневной режим: smart-auto -> облачные бесплатные провайдеры с fallback.
# «Утро» из рутины «Вечер -> Ночь -> Утро»: просто запустите этот скрипт.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec "$SCRIPT_DIR/start-proxy.sh" day "$@"
