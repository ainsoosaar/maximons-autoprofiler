#!/usr/bin/env python3
"""Smoke-тест локального LiteLLM Proxy контура (только stdlib).

Проверяет:
  1. GET /health/liveliness  — прокси жив (без авторизации, без LLM-вызовов)
  2. GET /v1/models          — список моделей из конфига (нужен master key)
  3. Один тестовый chat-запрос — только если задан LITELLM_MASTER_KEY
     и не указан --no-chat. ВНИМАНИЕ: запрос реально уходит в модель
     smart-auto: днём это может потратить немного бесплатного лимита
     провайдера, ночью — время локальной модели.

Использование:
  python3 scripts/smoke_test.py [--model smart-auto] [--no-chat]
                                [--base http://127.0.0.1:4000]
"""

import argparse
import json
import os
import sys
import urllib.error
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from env_tool import read_env  # noqa: E402


def http_json(method, url, api_key=None, payload=None, timeout=30):
    data = json.dumps(payload).encode("utf-8") if payload is not None else None
    request = urllib.request.Request(url, data=data, method=method)
    request.add_header("Content-Type", "application/json")
    if api_key:
        request.add_header("Authorization", f"Bearer {api_key}")
    with urllib.request.urlopen(request, timeout=timeout) as response:
        body = response.read().decode("utf-8", "replace")
        return response.status, json.loads(body) if body.strip() else {}


def main():
    env = read_env()
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--model", default="smart-auto",
                        help="модель для тестового запроса (по умолчанию smart-auto)")
    parser.add_argument("--no-chat", action="store_true",
                        help="не делать тестовый chat-запрос, только health и models")
    parser.add_argument("--base", default=None,
                        help="базовый URL прокси (по умолчанию из CONTOUR_HOST/CONTOUR_PORT)")
    args = parser.parse_args()

    host = env.get("CONTOUR_HOST") or "127.0.0.1"
    port = env.get("CONTOUR_PORT") or "4000"
    base = (args.base or f"http://{host}:{port}").rstrip("/")
    master_key = env.get("LITELLM_MASTER_KEY") or os.environ.get("LITELLM_MASTER_KEY", "")

    print(f"Smoke test: {base}")

    # 1. Liveliness
    try:
        status, _ = http_json("GET", f"{base}/health/liveliness", timeout=10)
        print(f"  [ok] /health/liveliness -> HTTP {status}")
    except (urllib.error.URLError, OSError, ValueError) as exc:
        print(f"  [FAIL] /health/liveliness: {exc}")
        print("  Прокси не отвечает. Запустите контур: START-HERE.bat или ./start-here.sh")
        return 1

    # 2. Models
    if not master_key:
        print("  [skip] LITELLM_MASTER_KEY не задан в contour/.env — "
              "пропускаю /v1/models и chat-тест.")
        print("  Запустите инсталлятор, он сгенерирует ключ.")
        return 0
    try:
        status, payload = http_json("GET", f"{base}/v1/models",
                                    api_key=master_key, timeout=15)
        names = [item.get("id", "?") for item in payload.get("data", [])]
        print(f"  [ok] /v1/models -> HTTP {status}: {', '.join(names) or '(пусто)'}")
    except (urllib.error.URLError, OSError, ValueError) as exc:
        print(f"  [FAIL] /v1/models: {exc}")
        return 1

    # 3. Один тестовый запрос
    if args.no_chat:
        print("  [skip] chat-тест пропущен (--no-chat).")
        return 0
    print(f"  [...] тестовый запрос к модели '{args.model}' "
          "(днём может потратить немного лимита провайдера)...")
    try:
        status, payload = http_json(
            "POST", f"{base}/v1/chat/completions", api_key=master_key,
            payload={
                "model": args.model,
                "messages": [{"role": "user", "content": "Reply with exactly: OK"}],
                "max_tokens": 8,
            },
            timeout=180,
        )
        choices = payload.get("choices") or []
        text = ""
        if choices:
            text = (choices[0].get("message") or {}).get("content", "").strip()
        served_by = payload.get("model", args.model)
        print(f"  [ok] chat -> HTTP {status}, модель {served_by}, ответ: {text[:80]!r}")
    except (urllib.error.URLError, OSError, ValueError) as exc:
        detail = ""
        if isinstance(exc, urllib.error.HTTPError):
            detail = exc.read().decode("utf-8", "replace")[:300]
        print(f"  [FAIL] chat-запрос: {exc} {detail}")
        print("  Проверьте: ключи в contour/.env, запущена ли Ollama "
              "(ночью), актуальны ли ID моделей в config/*.yaml.")
        return 1

    print("Smoke test passed.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
