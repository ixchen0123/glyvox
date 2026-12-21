#!/usr/bin/env python3
"""Choose each engine's word-confidence threshold from real recordings (AD-190).

Reads the dumps `run.py` wrote, labels every word cue right or wrong against
the reference transcript, and picks the highest threshold that marks at most
`--false-rate` of the correctly recognised words. It also checks that a run
with word confidence returned the same text as the same engine without it
(`<kind>-plain:` dumps).

    python3 eval/asr-confidence/score.py --work "$TMPDIR/asr-confidence"

Labels: the reference and each cue are tokenized like eval/mixed-asr (Han
characters one by one, Latin words, numbers; case, punctuation and fillers
ignored; both scripts converted to Traditional), the hypothesis tokens are
aligned to the reference by edit distance, and a cue is right when every one of
its tokens matches. Writes eval/asr-confidence/results/summary.json.
"""
from __future__ import annotations

import argparse
import collections
import json
import pathlib
import random
import sys

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / "mixed-asr"))
from score import to_traditional, tokenize  # noqa: E402

FALSE_RATES = (0.01, 0.02, 0.05)
# A threshold is adopted only when the recordings hold enough recognition
# errors to show the confidence separates them, and it catches a useful share.
MIN_ERRORS = 30
MIN_RECALL = 0.15


def align(ref: list[str], hyp: list[str]) -> list[bool]:
    """For each hypothesis token, whether the edit-distance alignment matches it."""
    rows, cols = len(ref) + 1, len(hyp) + 1
    cost = [[0] * cols for _ in range(rows)]
    for i in range(rows):
        cost[i][0] = i
    for j in range(cols):
        cost[0][j] = j
    for i in range(1, rows):
        for j in range(1, cols):
            cost[i][j] = min(cost[i - 1][j] + 1, cost[i][j - 1] + 1,
                             cost[i - 1][j - 1] + (ref[i - 1] != hyp[j - 1]))
    matched = [False] * len(hyp)
    i, j = len(ref), len(hyp)
    while i > 0 and j > 0:
        if ref[i - 1] == hyp[j - 1] and cost[i][j] == cost[i - 1][j - 1]:
            matched[j - 1] = True
            i, j = i - 1, j - 1
        elif cost[i][j] == cost[i - 1][j - 1] + 1:
            i, j = i - 1, j - 1
        elif cost[i][j] == cost[i][j - 1] + 1:
            j -= 1
        else:
            i -= 1
    return matched


def unplaced(text: str, words: list[str]) -> int:
    """Cues the review panel cannot place: like DictationReview.align, each cue is
    searched case-insensitively in the transcript after the previous one."""
    lowered, position, missing = text.casefold(), 0, 0
    for word in words:
        found = lowered.find(word.strip().casefold(), position)
        if not word.strip() or found < 0:
            missing += 1
        else:
            position = found + len(word.strip())
    return missing


def auc(right: list[float], wrong: list[float]) -> float | None:
    """Probability that a wrong word scores below a right one (ties count half)."""
    if not right or not wrong:
        return None
    ordered = sorted([(c, 1) for c in right] + [(c, 0) for c in wrong])
    rank, total, i = 0.0, 0.0, 0
    while i < len(ordered):
        j = i
        while j < len(ordered) and ordered[j][0] == ordered[i][0]:
            j += 1
        mean = (i + j + 1) / 2
        total += sum(mean for k in range(i, j) if ordered[k][1] == 0)
        i = j
    wrong_ranks = total - len(wrong) * (len(wrong) + 1) / 2
    return round(1 - wrong_ranks / (len(right) * len(wrong)), 4)


def threshold_for(right: list[float], wrong: list[float], rate: float) -> dict:
    """The highest cut marking at most `rate` of the right words (marked: confidence < cut)."""
    ordered = sorted(right)
    allowed = int(rate * len(ordered))
    # Marking `allowed` right words: the cut sits at the next right word's confidence.
    cut = ordered[allowed] if allowed < len(ordered) else 1.0
    false = sum(c < cut for c in right)
    caught = sum(c < cut for c in wrong)
    return {"threshold": round(cut, 4), "falseFlagRate": round(false / len(right), 4) if right else None,
            "errorRecall": round(caught / len(wrong), 4) if wrong else None,
            "flagged": false + caught, "flaggedWrong": caught}


