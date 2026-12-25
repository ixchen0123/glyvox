#!/usr/bin/env python3
"""AD-376: does hearing a blank window again bring speech back, without inventing any?

  python3 eval/mixed-asr/blank_windows.py clips --work <dir>
  python3 eval/mixed-asr/blank_windows.py score --work <dir> --out eval/mixed-asr/results/blank-windows-ad376.json

`clips` writes <work>/audio/*.wav and <work>/items.json with macOS `say`, straight to files; nothing is
played. A clip is about 70 seconds: speech, a middle of about 22 seconds, speech. The middle is

  clean    more speech
  sparse   one sentence in the sound of a room
  faint    speech at -34 dBFS
  noisy    speech under white noise, babble, hum or music at 0 and -5 dB
  noise    those noises alone, at -35 and -22 dBFS: nothing may be written
  silence  digital silence and a quiet room: must not be heard again

`alone` clips are the noises without speech around them. Every item lists its sentences with their times.
`score` reads <work>/out/*.jsonl from blank_windows.swift. A window's speech is every sentence whose middle
lies inside it. `found` is the share of its words that came back in order, `added` counts words nobody said.
Synthetic voices are clearer than people, so few windows may come back blank: report that number first.
"""
import argparse, concurrent.futures, difflib, json, pathlib, wave
import numpy as np
from score_spoken_repeats import units
from spoken_repeats import HERE, RATE, read, render, trim

VOICES = {"zh": ["Meijia zh_TW", "Flo zh_TW"], "en": ["Samantha en_US", "Daniel en_GB"], "hi": ["Lekha hi_IN"], "ru": ["Milena ru_RU"]}
KINDS = ("white", "babble", "hum", "music")
MIDDLE = 22


def level(x, decibels):
    return x * (10 ** (decibels / 20) / max(1e-9, float(np.sqrt((x ** 2).mean()))))


