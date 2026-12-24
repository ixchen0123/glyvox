#!/usr/bin/env python3
"""AD-271: audio for "does a model end normally when a person really repeats themselves?".

  python3 eval/mixed-asr/spoken_repeats.py --work <dir> --samples <folder of real recordings>

Writes <work>/audio/*.wav (16 kHz mono) and <work>/items.json. Nothing is played: macOS `say`
renders straight to files. Two groups:

  repeat  words and short phrases in Mandarin, English and Japanese, said 3 to 12 times:
          `run` without pauses, `comma` with the voice's own short pauses, `gap` with 0.5 s of
          silence, `inside` between two ordinary sentences, `long` 20 to 60 times, and `real`,
          one piece cut from a human recording and repeated.
  plain   speech without repetition that is hard to recognize: the mixed-language sentences in
          the voices that made Qwen3-ASR 0.6B loop (tw08), the English control sentences,
          Russian, Hindi and Arabic ones, noisy copies, and noise alone.

--fast writes only <work>/fast.json: every word and phrase said 8, 12 and 20 times without
pauses, as fast as the voices go. It looks for real repeats that the speed check would cut.

Synthetic voices are not people: they repeat a word with almost the same sound every time.
"""
import argparse, concurrent.futures, functools, json, pathlib, re, subprocess, tempfile, wave
import numpy as np

HERE = pathlib.Path(__file__).resolve().parent
RATE = 16_000
VOICES = {"zh": ["Meijia zh_TW", "Flo zh_TW"], "en": ["Samantha en_US", "Daniel en_GB"], "ja": ["Kyoko ja_JP", "Eddy ja_JP"]}
UNITS = {
    "zh": ["對", "好", "哈", "不要", "加油", "謝謝", "對不起", "等一下", "我知道了"],
    "en": ["no", "yes", "ha", "thank you", "come on", "I am sorry", "wait a minute"],
    "ja": ["はい", "うん", "だめ", "ありがとう", "ごめんなさい", "ちょっと待って"],
}
AROUND = {
    "zh": ("他站在門口一直說，", "，然後就離開了會議室。"),
    "en": ("She stood at the door and kept saying, ", ", and then she left the meeting."),
    "ja": ("彼は入り口でずっと、", "、と言って会議室を出ました。"),
}
COUNTS = [3, 4, 6, 8, 10, 12]


PENDING = None  # a list while collecting what to render


@functools.cache
def voices():
    """Name and locale to the name this Mac uses. `say` translates the names of some voices
    and silently speaks with the system voice when it does not know one."""
    listed = subprocess.run(["/usr/bin/say", "-v", "?"], capture_output=True, text=True, check=True).stdout
    found = re.findall(r"^(.+?)\s+([a-z]{2,3}_\w+)\s+#", listed, re.M)
    return {f"{name.split(' (')[0]} {locale}": name for name, locale in found}


def say(path, voice, text):
    if PENDING is not None:
        PENDING.append((path, voice, text))
        return np.ones(RATE, "f4")
    return read(path)


def render(job):
    path, voice, text = job
    if path.exists():
        return
    rate = re.search(r"-rate(\d+)$", path.stem)
    unfinished = path.with_suffix(".part.wav")
    command = ["/usr/bin/say", "-v", voices()[voice], *(["-r", rate[1]] if rate else []), "--file-format=WAVE", "--data-format=LEI16@16000", "-o", str(unfinished), text]
    for _ in range(3):  # `say` sometimes hangs with several running
        try:
            subprocess.run(command, check=True, timeout=60)
            unfinished.rename(path)
            return
        except subprocess.TimeoutExpired:
            continue
    raise RuntimeError(f"say hung three times on {path.name}")


def read(path):
    """Any WAV as 16 kHz mono samples."""
    with tempfile.NamedTemporaryFile(suffix=".wav") as copy:
        subprocess.run(["/usr/bin/afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1", str(path), copy.name], check=True, capture_output=True)
        with wave.open(copy.name) as f:
            return np.frombuffer(f.readframes(f.getnframes()), "<i2").astype(np.float32) / 32768


def trim(x, floor=0.01):
    loud = np.flatnonzero(np.abs(x) > floor)
    return x[max(0, loud[0] - 160):loud[-1] + 320] if len(loud) else x


