#!/usr/bin/env python3
"""Edits each cutting rule adds to an uncut decode of the same audio (cuts.swift).

Usage: score_cuts.py <out.jsonl>... [--write results/cuts.json]
"""
import argparse
import collections
import json
import math
import pathlib

from score import align, units


def paired(rows, old, new):
    """Seams whose cut moved: how many got better or worse, and the sign test between them."""
    better = worse = moved = 0
    for whole, texts, cuts in rows:
        if cuts[old] == cuts[new]:
            continue
        moved += 1
        difference = len(align(whole, units(texts[new]))) - len(align(whole, units(texts[old])))
        better += difference < 0
        worse += difference > 0
    trials = better + worse
    chance = min(1, 2 * sum(math.comb(trials, k) for k in range(min(better, worse) + 1)) / 2 ** trials)
    return {"moved": moved, "better": better, "worse": worse, "p": round(chance, 4)}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("outputs", nargs="+", type=pathlib.Path)
    parser.add_argument("--write", type=pathlib.Path)
    args = parser.parse_args()
    report, pairs, everything = {}, {}, []
    for path in args.outputs:
        groups = collections.defaultdict(lambda: collections.defaultdict(lambda: {"seams": 0, "edits": 0, "missing": 0, "damaged_seams": 0}))
        for line in path.read_text(encoding="utf-8").splitlines():
            row = json.loads(line)
            whole, cache = units(row["whole"]), {}
            for rule, text in row["texts"].items():
                edits = cache.setdefault(text, None) or align(whole, units(text))
                cache[text] = edits
                for group in ("all", row["id"].split("-", 1)[1], "noise" if row["noise"] else "clean", row["id"].split("-")[0]):
                    entry = groups[group][rule]
                    entry["seams"] += 1
                    entry["edits"] += len(edits)
                    entry["missing"] += sum(kind == "missing" for _, kind, _ in edits)
                    entry["damaged_seams"] += bool(edits)
        rows = [(units(row["whole"]), row["texts"], row["cuts"]) for row in map(json.loads, path.read_text(encoding="utf-8").splitlines())]
        everything += rows
        pairs[path.stem.removeprefix("cuts-")] = paired(rows, "frame20", "fade220")
        report[path.stem.removeprefix("cuts-")] = groups
    pairs["all"] = paired(everything, "frame20", "fade220")
    if args.write:
        args.write.write_text(json.dumps({"counts": report, "frame20 to fade220": pairs}, ensure_ascii=False, indent=1) + "\n", encoding="utf-8")
    for model, groups in report.items():
        for group, rules in groups.items():
            print(model, group, next(iter(rules.values()))["seams"], " ".join(
                f"{rule}:{entry['edits']}/{entry['missing']}/{entry['damaged_seams']}" for rule, entry in rules.items()))
    print("frame20 to fade220", json.dumps(pairs))


if __name__ == "__main__":
    main()
