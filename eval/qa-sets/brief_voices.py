"""AD-119 short speaker changes and single-voice controls. No playback or app calls."""
import array
import io
import json
import math
from pathlib import Path
import runpy
import sys
from typing import NamedTuple
import wave

# Resolve sibling tools even under python -I or a caller using runpy.
_H = runpy.run_path(str(Path(__file__).with_name("handoffs.py")))
_SCORE = runpy.run_path(str(Path(__file__).with_name("score.py")))
RATE = _H["RATE"]


class Block(NamedTuple):
    voice: str  # "0" is a silent gap.
    start: int
    end: int
    divisor: int


# Each pair is a source and duration in seconds. qN attenuates source N.
_PLANS = {
    "original": {
        "early": (("2", 4), ("1", 41)),
        "late": (("1", 41), ("2", 4)),
        "reply": (("1", 19), ("2", 4), ("1", 22)),
        "brief": (("1", 13), ("3", 2), ("1", 30)),
        "pause": (("1", 19), ("0", 4), ("1", 22)),
        "quiet": (("1", 19), ("q1", 10), ("1", 16)),
        "shortlate": (("2", 41), ("3", 2)),
        "returnlate": (("3", 30), ("2", 5), ("3", 10)),
    },
    "holdout": {
        "early": (("3", 3), ("2", 42)),
        "late": (("2", 39), ("3", 6)),
        "reply": (("2", 15), ("3", 5), ("2", 25)),
        "brief": (("3", 23), ("1", 3), ("3", 19)),
        "pause": (("2", 16), ("0", 6), ("2", 23)),
        "quiet": (("3", 22), ("q3", 7), ("3", 16)),
        "shortlate": (("3", 38), ("1", 5)),
        "returnlate": (("1", 27), ("3", 6), ("1", 12)),
    },
}


def cases(split="original"):
    """Map each stable case name to its ordered blocks, including pauses."""
    prefix = "" if split == "original" else "holdout-"
    result = {}
    for lang in ("en", "es", "zh"):
        for kind, parts in _PLANS[split].items():
            start, blocks = 0, []
            for source, seconds in parts:
                blocks.append(Block(source.removeprefix("q"), start, start + seconds,
                                    5 if source.startswith("q") else 1))
                start += seconds
            result[lang + prefix + kind] = tuple(blocks)
    return result


_CASES = {name: blocks for split in _PLANS for name, blocks in cases(split).items()}


def _attenuate(pcm, divisor):
    samples = array.array("h", pcm)
    if sys.byteorder == "big":
        samples.byteswap()
    quiet = array.array("h", (s // divisor for s in samples))
    if sys.byteorder == "big":
        quiet.byteswap()
    return quiet.tobytes()


def synthesize(sets, name):
    """Return PCM16 WAV bytes, restarting the pinned source at each block."""
    blocks = _CASES[name]
    pins = json.loads(_H["PINS"].read_text(encoding="utf-8"))["clips"]
    audio, identities = {}, set()
    for voice in sorted({block.voice for block in blocks} - {"0"}):
        key = f"{name[:2]}-single-{voice}"
        identity = pins[key]["where"].get("speaker")
        if not identity or identity.startswith("sentence-") or identity in identities:
            raise ValueError(f"Missing or repeated source speaker: {key}")
        identities.add(identity)
        audio[voice] = _H["_source"](sets, key, pins[key])

    buf = io.BytesIO()
    with wave.open(buf, "wb") as wav:
        wav.setparams((1, 2, RATE, 0, "NONE", ""))
        for block in blocks:
            size = (block.end - block.start) * RATE * 2
            if block.voice == "0":
                wav.writeframesraw(bytes(size))
                continue
            source = audio[block.voice]
            pcm = (source * (1 + size // len(source)))[:size]
            wav.writeframesraw(_attenuate(pcm, block.divisor) if block.divisor > 1 else pcm)
    return buf.getvalue()


def score(name, intervals):
    """Strict block majority, anonymous identity consistency and exact count."""
    blocks = _CASES[name]
    duration = blocks[-1].end
    spans, unknown = {}, False
    intervals = list(intervals or [])
    for span in intervals:
        start, end = span["start"], span["end"]
        if not math.isfinite(start) or not math.isfinite(end) or end <= start:
            raise ValueError("Invalid speaker interval")
        left, right = max(0, round(start * RATE)), min(duration * RATE, round(end * RATE))
        if right <= left:
            continue
        label = span.get("speaker")
        if not isinstance(label, str) or not label.strip() or label == "__unassigned__":
            unknown = True
            continue
        spans.setdefault(label, []).append((left, right))

    expected, assigned, coverage = [], [], []
    for block in blocks:
        if block.voice == "0":
            continue
        expected.append(dict(speaker=block.voice, start=block.start, end=block.end))
        lo, hi = block.start * RATE, block.end * RATE
        weights = {label: _H["_covered"]((max(a, lo), min(b, hi)) for a, b in parts if a < hi and b > lo)
                   for label, parts in spans.items()}
        best = max(weights.values(), default=0)
        winners = [s for s, weight in weights.items() if weight == best]
        assigned.append(winners[0] if len(winners) == 1 and best * 2 > hi - lo else None)
        coverage.append(best / (hi - lo))

    voices = [part["speaker"] for part in expected]
    consistent = all((a == b) == (x == y) for a, x in zip(voices, assigned) for b, y in zip(voices, assigned))
    passed = not unknown and None not in assigned and len(spans) == len(set(voices)) and consistent
    metrics = None
    if intervals and not unknown:
        frames = _SCORE["active_sets"](expected, duration * 100, reference=True)
        metrics = _SCORE["speaker_metrics"](frames, intervals)
    return dict(voices=voices, assigned=assigned, found=len(spans), coverage=coverage,
                unknown=unknown, allCorrect=passed, metrics=metrics)


def evaluate(reports, split="original"):
    """Score every planned case, including missing or ineligible reports as failures."""
    results = {}
    for name in cases(split):
        report = reports.get(name) or {}
        eligible = (report.get("status") == "passed" and report.get("exit", 0) == 0
                    and report.get("evaluationStage") == "segmentation" and report.get("speakerCountHint") == 0
                    and bool(report.get("speakerIntervals")))
        row = score(name, report["speakerIntervals"] if eligible else None)
        row["eligible"] = eligible
        results[name] = row
    controls = [row for row in results.values() if len(set(row["voices"])) == 1]
    passed = sum(row["allCorrect"] for row in results.values())
    controls_passed = sum(row["allCorrect"] for row in controls)
    return dict(split=split, cases=len(results), correct=passed, results=results,
                short_cases=len(results) - len(controls), short_correct=passed - controls_passed,
                control_cases=len(controls), control_correct=controls_passed)
