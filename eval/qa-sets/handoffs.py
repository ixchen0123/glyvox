"""AD-198 synthetic speaker handoffs. Standard library only, no app or playback."""
import argparse
import hashlib
import io
import json
import math
from pathlib import Path
import wave

RATE = 16000
PINS = Path(__file__).with_name("digests.json")
LAYOUTS = {"original": ("12", "21", "123", "121"),
           "holdout": ("13", "31", "231", "313")}


def cases(split="original"):
    """Return case ID -> (source index, start second, end second) tuples."""
    result = {}
    for lang in ("en", "es", "zh"):
        for turn in (25, 46):
            for layout in LAYOUTS[split]:
                cuts = [0, turn, turn + 11] if len(layout) == 2 else [0, turn // 2, turn, turn + 11]
                result[f"{lang}{turn}-{layout}"] = tuple(zip(layout, cuts, cuts[1:]))
    return result


def _sequence(name):
    for split in LAYOUTS:
        if name in (items := cases(split)):
            return items[name]
    raise ValueError(f"Unknown handoff case: {name}")


def _source(sets, key, pin):
    data = (Path(sets) / key[:2] / (key + ".wav")).read_bytes()
    if hashlib.sha256(data).hexdigest() != pin["audio_sha256"]:
        raise ValueError(f"Audio digest mismatch: {key}")
    with wave.open(io.BytesIO(data), "rb") as src:
        if (src.getnchannels(), src.getsampwidth(), src.getframerate(), src.getcomptype()) != (1, 2, RATE, "NONE"):
            raise ValueError(f"Expected 16 kHz mono PCM16: {key}")
        pcm = src.readframes(src.getnframes())
        if not pcm or len(pcm) != 2 * src.getnframes():
            raise ValueError(f"Empty or truncated audio: {key}")
        return pcm


def synthesize(sets, name):
    """Return one WAV as bytes. Only use verified AD-114 single-speaker recordings."""
    sequence = _sequence(name)
    pins = json.loads(PINS.read_text(encoding="utf-8"))["clips"]
    sources, identities = {}, set()
    for voice, _, _ in sequence:
        if voice in sources:
            continue
        key = f"{name[:2]}-single-{voice}"
        identity = pins[key]["where"].get("speaker")
        if not identity or identity.startswith("sentence-") or identity in identities:
            raise ValueError(f"Missing or repeated source speaker: {key}")
        identities.add(identity)
        sources[voice] = _source(sets, key, pins[key])
    buffer = io.BytesIO()
    with wave.open(buffer, "wb") as dst:
        dst.setparams((1, 2, RATE, 0, "NONE", ""))
        for voice, start, end in sequence:
            size = (end - start) * RATE * 2
            pcm = sources[voice]
            dst.writeframesraw((pcm * (1 + size // len(pcm)))[:size])
    return buffer.getvalue()


def _covered(spans):
    # Count duplicate and overlapping predictions for the same ID only once.
    total = right = 0
    for start, end in sorted(spans):
        total += max(0, end - max(start, right))
        right = max(end, right)
    return total


def score(name, intervals):
    """Check the dominant anonymous ID in each block, including non-adjacent returns."""
    sequence = _sequence(name)
    voices = [v for v, _, _ in sequence]
    intervals = list(intervals or [])
    assigned, found, coverage = [], set(), []
    for _, start, end in sequence:
        spans = {}
        unknown = False
        for interval in intervals:
            a, b = interval["start"], interval["end"]
            if not math.isfinite(a) or not math.isfinite(b) or b <= a:
                raise ValueError("Invalid speaker interval")
            left, right = max(round(a * RATE), start * RATE), min(round(b * RATE), end * RATE)
            if right <= left:
                continue
            speaker = interval.get("speaker")
            if not isinstance(speaker, str) or not speaker.strip() or speaker == "__unassigned__":
                unknown = True
                continue
            found.add(speaker)
            spans.setdefault(speaker, []).append((left, right))
        weights = {speaker: _covered(parts) for speaker, parts in spans.items()}
        best = max(weights.values(), default=0)
        winners = [s for s, weight in weights.items() if weight == best]
        assigned.append(winners[0] if len(winners) == 1 and not unknown else None)
        coverage.append(best / ((end - start) * RATE))

    # At each turn, its relation to every earlier ID must match the source layout.
    correct = []
    for i, label in enumerate(assigned):
        consistent = all(assigned[j] is not None and (assigned[j] == label) == (voices[j] == voices[i])
                         for j in range(i))
        correct.append(label is not None and consistent)
    changes = [a is not None and b is not None and a != b for a, b in zip(assigned, assigned[1:])]
    passed = all(correct) and len(found) == len(set(voices))
    return dict(turn=sequence[-1][1], voices=voices, assigned=assigned, found=len(found),
                coverage=coverage, turnCorrect=correct, changes=changes, changed=changes[-1],
                returnCorrect=passed if voices[0] == voices[-1] else None, allCorrect=passed)


def evaluate(reports, split="original"):
    """Score a complete split of automatic diarization reports, keeping all cases in the denominator."""
    results = {}
    for name in cases(split):
        report = reports.get(name) or {}
        valid = (bool(report.get("speakerIntervals")) and report.get("status") == "passed" and report.get("exit", 0) == 0
                 and report.get("evaluationStage") == "segmentation" and report.get("speakerCountHint") == 0)
        results[name] = score(name, report.get("speakerIntervals") if valid else None)
        results[name]["eligible"] = valid
    returns = [r["returnCorrect"] for r in results.values() if r["returnCorrect"] is not None]
    return {"split": split, "cases": len(results), "correct": sum(r["allCorrect"] for r in results.values()),
            "return_cases": len(returns), "returns_correct": sum(returns), "results": results}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--split", choices=LAYOUTS, default="original")
    parser.add_argument("--reports", type=Path, required=True, help="JSON object keyed by case ID")
    args = parser.parse_args()
    print(json.dumps(evaluate(json.loads(args.reports.read_text(encoding="utf-8")), args.split), indent=2))
