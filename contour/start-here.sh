#!/usr/bin/env bash
# LLM+ Hybrid Contour — установка и первый запуск (Linux/macOS).
#
# Что делает, по шагам и только с вашего согласия на загрузки:
#   1. Проверяет Python 3.10+
#   2. Создаёт локальное окружение contour/.venv и ставит litellm[proxy]
#   3. Создаёт contour/.env из .env.example, генерирует локальный
#      master key и предлагает ввести ключи провайдеров (можно пропустить)
#   4. Проверяет Ollama и предлагает скачать локальную модель
#      (показывает размер; без вашего «да» ничего не качает),
#      создаёт алиас qwen-night с num_ctx=4096
#   5. Предлагает поставить Jcode и прописать провайдера контура
#      (опционально, только с вашего согласия)
#   6. Запускает прокси на http://127.0.0.1:4000, проверяет health
#      и печатает endpoint и дальнейшие шаги
#
# Параметры:
#   --mode day|night   режим первого запуска (по умолчанию day)
#   --skip-keys        не спрашивать ключи провайдеров
#   --skip-model       не предлагать загрузку локальной модели
#   --skip-jcode       не предлагать установку и настройку Jcode
#   --no-start         только установить, прокси не запускать
#   --no-wait          запустить прокси в фоне и вернуть терминал
#   --yes              отвечать «да» на вопросы о загрузках
#                      (это ваше явное согласие на скачивание пакетов и модели)
set -euo pipefail

CONTOUR_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$CONTOUR_DIR"

MODE="day"
SKIP_KEYS=0
SKIP_MODEL=0
SKIP_JCODE=0
NO_START=0
NO_WAIT=0
ASSUME_YES=0
while [ $# -gt 0 ]; do
  case "$1" in
    --mode) MODE="${2:-day}"; shift 2 ;;
    --skip-keys) SKIP_KEYS=1; shift ;;
    --skip-model) SKIP_MODEL=1; shift ;;
    --skip-jcode) SKIP_JCODE=1; shift ;;
    --no-start) NO_START=1; shift ;;
    --no-wait) NO_WAIT=1; shift ;;
    --yes) ASSUME_YES=1; shift ;;
    -h|--help) sed -n '2,25p' "${BASH_SOURCE[0]}"; exit 0 ;;
    *) echo "Неизвестный параметр: $1" >&2; exit 2 ;;
  esac
done
case "$MODE" in day|night) ;; *) echo "--mode должен быть day или night" >&2; exit 2 ;; esac

ask_yes() {
  # ask_yes "Вопрос" -> 0 если да. Без терминала и без --yes отвечает «нет»:
  # загрузки без спроса не делаем.
  local prompt="$1" answer=""
  if [ "$ASSUME_YES" -eq 1 ]; then
    echo "$prompt [да: --yes]"
    return 0
  fi
  if [ ! -t 0 ]; then
    echo "$prompt [нет: нет интерактивного терминала, используйте --yes]"
    return 1
  fi
  printf '%s [y/N] ' "$prompt"
  read -r answer || true
  case "$answer" in y|Y|yes|YES|д|Д|да|Да|ДА) return 0 ;; *) return 1 ;; esac
}

echo "=============================================================="
echo " LLM+ Hybrid Contour — установка"
echo " LiteLLM Proxy + бесплатные провайдеры днём + локальная модель ночью"
echo "=============================================================="
echo

# --- 1. Python -------------------------------------------------------------
PYTHON=""
for candidate in python3 python; do
  if command -v "$candidate" >/dev/null 2>&1; then
    if "$candidate" -c 'import sys; sys.exit(0 if sys.version_info >= (3, 10) else 1)' 2>/dev/null; then
      PYTHON="$candidate"
      break
    fi
  fi
done
if [ -z "$PYTHON" ]; then
  echo "Нужен Python 3.10 или новее, но подходящий не найден."
  echo "Установите Python: https://www.python.org/downloads/"
  echo "(Linux: пакет python3 и python3-venv из вашего дистрибутива;"
  echo " macOS: brew install python) — и запустите этот скрипт снова."
  exit 1
fi
echo "[1/6] Python: $("$PYTHON" --version 2>&1) ($(command -v "$PYTHON"))"

