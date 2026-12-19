"""AD-119 held-out single-voice controls and short speaker changes, in memory only."""
import array
import hashlib
import io
import json
import math
from pathlib import Path
import random
import runpy
import sys
import wave

# Register only in a private copy of the existing scorer. Its published splits stay unchanged.
_BRIEF = runpy.run_path(str(Path(__file__).with_name("brief_voices.py")))
_H = _BRIEF["_H"]
RATE = _BRIEF["RATE"]

# Source indices in order, then block durations in seconds. Zero is silence.
_LAYOUTS = {
    "clean": ("111", (12, 14, 12)),
    "order": ("222", (16, 11, 17)),
    "pause": ("30303", (13, 1, 16, 1, 12)),
    "level": ("111", (15, 13, 21)),
    "noise": ("222", (12, 18, 14)),
    "filter": ("333", (19, 15, 20)),
    "early": ("121", (7, 3, 29)),
    "middle": ("313", (18, 5, 22)),
    "late": ("232", (34, 7, 10)),
}


_EXTENDED = {
    "return": ("12321312", (35, 27, 35, 54, 44, 33, 55, 77)),
    "short": ("12131", (85, 6, 101, 4, 164)),
}


def _plans(layouts, prefix):
    plans = {}
    for lang in ("en", "es", "zh", "ja"):
        for kind, (voices, lengths) in layouts.items():
            blocks, start = [], 0
            for i, (voice, length) in enumerate(zip(voices, lengths)):
                divisor = 3 if kind == "level" and i == 1 else 1
                blocks.append(_BRIEF["Block"](voice, start, start + length, divisor))
                start += length
            plans[f"{lang}-{prefix}{kind}"] = tuple(blocks)
    return plans


def cases():
    """The original 36 controls and short changes only."""
    return _plans(_LAYOUTS, "")


def extended_cases():
    """Separate, six-minute three-speaker diagnostics, beyond the Auto recheck limit."""
    return _plans(_EXTENDED, "360-")


_CASES = cases()
_LONG_CASES = extended_cases()
_BRIEF["_CASES"].update(_LONG_CASES)
_BRIEF["_CASES"].update(_CASES)


def _japanese(sets, pin):
    # FLEURS has sentence IDs only. Use three non-overlapping solo regions of
    # the same Sakura conversation for changes, verifying every selected time.
    path = Path(sets) / "ja" / "ja-group-1.json"
    data = path.read_bytes()
    if hashlib.sha256(data).hexdigest() != pin["reference_sha256"]:
        raise ValueError("Japanese reference digest mismatch")
    ref = json.loads(data)
    pcm = _H["_source"](sets, "ja-group-1", pin)
    clips, used = {}, set()
    for voice, start, end in (("1", 27, 33), ("2", 156.5, 161.5), ("3", 67.6, 74.6)):
        parts = [s for s in ref["segments"] if s["start"] < end and s["end"] > start]
        ids = {s["speaker"] for s in parts}
        spans = [(max(start, s["start"]), min(end, s["end"])) for s in parts]
        if (len(ids) != 1 or not ids <= set(ref["speaker_labels"]) or ids & used
                or not math.isclose(_H["_covered"](spans), end - start)):
            raise ValueError("Sakura source must have one distinct, continuously annotated speaker per region")
        used.update(ids)
        clips[voice] = pcm[round(start * RATE) * 2:round(end * RATE) * 2]
    return clips


def _sources(sets, lang, voices):
    pins = json.loads(_H["PINS"].read_text(encoding="utf-8"))["clips"]
    if lang == "ja" and len(voices) > 1:
        return _japanese(sets, pins["ja-group-1"])
    audio, used = {}, set()
    for voice in sorted(voices):
        key = f"{lang}-single-{voice}"
        identity = pins[key]["where"].get("speaker")
        if not identity or identity in used or (len(voices) > 1 and identity.startswith("sentence-")):
            raise ValueError(f"Missing or repeated source speaker: {key}")
        used.add(identity)
        audio[voice] = _H["_source"](sets, key, pins[key])
    return audio