def interval(recordings, cut: float, side: int, rounds: int = 2000, seed: int = 190) -> list[float]:
    """95% bootstrap interval, resampling recordings, of the share of right (side 0)
    or wrong (side 1) words below the cut."""
    rng = random.Random(seed)
    values = []
    for _ in range(rounds):
        sample = [recordings[rng.randrange(len(recordings))] for _ in recordings]
        total = sum(len(r[side]) for r in sample)
        below = sum(c < cut for r in sample for c in r[side])
        values.append(below / total if total else 0.0)
    values.sort()
    return [round(values[int(0.025 * rounds)], 4), round(values[int(0.975 * rounds) - 1], 4)]


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--work", required=True, type=pathlib.Path)
    parser.add_argument("--false-rate", type=float, default=0.02)
    args = parser.parse_args()
    corpus = {item["id"]: item for item in json.loads((args.work / "corpus.json").read_text())}
    dumps = {path.stem: [json.loads(line) for line in path.read_text().splitlines() if line.strip()]
             for path in sorted((args.work / "dumps").glob("*.jsonl"))}

    # One Traditional conversion pass over every string involved.
    strings = sorted({item["reference"] for item in corpus.values()}
                     | {row["text"] for rows in dumps.values() for row in rows}
                     | {word["text"] for rows in dumps.values() for row in rows for word in row["words"]})
    traditional = dict(zip(strings, to_traditional(strings)))

    def tokens(text: str) -> list[str]:
        return tokenize(traditional.get(text, text))

    summary = {"falseRateTarget": args.false_rate, "minErrors": MIN_ERRORS, "minRecall": MIN_RECALL,
               "engines": {}, "textUnchanged": {}}
    for name, rows in dumps.items():
        kind = name.split("__", 1)[0]
        if kind.endswith(("-plain", "-rerun")):
            continue
        right, wrong = [], []
        per_recording: list[tuple[list[float], list[float]]] = []
        by_corpus = collections.defaultdict(lambda: {"right": [], "wrong": []})
        unscored = no_confidence = errors = mismatch = not_placed = 0
        for row in rows:
            if row.get("error"):
                errors += 1
                continue
            item = corpus[row["id"]]
            ref = tokens(item["reference"])
            hyp, owner = [], []
            for index, word in enumerate(row["words"]):
                for token in tokens(word["text"]):
                    hyp.append(token)
                    owner.append(index)
            # Compared before script conversion, which can choose a different
            # character for a lone cue than for the same character in context.
            if [t for word in row["words"] for t in tokenize(word["text"])] != tokenize(row["text"]):
                mismatch += 1
            not_placed += unplaced(row["text"], [word["text"] for word in row["words"]])
            matched = align(ref, hyp)
            verdict: dict[int, bool] = {}
            for token_match, index in zip(matched, owner):
                verdict[index] = verdict.get(index, True) and token_match
            recording = ([], [])
            per_recording.append(recording)
            for index, word in enumerate(row["words"]):
                if index not in verdict:
                    unscored += 1
                    continue
                if word.get("confidence") is None:
                    no_confidence += 1
                    continue
                bucket = right if verdict[index] else wrong
                bucket.append(word["confidence"])
                recording[0 if verdict[index] else 1].append(word["confidence"])
                by_corpus[item["corpus"]]["right" if verdict[index] else "wrong"].append(word["confidence"])
        engine = rows[0]["engine"] if rows else name
        result = {
            "dump": f"{name}.jsonl", "recordings": len(rows), "failedRecordings": errors,
            "rightWords": len(right), "wrongWords": len(wrong), "wordsWithoutConfidence": no_confidence,
            "unscoredCues": unscored, "recordingsWhoseCuesDifferFromText": mismatch,
            "cuesTheReviewCannotPlace": not_placed,
            "auc": auc(right, wrong),
            "latencyMsMedian": sorted(r["latencyMs"] for r in rows if not r.get("error"))[len(rows) // 2] if rows else None,
            "cuts": {str(rate): threshold_for(right, wrong, rate) for rate in FALSE_RATES} if right else {},
            "byCorpus": {corpus_name: {"right": len(v["right"]), "wrong": len(v["wrong"]), "auc": auc(v["right"], v["wrong"])}
                         for corpus_name, v in sorted(by_corpus.items())},
        }
        chosen = threshold_for(right, wrong, args.false_rate) if right else None
        adopted = bool(chosen and len(wrong) >= MIN_ERRORS and (chosen["errorRecall"] or 0) >= MIN_RECALL)
        if chosen:
            chosen["falseFlagRate95"] = interval(per_recording, chosen["threshold"], 0)
            chosen["errorRecall95"] = interval(per_recording, chosen["threshold"], 1)
        result["chosen"] = chosen
        result["adopted"] = adopted
        if not adopted:
            result["reason"] = ("no word confidence" if not right else
                                f"only {len(wrong)} wrong words (need {MIN_ERRORS})" if len(wrong) < MIN_ERRORS else
                                f"catches {chosen['errorRecall']:.0%} of wrong words (need {MIN_RECALL:.0%})")
        summary["engines"][engine] = result

    for name, rows in dumps.items():
        kind, _, rest = name.partition("__")
        if not kind.endswith(("-plain", "-rerun")):
            continue
        base = kind.removesuffix("-plain").removesuffix("-rerun")
        partner = dumps.get(f"{base}__{rest}")
        if partner is None:
            continue
        plain = {row["id"]: row for row in rows if not row.get("error")}
        timed = {row["id"]: row for row in partner if not row.get("error")}
        shared = sorted(plain.keys() & timed.keys())
        differ = [i for i in shared if plain[i]["text"] != timed[i]["text"]]
        latency = lambda table: sorted(table[i]["latencyMs"] for i in shared)[len(shared) // 2] if shared else None
        # -plain: the same transcriber without reading confidence. -rerun: a second
        # run of an engine whose decoding confidence does not touch, measuring how
        # much its text varies by itself.
        table = "textUnchanged" if kind.endswith("-plain") else "runToRun"
        summary.setdefault(table, {})[f"{base}:{rest}"] = {
            "compared": len(shared), "identical": len(shared) - len(differ), "differ": differ[:20],
            "latencyMsMedianWithout": latency(plain), "latencyMsMedianWith": latency(timed),
        }

    out = HERE / "results" / "summary.json"
    out.parent.mkdir(exist_ok=True)
    measured = {table: dict(summary.get(table, {})) for table in ("engines", "textUnchanged", "runToRun")}
    # Engines measured in earlier runs keep their results; this run replaces its own.
    if out.exists():
        earlier = json.loads(out.read_text())
        for table in measured:
            summary[table] = {**earlier.get(table, {}), **summary.get(table, {})}
    out.write_text(json.dumps(summary, indent=2, ensure_ascii=False) + "\n")
    summary = {**summary, **measured}
    for engine, result in summary["engines"].items():
        chosen = result["chosen"] or {}
        print(f"{engine:45} right {result['rightWords']:5} wrong {result['wrongWords']:4} auc {result['auc']} "
              f"cut {chosen.get('threshold')} false {chosen.get('falseFlagRate')} {chosen.get('falseFlagRate95')} recall {chosen.get('errorRecall')} "
              f"{'ADOPT' if result['adopted'] else result.get('reason')}")
    for engine, check in summary.get("textUnchanged", {}).items():
        print(f"text unchanged {engine}: {check['identical']}/{check['compared']} "
              f"latency {check['latencyMsMedianWithout']} -> {check['latencyMsMedianWith']} ms")
    return 0


if __name__ == "__main__":
    sys.exit(main())