# --- 2. venv + LiteLLM ------------------------------------------------------
VENV_PYTHON="$CONTOUR_DIR/.venv/bin/python"
if [ ! -x "$VENV_PYTHON" ]; then
  echo "[2/6] Создаю локальное окружение contour/.venv ..."
  if ! "$PYTHON" -m venv "$CONTOUR_DIR/.venv"; then
    echo "Не удалось создать venv. На Debian/Ubuntu обычно помогает:" >&2
    echo "  sudo apt install python3-venv" >&2
    exit 1
  fi
else
  echo "[2/6] Окружение contour/.venv уже есть."
fi

if [ -x "$CONTOUR_DIR/.venv/bin/litellm" ]; then
  echo "      LiteLLM уже установлен в .venv, пропускаю установку пакетов."
else
  echo "      Для работы прокси нужно скачать Python-пакеты litellm[proxy]"
  echo "      (десятки мегабайт с PyPI, только в локальный .venv)."
  echo "      Версии 1.82.7 и 1.82.8 исключены: в марте 2026 они были"
  echo "      скомпрометированы на PyPI. После проверки зафиксируйте версию,"
  echo "      которая работает у вас (см. contour/README.md)."
  if ask_yes "Скачать и установить litellm[proxy] в contour/.venv?"; then
    "$VENV_PYTHON" -m pip install --upgrade pip
    "$VENV_PYTHON" -m pip install 'litellm[proxy]!=1.82.7,!=1.82.8'
  else
    echo "Установка пакетов пропущена. Без LiteLLM прокси не запустится;"
    echo "запустите скрипт снова, когда будете готовы."
    exit 1
  fi
fi

# --- 3. .env и ключи ---------------------------------------------------------
echo "[3/6] Локальная конфигурация и ключи..."
"$VENV_PYTHON" "$CONTOUR_DIR/scripts/env_tool.py" init
if [ "$SKIP_KEYS" -eq 0 ]; then
  "$VENV_PYTHON" "$CONTOUR_DIR/scripts/env_tool.py" prompt
else
  echo "      Вопросы о ключах пропущены (--skip-keys). Ключи можно вписать"
  echo "      позже прямо в contour/.env."
fi

# --- 4. Ollama и локальная модель -------------------------------------------
echo "[4/6] Локальная ночная модель (Ollama)..."
OLLAMA_MODEL="$("$VENV_PYTHON" "$CONTOUR_DIR/scripts/env_tool.py" get OLLAMA_MODEL)"
[ -n "$OLLAMA_MODEL" ] || OLLAMA_MODEL="qwen2.5-coder:3b"

ollama_api_ok() {
  "$VENV_PYTHON" - <<'PYEOF' >/dev/null 2>&1
import urllib.request
try:
    with urllib.request.urlopen("http://127.0.0.1:11434/api/tags", timeout=3) as r:
        raise SystemExit(0 if r.status == 200 else 1)
except Exception:
    raise SystemExit(1)
PYEOF
}

if [ "$SKIP_MODEL" -eq 1 ]; then
  echo "      Загрузка модели пропущена (--skip-model)."
elif ! command -v ollama >/dev/null 2>&1; then
  echo "      Ollama не найдена. Она нужна для ночного офлайн-режима."
  echo "      Установите её сами с https://ollama.com/download"
  echo "      (инсталлятор контура чужие программы без спроса не ставит),"
  echo "      затем запустите этот скрипт снова — он предложит модель."
  echo "      Дневной онлайн-режим работает и без Ollama, если заданы ключи."
else
  if ! ollama_api_ok; then
    echo "      Ollama установлена, но её сервер не отвечает на :11434."
    echo "      Попробуйте запустить: ollama serve   (в отдельном окне)"
    echo "      Продолжаю без локальной модели."
  elif ollama list 2>/dev/null | awk '{print $1}' | grep -qx "qwen-night:latest\|qwen-night"; then
    echo "      Алиас qwen-night уже есть в Ollama, ничего не качаю."
  else
    case "$OLLAMA_MODEL" in
      *":7b"*) SIZE_HINT="около 4.7 ГБ" ;;
      *":3b"*) SIZE_HINT="около 2 ГБ" ;;
      *) SIZE_HINT="размер покажет Ollama" ;;
    esac
    echo "      Локальная модель: $OLLAMA_MODEL ($SIZE_HINT загрузки)."
    echo "      Из неё будет создан алиас qwen-night с num_ctx=4096 —"
    echo "      это ночная модель для слабого железа (пример: GTX 1050 Ti 4 ГБ)."
    if ask_yes "Скачать $OLLAMA_MODEL через Ollama?"; then
      ollama pull "$OLLAMA_MODEL"
      mkdir -p "$CONTOUR_DIR/.local"
      cat >"$CONTOUR_DIR/.local/Modelfile.qwen-night" <<EOF