def _effect(pcm, kind):
    samples = array.array("h", pcm)
    if sys.byteorder == "big":
        samples.byteswap()
    if kind == "noise":
        rng = random.Random(119)
        level = math.isqrt(sum(x * x for x in samples) // len(samples)) // 5
        for i, x in enumerate(samples):
            samples[i] = max(-32768, min(32767, x + rng.randint(-level, level)))
    else:
        for i in range(1, len(samples)):
            samples[i] = (3 * samples[i - 1] + samples[i]) // 4
    if sys.byteorder == "big":
        samples.byteswap()
    return samples.tobytes()


def synthesize(sets, name):
    """Return one verified 16 kHz mono PCM16 WAV as bytes."""
    extended = name in _LONG_CASES
    blocks = (_LONG_CASES if extended else _CASES)[name]
    lang, kind = name.split("-", 1)
    audio = _sources(sets, lang, {b.voice for b in blocks} - {"0"})
    buf = io.BytesIO()
    with wave.open(buf, "wb") as wav:
        wav.setparams((1, 2, RATE, 0, "NONE", ""))
        for i, block in enumerate(blocks):
            size = (block.end - block.start) * RATE * 2
            if block.voice == "0":
                wav.writeframesraw(bytes(size))
                continue
            source = audio[block.voice]
            # Change the starting point without reversing speech or switching speakers.
            phase = (0, 2, 1)[i] if kind == "order" else i % 3
            offset = 0 if extended else (len(source) // 2 * phase // 3) * 2
            pcm = (source * (2 + size // len(source)))[offset:offset + size]
            if block.divisor > 1:
                pcm = _BRIEF["_attenuate"](pcm, block.divisor)
            if kind in ("noise", "filter") and i == 1:
                pcm = _effect(pcm, kind)
            wav.writeframesraw(pcm)
    return buf.getvalue()


def _score_cases(plans, reports, hint):
    results = {}
    for name in plans:
        r = reports.get(name) or {}
        eligible = (r.get("status") == "passed" and r.get("exit", 0) == 0
                    and r.get("evaluationStage") == "segmentation" and r.get("speakerCountHint") == hint
                    and bool(r.get("speakerIntervals")))
        row = _BRIEF["score"](name, r["speakerIntervals"] if eligible else None)
        expected = len(set(row["voices"]))
        row.update(eligible=eligible, control=expected == 1, overSplit=eligible and row["found"] > expected,
                   uncovered=eligible and min(row["coverage"]) <= 0.5,
                   tied=eligible and any(a is None and c > 0.5 for a, c in zip(row["assigned"], row["coverage"])))
        results[name] = row
    return results


def evaluate_extended(reports, *, hint=0):
    """Never pool Auto and three-speaker runs or count a forced label as a successful turn."""
    if hint not in (0, 3):
        raise ValueError("Expected Auto (0) or three speakers")
    results = _score_cases(_LONG_CASES, reports, hint)
    return dict(cases=len(results), hint=hint, results=results,
                count_correct=sum(r["eligible"] and r["found"] == 3 for r in results.values()),
                correct=sum(r["allCorrect"] for r in results.values()))


def evaluate(reports):
    """Keep missing reports in the denominator. Split and coverage flags can coexist."""
    results = _score_cases(_CASES, reports, 0)
    controls = [r for r in results.values() if r["control"]]
    short = [r for r in results.values() if not r["control"]]
    return dict(cases=len(results), correct=sum(r["allCorrect"] for r in results.values()), results=results,
                control_cases=len(controls), control_correct=sum(r["allCorrect"] for r in controls),
                control_oversplit=sum(r["overSplit"] for r in controls),
                control_uncovered=sum(r["uncovered"] for r in controls),
                short_cases=len(short), short_correct=sum(r["allCorrect"] for r in short))
