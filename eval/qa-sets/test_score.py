"""Synthetic AD-198 regressions. Run with python3 -IB eval/qa-sets/test_score.py."""
import contextlib
import importlib.util
import io
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import score


def span(speaker, start, end):
    return dict(speaker=speaker, start=start, end=end)


def measure(ref, hyp):
    return score.speaker_metrics(score.active_sets(ref, 1000, reference=True), hyp)


def said(speaker, text, start=0, end=1):
    return dict(span(speaker, start, end), text=text)


class SpeakerTextTests(unittest.TestCase):
    def test_negation_moves_to_wrong_person_with_perfect_text_and_timing(self):
        ref = [said("A", "we agree", 0, 2), said("B", "not today", 2, 4)]
        hyp = [said("1", "we agree not", 0, 2), said("2", "today", 2, 4)]
        self.assertEqual(" ".join(s["text"] for s in ref), " ".join(s["text"] for s in hyp))
        self.assertEqual(measure(ref, hyp)["speaker_time_der"], 0)
        result = score.speaker_text_metrics(ref, hyp, "en")
        self.assertEqual(result["metric"], "cpWER")
        self.assertEqual(result["edits"], 2)
        self.assertEqual(result["error_rate"], 0.5)

    def test_overlap_uses_both_voices_and_ignores_label_names_and_interleaving(self):
        ref = [said("A", "one", 0, 2), said("B", "yes", 1, 2), said("A", "two", 2, 3)]
        hyp = [said("z", "yes", 1, 2), said("a", "ONE TWO!", 0, 3)]
        self.assertEqual(score.speaker_text_metrics(ref, hyp, "en")["edits"], 0)
        self.assertEqual(score.speaker_text_metrics(ref, hyp[1:], "en")["edits"], 1)
        self.assertEqual(score.speaker_text_metrics(ref, [said("x", "one yes two")], "en")["edits"], 2)

    def test_unassigned_tokens_cannot_impersonate_an_identified_speaker(self):
        ref = [said("A", "yes"), said("B", "no")]
        for unknown in ("", None, "__unassigned__"):
            hyp = [said("x", "yes"), said(unknown, "no")]
            result = score.speaker_text_metrics(ref, hyp, "en")
            self.assertEqual(result["unassigned_tokens"], 1)
            self.assertEqual(result["edits"], 2)
        self.assertEqual(score.speaker_text_metrics(ref, [], "en")["error_rate"], 1)

    def test_missing_or_unattributable_reference_and_timing_only_output(self):
        hyp = [said("1", "yes")]
        for ref in (None, [], [said("A", "...")], [span("A", 0, 1)],
                    [said(s, "yes") for s in ("ALL", "UNI", "INV", None, "", "__unassigned__")]):
            self.assertIsNone(score.speaker_text_metrics(ref, hyp, "en"))
        self.assertIsNone(score.speaker_text_metrics(hyp, None, "en"))
        self.assertIsNone(score.speaker_text_metrics(hyp, [span("1", 0, 1)], "en"))

    def test_normalization_and_units(self):
        for lang, actual, expected, metric, count in (
            ("es", "¡SÍ, mañana!", "sí mañana", "cpWER", 2),
            ("en", "DON’T stop.", "dont stop", "cpWER", 2),
            ("ja", "ＡＩ、です。", "ai です", "cpCER", 4),
        ):
            result = score.speaker_text_metrics([said("A", expected)], [said("x", actual)], lang)
            self.assertEqual((result["metric"], result["ref_tokens"], result["edits"]), (metric, count, 0))

    @unittest.skipUnless(importlib.util.find_spec("opencc"), "Chinese text scoring needs the existing OpenCC")
    def test_chinese_uses_the_transcript_converter(self):
        result = score.speaker_text_metrics([said("A", "开会")], [said("x", "開 會！")], "zh")
        self.assertEqual((result["metric"], result["ref_tokens"], result["edits"]), ("cpCER", 2, 0))

    def test_many_output_ids_and_pooled_denominator(self):
        ref = [said(str(i), str(i)) for i in range(5)]
        hyp = [said(str(i + 10), str(i)) for i in range(25)]
        extra = score.speaker_text_metrics(ref, hyp, "en")
        self.assertEqual(extra["edits"], 20)
        correct = score.speaker_text_metrics(ref[:1], hyp[:1], "en")
        item = {}
        score.summarize_media(item, [{"speaker_text": t} for t in (extra, correct, None)])
        self.assertEqual(item["speaker_text"]["clips"], 2)
        self.assertEqual(item["speaker_text"]["error_rate"], round(20 / 6, 4))