FROM $OLLAMA_MODEL
PARAMETER num_ctx 4096
EOF
      ollama create qwen-night -f "$CONTOUR_DIR/.local/Modelfile.qwen-night"
      echo "      Алиас qwen-night создан."
    else
      echo "      Загрузка модели пропущена. Ночной режим заработает после:"
      echo "        ollama pull $OLLAMA_MODEL"
      echo "      и повторного запуска этого скрипта."
    fi
  fi
fi


# --- 5. Jcode (опционально) ---------------------------------------------------
echo "[5/6] Jcode — лёгкий harness для роя агентов (опционально)..."
if [ "$SKIP_JCODE" -eq 1 ]; then
  echo "      Jcode пропущен (--skip-jcode)."
else
  JCODE_READY=0
  if command -v jcode >/dev/null 2>&1; then
    echo "      Jcode уже установлен: $(jcode --version 2>/dev/null || echo 'версия не определилась')"
    JCODE_READY=1
  elif ask_yes "Скачать и установить Jcode (официальный инсталлятор jcode.sh)?"; then
    if curl -fsSL https://jcode.sh/install | bash; then
      export PATH="$HOME/.local/bin:$HOME/.jcode/bin:$PATH"
      if command -v jcode >/dev/null 2>&1; then
        JCODE_READY=1
      else
        echo "      Jcode установлен, но не найден в PATH этого окна."
        echo "      Откройте новый терминал и пропишите провайдера вручную"
        echo "      (команда — в docs/jcode-integration.md)."
      fi
    else
      echo "      Установка Jcode не удалась, продолжаю без него."
    fi
  else
    echo "      Установка Jcode пропущена. Позже: https://jcode.sh"
  fi
  if [ "$JCODE_READY" -eq 1 ]; then
    MASTER_KEY="$("$VENV_PYTHON" "$CONTOUR_DIR/scripts/env_tool.py" get LITELLM_MASTER_KEY)"
    if [ -n "$MASTER_KEY" ] && ask_yes "Прописать в Jcode провайдера llm-plus (smart-auto на локальном контуре)?"; then
      if printf '%s' "$MASTER_KEY" | jcode provider add llm-plus \
          --base-url http://127.0.0.1:4000/v1 \
          --model smart-auto \
          --api-key-stdin \
          --set-default; then
        echo "      Провайдер llm-plus прописан. Запуск: jcode --provider-profile llm-plus"
        echo "      Проверка после старта прокси: jcode --provider-profile llm-plus auth-test"
      else
        echo "      Не удалось прописать провайдера (возможно, профиль уже есть)."
        echo "      Ручная команда — в docs/jcode-integration.md."
      fi
    fi
  fi
fi

# --- 6. Запуск ----------------------------------------------------------------
echo "[6/6] Запуск контура..."
if [ "$NO_START" -eq 1 ]; then
  echo "Установка завершена, запуск пропущен (--no-start)."
  echo "Запуск днём:  ./scripts/day.sh"
  echo "Запуск ночью: ./scripts/night.sh"
  exit 0
fi

echo "Дальше:"
echo "  - клиенты (Jcode/Cline/OpenCode/Claude Code) подключаются к endpoint ниже,"
echo "    модель smart-auto, ключ — LITELLM_MASTER_KEY из contour/.env;"
echo "  - вечером: ./scripts/stop.sh && ./scripts/night.sh  (офлайн);"
echo "  - утром:   ./scripts/stop.sh && ./scripts/day.sh    (онлайн);"
echo "  - проверка: ./scripts/smoke-test.sh"
echo

if [ "$NO_WAIT" -eq 1 ]; then
  exec "$CONTOUR_DIR/scripts/start-proxy.sh" "$MODE" --no-wait
else
  exec "$CONTOUR_DIR/scripts/start-proxy.sh" "$MODE"
fi
