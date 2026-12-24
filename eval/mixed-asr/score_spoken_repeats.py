#!/usr/bin/env python3
"""AD-271: scores the runs of spoken_repeats.swift.

  python3 eval/mixed-asr/score_spoken_repeats.py --work <dir> --out eval/mixed-asr/results/spoken-repeats-ad271.json

<work>/raw/<engine>.jsonl holds what the decoder wrote (built before AD-271), <work>/new/<engine>.jsonl
what the engine returns now. `stress` runs in <work>/stress-raw and <work>/stress-new are optional.
A long repeat is `invented` when the speaker did not repeat anything, or when it is written more
than 1.5 times as often as it was said. WhisperKit samples at random when a decode looks poor, so
two runs of one clip differ and are not compared text by text. Its repeated runs are in
<work>/control: off-<n>.jsonl without the second hearing, on-<n>.jsonl with it, and on-<n>.jsonl.log
with the asr-recovery log lines of that run. --followup scores <work>/new alone: what the speed check
cut, how fast real repeats were, and how often each count came back. The tokens and thresholds copy TranscriptRepetition.
"""
import argparse, json, pathlib, re, statistics

CJK = r"\u3400-\u9fff\u3040-\u30ff\uac00-\ud7af"
TOKEN = re.compile(rf"[{CJK}]|[^\W_{CJK}]+(?:['’]\w+)*")


def units(text):
    return TOKEN.findall(text.lower())


