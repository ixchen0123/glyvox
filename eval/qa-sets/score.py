#!/usr/bin/env python3
"""Score run_eval.py results against the AD-114 references.

  uv run --with opencc-python-reimplemented python -I eval/qa-sets/score.py \
      --sets "<qa-sets dir>" --work <dir> [--out summary.json]

Text: NFKC, lower case, apostrophes dropped, every punctuation or symbol becomes
a space; Chinese is converted to Simplified on both sides. zh/ja are scored as
CER over characters without whitespace, en/es as WER. Numbers are not
converted, so `25` against `twenty-five` counts as an error. A failed run counts
as a full deletion. Aggregates are pooled (total edits / total reference tokens).

Legacy speakers (media suite): frame-level (10 ms) diarization error against the
reference segments. Reference speech is the union of segments; overlap counts as
correct when the mapped hypothesis speaker is any active reference speaker.
Hypothesis speakers map one-to-one to reference speakers by greatest overlap,
greedily. DER = (missed + false alarm + confusion) / reference speech. No
collar is applied; segment-timed models make DER pessimistic at turn edges.

AD-198 also measures simultaneous speaker time and individual recall for
turns and, when available, raw speaker intervals. Full media scoring also
compares the text attributed to each speaker. See README for denominators.
"""
import argparse, collections, json, pathlib, unicodedata

CJK = {"zh", "ja"}
_cc = None


def tokens(text, lang):
    global _cc
    t = unicodedata.normalize("NFKC", text or "").lower().replace("'", "").replace("’", "")
    if lang == "zh":
        if _cc is None:
            import opencc
            _cc = opencc.OpenCC("t2s")
        t = _cc.convert(t)
    t = "".join(" " if unicodedata.category(c)[0] in "PS" else c for c in t)
    return list("".join(t.split())) if lang in CJK else t.split()


def edits(ref, hyp):
    prev = list(range(len(hyp) + 1))
    for i, r in enumerate(ref, 1):
        cur = [i]
        for j, h in enumerate(hyp, 1):
            cur.append(min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (r != h)))
        prev = cur
    return prev[-1]


def der(ref_segments, turns, duration, step=0.01):
    n = int(duration / step) + 1
    ref = [set() for _ in range(n)]
    hyp = [None] * n
    for s in ref_segments:
        if s["speaker"] in {"ALL", "UNI", "INV"}:
            continue
        for k in range(max(0, int(s["start"] / step)), min(n, int(s["end"] / step))):
            ref[k].add(s["speaker"])
    for t in turns:
        if not t.get("speaker"):
            continue
        for k in range(max(0, int(t["start"] / step)), min(n, int(t["end"] / step))):
            hyp[k] = t["speaker"]
    overlap = collections.Counter((h, r) for k in range(n) if hyp[k] for r in ref[k] for h in [hyp[k]])
    mapping, used = {}, set()
    for (h, r), _ in overlap.most_common():
        if h not in mapping and r not in used:
            mapping[h] = r
            used.add(r)
    speech = sum(1 for k in range(n) if ref[k])
    miss = sum(1 for k in range(n) if ref[k] and not hyp[k])
    fa = sum(1 for k in range(n) if hyp[k] and not ref[k])
    conf = sum(1 for k in range(n) if ref[k] and hyp[k] and mapping.get(hyp[k]) not in ref[k])
    return {"der": round((miss + fa + conf) / max(1, speech), 4), "missed": round(miss / max(1, speech), 4),
            "false_alarm": round(fa / max(1, speech), 4), "confusion": round(conf / max(1, speech), 4)}


def active_sets(segments, frames, *, reference=False):
    active = [set() for _ in range(frames)]
    for segment in segments:
        speaker = segment.get("speaker")
        if not speaker or speaker == "__unassigned__" or (reference and speaker in {"ALL", "UNI", "INV"}):
            continue
        start = max(0, round(segment["start"] * 100))
        end = min(frames, round(segment["end"] * 100))
        for k in range(start, end):
            active[k].add(speaker)
    return active


def best_mapping(refs, hypotheses, shared):
    """Exact maximum weight, one ID per person. AD-114 has at most five reference speakers."""
    # Each state keeps only the best assignment for this subset of reference IDs.
    refs = sorted(refs)
    states = {frozenset(): (0, {})}
    for h in sorted(hypotheses):
        for used, (total, mapping) in list(states.items()):
            for r in refs:
                weight = shared[h, r]
                if r in used or not weight:
                    continue
                key = used | {r}
                if key not in states or total + weight > states[key][0]:
                    states[key] = total + weight, {**mapping, h: r}
    return max(states.values(), key=lambda pair: (pair[0], len(pair[1])))[1]


