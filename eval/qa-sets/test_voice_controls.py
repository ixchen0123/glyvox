"""Synthetic regression checks. No WAV files, app or playback."""
import hashlib
import io
import json
from pathlib import Path
import struct
import sys
import unittest
from unittest.mock import patch
import wave

sys.path.insert(0, str(Path(__file__).resolve().parent))
import brief_voices
import voice_controls as V


def span(label, start, end):
    return dict(speaker=label, start=start, end=end)


def report(*intervals):
    return dict(status="passed", evaluationStage="segmentation", speakerCountHint=0,
                speakerIntervals=list(intervals))


class VoiceControlsTests(unittest.TestCase):
    def test_extended_keeps_hint_count_and_identity_separate(self):
        reports = {}
        for name, blocks in V.extended_cases().items():
            self.assertEqual(blocks[-1].end, 360)
            self.assertEqual({b.voice for b in blocks}, set("123"))
            reports[name] = report(*(span(b.voice, b.start, b.end) for b in blocks))
        self.assertEqual(V.evaluate_extended(reports)["correct"], 8)
        self.assertEqual(V.evaluate_extended(reports, hint=3)["count_correct"], 0)
        self.assertEqual(V.evaluate(reports)["correct"], 0)
        swapped = reports["zh-360-short"]
        swapped["speakerIntervals"][-1]["speaker"] = "2"
        swapped["speakerCountHint"] = 3
        result = V.evaluate_extended({"zh-360-short": swapped}, hint=3)
        self.assertEqual((result["cases"], result["count_correct"], result["correct"]), (8, 1, 0))
        with self.assertRaises(ValueError):
            V.evaluate_extended({}, hint=2)

    def test_balance_and_perfect_reports(self):
        plans = V.cases()
        reports = {}
        for lang in ("en", "es", "zh", "ja"):
            controls, short = [], []
            for name, blocks in plans.items():
                if not name.startswith(lang + "-"):
                    continue
                self.assertTrue(35 <= blocks[-1].end <= 58)
                voices = [b for b in blocks if b.voice != "0"]
                reports[name] = report(*(span("id" + b.voice, b.start, b.end) for b in voices))
                if len({b.voice for b in voices}) == 1:
                    controls.append(voices[0].voice)
                else:
                    short.append(min(b.end - b.start for b in voices))
            self.assertEqual(sorted(controls), list("112233"))
            self.assertEqual(sorted(short), [3, 5, 7])
        result = V.evaluate(reports)
        self.assertEqual((result["control_correct"], result["short_correct"]), (24, 12))
        self.assertEqual((result["control_oversplit"], result["control_uncovered"]), (0, 0))
        self.assertTrue(plans.keys().isdisjoint(brief_voices._CASES))

    def test_split_coverage_tie_and_unknown_are_distinct(self):
        result = V.evaluate({
            "en-clean": report(span("a", 0, 12), span("b", 12, 38)),
            "zh-level": report(span("a", 0, 21.5), span("a", 28, 49)),
            "es-clean": report(span("a", 0, 38), span("b", 0, 12)),
            "ja-pause": report(span("a", 0, 43), span("__unassigned__", 13, 14)),
            "en-middle": report(span("a", 0, 45)),
        })
        rows = result["results"]
        self.assertEqual(result["correct"], 0)
        self.assertTrue(rows["en-clean"]["overSplit"])
        self.assertFalse(rows["en-clean"]["uncovered"])
        self.assertFalse(rows["zh-level"]["overSplit"])
        self.assertTrue(rows["zh-level"]["uncovered"])
        self.assertTrue(rows["es-clean"]["tied"])
        self.assertTrue(rows["ja-pause"]["unknown"])
        self.assertFalse(rows["en-middle"]["control"])
        self.assertFalse(rows["ja-clean"]["eligible"])
        self.assertEqual((result["control_oversplit"], result["control_uncovered"]), (2, 1))

    def test_automatic_only_and_exact_majority(self):
        a = report(span("A", 0, 7), span("B", 7, 8.5), span("A", 10, 39))
        b = report(span("A", 0, 7), span("B", 7, 8.5 + 1 / 16000), span("A", 10, 39))
        result = V.evaluate({"en-early": a, "zh-early": b, "es-early": dict(b, speakerCountHint=2),
                             "ja-early": dict(b, evaluationStage="transcript")})
        self.assertEqual((result["cases"], result["short_correct"]), (36, 1))
        self.assertTrue(result["results"]["zh-early"]["allCorrect"])

    def test_in_memory_effects_and_silence(self):
        def render(name):
            sources = {v: struct.pack("<hh", 3000, -3000) for v in "123"}
            with patch.object(V, "_sources", return_value=sources):
                with wave.open(io.BytesIO(V.synthesize(".", name)), "rb") as src:
                    self.assertEqual(src.getparams()[:3], (1, 2, 16000))
                    src.setpos(V.cases()[name][1].start * 16000)
                    return src.readframes(100)
        self.assertEqual(render("zh-pause"), bytes(200))
        self.assertEqual(render("ja-level"), struct.pack("<hh", 1000, -1000) * 50)
        self.assertEqual(render("es-noise"), render("es-noise"))
        self.assertNotEqual(render("es-noise"), render("es-clean"))
        self.assertNotEqual(render("en-filter"), render("en-clean"))

    def test_japanese_annotations_must_be_pinned_exclusive_and_distinct(self):
        def load(parts, valid=True):
            data = json.dumps(dict(speaker_labels=["a", "b", "c"], segments=parts)).encode()
            digest = hashlib.sha256(data).hexdigest() if valid else "corrupt"
            with patch.object(Path, "read_bytes", return_value=data), \
                    patch.dict(V._H, {"_source": lambda *args: bytes(162 * 32000)}):
                return V._japanese(".", {"reference_sha256": digest})
        parts = [span("a", 27, 33), span("b", 156.5, 161.5), span("c", 67.6, 74.6)]
        self.assertEqual([len(b) for b in load(parts).values()], [6 * 32000, 5 * 32000, 7 * 32000])
        for bad in (parts + [span("b", 28, 29)], parts[:-1], parts[:-1] + [span("a", 67.6, 74.6)]):
            with self.assertRaises(ValueError):
                load(bad)
        with self.assertRaisesRegex(ValueError, "digest"):
            load(parts, valid=False)


if __name__ == "__main__":
    unittest.main()
