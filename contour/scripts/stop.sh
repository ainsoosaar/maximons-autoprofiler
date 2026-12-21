#!/usr/bin/env bash
# Остановить прокси контура, запущенный скриптами day/night/start-here.
set -euo pipefail
CONTOUR_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PID_FILE="$CONTOUR_DIR/.local/litellm.pid"

if [ ! -f "$PID_FILE" ]; then
  echo "Pid-файл не найден: прокси, похоже, не запущен нашими скриптами."
  exit 0
fi
PID="$(cat "$PID_FILE")"
if [ -n "$PID" ] && kill -0 "$PID" 2>/dev/null; then
  kill "$PID"
  echo "Прокси остановлен (pid $PID)."
else
  echo "Процесс $PID уже не работает."
fi
rm -f "$PID_FILE"
