"""Synthetic checks for AD-119. No audio files are created or opened."""
import hashlib
import io
import json
from pathlib import Path
import runpy
import struct
import unittest
from unittest.mock import patch
import wave

B = runpy.run_path(str(Path(__file__).with_name("brief_voices.py")))


def span(label, start, end):
    return {"speaker": label, "start": start, "end": end}


def report(blocks):
    intervals = [span("id-" + b.voice, b.start, b.end) for b in blocks if b.voice != "0"]
    return dict(status="passed", evaluationStage="segmentation", speakerCountHint=0, speakerIntervals=intervals)


def fixture(value):
    data = io.BytesIO()
    with wave.open(data, "wb") as dst:
        dst.setparams((1, 2, 16000, 0, "NONE", ""))
        dst.writeframes(struct.pack("<hhh", value, -11, 12))
    return data.getvalue()


def render(name, identities=("a", "b", "c"), corrupt=False):
    blobs = {f"en-single-{i}": fixture(i * 11) for i in range(1, 4)}
    pins = {key: dict(where=dict(speaker=identity), audio_sha256=hashlib.sha256(data).hexdigest())
            for (key, data), identity in zip(blobs.items(), identities)}
    if corrupt:
        blobs["en-single-1"] = b"invalid"
    with patch.object(Path, "read_bytes", lambda path: blobs[path.stem]), \
            patch.object(Path, "read_text", return_value=json.dumps({"clips": pins})):
        return B["synthesize"](".", name)


class BriefVoicesTests(unittest.TestCase):
    def test_fixed_splits_and_anonymous_ids(self):
        original = B["cases"]("original")
        self.assertFalse(original.keys() & B["cases"]("holdout").keys())
        self.assertEqual(original["enbrief"][1], ("3", 13, 15, 1))
        self.assertEqual(original["esshortlate"][-1].end, 43)
        for split in ("original", "holdout"):
            plans = B["cases"](split)
            self.assertEqual({name[:2] for name in plans}, {"en", "es", "zh"})
            for blocks in plans.values():
                if len({b.voice for b in blocks} - {"0"}) > 1:
                    self.assertTrue(any(2 <= b.end - b.start <= 6 for b in blocks))
            summary = B["evaluate"]({name: report(blocks) for name, blocks in plans.items()}, split)
            self.assertEqual((summary["cases"], summary["correct"]), (24, 24))
            self.assertEqual((summary["short_correct"], summary["control_correct"]), (18, 6))
            self.assertTrue(all(row["metrics"]["speaker_time_der"] == 0 for row in summary["results"].values()))

    def test_restart_and_exact_duration(self):
        with wave.open(io.BytesIO(render("enreply")), "rb") as wav:
            self.assertEqual(wav.getparams()[:4], (1, 2, 16000, 45 * 16000))
            for start, value in ((0, 11), (19, 22), (23, 11)):
                wav.setpos(start * 16000)
                self.assertEqual(wav.readframes(3), struct.pack("<hhh", value, -11, 12))

    def test_silence_and_quiet_use_the_same_identity(self):
        with wave.open(io.BytesIO(render("enpause")), "rb") as wav:
            wav.setpos(19 * 16000)
            self.assertEqual(wav.readframes(4 * 16000), bytes(4 * 32000))
        for name, start, value in (("enquiet", 19, 2), ("enholdout-quiet", 22, 6)):
            with wave.open(io.BytesIO(render(name)), "rb") as wav:
                wav.setpos(start * 16000)
                self.assertEqual(wav.readframes(3), struct.pack("<hhh", value, -3, 2))

    def test_pins_and_identity_fail_closed(self):
        with self.assertRaisesRegex(ValueError, "digest mismatch"):
            render("enreply", corrupt=True)
        for ids in (("x", "x", "y"), ("sentence-1", "x", "y"), ("", "x", "y")):
            with self.assertRaisesRegex(ValueError, "source speaker"):
                render("enreply", ids)

    def test_strict_majority_tie_and_duplicate_spans(self):
        outer = [span("x", 0, 13), span("x", 15, 45)]
        for middle in ([], [span("y", 13, 14)], [span("y", 13, 14)] * 2,
                       [span("y", 13, 14.5), span("x", 13.5, 15)]):
            row = B["score"]("enbrief", outer + middle)
            self.assertIsNone(row["assigned"][1])
            self.assertFalse(row["allCorrect"])
        row = B["score"]("enbrief", outer + [span("y", 13, 14 + 1 / 16000)])
        self.assertTrue(row["allCorrect"])

    def test_extra_unknown_or_wrong_return_never_passes(self):
        base = [span("x", 0, 19), span("x", 23, 45)]
        for label in ("z", "", None, "__unassigned__"):
            self.assertFalse(B["score"]("enpause", base + [span(label, 20, 21)])["allCorrect"])
        for last in ("y", "z"):
            spans = [span("x", 0, 19), span("y", 19, 23), span(last, 23, 45)]
            self.assertFalse(B["score"]("enreply", spans)["allCorrect"])
        self.assertTrue(B["score"]("enquiet", base)["allCorrect"])  # 6 of 10 quiet seconds.
        self.assertFalse(B["score"]("enquiet", [base[0], span("x", 24, 45)])["allCorrect"])
        with self.assertRaises(ValueError):
            B["score"]("enreply", [span("x", 0, float("nan"))])

    def test_missing_failed_assisted_and_wrong_stage(self):
        good = report(B["cases"]()["enreply"])
        for change in ({"speakerIntervals": []}, {"status": "failed"}, {"exit": 1},
                       {"speakerCountHint": 2}, {"evaluationStage": "transcript"}):
            summary = B["evaluate"]({"enreply": dict(good, **change)})
            self.assertEqual((summary["correct"], summary["cases"]), (0, 24))
            self.assertFalse(summary["results"]["enreply"]["eligible"])
            self.assertIsNone(summary["results"]["enlate"]["metrics"])


if __name__ == "__main__":
    unittest.main()
