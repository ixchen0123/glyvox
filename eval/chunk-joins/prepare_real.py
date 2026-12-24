#!/usr/bin/env python3
"""AD-311: long single-speaker recordings from the real speech of the QA sets (AD-114).

Usage: prepare_real.py <qa-sets folder> <work folder> [--talk <WhisperKit's ted_60.m4a>]

Joins what one person says in a meeting, call or speech into one recording, in order, leaving out
sentences someone else talks over. Pauses inside a stretch are the person's own; where other people
spoke in between, a stretch of the same room's quietest sound stands in for them. Recordings from the
`small` clips choose settings and those from the `group` clips check them: no recording is in both.
The audio may not be redistributed (eval/qa-sets/README.md, Licences), so it stays in the work folder.
Needs numpy. Nothing is downloaded or played.
"""
import argparse
import json
import pathlib
import subprocess
import wave

import numpy as np

RATE = 16_000
SHORTEST, LONGEST = 24.0, 90.0
PAUSE = 0.6


def read(path):
    with wave.open(str(path)) as file:
        assert file.getframerate() == RATE and file.getnchannels() == 1
        return np.frombuffer(file.readframes(file.getnframes()), dtype=np.int16)


def write(path, audio):
    with wave.open(str(path), "wb") as file:
        file.setnchannels(1)
        file.setsampwidth(2)
        file.setframerate(RATE)
        file.writeframes(audio.astype(np.int16).tobytes())


def room_tone(audio):
    """The quietest stretch as long as a pause."""
    size = int(PAUSE * RATE)
    energy = np.concatenate([[0], np.cumsum(audio.astype(np.float64) ** 2)])
    starts = np.arange(0, len(audio) - size, RATE // 100)
    start = starts[np.argmin(energy[starts + size] - energy[starts])]
    return audio[start:start + size]


def recordings(clip, audio, segments):
    """(speaker, audio, text) for everyone who talks long enough on their own."""
    tone = room_tone(audio)
    for speaker in sorted({part["speaker"] for part in segments}):
        others = [part for part in segments if part["speaker"] != speaker]
        alone = [part for part in segments if part["speaker"] == speaker and part["text"].strip()
                 and sum(max(0, min(part["end"], other["end"]) - max(part["start"], other["start"])) for other in others) <= 0.2]
        pieces, texts, length, last = [], [], 0.0, None
        number = 0
        for part in alone + [None]:
            if part is not None and length + part["end"] - part["start"] <= LONGEST:
                if last is not None:
                    gap = part["start"] - last
                    free = not any(other["start"] < part["start"] and other["end"] > last for other in others)
                    pieces.append(audio[int(last * RATE):int(part["start"] * RATE)] if free and 0 <= gap <= 1.5 else tone)
                pieces.append(audio[int(part["start"] * RATE):int(part["end"] * RATE)])
                texts.append(part["text"].strip())
                length, last = sum(map(len, pieces)) / RATE, part["end"]
                continue
            if length >= SHORTEST:
                number += 1
                yield f"{clip}-{speaker}-{number}", np.concatenate(pieces), texts
            if part is not None:
                pieces, texts, last = [audio[int(part["start"] * RATE):int(part["end"] * RATE)]], [part["text"].strip()], part["end"]
                length = len(pieces[0]) / RATE


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("sets", type=pathlib.Path)
    parser.add_argument("work", type=pathlib.Path)
    parser.add_argument("--talk", type=pathlib.Path)
    args = parser.parse_args()
    (args.work / "audio").mkdir(parents=True, exist_ok=True)
    items = []

    def add(id, language, group, audio, text):
        write(args.work / f"audio/{id}.wav", audio)
        items.append({"id": id, "language": language, "group": group, "seconds": round(len(audio) / RATE, 2), "reference": text})

    for path in sorted(args.sets.glob("*/*.json")):
        clip, language = path.stem, path.parent.name
        if "single" in clip:
            continue
        joiner = "" if language in ("zh", "ja") else " "
        for id, audio, texts in recordings(clip, read(path.with_suffix(".wav")), json.loads(path.read_text(encoding="utf-8"))["segments"]):
            add(id, language, "check" if "group" in clip else "choose", audio, joiner.join(texts))
    if args.talk:
        target = args.work / "talk.wav"
        subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1", str(args.talk), str(target)], check=True)
        # No transcript comes with it, so it only counts against the uncut decode.
        add("en-talk", "en", "check", read(target), "")
        target.unlink()
    (args.work / "items.json").write_text(json.dumps(items, ensure_ascii=False, indent=1), encoding="utf-8")
    for item in items:
        print(item["group"], item["id"], item["seconds"], len(item["reference"]))
    for group in ("choose", "check"):
        print(group, round(sum(item["seconds"] for item in items if item["group"] == group)), "s")


if __name__ == "__main__":
    main()