def pieces(x, count=3):
    """Voiced pieces of 0.35 to 1.3 s between the quieter moments of a recording."""
    frame = 320
    rms = np.sqrt((x[:len(x) // frame * frame].reshape(-1, frame) ** 2).mean(1))
    voiced = rms > max(0.01, np.percentile(rms, 90) * 0.12)
    found, start = [], None
    for index, value in enumerate(list(voiced) + [False]):
        if value and start is None:
            start = index
        elif not value and start is not None:
            if 0.35 <= (index - start) * 0.02 <= 1.3:
                found.append(x[max(0, start - 1) * frame:(index + 1) * frame])
            start = None
    if not found:  # no pause to cut at: take the opening 0.8 s of speech
        first = int(np.argmax(voiced)) * frame
        found = [x[first:first + 12_800]]
    return found[:count]


def main():
    global PENDING
    parser = argparse.ArgumentParser()
    parser.add_argument("--work", required=True, type=pathlib.Path)
    parser.add_argument("--samples", type=pathlib.Path, action="append", default=[], help="folder of <language>.wav recordings")
    parser.add_argument("--stress", action="store_true", help="only the noisy sentences, in every combination")
    parser.add_argument("--fast", action="store_true", help="only words repeated as fast as the voices go")
    args = parser.parse_args()
    audio, parts = args.work / "audio", args.work / "parts"
    audio.mkdir(parents=True, exist_ok=True)
    parts.mkdir(exist_ok=True)
    PENDING = []
    build(args, audio, parts)  # first pass only lists the sentences
    jobs, PENDING = PENDING, None
    with concurrent.futures.ThreadPoolExecutor(8) as pool:
        list(pool.map(render, jobs))
    items = build(args, audio, parts)
    if args.stress:
        items = [item for item in items if item["style"] == "noisy"]
    (args.work / ("stress.json" if args.stress else "fast.json" if args.fast else "items.json")).write_text(json.dumps(items, ensure_ascii=False, indent=1))
    styles = {}
    for item in items:
        entry = styles.setdefault((item["group"], item["style"]), [0, 0.0])
        entry[0] += 1
        entry[1] += item["seconds"]
    for key, (count, seconds) in styles.items():
        print(*key, count, f"{seconds:.0f}s")


def build(args, audio, parts):
    items = []

    def put(name, x, **fields):
        if PENDING is not None:
            return
        x = np.clip(x, -1, 1)
        with wave.open(str(audio / f"{name}.wav"), "wb") as f:
            f.setnchannels(1); f.setsampwidth(2); f.setframerate(RATE)
            f.writeframes((x * 32767).astype("<i2").tobytes())
        items.append({"id": name, "seconds": round(len(x) / RATE, 2), **fields})

    if args.fast:
        for language, units in UNITS.items():
            for index, unit in enumerate(units):
                for count in (8, 12, 20):
                    for rate in (300, 450, 600):
                        stem = f"fast-{language}{index}-{count:02}-rate{rate}"
                        x = trim(say(parts / f"{stem}.wav", VOICES[language][index % 2], ("" if language != "en" else " ").join([unit] * count)))
                        put(stem, x, group="repeat", style="fast", language=language, unit=unit, said=count, voice=VOICES[language][index % 2])
        return items

    for language, units in UNITS.items():
        comma, bare = ("，" if language == "zh" else "、", "") if language != "en" else (", ", " ")
        for index, unit in enumerate(units):
            voice = VOICES[language][index % 2]
            one = trim(say(parts / f"{language}{index}.wav", voice, unit))
            common = {"group": "repeat", "language": language, "unit": unit, "voice": voice}
            for count in COUNTS:
                stem = f"{language}{index}-{count:02}"
                put(f"{stem}-run", say(parts / f"{stem}-run.wav", voice, bare.join([unit] * count)), style="run", said=count, **common)
                put(f"{stem}-comma", say(parts / f"{stem}-comma.wav", voice, comma.join([unit] * count)), style="comma", said=count, **common)
                put(f"{stem}-gap", np.concatenate([np.concatenate([one, np.zeros(RATE // 2, "f4")])] * count), style="gap", said=count, **common)
                if count in (4, 8, 12):
                    before, after = AROUND[language]
                    text = before + comma.join([unit] * count) + after
                    put(f"{stem}-inside", say(parts / f"{stem}-inside.wav", voice, text), style="inside", said=count, **common)
            for count in (20, 40, 60):
                stem = f"{language}{index}-{count}"
                before, after = AROUND[language]
                text = before + comma.join([unit] * count) + after
                put(f"{stem}-long", say(parts / f"{stem}-long.wav", voice, text), style="long", said=count, **common)

    recordings = [p for folder in args.samples for p in sorted(folder.glob("*.wav"))]
    for path in recordings:
        x = read(path)
        for number, piece in enumerate(pieces(x)):
            for count in COUNTS:
                for gap in (0.1, 0.5):
                    tiled = np.concatenate([np.concatenate([piece, np.zeros(int(RATE * gap), "f4")])] * count)
                    put(f"real-{path.stem}{number}-{count:02}-{int(gap * 10)}", tiled, group="repeat", style="real",
                        language=path.stem, said=count, unit=None, voice="human")
        put(f"plain-real-{path.stem}", x, group="plain", style="real", language=path.stem)

    taiwan = json.loads((HERE / "taiwan_synthetic.json").read_text())
    clean = []
    for voice in ("Meijia zh_TW", "Reed zh_TW", "Flo zh_TW", "Eddy zh_TW"):
        for entry in taiwan:
            name = f"plain-{voice.split()[0].lower()}-{entry['id']}"
            x = say(parts / f"{name}.wav", voice, entry["text"])
            put(name, x, group="plain", style="mixed", language="zh", reference=entry["text"])
            clean.append((name, "zh", entry["text"], x))
    for index, entry in enumerate(json.loads((HERE / "english_control.json").read_text())):
        voice = ["Samantha en_US", "Daniel en_GB", "Karen en_AU", "Rishi en_IN"][index % 4]
        x = say(parts / f"en-{entry['id']}.wav", voice, entry["text"])
        put(f"plain-en-{entry['id']}", x, group="plain", style="english", language="en", reference=entry["text"])
        clean.append((f"plain-en-{entry['id']}", "en", entry["text"], x))
    for entry in json.loads((HERE / "intl_control.json").read_text()):
        voice = {"ru": "Milena ru_RU", "hi": "Lekha hi_IN", "ar": "Majed ar_001"}[entry["language"]]
        x = say(parts / f"intl-{entry['id']}.wav", voice, entry["text"])
        put(f"plain-intl-{entry['id']}", x, group="plain", style="intl", language=entry["language"], reference=entry["text"])

    # Fixed seed: a rerun writes the same files.
    random = np.random.default_rng(271)

    def noise(kind, length):
        t = np.arange(length) / RATE
        if kind == "white":
            y = random.normal(0, 1, length)
        elif kind == "babble":
            y = sum(np.resize(np.roll(clean[k][3], random.integers(RATE)), length) for k in random.choice(len(clean), 6))
        elif kind == "hum":
            y = sum(np.sin(2 * np.pi * 60 * h * t) / h for h in range(1, 8)) + random.normal(0, 0.05, length)
        else:  # a slow chord sequence
            y = sum(np.sin(2 * np.pi * 130 * 2 ** (np.resize(np.repeat(random.choice([0, 3, 5, 7, 10], 16), RATE // 2), length) / 12) * h * t) / h for h in (1, 2, 3))
        return (y / np.abs(y).max()).astype("f4")

    kinds = ("white", "babble", "hum", "music")
    # --stress adds every sentence with every noise, to look for loops in many more clips.
    mixes = [(c, kinds[i % 4], (5, 0, -5)[i % 3]) for i, c in enumerate(clean[::2])]
    if args.stress:
        mixes = [(c, kind, ratio) for c in clean for kind in kinds for ratio in (5, 0, -5)]
    for (name, language, text, x), kind, ratio in mixes:
        y = noise(kind, len(x))
        y *= np.sqrt((x ** 2).mean() / (y ** 2).mean() / 10 ** (ratio / 10))
        put(f"noisy-{kind}{ratio}-{name[6:]}", (x + y) * 0.6, group="plain", style="noisy", language=language, reference=text)
    for kind in kinds:
        for index, (seconds, level) in enumerate([(3, 0.4), (8, 0.1), (15, 0.05), (24, 0.3)]):
            put(f"noise-{kind}{index}", noise(kind, seconds * RATE) * level, group="plain", style="noise", language="zh", reference="")

    return items


if __name__ == "__main__":
    main()
