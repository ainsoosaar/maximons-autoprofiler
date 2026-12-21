#!/usr/bin/env python3
"""Работа с локальным contour/.env без внешних зависимостей.

Команды:
  init    создать .env из .env.example (если нет) и сгенерировать
          LITELLM_MASTER_KEY, если он пуст
  prompt  интерактивно спросить ключи провайдеров (ввод скрыт,
          Enter = пропустить; уже заполненные ключи не трогаем)
  get KEY напечатать значение переменной из .env (или пустую строку)
  export  напечатать export-команды для shell (--shell) или
          PowerShell (--powershell), чтобы скрипты запуска подхватили .env

Секреты никогда не печатаются в лог, кроме явного `get`/`export`,
которые нужны самим скриптам запуска на этой же машине.
"""

import argparse
import getpass
import os
import secrets
import shlex
import shutil
import sys

CONTOUR_DIR = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ENV_PATH = os.path.join(CONTOUR_DIR, ".env")
EXAMPLE_PATH = os.path.join(CONTOUR_DIR, ".env.example")

# Ключи, которые инсталлятор предлагает ввести: (переменная, подсказка)
PROMPT_KEYS = [
    ("GROQ_API_KEY", "Groq API key (console.groq.com/keys)"),
    ("GEMINI_API_KEY", "Google Gemini API key (aistudio.google.com/apikey)"),
    ("OPENROUTER_API_KEY", "OpenRouter API key (openrouter.ai/keys)"),
    ("NVIDIA_NIM_API_KEY", "NVIDIA NIM API key, nvapi-... (build.nvidia.com)"),
    ("ANTHROPIC_API_KEY", "Anthropic API key, optional, paid (console.anthropic.com)"),
]


def read_env(path=ENV_PATH):
    values = {}
    if not os.path.exists(path):
        return values
    with open(path, encoding="utf-8") as fh:
        for line in fh:
            line = line.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            key, _, value = line.partition("=")
            values[key.strip()] = value.strip().strip('"').strip("'")
    return values


def set_env_value(key, value, path=ENV_PATH):
    """Записать KEY=value в .env, сохранив остальные строки и комментарии."""
    lines = []
    if os.path.exists(path):
        with open(path, encoding="utf-8") as fh:
            lines = fh.read().splitlines()
    replaced = False
    for i, line in enumerate(lines):
        stripped = line.strip()
        if stripped.startswith(key + "=") and not stripped.startswith("#"):
            lines[i] = f"{key}={value}"
            replaced = True
            break
    if not replaced:
        lines.append(f"{key}={value}")
    with open(path, "w", encoding="utf-8", newline="\n") as fh:
        fh.write("\n".join(lines) + "\n")
    try:
        os.chmod(path, 0o600)
    except OSError:
        pass  # Windows: права файла так не выставляются, это нормально


def cmd_init(_args):
    if not os.path.exists(ENV_PATH):
        if not os.path.exists(EXAMPLE_PATH):
            print("ERROR: .env.example not found next to the installer.", file=sys.stderr)
            return 1
        shutil.copyfile(EXAMPLE_PATH, ENV_PATH)
        try:
            os.chmod(ENV_PATH, 0o600)
        except OSError:
            pass
        print("Created contour/.env from .env.example (local only, not for git).")
    values = read_env()
    if not values.get("LITELLM_MASTER_KEY"):
        set_env_value("LITELLM_MASTER_KEY", "sk-local-" + secrets.token_hex(16))
        print("Generated a local LITELLM_MASTER_KEY in contour/.env.")
    return 0


def cmd_prompt(_args):
    if not sys.stdin.isatty():
        print("Non-interactive terminal: skipping API key prompts.")
        print("You can add keys later by editing contour/.env.")
        return 0
    values = read_env()
    print("API keys are optional. Press Enter to skip any of them;")
    print("the contour also works with no keys (local qwen-night only).")
    for key, label in PROMPT_KEYS:
        if values.get(key):
            print(f"  {key}: already set, keeping it.")
            continue
        try:
            entered = getpass.getpass(f"  {label} [{key}]: ").strip()
        except (EOFError, KeyboardInterrupt):
            print("\nSkipping the rest of the key prompts.")
            break
        if entered:
            set_env_value(key, entered)
            print(f"  {key}: saved to contour/.env.")
        else:
            print(f"  {key}: skipped.")
    return 0


def cmd_get(args):
    print(read_env().get(args.key, ""))
    return 0


def cmd_export(args):
    values = read_env()
    for key, value in values.items():
        if not key.replace("_", "").isalnum():
            continue
        if args.powershell:
            escaped = value.replace("'", "''")
            print(f"$env:{key} = '{escaped}'")
        else:
            print(f"export {key}={shlex.quote(value)}")
    return 0


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("init")
    sub.add_parser("prompt")
    get_parser = sub.add_parser("get")
    get_parser.add_argument("key")
    export_parser = sub.add_parser("export")
    export_parser.add_argument("--powershell", action="store_true")
    args = parser.parse_args()
    handlers = {
        "init": cmd_init,
        "prompt": cmd_prompt,
        "get": cmd_get,
        "export": cmd_export,
    }
    return handlers[args.command](args)


if __name__ == "__main__":
    sys.exit(main())
