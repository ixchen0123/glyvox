#!/usr/bin/env python3
"""AD-311: words lost at the seams of real long speech, by how the recording is cut.

Usage: real.py jobs <work> <window seconds> <jobs.jsonl> [--rules a,b] [--long 40,60,90] [--group choose|check] [--step 6]
       real.py seams <work> <window seconds> <out.jsonl>...
       real.py pauses <work> <window seconds> [--rules a,b]
       real.py score <work> <window seconds> <out.jsonl>... [--group choose|check] [--write <file>]

`spans` decodes 24 seconds whole and cut in two, so what the cut costs can be told from what the model
gets wrong anyway: a word counts as lost only when the uncut decode had it right. `whole` runs the
full recordings through each way of cutting them, starting 0, 4, 8 and 12 seconds in, so a recording
has several seams. With --long, windows of those lengths against <window seconds>, all cut as now. decode.swift does the decoding. Recordings a model gets mostly wrong without any cut
(telephone Japanese, or a language it does not have) are left out for that model: a word that changes
there says nothing about the seam. Needs numpy.
"""
import argparse
import collections
import difflib
import functools
import itertools
import json
import pathlib
import re
import unicodedata
import wave

import numpy as np

RATE, FRAME = 16_000, 320
TAIL = 3
OFFSETS = (0, 4, 8, 12)
FILLERS = set("呃嗯啊唉哦噢") | {"um", "uh", "eh", "mm", "hmm"}
# Name: seconds searched before the end of the window, frames on each side that count.
RULES = {"now": (6, 5), "wide9": (9, 5), "wide12": (12, 5), "long6": (6, 15), "long9": (9, 15), "long12": (12, 15), "need12": (6, 5), "overlap": (6, 5),
         "fixed": (0, 0)}  # At the end of the window, whatever is said there: timed transcripts before AD-392.
STEP = 3  # seconds between the places where `spans` cuts; 6 for models that take minutes
OVERLAP = 2  # seconds each side of the seam that both pieces hear, for `overlap`


@functools.cache
def load(path):
    with wave.open(str(path)) as file:
        audio = np.frombuffer(file.readframes(file.getnframes()), np.int16) / 32768
    return audio


def energies(audio):
    count = len(audio) // FRAME
    return (audio[:count * FRAME].reshape(count, FRAME) ** 2).sum(1)


