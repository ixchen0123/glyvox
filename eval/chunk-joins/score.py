#!/usr/bin/env python3
"""Compare the words near each seam with the script that was read, and with the rest of the text.

Usage: score.py <work folder> <out.jsonl>... [--write results/seams.json]
"""
import argparse
import json
import pathlib
import re

NEAR = 5  # units on each side of a seam


def units(text):
    return re.findall(r"[㐀-鿿぀-ヿ々]|[a-z0-9]+(?:'[a-z]+)?", text.lower())


def align(reference, heard):
    """Edits as (position in `heard`, kind, unit)."""
    rows, columns = len(reference), len(heard)
    cost = [[0] * (columns + 1) for _ in range(rows + 1)]
    for i in range(rows + 1):
        cost[i][0] = i
    for j in range(columns + 1):
        cost[0][j] = j
    for i in range(1, rows + 1):
        for j in range(1, columns + 1):
            cost[i][j] = min(cost[i - 1][j - 1] + (reference[i - 1] != heard[j - 1]), cost[i - 1][j] + 1, cost[i][j - 1] + 1)
    edits, i, j = [], rows, columns
    while i or j:
        if i and j and cost[i][j] == cost[i - 1][j - 1] + (reference[i - 1] != heard[j - 1]):
            if reference[i - 1] != heard[j - 1]:
                edits.append((j - 1, "wrong", f"{reference[i - 1]}>{heard[j - 1]}"))
            i, j = i - 1, j - 1
        elif i and cost[i][j] == cost[i - 1][j] + 1:
            edits.append((j, "missing", reference[i - 1]))
            i -= 1
        else:
            edits.append((j - 1, "extra", heard[j - 1]))
            j -= 1
    return edits[::-1]


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("work", type=pathlib.Path)
    parser.add_argument("outputs", nargs="+", type=pathlib.Path)
    parser.add_argument("--write", type=pathlib.Path)
    args = parser.parse_args()
    scripts = {item["id"]: item["text"] for item in json.loads((args.work / "items.json").read_text(encoding="utf-8"))}
    report = []
    for path in args.outputs:
        for line in path.read_text(encoding="utf-8").splitlines():
            row = json.loads(line)
            heard = units(row["text"])
            edits = align(units(scripts[row["id"]]), heard)
            seams, position = [], 0
            for window in row["windows"][:-1]:
                position += len(units(window))
                seams.append(position)
            near = [edit for edit in edits if any(seam - NEAR <= edit[0] < seam + NEAR for seam in seams)]
            report.append({
                "id": row["id"], "engine": row["engine"], "units": len(heard), "edits": len(edits), "seams": len(seams),
                "edits_near_seams": [f"{kind} {unit}" for _, kind, unit in near],
                "windows_equal_whole": units("".join(w + " " for w in row["windows"])) == heard,
                "live_equals_final": None if row.get("live") is None else row["live"] == row["text"],
                "around_seams": [f"{before[-14:]} | {after[:14]}" for before, after in zip(row["windows"], row["windows"][1:])],
            })
    text = json.dumps(report, ensure_ascii=False, indent=1) + "\n"
    if args.write:
        args.write.write_text(text, encoding="utf-8")
    print(text, end="")


if __name__ == "__main__":
    main()