def collisions(pairs):
    """Count excess IDs sharing a unique strongest counterpart in solo speech."""
    by_id = collections.defaultdict(collections.Counter)
    for (a, b), frames in pairs.items():
        by_id[a][b] += frames
    winners = []
    for counts in by_id.values():
        top = counts.most_common(2)
        if len(top) == 1 or top[0][1] > top[1][1]:
            winners.append(top[0][0])
    return len(winners) - len(set(winners))


def ratio(n, d):
    return round(n / d, 4) if d else None


def speaker_metrics(ref, segments):
    """Score sets of IDs, counting each active person once per frame."""
    hyp = active_sets(segments, len(ref))
    # Collapse repeated frames before matching and scoring.
    spans = collections.Counter((frozenset(r), frozenset(h)) for r, h in zip(ref, hyp))
    totals, shared, solo = collections.Counter(), collections.Counter(), collections.Counter()
    ids = set()
    for (rs, hs), frames in spans.items():
        ids.update(hs)
        for r in rs:
            totals[r] += frames
            for h in hs:
                shared[h, r] += frames
                if len(rs) == len(hs) == 1:
                    solo[r, h] += frames
    mapping = best_mapping(totals, ids, shared)
    correct = {r: shared[h, r] for h, r in mapping.items()}
    missed = extra = confused = overlap_time = overlap_errors = 0
    for (rs, hs), frames in spans.items():
        hits = sum(mapping.get(h) in rs for h in hs)
        missed += frames * max(0, len(rs) - len(hs))
        extra += frames * max(0, len(hs) - len(rs))
        confused += frames * (min(len(rs), len(hs)) - hits)
        if len(rs) >= 2:
            overlap_time += frames * len(rs)
            overlap_errors += frames * (len(rs) - hits)
    speech = sum(totals.values())
    recalls = {r: correct.get(r, 0) / totals[r] for r in sorted(totals)}
    return {
        "speakers": len(ids), "speaker_time_der": ratio(missed + extra + confused, speech),
        "missed": ratio(missed, speech), "false_alarm": ratio(extra, speech),
        "confusion": ratio(confused, speech), "overlap_miss_rate": ratio(overlap_errors, overlap_time),
        "overlap_speaker_seconds": overlap_time / 100,
        "speaker_recall": {r: round(v, 4) for r, v in recalls.items()},
        "macro_recall": ratio(sum(recalls.values()), len(recalls)),
        "missed_speakers": len(totals) - len(correct),
        "merge_candidates": collisions(solo),
        "split_candidates": collisions({(h, r): n for (r, h), n in solo.items()}),
    }


def speaker_text_metrics(ref_segments, turns, lang):
    """Minimum edit rate across anonymous speaker streams, or None without usable annotations."""
    if not ref_segments or turns is None:
        return None
    ref, hyp = collections.defaultdict(list), collections.defaultdict(list)
    unassigned = 0
    for segments, streams, reference in ((ref_segments, ref, True), (turns, hyp, False)):
        for segment in segments:
            speaker = segment.get("speaker")
            unknown = speaker in (None, "", "__unassigned__")
            if reference and (unknown or speaker in {"ALL", "UNI", "INV"}):
                continue
            if segment.get("text") is None:
                return None  # Timing-only report, not a transcript of silence.
            words = tokens(segment["text"], lang)
            if unknown:
                unassigned += len(words)
            elif words:
                streams[str(speaker)].extend(words)
    total = sum(map(len, ref.values()))
    if not total:
        return None

    # Start with every reference deleted and every output inserted. Match IDs
    # only once per clip, maximizing the edits saved by pairing their streams.
    savings = {(h, r): len(rt) + len(ht) - edits(rt, ht)
               for r, rt in ref.items() for h, ht in hyp.items()}
    mapping = best_mapping(ref, hyp, savings)
    errors = total + sum(map(len, hyp.values())) + unassigned - sum(savings[h, r] for h, r in mapping.items())
    return {"metric": "cpCER" if lang in CJK else "cpWER", "ref_tokens": total,
            "edits": errors, "error_rate": ratio(errors, total), "unassigned_tokens": unassigned}


def score_media(row, ref, report):
    row["mediaMs"] = report.get("mediaMs")
    row["hyp_speakers"] = report.get("speakerCount")
    if report.get("status") != "passed" or ref.get("segments") is None:
        return
    if report.get("turns"):
        row.update(der(ref["segments"], report["turns"], ref["duration"]))
    frames = active_sets(ref["segments"], round(ref["duration"] * 100), reference=True)
    for field, name in (("turns", "turn_metrics"), ("speakerIntervals", "interval_metrics")):
        if report.get(field) is not None:
            row[name] = speaker_metrics(frames, report[field])
    if report.get("editableSpeakerIDs") is not None:
        row["editable_speakers"] = len(set(report["editableSpeakerIDs"]) - {None, "", "__unassigned__"})


