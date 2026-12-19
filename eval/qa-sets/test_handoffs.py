"""Synthetic handoff checks. No corpus, model, audio device or app required."""
import hashlib
import io
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch
import wave

sys.path.insert(0, str(Path(__file__).resolve().parent))
import handoffs as H


def span(speaker, start, end):
    return dict(speaker=speaker, start=start, end=end)


def report(intervals):
    return dict(status="passed", speakerCountHint=0, evaluationStage="segmentation", speakerIntervals=intervals)


class HandoffTests(unittest.TestCase):
    def test_fixed_splits_and_perfect_anonymous_labels(self):
        self.assertFalse(H.cases().keys() & H.cases("holdout").keys())
        self.assertEqual(H.cases()["en25-121"], (("1", 0, 12), ("2", 12, 25), ("1", 25, 36)))
        self.assertEqual(H.cases()["zh46-21"], (("2", 0, 46), ("1", 46, 57)))
        for split in H.LAYOUTS:
            plans = H.cases(split)
            self.assertEqual(len(plans), 24)
            self.assertEqual({name[:2] for name in plans}, {"en", "es", "zh"})
            reports = {k: report([span("anonymous-" + v, a, b) for v, a, b in plan]) for k, plan in plans.items()}
            summary = H.evaluate(reports, split)
            self.assertEqual((summary["correct"], summary["return_cases"], summary["returns_correct"]), (24, 6, 6))
        with self.assertRaises(ValueError):
            H.synthesize(".", "ja25-121")

    def test_two_switches_still_fail_when_first_speaker_returns_with_new_id(self):
        result = H.score("es25-121", [span("a", 0, 12), span("b", 12, 25), span("c", 25, 36)])
        self.assertEqual(result["changes"], [True, True])
        self.assertEqual(result["turnCorrect"], [True, True, False])
        self.assertFalse(result["returnCorrect"])
        self.assertFalse(result["allCorrect"])

    def test_correct_count_and_last_switch_can_hide_a_wrong_first_switch(self):
        result = H.score("zh25-121", [span("x", 0, 25), span("y", 25, 36)])
        self.assertEqual(result["found"], 2)
        self.assertTrue(result["changed"])
        self.assertEqual(result["changes"], [False, True])
        self.assertFalse(result["returnCorrect"])

    def test_missing_unknown_tied_and_extra_ids(self):
        a, b = span("a", 0, 25), span("b", 25, 36)
        for bad in (None, [], [a], [a, b, span("c", 25, 36)], [a, b, span("c", 3, 4)],
                    [a, b, span("__unassigned__", 3, 4)], [a, span("", 25, 36)], [a, span(None, 25, 36)]):
            self.assertFalse(H.score("en25-12", bad)["allCorrect"])
        for end in (float("nan"), float("inf"), 0, -1):
            with self.assertRaises(ValueError):
                H.score("en25-12", [span("a", 0, end)])

    def test_union_of_clipped_spans_avoids_duplicate_votes(self):
        spans = [span("a", -1, 13), span("b", 13, 25), span("b", 13, 40), span("c", 36, 38)]
        result = H.score("en25-12", reversed(spans))
        self.assertEqual(result["assigned"], ["a", "b"])
        self.assertEqual(result["coverage"], [13 / 25, 1])
        self.assertTrue(result["allCorrect"])
        self.assertIsNone(result["returnCorrect"])

    def test_missing_failed_or_assisted_reports_never_pass(self):
        valid = report([span("x", 0, 25), span("y", 25, 36)])
        for change in ({"speakerCountHint": 2}, {"speakerCountHint": None}, {"evaluationStage": "transcript"},
                       {"status": "failed"}, {"exit": 1}, {"speakerIntervals": []}):
            summary = H.evaluate({"en25-12": dict(valid, **change)})
            self.assertEqual((summary["correct"], summary["cases"]), (0, 24))
            self.assertEqual((summary["returns_correct"], summary["return_cases"]), (0, 6))
            self.assertFalse(summary["results"]["en25-12"]["eligible"])

    def test_digest_verified_repeat_crop_and_restart(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "en").mkdir()
            pins = {}
            for voice in ("1", "2"):
                key = "en-single-" + voice
                source = root / "en" / (key + ".wav")
                with wave.open(str(source), "wb") as audio:
                    audio.setparams((1, 2, 16000, 0, "NONE", ""))
                    audio.writeframes((voice.encode() + b"\0") * 6 + b"X\0")
                pins[key] = {"where": {"speaker": voice}, "audio_sha256": hashlib.sha256(source.read_bytes()).hexdigest()}
            manifest = root / "digests.json"
            manifest.write_text(json.dumps({"clips": pins}))
            with patch.object(H, "PINS", manifest):
                data = H.synthesize(root, "en25-121")
                with wave.open(io.BytesIO(data), "rb") as audio:
                    self.assertEqual((audio.getnchannels(), audio.getsampwidth(), audio.getframerate()), (1, 2, 16000))
                    self.assertEqual(audio.getnframes(), 36 * 16000)
                    for start, voice in [(0, b"1"), (12, b"2"), (25, b"1")]:
                        audio.setpos(start * 16000)
                        self.assertEqual(audio.readframes(7), (voice + b"\0") * 6 + b"X\0")
                pins["en-single-2"]["where"]["speaker"] = "1"
                manifest.write_text(json.dumps({"clips": pins}))
                with self.assertRaisesRegex(ValueError, "source speaker"):
                    H.synthesize(root, "en25-12")
                source.write_bytes(b"corrupted")
                with self.assertRaisesRegex(ValueError, "digest mismatch"):
                    H.synthesize(root, "en25-21")


if __name__ == "__main__":
    unittest.main()