def quietest(energy, reach):
    """Index of the frame with the quietest surroundings, like AudioChunker.quietestPoint."""
    reach = min(reach, (len(energy) - 1) // 2)
    weights = reach + 1 - np.abs(np.arange(-reach, reach + 1))
    return int(np.argmin(np.convolve(energy, weights, "valid"))) + reach


def pause(energy, at, threshold):
    """Seconds of quiet around a frame."""
    low = high = at
    while low > 0 and energy[low - 1] < threshold:
        low -= 1
    while high + 1 < len(energy) and energy[high + 1] < threshold:
        high += 1
    return (high - low + 1) * FRAME / RATE if energy[at] < threshold else 0


def cut(audio, start, end, rule):
    """Where `rule` cuts a window that may not go past `end`."""
    if rule == "fixed":
        return end
    seconds, reach = RULES[rule]

    def find(seconds, reach):
        begin = max(start + FRAME, end - seconds * RATE)
        energy = energies(audio[begin:end])
        index = quietest(energy, reach)
        return begin + index * FRAME + FRAME // 2, energy, index

    position, energy, index = find(seconds, reach)
    if rule == "need12":
        window = 10 * np.log10(energies(audio[start:end]) / FRAME + 1e-9)
        floor, speech = np.percentile(window, 5), np.percentile(window, 90)
        if pause(10 * np.log10(energy / FRAME + 1e-9), index, floor + 0.25 * (speech - floor)) < 0.3:
            position = find(12, 5)[0]
    return position


def split(audio, seconds, rule):
    limit, start, bounds = int(seconds * RATE), 0, [0]
    while (left := len(audio) - start) > limit:
        if rule == "fixed":  # A remainder under a second was shared with the window before it.
            start += left // 2 if left - limit < RATE else limit
        else:
            start = cut(audio, start, start + min(limit, len(audio) - start - TAIL * RATE), rule)
        bounds.append(start)
    return bounds + [len(audio)]


def spans(item, audio):
    end = 16 * RATE
    while end + 8 * RATE <= len(audio):
        yield end - 16 * RATE, end, end + 8 * RATE
        end += STEP * RATE


def overlapping(bounds):
    extra = OVERLAP * RATE
    return [(max(bounds[0], a - extra), min(bounds[-1], b + extra)) for a, b in zip(bounds, bounds[1:])]


def aligned(pieces, texts):
    """Joins pieces that heard the same seconds in the middle of the longest run both wrote there, and
    counts the seams where they share no run of two words, which leaves the seconds in twice."""
    joined, failed = list(texts[0]), 0
    for (before, after), (heard, new) in zip(zip(pieces, pieces[1:]), zip(texts, texts[1:])):
        shared = before[1] - after[0]
        # Twice the words that fit the shared seconds at the piece's own rate.
        left = min(len(joined), 4 + 2 * len(heard) * shared // (before[1] - before[0]))
        right = min(len(new), 4 + 2 * len(new) * shared // (after[1] - after[0]))
        tail, head = joined[len(joined) - left:], new[:right]
        run = difflib.SequenceMatcher(None, tail, head, autojunk=False).find_longest_match()
        if run.size < 2:
            failed += 1
            joined += new
        else:
            joined = joined[:len(joined) - left + run.a + run.size // 2] + new[run.b + run.size // 2:]
    return joined, failed


def plan(work, seconds, rules, long, group=None):
    """Every decode each result is made of: (experiment, recording, place, way) → pieces."""
    pieces = {}
    for item in json.loads((work / "items.json").read_text(encoding="utf-8")):
        if group and item["group"] != group:
            continue
        audio = load(work / f"audio/{item['id']}.wav")
        if not long:
            for begin, end, stop in spans(item, audio):
                pieces["spans", item["id"], begin, "uncut"] = [(begin, stop)]
                for rule in rules:
                    at = begin + cut(audio[begin:stop], 0, end - begin, rule)
                    pieces["spans", item["id"], begin, rule] = overlapping([begin, at, stop]) if rule == "overlap" else [(begin, at), (at, stop)]
        for offset in OFFSETS:
            begin = offset * RATE
            if len(audio) - begin <= seconds * RATE:
                continue
            for way in (["now"] + [f"window{limit}" for limit in long] if long else rules):
                limit = int(way[6:]) if way.startswith("window") else seconds - 2 * OVERLAP if way == "overlap" else seconds
                bounds = [begin + at for at in split(audio[begin:], limit, "now" if long else way)]
                pieces["whole", item["id"], begin, way] = overlapping(bounds) if way == "overlap" else list(zip(bounds, bounds[1:]))
    return pieces


def units(text):
    text = "".join(c for c in unicodedata.normalize("NFKD", text.lower()) if c in "\u3099\u309a" or not unicodedata.combining(c))
    text = unicodedata.normalize("NFC", text)
    return [unit for unit in re.findall(r"[㐀-鿿ぁ-ヿ々]|[a-z0-9]+(?:'[a-z]+)?", text) if unit not in FILLERS]


def match(reference, heard, part=False):
    """Indices of `reference` heard right, the counts of wrong, missing and extra words, and with `part` the
    stretch of the reference that `heard` covers best instead of all of it."""
    rows, columns = len(reference), len(heard)
    cost = np.zeros((rows + 1, columns + 1), int)
    cost[0] = np.arange(columns + 1)
    for i in range(1, rows + 1):
        previous, current = cost[i - 1].tolist(), [0 if part else i]
        for j in range(1, columns + 1):
            current.append(min(previous[j - 1] + (reference[i - 1] != heard[j - 1]), previous[j] + 1, current[-1] + 1))
        cost[i] = current
    end = i = int(np.argmin(cost[:, columns])) if part else rows
    j = columns
    right, wrong, missing, extra = set(), 0, 0, 0
    while j or (i and not part):
        if i and j and cost[i][j] == cost[i - 1][j - 1] + (reference[i - 1] != heard[j - 1]):
            if reference[i - 1] == heard[j - 1]:
                right.add(i - 1)
            else:
                wrong += 1
            i, j = i - 1, j - 1
        elif i and cost[i][j] == cost[i - 1][j] + 1:
            missing, i = missing + 1, i - 1
        else:
            extra, j = extra + 1, j - 1
    return right, wrong, missing, extra, (i, end)


def key(id, piece):
    return f"{id}:{piece[0]}-{piece[1]}"


def score(work, seconds, path, group, long, rules):
    """(experiment, recording, place) → way → counts, for places where every way finished."""
    rows = {row["key"]: row for row in map(json.loads, path.read_text(encoding="utf-8").splitlines())}
    items = {item["id"]: item for item in json.loads((work / "items.json").read_text(encoding="utf-8"))}
    texts, places = {}, collections.defaultdict(dict)
    for place, pieces in plan(work, seconds, rules, long).items():
        found = [rows.get(key(place[1], piece)) for piece in pieces]
        if (group and items[place[1]]["group"] != group) or not all(found):
            continue
        heard, unaligned = [unit for row in found for unit in units(row["text"])], 0
        if place[3] == "overlap":
            heard, unaligned = aligned(pieces, [units(row["text"]) for row in found])
        texts[place] = heard
        places[place[:3]][place[3]] = {"heard": len(heard), "ms": sum(row["ms"] for row in found), "seams": len(pieces) - 1}
        if place[3] == "overlap":
            places[place[:3]][place[3]]["unaligned"] = unaligned
    # Every way is held to the same words: all that any of them covers, and to the end of a whole recording.
    # Otherwise words dropped at an edge would look like a shorter recording.
    for place in list(places):
        reference = units(items[place[1]]["reference"])
        if not reference and place[0] == "whole":
            del places[place]
            continue
        if reference:
            covered = [match(reference, texts[(*place, way)], part=True)[4] for way in places[place]]
            first = 0 if place[0] == "whole" and place[2] == 0 else min(low for low, _ in covered)
            reference = reference[first:None if place[0] == "whole" else max(high for _, high in covered)]
        else:
            reference = texts[(*place, "uncut")]
        for way, result in places[place].items():
            right, wrong, missing, extra, _ = match(reference, texts[(*place, way)])
            result |= {"right": right, "wrong": wrong, "missing": missing, "extra": extra, "edits": wrong + missing + extra, "reference": reference}
    ways = {kind: max((set(found) for place, found in places.items() if place[0] == kind), key=len) for kind in {place[0] for place in places}}
    errors = collections.defaultdict(list)
    for place, found in places.items():
        first = found.get("uncut") or found["now"] if "now" in found else next(iter(found.values()))
        errors[place[1]].append(first["edits"] / len(first["reference"]) if first["reference"] else 1)
    understood = {id for id, values in errors.items() if np.mean(values) < 0.5}
    return {place: found for place, found in places.items() if set(found) == ways[place[0]] and place[1] in understood}, items


def summary(places, kind, names):
    """Totals of every way, and against `now`: places better and worse, and a 95% interval of the difference
    in edits per seam that resamples recordings, since places in one recording share their sound."""
    chosen = {place: found for place, found in places.items() if place[0] == kind and place[1] in names}
    report = {}
    for way in sorted({way for found in chosen.values() for way in found}):
        total = collections.Counter()
        by_recording = collections.defaultdict(lambda: [0, 0])
        better = worse = 0
        for (_, id, _), found in chosen.items():
            result, uncut, now = found[way], found.get("uncut"), found.get("now")
            total.update({name: value for name, value in result.items() if name not in ("right", "reference")} | {"words": len(result["reference"])} | {"places": 1, "right": len(result["right"])})
            if uncut:
                total.update({"lost": len(uncut["right"] - result["right"]), "gained": len(result["right"] - uncut["right"]),
                              "added": result["edits"] - uncut["edits"], "added_extra": result["extra"] - uncut["extra"]})
            if now:
                difference = result["edits"] - now["edits"]
                better, worse = better + (difference < 0), worse + (difference > 0)
                by_recording[id][0] += difference
                by_recording[id][1] += now["seams"]
        report[way] = dict(total)
        if by_recording and way not in ("now", "uncut"):
            values = np.array(list(by_recording.values()), float)
            picks = np.random.default_rng(7).integers(0, len(values), (4000, len(values)))
            sums = values[picks].sum(1)
            low, high = np.percentile(sums[:, 0] / sums[:, 1], [2.5, 97.5])
            report[way] |= {"better": better, "worse": worse, "per_seam": round(float(values[:, 0].sum() / values[:, 1].sum()), 2), "interval": [round(float(low), 2), round(float(high), 2)]}
    return report


def pauses(work, seconds, rules):
    """Where each way of cutting whole recordings falls, without any model: cuts by the length of the pause there."""
    report = {rule: collections.Counter() for rule in rules}
    for item in json.loads((work / "items.json").read_text(encoding="utf-8")):
        audio = load(work / f"audio/{item['id']}.wav")
        level = 10 * np.log10(energies(audio) / FRAME + 1e-9)
        floor, speech = np.percentile(level, 5), np.percentile(level, 90)
        for offset, rule in itertools.product(OFFSETS, rules):
            for at in split(audio[offset * RATE:], seconds, rule)[1:-1]:
                length = pause(level, min(len(level) - 1, offset * RATE // FRAME + at // FRAME), floor + 0.25 * (speech - floor))
                report[rule].update({"cuts": 1, "none": not length, "under 0.2 s": 0 < length < 0.2, "0.2 to 0.5 s": 0.2 <= length < 0.5, "0.5 s or more": length >= 0.5})
    return {rule: dict(values) for rule, values in report.items()}


def seams(work, seconds, path, long, rules):
    """What the cut made now costs by where it falls: the pause there, and how far from it words change."""
    places, items = score(work, seconds, path, None, long, rules)
    rows = {row["key"]: row for row in map(json.loads, path.read_text(encoding="utf-8").splitlines())}
    report = collections.defaultdict(collections.Counter)
    for place, pieces in plan(work, seconds, rules, long).items():
        found = places.get(place[:3])
        if place[0] != "spans" or place[3] != "now" or not found:
            continue
        audio = load(work / f"audio/{place[1]}.wav")
        begin, at, stop = pieces[0][0], pieces[0][1], pieces[1][1]
        level = 10 * np.log10(energies(audio[begin:stop]) / FRAME + 1e-9)
        floor, speech = np.percentile(level, 5), np.percentile(level, 90)
        length = pause(level, (at - begin) // FRAME, floor + 0.25 * (speech - floor))
        first = units(rows[key(place[1], pieces[0])]["text"])
        seam = max(match(found["now"]["reference"], first, part=True)[0], default=0) + 0.5
        now, uncut = found["now"], found["uncut"]
        lost, gained = uncut["right"] - now["right"], now["right"] - uncut["right"]
        near = {name: sum(abs(index - seam) < 5 for index in changed) for name, changed in (("lost", lost), ("gained", gained))}
        for name in ("all", "pause under 0.2 s" if length < 0.2 else "pause 0.2 to 0.5 s" if length < 0.5 else "pause over 0.5 s"):
            report[name].update({"seams": 1, "intact": not lost, "added": now["edits"] - uncut["edits"], "lost": len(lost), "gained": len(gained),
                                 "lost_near": near["lost"], "gained_near": near["gained"]})
    return {name: dict(values) for name, values in report.items()}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("action", choices=["jobs", "score", "seams", "pauses"])
    parser.add_argument("work", type=pathlib.Path)
    parser.add_argument("seconds", type=float)
    parser.add_argument("files", nargs="*", type=pathlib.Path)
    parser.add_argument("--rules", default=",".join(RULES))
    parser.add_argument("--long", type=lambda text: text.split(","), default=[])
    parser.add_argument("--group")
    parser.add_argument("--languages", action="store_true")
    parser.add_argument("--write", type=pathlib.Path)
    parser.add_argument("--step", type=int, default=STEP)
    args = parser.parse_args()
    globals()["STEP"] = args.step
    if args.action == "jobs":
        jobs = {key(place[1], piece): (place[1], piece) for place, pieces in plan(args.work, args.seconds, args.rules.split(","), args.long, args.group).items() for piece in pieces}
        with args.files[0].open("w", encoding="utf-8") as file:
            for name, (id, piece) in sorted(jobs.items()):
                file.write(json.dumps({"key": name, "file": str((args.work / f"audio/{id}.wav").resolve()), "from": int(piece[0]), "to": int(piece[1])}) + "\n")
        print(len(jobs), "decodes,", round(sum(b - a for _, (a, b) in jobs.values()) / RATE), "s of audio")
        return
    report = {}
    if args.action == "pauses":
        report = pauses(args.work, args.seconds, args.rules.split(","))
        print(json.dumps(report, indent=1))
    if args.action == "seams":
        report = {path.stem: seams(args.work, args.seconds, path, args.long, args.rules.split(",")) for path in args.files}
        print(json.dumps(report, indent=1))
        args.files = []
    for path in args.files:
        places, items = score(args.work, args.seconds, path, args.group, args.long, args.rules.split(","))
        report[path.stem] = {}
        for kind in sorted({place[0] for place in places}):
            understood = {place[1] for place in places}
            for language in ("all", *sorted({items[id]["language"] for id in understood})):
                names = {id for id in understood if language in ("all", items[id]["language"])}
                report[path.stem][f"{kind} {language}"] = found = summary(places, kind, names)
                if language == "all" or args.languages:
                    for way, values in found.items():
                        print(path.stem, kind, language, way, " ".join(f"{name}={value}" for name, value in values.items() if name not in ("heard", "wrong")))
    if args.write:
        args.write.write_text(json.dumps(report, ensure_ascii=False, indent=1) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
