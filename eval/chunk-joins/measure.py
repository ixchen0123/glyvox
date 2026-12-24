#!/usr/bin/env python3
"""Count how each speech model spaces Chinese or Japanese next to Latin letters and digits.

Reads the outputs already committed by eval/mixed-asr and eval/eja-asr. It loads no model.
Usage: python3 eval/chunk-joins/measure.py [--write]
"""
import argparse
import collections
import csv
import json
import pathlib
import re

ROOT = pathlib.Path(__file__).resolve().parents[1]
CJK, LATIN, DIGIT = "[\u3400-\u9fff\u3040-\u30ff々]", "[A-Za-z]", "[0-9]"
MARK = "[。，、？！：；」）』…]"
SEAMS = {
    "cjk_latin": (CJK, LATIN), "latin_cjk": (LATIN, CJK), "cjk_digit": (CJK, DIGIT), "digit_cjk": (DIGIT, CJK),
    "mark_latin": (MARK, LATIN), "latin_mark": (LATIN, MARK), "mark_digit": (MARK, DIGIT), "digit_mark": (DIGIT, MARK),
}


def count(text, before, after, space):
    return len(re.findall(f"{before}{space}(?={after})", text))


def habit(text, before, after):
    joined, spaced = count(text, before, after, ""), count(text, before, after, " ")
    return None if joined == spaced else spaced > joined


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--write", action="store_true", help="save results/summary.json")
    args = parser.parse_args()
    sources = sorted(path for study in ("mixed-asr", "eja-asr") for path in (ROOT / study / "results").glob("**/utterances.csv"))
    report = {"sources": {}, "digits_follow_letters": {"agree": 0, "differ": 0}}
    for path in sources:
        models = collections.defaultdict(lambda: {"seams": {name: {"joined": 0, "spaced": 0} for name in SEAMS},
                                                  "texts_one_way": 0, "texts_both_ways": 0})
        for row in csv.DictReader(path.open(encoding="utf-8")):
            text = row.get("raw") or row["final"] or ""
            if not re.search(CJK, text):
                continue
            entry = models[row["model"]]
            for name, (before, after) in SEAMS.items():
                entry["seams"][name]["joined"] += count(text, before, after, "")
                entry["seams"][name]["spaced"] += count(text, before, after, " ")
            joined = count(text, CJK, LATIN, "") + count(text, LATIN, CJK, "")
            spaced = count(text, CJK, LATIN, " ") + count(text, LATIN, CJK, " ")
            if joined + spaced > 1:
                entry["texts_both_ways" if joined and spaced else "texts_one_way"] += 1
            for letters, digits in ((SEAMS["cjk_latin"], SEAMS["cjk_digit"]), (SEAMS["latin_cjk"], SEAMS["digit_cjk"])):
                pair = habit(text, *letters), habit(text, *digits)
                if None not in pair:
                    report["digits_follow_letters"]["agree" if pair[0] == pair[1] else "differ"] += 1
        report["sources"][str(path.relative_to(ROOT))] = dict(sorted(models.items()))
    output = json.dumps(report, ensure_ascii=False, indent=1) + "\n"
    if args.write:
        (pathlib.Path(__file__).parent / "results" / "summary.json").write_text(output, encoding="utf-8")
    print(output, end="")


if __name__ == "__main__":
    main()