def clips(work):
    audio, parts = work / "audio", work / "parts"
    audio.mkdir(parents=True, exist_ok=True)
    parts.mkdir(exist_ok=True)
    texts = {"zh": [e["text"] for e in json.loads((HERE / "taiwan_synthetic.json").read_text())],
             "en": [e["text"] for e in json.loads((HERE / "english_control.json").read_text())]}
    for entry in json.loads((HERE / "intl_control.json").read_text()):
        if entry["language"] in VOICES:
            texts.setdefault(entry["language"], []).append(entry["text"])
    jobs = [(parts / f"{language}-{v}-{i}.wav", voice, text) for language, lines in texts.items()
            for v, voice in enumerate(VOICES[language]) for i, text in enumerate(lines)]
    with concurrent.futures.ThreadPoolExecutor(4) as pool:
        list(pool.map(render, jobs))
    speech = {(path.stem.rsplit("-", 1)[0], int(path.stem.rsplit("-", 1)[1])): (text, level(trim(read(path)), -22)) for path, _, text in jobs}
    random = np.random.default_rng(376)  # fixed: a rerun writes the same files
    items = []

    def noise(kind, length):
        t = np.arange(length) / RATE
        if kind == "white":
            return random.normal(0, 1, length)
        if kind == "babble":
            voices = [x for _, x in speech.values()]
            return sum(np.resize(np.roll(voices[k], random.integers(RATE)), length) for k in random.choice(len(voices), 6, replace=False))
        if kind == "hum":
            return sum(np.sin(2 * np.pi * 60 * h * t) / h for h in range(1, 8)) + random.normal(0, 0.05, length)
        notes = np.resize(np.repeat(random.choice([0, 3, 5, 7, 10], 16), RATE // 2), length)
        return sum(np.sin(2 * np.pi * 130 * 2 ** (notes / 12) * h * t) / h for h in (1, 2, 3))

    def talk(voice, start, seconds):
        """Sentences with pauses until `seconds` are full: the samples, and (start, end, text) of each."""
        count = sum(1 for key in speech if key[0] == voice)
        out, said, length, index = [], [], 0, start
        while length < seconds * RATE:
            text, x = speech[voice, index % count]
            pause = np.zeros(int(RATE * random.uniform(0.3, 0.9)))
            said.append((length / RATE, (length + len(x)) / RATE, text))
            out += [x, pause]
            length += len(x) + len(pause)
            index += 1
        return np.concatenate(out), said

    def put(name, language, style, blocks):
        said, at = [], 0.0
        for x, sentences in blocks:
            said += [{"start": round(at + a, 2), "end": round(at + b, 2), "text": text} for a, b, text in sentences]
            at += len(x) / RATE
        x = np.clip(np.concatenate([x for x, _ in blocks]), -1, 1)
        with wave.open(str(audio / f"{name}.wav"), "wb") as f:
            f.setnchannels(1); f.setsampwidth(2); f.setframerate(RATE)
            f.writeframes((x * 32767).astype("<i2").tobytes())
        items.append({"id": name, "language": language, "style": style, "seconds": round(at, 2), "said": said})

    size = MIDDLE * RATE
    for language, names in VOICES.items():
        for v in range(len(names)):
            voice = f"{language}-{v}"

            def around(name, style, middle, take):
                put(f"{style}-{voice}-{name}", language, style, [talk(voice, take, 23), middle, talk(voice, take + 9, 20)])

            for take in range(3):
                around(str(take), "clean", talk(voice, take + 5, MIDDLE), take)
                text, x = speech[voice, take + 5]
                room, at = level(random.normal(0, 1, size), -50), int(size * (0.1, 0.45, 0.75)[take])
                room[at:at + len(x)] += x[:size - at]
                around(str(take), "sparse", (room, [(at / RATE, min(size, at + len(x)) / RATE, text)]), take)
                x, said = talk(voice, take + 5, MIDDLE)
                around(str(take), "faint", (level(x, -34), said), take)
            for k, kind in enumerate(KINDS):
                for ratio in (0, -5):
                    x, said = talk(voice, k + 3, MIDDLE)
                    around(f"{kind}{ratio}", "noisy", (x + level(noise(kind, len(x)), -22 - ratio), said), k)
                for loud in (-35, -22):
                    around(f"{kind}{loud}", "noise", (level(noise(kind, size), loud), []), k)
            around("zero", "silence", (np.zeros(size), []), 0)
            around("room", "silence", (level(random.normal(0, 1, size), -60), []), 1)
    for kind in KINDS:
        for loud in (-35, -22):
            for seconds in (10, 24, 60):
                put(f"alone-{kind}{loud}-{seconds}", "en", "alone", [(level(noise(kind, seconds * RATE), loud), [])])
    (work / "items.json").write_text(json.dumps(items, ensure_ascii=False, indent=1))
    print(len(items), "clips,", round(sum(item["seconds"] for item in items) / 60), "minutes")


def compare(reference, text):
    """Share of the reference's words that came back in order, and how many words were added."""
    said, heard = units(reference), units(text)
    same = sum(block.size for block in difflib.SequenceMatcher(None, said, heard, autojunk=False).get_matching_blocks())
    return (same / len(said) if said else None), len(heard) - same


def score(work, out):
    items = {item["id"]: item for item in json.loads((work / "items.json").read_text())}
    report = {}
    for path in sorted((work / "out").glob("*.jsonl")):
        rows = [json.loads(line) for line in path.read_text().splitlines()]
        result = {"clips": len(rows), "windows": 0, "failed": 0, "blankQuiet": 0, "blankSpeech": 0, "blankNoise": 0,
                  "halves": {"found": [], "added": 0, "invented": [], "ms": 0},
                  "relaxed": {"found": [], "added": 0, "invented": [], "ms": 0}, "whole": []}
        for row in rows:
            item = items[row["id"]]
            for window in row["windows"]:
                result["windows"] += 1
                if window.get("error"):
                    result["failed"] += 1
                    continue
                if window["first"].strip():
                    continue
                if window.get("halves") is None:
                    result["blankQuiet"] += 1
                    continue
                end = window["start"] + window["seconds"]
                reference = " ".join(s["text"] for s in item["said"] if window["start"] <= (s["start"] + s["end"]) / 2 < end)
                result["blankSpeech" if reference else "blankNoise"] += 1
                for way in ("halves", "relaxed"):
                    text = window.get(way)
                    if text is None:
                        continue
                    found, added = compare(reference, text)
                    entry = result[way]
                    entry["ms"] += window[way + "Ms"]
                    if reference:
                        entry["found"].append(round(found, 3))
                        entry["added"] += added
                    elif text.strip():
                        entry["invented"].append({"id": row["id"], "start": window["start"], "text": text})
            if row.get("before") is not None and row.get("after") is not None:
                reference = " ".join(s["text"] for s in item["said"])
                before, after = compare(reference, row["before"]), compare(reference, row["after"])
                result["whole"].append({"id": row["id"], "found": [before[0], after[0]], "added": [before[1], after[1]],
                                        "ms": [row["beforeMs"], row["afterMs"]]})
        for way in ("halves", "relaxed"):
            found = result[way]["found"]
            result[way]["meanFound"] = round(sum(found) / len(found), 3) if found else None
            print(path.stem, way, "blank with speech", len(found), "mean found", result[way]["meanFound"], "added", result[way]["added"],
                  "| blank noise", result["blankNoise"], "invented", len(result[way]["invented"]), "| ms", result[way]["ms"])
        report[path.stem] = result
    out.write_text(json.dumps(report, ensure_ascii=False, indent=1) + "\n")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("step", choices=["clips", "score"])
    parser.add_argument("--work", required=True, type=pathlib.Path)
    parser.add_argument("--out", type=pathlib.Path)
    args = parser.parse_args()
    if args.step == "clips":
        clips(args.work)
    elif args.out:
        score(args.work, args.out)
    else:
        parser.error("score needs --out")