def summarize_media(item, rows):
    text = [r["speaker_text"] for r in rows if r.get("speaker_text") is not None]
    if text:
        pooled = {key: sum(t[key] for t in text) for key in ("ref_tokens", "edits", "unassigned_tokens")}
        item["speaker_text"] = dict(pooled, metric=text[0]["metric"], clips=len(text),
                                    error_rate=ratio(pooled["edits"], pooled["ref_tokens"]))
    if any("der" in r for r in rows):
        item["der"] = round(sum(r.get("der", 1) for r in rows) / len(rows), 4)
        item["speaker_count_exact"] = sum(r.get("hyp_speakers") == r["speakers"] for r in rows)
    for name in ("turn_metrics", "interval_metrics"):
        available = [r for r in rows if name in r]
        if not available:
            continue
        stats = [r[name] for r in available]
        group = {"clips": len(stats),
                 "speaker_count_exact": sum(r[name]["speakers"] == r["speakers"] for r in available)}
        for metric in ("speaker_time_der", "macro_recall", "overlap_miss_rate"):
            values = [s[metric] for s in stats if s[metric] is not None]
            group[metric] = ratio(sum(values), len(values))
            if metric == "overlap_miss_rate":
                group["overlap_clips"] = len(values)
        for metric in ("missed_speakers", "merge_candidates", "split_candidates"):
            group[metric] = sum(s[metric] for s in stats)
        item[name] = group
    editable = [r for r in rows if "editable_speakers" in r]
    if editable:
        item["editable_clips"] = len(editable)
        item["editable_count_exact"] = sum(r["editable_speakers"] == r["speakers"] for r in editable)


