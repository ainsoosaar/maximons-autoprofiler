#!/usr/bin/env bash
# Smoke-тест: health + список моделей + один тестовый запрос
# (если задан master key; --no-chat отключает запрос).
set -euo pipefail
CONTOUR_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PYTHON_BIN="$CONTOUR_DIR/.venv/bin/python"
[ -x "$PYTHON_BIN" ] || PYTHON_BIN="$(command -v python3 || command -v python)"
exec "$PYTHON_BIN" "$CONTOUR_DIR/scripts/smoke_test.py" "$@"