def loop(tokens, rule=True):
    """(tokens covered, block length, copies, block) of the longest repeat."""
    best = None
    for period in range(1, min(10, len(tokens) // 2) + 1):
        need = {1: 8, 2: 6}.get(period, max(4, -(-12 // period))) if rule else 2
        start = 0
        while start + period < len(tokens):
            same = 0
            while start + same + period < len(tokens) and tokens[start + same] == tokens[start + same + period]:
                same += 1
            if not same:
                start += 1
                continue
            covered = same + period
            if covered // period >= need and (best is None or covered > best[0]):
                best = (covered, period, covered // period, tokens[start:start + period])
            start += same
    return best


def copies(item, text, rule=False):
    """How often the text says it. A one-word unit of two equal characters counts as one."""
    tokens = units(text)
    if not tokens:
        return 0
    found = loop(tokens, rule)
    if not found:
        return 1
    unit = units(item.get("unit") or "")
    return found[0] / len(unit) if len(unit) > 1 and len(set(unit)) == 1 and found[1] == 1 else found[2]


def spoken(item, found):
    if item["group"] == "plain":
        return False
    size = len(units(item.get("unit") or ""))
    return (found[0] / size if size else found[2]) <= item["said"] * 1.5


def rows(path):
    return [json.loads(line) for line in path.open()] if path.exists() else []


def score(items, raw, new):
    new = {row["id"]: row for row in new}
    counts = dict.fromkeys(("clips", "failed", "withoutRepeat", "spoken", "invented", "inventedInPlainSpeech"), 0)
    again = dict.fromkeys(("withoutRepeat", "changed", "spoken", "keptWhole", "invented", "cut", "failed"), 0)
    said = {"clips": 0, "exact": 0, "withinOne": 0}
    before, after, slower, fastest, invented = [], [], [], 0.0, []
    for row in raw:
        item = items[row["id"]]
        counts["clips"] += 1
        if row.get("error"):
            counts["failed"] += 1
            continue
        if item["group"] == "repeat" and item["style"] != "long":
            error = abs(copies(item, row["text"]) - item["said"])
            said["clips"] += 1
            said["exact"] += error == 0
            said["withinOne"] += error <= 1
        now, found = new.get(row["id"]), loop(units(row["text"]))
        if not found:
            counts["withoutRepeat"] += 1
            again["withoutRepeat"] += bool(now)
            again["changed"] += bool(now) and now["text"] != row["text"]
            continue
        real = spoken(item, found)
        counts["spoken" if real else "invented"] += 1
        if real:
            fastest = max(fastest, found[0] / item["seconds"])
        else:
            counts["inventedInPlainSpeech"] += item["group"] == "plain"
            invented.append({"id": row["id"], "said": item.get("said"), "written": found[2], "block": "".join(found[3]), "perSecond": round(found[0] / item["seconds"], 1)})
        if not now:
            continue
        again["spoken" if real else "invented"] += 1
        if now.get("error"):
            again["failed"] += 1
            continue
        again["keptWhole"] += real and now["text"] == row["text"]
        again["cut"] += not real and now["text"] != row["text"]
        if not real:
            invented[-1]["now"] = (loop(units(now["text"]), False) or (0, 0, 1))[2]
        slower.append(now["ms"] / max(1, row["ms"]))
        if item["group"] == "repeat":
            before.append(abs(1 - item["said"]))
            after.append(abs(copies(item, now["text"]) - item["said"]))
    result = dict(counts)
    if said["clips"]:
        result["said3to12"] = said
    if counts["spoken"]:
        result["fastestSpokenUnitsPerSecond"] = round(fastest, 1)
    if new:  # run again with the AD-271 rule
        result["runAgain"] = again
    if slower:
        result["timeRatioMedian"] = round(statistics.median(slower), 2)
    if after:
        result["meanCountError"] = {"cutToOne": round(statistics.mean(before), 2), "now": round(statistics.mean(after), 2), "clips": len(after)}
    return {**result, "inventedRepeats": invented}


def without_pairs(result):
    """Drops what compares two runs of one clip."""
    for key in ("changed", "keptWhole", "cut"):
        result["runAgain"].pop(key)
    for row in result["inventedRepeats"]:
        row.pop("now", None)


def control(folder):
    """Repeated runs of one engine over the same clips, without and with the second hearing."""
    report = {}
    for mode in ("off", "on"):
        paths = sorted(folder.glob(f"{mode}-*.jsonl"))
        runs = [rows(path) for path in paths]
        report[mode] = {"runs": len(runs), "clips": sum(map(len, runs)), "failed": sum(bool(row.get("error")) for run in runs for row in run),
                        "empty": sum(not row["text"].strip() and not row.get("error") for run in runs for row in run)}
        if mode == "on":
            lines = [line for path in paths for line in pathlib.Path(f"{path}.log").read_text().splitlines() if "heard again" in line]
            report[mode] |= {"heardAgain": len(lines), "cut": sum(" cut=0 " not in line for line in lines)}
    return report


def followup(work):
    items = {item["id"]: item for name in ("items.json", "fast.json") if (work / name).exists() for item in json.loads((work / name).read_text())}
    report = {}
    for path in sorted((work / "new").glob("*.jsonl")):
        result = report[path.stem] = {"clips": 0, "failed": 0, "cut": 0, "cutClips": [], "fastestRepeatUnitsPerSecond": 0.0, "saidToWritten": {}}
        for row in rows(path):
            item = items[row["id"]]
            result["clips"] += 1
            if row.get("error"):
                result["failed"] += 1
                continue
            if row["cut"]:
                result["cut"] += 1
                result["cutClips"].append(row["id"])
            found = loop(units(row["text"]))
            if found:
                result["fastestRepeatUnitsPerSecond"] = max(result["fastestRepeatUnitsPerSecond"], round(found[0] / item["seconds"], 1))
            if item["group"] == "repeat" and item["said"] <= 12:
                written = result["saidToWritten"].setdefault(item["said"], {})
                count = round(copies(item, row["text"]))
                written[count] = written.get(count, 0) + 1
        result["saidToWritten"] = {said: dict(sorted(written.items())) for said, written in sorted(result["saidToWritten"].items())}
    return report


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--work", required=True, type=pathlib.Path)
    parser.add_argument("--out", type=pathlib.Path)
    parser.add_argument("--followup", action="store_true")
    args = parser.parse_args()
    if args.followup:
        report = followup(args.work)
        for engine, result in report.items():
            print(engine, result)
        if args.out:
            args.out.write_text(json.dumps(report, ensure_ascii=False, indent=1) + "\n")
        return
    report = {}
    for name, listing, raw, new in (("clips", "items.json", "raw", "new"), ("stress", "stress.json", "stress-raw", "stress-new")):
        if not (args.work / listing).exists():
            continue
        items = {item["id"]: item for item in json.loads((args.work / listing).read_text())}
        report[name] = {path.stem: score(items, rows(path), rows(args.work / new / path.name)) for path in sorted((args.work / raw).glob("*.jsonl")) if path.stat().st_size}
    whisper = report["clips"].get("whisper-auto")
    if whisper and "runAgain" in whisper:
        without_pairs(whisper)
        if (args.work / "control").exists():
            whisper["control"] = control(args.work / "control")
    for name, engines in report.items():
        for engine, result in engines.items():
            print(name, engine, {key: value for key, value in result.items() if key != "inventedRepeats"})
    if args.out:
        args.out.write_text(json.dumps(report, ensure_ascii=False, indent=1) + "\n")


if __name__ == "__main__":
    main()
