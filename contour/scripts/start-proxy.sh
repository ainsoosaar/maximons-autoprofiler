#!/usr/bin/env bash
# Запуск LiteLLM Proxy контура в режиме day или night.
# Использование: start-proxy.sh [day|night] [--no-wait]
#   --no-wait  не держать терминал: прокси остаётся в фоне (лог и pid —
#              в contour/logs и contour/.local), остановить — scripts/stop.sh
set -euo pipefail

CONTOUR_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MODE="${1:-day}"
WAIT=1
for arg in "$@"; do
  [ "$arg" = "--no-wait" ] && WAIT=0
done

case "$MODE" in
  day|night) ;;
  *) echo "Использование: $0 [day|night] [--no-wait]" >&2; exit 2 ;;
esac

CONFIG="$CONTOUR_DIR/config/litellm.$MODE.yaml"
LITELLM_BIN="$CONTOUR_DIR/.venv/bin/litellm"
PYTHON_BIN="$CONTOUR_DIR/.venv/bin/python"
[ -x "$PYTHON_BIN" ] || PYTHON_BIN="$(command -v python3 || command -v python || true)"

if [ ! -x "$LITELLM_BIN" ]; then
  echo "LiteLLM ещё не установлен. Сначала запустите инсталлятор:" >&2
  echo "  ./start-here.sh" >&2
  exit 1
fi
if [ ! -f "$CONTOUR_DIR/.env" ]; then
  echo "Нет contour/.env. Сначала запустите инсталлятор: ./start-here.sh" >&2
  exit 1
fi

# Подхватить ключи из локального .env (значения экранирует env_tool.py)
eval "$("$PYTHON_BIN" "$CONTOUR_DIR/scripts/env_tool.py" export)"
HOST="${CONTOUR_HOST:-127.0.0.1}"
PORT="${CONTOUR_PORT:-4000}"
BASE="http://$HOST:$PORT"

health_ok() {
  "$PYTHON_BIN" - "$BASE" <<'PYEOF' >/dev/null 2>&1
import sys, urllib.request
try:
    with urllib.request.urlopen(sys.argv[1] + "/health/liveliness", timeout=3) as r:
        sys.exit(0 if r.status == 200 else 1)
except Exception:
    sys.exit(1)
PYEOF
}

if health_ok; then
  echo "Прокси уже отвечает на $BASE — второй экземпляр не запускаю."
  echo "Если нужен другой режим (day/night), сначала остановите текущий:"
  echo "  ./scripts/stop.sh && ./scripts/$MODE.sh"
  exit 0
fi

mkdir -p "$CONTOUR_DIR/logs" "$CONTOUR_DIR/.local"
LOG_FILE="$CONTOUR_DIR/logs/litellm-$MODE.log"
PID_FILE="$CONTOUR_DIR/.local/litellm.pid"

echo "Запускаю LLM+ контур ($MODE) на $BASE ..."
echo "Конфиг: config/litellm.$MODE.yaml, лог: logs/litellm-$MODE.log"
nohup "$LITELLM_BIN" --config "$CONFIG" --host "$HOST" --port "$PORT" \
  >>"$LOG_FILE" 2>&1 &
PROXY_PID=$!
echo "$PROXY_PID" >"$PID_FILE"

for _ in $(seq 1 60); do
  if health_ok; then
    echo
    echo "Готово. Контур работает в режиме: $MODE"
    echo "  OpenAI-совместимый endpoint: $BASE/v1"
    echo "  Модель для клиентов:         smart-auto"
    echo "  API-ключ для клиентов:       LITELLM_MASTER_KEY из contour/.env"
    echo "  Проверка:                    ./scripts/smoke-test.sh"
    echo "  Остановка:                   Ctrl+C здесь или ./scripts/stop.sh"
    if [ "$WAIT" -eq 1 ]; then
      echo
      echo "Прокси работает в этом окне. Ctrl+C — остановить."
      trap 'kill "$PROXY_PID" 2>/dev/null || true; exit 0' INT TERM
      wait "$PROXY_PID" || true
    fi
    exit 0
  fi
  if ! kill -0 "$PROXY_PID" 2>/dev/null; then
    echo "Прокси завершился при старте. Последние строки лога:" >&2
    tail -n 30 "$LOG_FILE" >&2 || true
    exit 1
  fi
  sleep 1
done

echo "Прокси не ответил за 60 секунд. Смотрите лог: $LOG_FILE" >&2
tail -n 30 "$LOG_FILE" >&2 || true
exit 1
