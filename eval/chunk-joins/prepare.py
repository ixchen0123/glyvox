#!/usr/bin/env python3
"""Write the long synthetic dictations of passages.json as 16 kHz WAV files (AD-307).

Usage: prepare.py <work folder>. macOS `say` writes straight to files; nothing is played.
Each passage is spoken twice: with its pauses, and without punctuation and faster, so that a
window may have to be cut where nobody paused.
"""
import json
import pathlib
import re
import subprocess
import sys

VOICES = {"zh": "Meijia", "ja": "Kyoko", "en": "Samantha", "mixed": "Meijia"}


def voice(name):
    listed = subprocess.run(["/usr/bin/say", "-v", "?"], capture_output=True, text=True, check=True).stdout
    found = [line.split("  ")[0].strip() for line in listed.splitlines()]
    # Some systems list a voice under a translated or longer name.
    return next((entry for entry in found if entry.startswith(name)), name)


def main():
    here = pathlib.Path(__file__).parent
    audio = pathlib.Path(sys.argv[1]) / "audio"
    audio.mkdir(parents=True, exist_ok=True)
    items = []
    for language, text in json.loads((here / "passages.json").read_text(encoding="utf-8")).items():
        bare = re.sub(r"\s+", " ", re.sub(r"[。，、.,]", " " if language == "en" else "", text)).strip()
        for style, spoken, rate in (("pauses", text, None), ("run-on", bare, "230")):
            name = f"{language}-{style}"
            command = ["/usr/bin/say", "-v", voice(VOICES[language]), "--file-format=WAVE", "--data-format=LEI16@16000",
                       "-o", str(audio / f"{name}.wav")] + (["-r", rate] if rate else []) + [spoken]
            subprocess.run(command, check=True, timeout=120)
            items.append({"id": name, "language": {"mixed": "zh"}.get(language, language), "text": text})
    (audio.parent / "items.json").write_text(json.dumps(items, ensure_ascii=False, indent=1), encoding="utf-8")


if __name__ == "__main__":
    main()