def compare_turn_recall(baseline, current):
    """Compare reference IDs, never the arbitrary speaker labels assigned by the app."""
    def index(rows):
        by_clip = {}
        for row in rows:
            if row["suite"] != "media":
                continue
            key = row["model"], row["clip"]
            if key in by_clip:
                raise ValueError(f"Duplicate media result: {key}")
            by_clip[key] = row
        return by_clip

    old, new = index(baseline), index(current)
    missing, drops = [], []
    compared = 0
    for model, clip in sorted(old.keys() | new.keys()):
        before, after = old.get((model, clip)), new.get((model, clip))
        key = dict(model=model, clip=clip)
        if not before or not after:
            missing.append(dict(key, reason="missing baseline" if not before else "missing current"))
            continue
        a = (before.get("turn_metrics") or {}).get("speaker_recall")
        b = (after.get("turn_metrics") or {}).get("speaker_recall")
        if before.get("status") != "passed" or after.get("status") != "passed" or not a or not b:
            missing.append(dict(key, reason="failed or unscored"))
            continue
        if a.keys() != b.keys() or before["duration"] != after["duration"]:
            missing.append(dict(key, reason="different reference"))
            continue
        compared += 1
        for speaker in sorted(a):
            if b[speaker] < a[speaker]:
                drops.append(dict(key, speaker=speaker, before=a[speaker], after=b[speaker],
                                  lost_points=round(100 * (a[speaker] - b[speaker]), 2)))
    return dict(compared=compared, unpaired=missing,
                drops=sorted(drops, key=lambda r: -r["lost_points"]))


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--sets", required=True, type=pathlib.Path)
    ap.add_argument("--work", required=True, type=pathlib.Path)
    ap.add_argument("--out", type=pathlib.Path)
    ap.add_argument("--speakers-only", action="store_true", help="Skip text scoring and non-media runs (stdlib only).")
    ap.add_argument("--compare-speakers", type=pathlib.Path, help="Prior score JSON from the same reference set")
    a = ap.parse_args()
    if a.compare_speakers and a.out and a.compare_speakers.resolve() == a.out.resolve():
        ap.error("Choose a different output to preserve the baseline")
    refs = {p.stem: json.loads(p.read_text()) for p in a.sets.glob("*/*.json")}
    rows = []
    pattern = "media/*/*.json" if a.speakers_only else "*/*/*.json"
    for path in sorted((a.work / "runs").glob(pattern)):
        r = json.loads(path.read_text())
        if a.speakers_only and r["suite"] != "media":
            continue
        ref = refs[r["clip"]]
        lang = ref["language"]
        ok = r.get("status") == "passed"
        row = {"suite": r["suite"], "model": r["model"], "clip": r["clip"], "language": lang, "kind": ref["kind"],
               "speakers": ref["speakers"], "duration": ref["duration"], "status": r.get("status"),
               "error": r.get("error") or r.get("documentIssue") or "", "wall_s": r.get("wall_s"),
               "peak_footprint": r.get("peak_footprint")}
        if r["suite"] == "media":
            score_media(row, ref, r)
            if a.speakers_only:
                rows.append(row)
                continue
            hyp = r.get("text") if ok else ""
            row["speaker_text"] = speaker_text_metrics(ref.get("segments"), r.get("turns"), lang) if ok else None
        else:
            # A refinement fallback still delivers the raw transcript; score what was delivered.
            delivered = ok or r.get("pipelineStatus") == "passed"
            hyp = (r.get("final") if delivered else "") or ""
            row["asrMs"] = r.get("asrMs")
            row["processingMs"] = (r.get("timings") or {}).get("processingMs")
        rt = tokens(ref["text"], lang)
        row["ref_tokens"] = len(rt)
        if r["suite"] == "refine":
            row["raw_edits"] = edits(rt, tokens(r.get("raw") or "", lang))
            row["refinement"] = r.get("refinementStatus")
            row["refinement_skipped"] = r.get("refinementSkipped")
        row["edits"] = edits(rt, tokens(hyp, lang))
        row["error_rate"] = round(row["edits"] / max(1, len(rt)), 4)
        row["hyp"] = hyp
        rows.append(row)
    groups = collections.defaultdict(list)
    for row in rows:
        groups[(row["suite"], row["language"], row["model"], row["kind"])].append(row)
    summary = []
    for (suite, lang, model, kind), rs in sorted(groups.items()):
        item = {"suite": suite, "language": lang, "model": model, "kind": kind, "clips": len(rs),
                "failed": sum(r["status"] != "passed" for r in rs)}
        if not a.speakers_only:
            item["error_rate"] = round(sum(r["edits"] for r in rs) / max(1, sum(r["ref_tokens"] for r in rs)), 4)
            item["metric"] = "CER" if lang in CJK else "WER"
        if suite == "refine":
            item["raw_error_rate"] = round(sum(r["raw_edits"] for r in rs) / max(1, sum(r["ref_tokens"] for r in rs)), 4)
            item["fallbacks"] = sum(r.get("refinement") == "fallback" for r in rs)
        if suite == "media":
            summarize_media(item, rs)
        if suite != "media":
            rtf = [r["asrMs"] / 1000 / r["duration"] for r in rs if r.get("asrMs")]
            item["rtf"] = round(sum(rtf) / len(rtf), 4) if rtf else None
        else:
            rtf = [r["mediaMs"] / 1000 / r["duration"] for r in rs if r.get("mediaMs")]
            item["rtf"] = round(sum(rtf) / len(rtf), 4) if rtf else None
        summary.append(item)
    for s in summary:
        text_score = "" if a.speakers_only else f"{s['metric']} {s['error_rate']:.3f} "
        extra = ""
        if "raw_error_rate" in s:
            extra += f" raw {s['raw_error_rate']:.3f} fallbacks {s['fallbacks']}"
        if "der" in s:
            extra += f" DER {s['der']:.3f} speakers exact {s['speaker_count_exact']}/{s['clips']}"
        for name in ("turn_metrics", "interval_metrics"):
            if name in s:
                m = s[name]
                overlap = m["overlap_miss_rate"] if m["overlap_clips"] else "n/a"
                extra += (f" {name} {m['speaker_count_exact']}/{m['clips']} speaker-time DER {m['speaker_time_der']}"
                          f" recall {m['macro_recall']} missed speakers {m['missed_speakers']}"
                          f" overlap miss {overlap} (n={m['overlap_clips']})")
        if "editable_clips" in s:
            extra += f" editable {s['editable_count_exact']}/{s['editable_clips']}"
        if "speaker_text" in s:
            st = s["speaker_text"]
            extra += f" {st['metric']} {st['error_rate']:.3f} (n={st['clips']}/{s['clips']})"
        print(f"{s['suite']:9} {s['language']} {s['model']:30} {s['kind']:6} n={s['clips']} fail={s['failed']} "
              f"{text_score}RTF {s['rtf']}{extra}")
    result = {"summary": summary, "clips": rows}
    if a.compare_speakers:
        prior = json.loads(a.compare_speakers.read_text())["clips"]
        changes = compare_turn_recall(prior, rows)
        result["turn_recall_comparison"] = changes
        print(f"Turn recall: {changes['compared']} paired, {len(changes['unpaired'])} unpaired, "
              f"{len(changes['drops'])} speaker declines")
        for row in changes["drops"]:
            print(f"{row['model']} {row['clip']} {row['speaker']} -{row['lost_points']:.2f} pp")
    if a.out:
        a.out.write_text(json.dumps(result, ensure_ascii=False, indent=1) + "\n")


if __name__ == "__main__":
    main()