class SpeakerTests(unittest.TestCase):
    def test_recall_drop_is_visible_even_when_the_mean_improves(self):
        old = dict(suite="media", model="m", clip="call", status="passed", duration=90,
                   turn_metrics={"speaker_recall": {"B": .996, "A": 0.0}})
        new = dict(old, turn_metrics={"speaker_recall": {"A": .7411, "B": .4344}})
        diff = score.compare_turn_recall([old], [new])
        self.assertEqual(diff["compared"], 1)
        self.assertEqual(diff["drops"], [dict(model="m", clip="call", speaker="B",
                                              before=.996, after=.4344, lost_points=56.16)])

    def test_recall_comparison_does_not_hide_unmatched_failed_or_changed_references(self):
        r = dict(suite="media", model="m", clip="call", status="passed", duration=90,
                 turn_metrics={"speaker_recall": {"B": 1.0}})
        for candidate in [dict(r, status="failed"), dict(r, duration=91), dict(r, turn_metrics={}),
                          dict(r, turn_metrics={"speaker_recall": {"A": .5}})]:
            diff = score.compare_turn_recall([r], [candidate])
            self.assertEqual((diff["compared"], len(diff["unpaired"])), (0, 1))
        other = dict(r, model="another")
        self.assertEqual(len(score.compare_turn_recall([r], [other])["unpaired"]), 2)
        with self.assertRaises(ValueError):
            score.compare_turn_recall([r, r], [r])


    def test_overlap_only_guest_is_invisible_to_legacy_der(self):
        ref = [span("A", 0, 10), span("B", 3, 7)]
        hyp = [span("x", 0, 10)]
        self.assertEqual(score.der(ref, hyp, 10)["der"], 0)
        result = measure(ref, hyp)
        self.assertEqual(result["speaker_time_der"], round(4 / 14, 4))
        self.assertEqual(result["overlap_speaker_seconds"], 8)
        self.assertEqual(result["overlap_miss_rate"], 0.5)
        self.assertEqual(result["speaker_recall"], {"A": 1, "B": 0})
        self.assertEqual(result["macro_recall"], 0.5)
        self.assertEqual(result["missed_speakers"], 1)
        self.assertEqual(result["merge_candidates"], 0)

    def test_overlap_is_order_independent_and_deduplicated(self):
        ref = [span("A", 0, 10), span("B", 3, 7), span("C", 4, 5)]
        hyp = [span("y", 3, 7), span("x", -1, 12), span("z", 4, 5), span("x", 4, 6)]
        result = measure(ref, hyp)
        self.assertEqual(result, measure(ref, reversed(hyp)))
        self.assertEqual(result["speakers"], 3)
        self.assertEqual(result["speaker_time_der"], 0)
        self.assertEqual(result["overlap_miss_rate"], 0)
        self.assertEqual(result["macro_recall"], 1)

    def test_short_reply_merged_and_one_person_split(self):
        merged = measure([span("A", 0, 9.9), span("B", 9.9, 10)], [span("x", 0, 10)])
        self.assertEqual(merged["speaker_time_der"], 0.01)
        self.assertEqual(merged["macro_recall"], 0.5)
        self.assertEqual(merged["merge_candidates"], 1)
        self.assertIsNone(merged["overlap_miss_rate"])
        split = measure([span("A", 0, 10)], [span("x", 0, 6), span("y", 6, 10)])
        self.assertEqual(split["confusion"], 0.4)
        self.assertEqual(split["split_candidates"], 1)
        self.assertEqual(split["merge_candidates"], 0)

    def test_global_assignment_beats_largest_pair_first(self):
        # x:A=4, x:B=3, y:A=3. The optimal pairing gets six seconds right.
        ref = [span("A", 0, 7), span("B", 7, 10)]
        hyp = [span("y", 0, 3), span("x", 3, 10)]
        self.assertEqual(score.der(ref, hyp, 10)["der"], 0.6)
        self.assertEqual(measure(ref, hyp)["speaker_time_der"], 0.4)

    def test_correct_count_can_hide_a_missing_speaker(self):
        ref = [span("A", 0, 8), span("B", 8, 10)]
        hyp = [span("x", 0, 5), span("y", 5, 8)]
        result = measure(ref, hyp)
        self.assertEqual(result["speakers"], 2)
        self.assertEqual(result["speaker_recall"], {"A": 0.625, "B": 0})
        self.assertEqual(result["missed_speakers"], 1)
        self.assertEqual(result["split_candidates"], 1)
        self.assertEqual(result["missed"], 0.2)
        self.assertEqual(result["confusion"], 0.3)

    def test_unknowns_silence_and_extra_voices(self):
        ref = [span("A", 0, 4)] + [span(s, 0, 10) for s in ("ALL", "UNI", "INV")]
        hyp = [span(s, 0, 10) for s in ("", None, "__unassigned__")]
        self.assertEqual(measure(ref, hyp)["missed"], 1)
        self.assertIsNone(measure([], hyp)["speaker_time_der"])
        result = measure(ref, [span("x", 0, 5), span("y", 1, 2)])
        self.assertEqual(result["false_alarm"], 0.5)
        self.assertEqual(result["missed"], 0)
        self.assertEqual(result["confusion"], 0)

    def test_old_new_empty_and_failed_reports(self):
        ref = dict(segments=[span("A", 0, 10), span("B", 2, 5)], duration=10, speakers=2)
        old = dict(status="passed", turns=[span("x", 0, 10)], speakerCount=1)
        new = dict(old, speakerIntervals=[span("x", 0, 10), span("y", 2, 5)],
                   editableSpeakerIDs=["x", "x", "y", "", "__unassigned__"])
        rows = []
        for report in (old, new, dict(new, speakerIntervals=[], editableSpeakerIDs=[]), dict(new, status="failed")):
            row = {"speakers": 2}
            score.score_media(row, ref, report)
            rows.append(row)
        self.assertNotIn("interval_metrics", rows[0])
        self.assertNotIn("editable_speakers", rows[0])
        self.assertEqual(rows[1]["editable_speakers"], 2)
        self.assertEqual(rows[1]["interval_metrics"]["speaker_time_der"], 0)
        self.assertEqual(rows[2]["interval_metrics"]["missed_speakers"], 2)
        self.assertNotIn("turn_metrics", rows[3])
        summary = {}
        score.summarize_media(summary, rows)
        self.assertEqual(summary["der"], 0.25)  # Legacy failed clip penalty.
        self.assertEqual(summary["turn_metrics"]["clips"], 3)
        self.assertEqual(summary["interval_metrics"]["clips"], 2)
        self.assertEqual(summary["interval_metrics"]["overlap_miss_rate"], 0.5)
        self.assertEqual(summary["editable_count_exact"], 1)
        self.assertEqual(summary["editable_clips"], 2)

    def test_cli_without_opencc_or_transcript_and_default_text_scoring(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            refs = root / "sets" / "lang"
            runs = root / "runs" / "media" / "model"
            refs.mkdir(parents=True)
            runs.mkdir(parents=True)
            out = root / "out.json"
            args = ["score.py", "--sets", str(root / "sets"), "--work", tmp, "--out", str(out)]
            for lang, flags in (("zh", ["--speakers-only"]), ("en", [])):
                ref = dict(language=lang, kind="small", speakers=2, duration=10,
                           segments=[said("A", "one", 0, 6), said("B", "two", 6, 10)], text="one two")
                report = dict(suite="media", model="test", clip="sample", status="passed",
                              turns=[said("x", "one", 0, 6), said("y", "", 6, 10)], speakerCount=2, text="one")
                (refs / "sample.json").write_text(json.dumps(ref))
                (runs / "sample.json").write_text(json.dumps(report))
                with patch.object(sys, "argv", args + flags), contextlib.redirect_stdout(io.StringIO()):
                    score.main()
                data = json.loads(out.read_text())
                group = data["summary"][0]
                self.assertEqual(group["speaker_count_exact"], 1)
                self.assertEqual(group["turn_metrics"]["overlap_clips"], 0)
                self.assertIsNone(group["turn_metrics"]["overlap_miss_rate"])
                if flags:
                    compared = root / "compared.json"
                    compare = args + flags + ["--compare-speakers", str(out)]
                    with patch.object(sys, "argv", compare), contextlib.redirect_stderr(io.StringIO()):
                        with self.assertRaises(SystemExit):
                            score.main()
                    compare[compare.index("--out") + 1] = str(compared)
                    with patch.object(sys, "argv", compare), contextlib.redirect_stdout(io.StringIO()):
                        score.main()
                    self.assertEqual(json.loads(compared.read_text())["turn_recall_comparison"],
                                     {"compared": 1, "unpaired": [], "drops": []})
                    self.assertNotIn("speaker_text", group)
                    self.assertNotIn("hyp", data["clips"][0])
                    self.assertNotIn("error_rate", group)
                else:
                    self.assertEqual(group["speaker_text"]["error_rate"], 0.5)
                    self.assertEqual(data["clips"][0]["speaker_text"]["metric"], "cpWER")
                    self.assertEqual(group["error_rate"], 0.5)
                    self.assertEqual(group["metric"], "WER")


if __name__ == "__main__":
    unittest.main()
