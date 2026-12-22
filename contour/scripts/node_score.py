#!/usr/bin/env python3
"""LLM+ node use-case prioritisation (impact / complexity / risk).

Borrowed from AI-initiative assessment practice: do not launch
everything at once. Score candidate roles for this node by expected
impact, implementation complexity and risk, check them against the
measured hardware, and start with the pilot that wins.

Usage:
  python3 node_score.py --profile hardware_profile.json
  python3 node_score.py --ram-gb 8 --vram-gb 4
Stdlib only. See docs/use-cases-and-metrics.md.
"""

import argparse
import json
import sys

# impact/complexity/risk: 1..5, judged for a home/small-team node.
# min_ram_gb: comfortable local operation (night mode included).
USE_CASES = [
    {"id": "coding-agent", "name": "Кодинг-агент (Jcode поверх smart-auto)",
     "impact": 5, "complexity": 2, "risk": 2, "min_ram_gb": 8,
     "metric": "доля задач, закрытых без облака; время до первого ответа"},
    {"id": "docs-rag", "name": "Корпоративная база знаний (RAG + reranker)",
     "impact": 5, "complexity": 3, "risk": 2, "min_ram_gb": 8,
     "metric": "доля вопросов без эксперта; время ответа"},
    {"id": "support-assistant", "name": "Ассистент поддержки 24/7 с передачей человеку",
     "impact": 4, "complexity": 4, "risk": 4, "min_ram_gb": 16,
     "metric": "доля рутинных обращений; эскалации с контекстом"},
    {"id": "doc-processing", "name": "Обработка документов (извлечение, проверка)",
     "impact": 4, "complexity": 3, "risk": 3, "min_ram_gb": 8,
     "metric": "время подготовки документа; ошибки переноса данных"},
    {"id": "reporting", "name": "Управленческая отчётность (сводки, P&L)",
     "impact": 3, "complexity": 3, "risk": 3, "min_ram_gb": 8,
     "metric": "время сборки отчёта; доля ручной сверки"},
    {"id": "call-qa", "name": "Контроль качества звонков/переписок",
     "impact": 3, "complexity": 4, "risk": 3, "min_ram_gb": 16,
     "metric": "покрытие звонков проверкой; точность разметки"},
]


def score(case, ram_gb):
    fits = ram_gb is None or ram_gb >= case["min_ram_gb"]
    value = case["impact"] * 2 - case["complexity"] - case["risk"]
    return {**case, "fits_hardware": fits, "score": value if fits else value - 10}


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--profile")
    ap.add_argument("--ram-gb", type=float)
    ap.add_argument("--vram-gb", type=float)
    ap.add_argument("--json", action="store_true")
    args = ap.parse_args(argv)

    ram = args.ram_gb
    if args.profile:
        try:
            ram = json.load(open(args.profile, encoding="utf-8")).get("ram_gb", ram)
        except OSError as exc:
            print(f"Cannot read profile: {exc}", file=sys.stderr)
            return 2
    ranked = sorted((score(c, ram) for c in USE_CASES),
                    key=lambda c: -c["score"])
    if args.json:
        print(json.dumps(ranked, indent=2, ensure_ascii=False))
        return 0
    print(f"RAM: {ram} GB. Приоритет = эффект×2 − сложность − риск; "
          "не влезает в железо — штраф.")
    for i, c in enumerate(ranked, 1):
        mark = "OK " if c["fits_hardware"] else "!! "
        print(f"{mark}{i}. [{c['score']:+d}] {c['name']}")
        print(f"     эффект {c['impact']}, сложность {c['complexity']}, "
              f"риск {c['risk']}, нужно RAM от {c['min_ram_gb']} ГБ")
        print(f"     метрика пилота: {c['metric']}")
    print("Начните с пилота №1, замерьте метрику до/после, "
          "потом следующий по списку.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
