#!/usr/bin/env python3
"""Rebuild the audio this measurement uses from the existing eval manifests.

No new selection: the utterances are exactly those listed in
eval/mixed-asr/manifest.json (ASCEND code-switching and the Taiwan `say` sets)
and eval/eja-asr/manifest.json / manifest-chinese.json (FLEURS English and
Mandarin). Parquets are checked against the digests those folders pin, every
extracted recording against its manifest SHA-256, and the parquets are deleted
once the recordings are written. Audio stays in --work (a temporary folder).

    python3 eval/asr-confidence/prepare_corpus.py --work "$TMPDIR/asr-confidence"
"""
import argparse, hashlib, json, pathlib, subprocess, sys

HERE = pathlib.Path(__file__).resolve().parent
EVAL = HERE.parent
FLEURS_REVISION = "70bb2e84b976b7e960aa89f1c648e09c59f894dd"
FLEURS = {
    "en_us": "6428a4d04d3aac29e16b45e039bb1470a8bd7aa334cf92f7984c9c520d1f234d",
    "cmn_hans_cn": "87c0aebbe183f3a36ac87b5c3421b6ab57036824744ff695029a3f858e7622fd",
}
ASCEND_REVISION = "737e9800ae31be9932ba8464c80366559bd28424"
ASCEND = {
    "test": ("test-00000-of-00001.parquet", "a4c81d2b5ed6124f052089a695972808c16e0ce0c365ec9773c5d1a8fcf043a7"),
    "validation": ("validation-00000-of-00001.parquet", "3bdec53d2abfd3dd4f0d86a6df4e27e60f20660edc9b66055ae0ef8ec05cf7e2"),
}


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)
    return h.hexdigest()


def fetch(url, target, digest):
    if not target.exists():
        partial = target.with_suffix(".part")
        subprocess.run(["/usr/bin/curl", "-fsSL", "-o", str(partial), url], check=True)
        partial.rename(target)
    if sha256(target) != digest:
        sys.exit(f"digest mismatch: {target.name}")


def extract(parquet, wanted, key, out, items):
    import pyarrow.parquet as pq
    for row in pq.read_table(parquet).to_pylist():
        item = wanted.get(key(row))
        if item is None:
            continue
        wav = out / f"{item['id']}.wav"
        wav.write_bytes(row["audio"]["bytes"])
        if sha256(wav) != item["audio_sha256"]:
            sys.exit(f"audio digest mismatch: {item['id']}")
        items.append(item | {"path": str(wav)})


def taiwan_voice(name: str) -> str:
    """The installed zh_TW voice for a manifest name such as "Flo (Chinese (Taiwan))".

    `say -v` matches the voice's display name, which follows the system
    language, and an unknown name silently falls back to the default voice.
    """
    base = name.split(" (")[0]
    listing = subprocess.run(["/usr/bin/say", "-v", "?"], capture_output=True, text=True, check=True).stdout
    for line in listing.splitlines():
        display, _, rest = line.partition("  ")
        display = display.strip()
        if rest.split() and rest.split()[0] == "zh_TW" and (display == base or display.startswith(base + " (")):
            return display
    raise SystemExit(f"zh_TW voice {name!r} is not installed")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--work", required=True, type=pathlib.Path)
    args = parser.parse_args()
    dl = args.work / "dl"
    dl.mkdir(parents=True, exist_ok=True)
    items = []

    mixed = json.loads((EVAL / "mixed-asr/manifest.json").read_text())["items"]
    ascend = {(i["split"], i["row_id"]): i | {"language": "auto"} for i in mixed if i["corpus"] == "ascend"}
    out = args.work / "audio/ascend"
    out.mkdir(parents=True, exist_ok=True)
    for split, (name, digest) in ASCEND.items():
        parquet = dl / f"ascend-{split}.parquet"
        fetch(f"https://huggingface.co/datasets/CAiRE/ASCEND/resolve/{ASCEND_REVISION}/main/{name}", parquet, digest)
        extract(parquet, ascend, lambda r, s=split: (s, r["id"]), out, items)
        parquet.unlink()

    for manifest, config in (("manifest.json", "en_us"), ("manifest-chinese.json", "cmn_hans_cn")):
        listed = json.loads((EVAL / "eja-asr" / manifest).read_text())["items"]
        wanted = {(i["fleurs_id"], i["source_file"]): i for i in listed if i["corpus"] == config}
        out = args.work / "audio" / config
        out.mkdir(parents=True, exist_ok=True)
        parquet = dl / f"{config}.parquet"
        fetch(f"https://huggingface.co/datasets/google/fleurs/resolve/{FLEURS_REVISION}/parquet-data/{config}/test-00000-of-00001.parquet",
              parquet, FLEURS[config])
        extract(parquet, wanted, lambda r: (r["id"], pathlib.PurePosixPath(r["path"]).name), out, items)
        parquet.unlink()

    # The Taiwan workplace sentences, synthesized again with the same voice
    # rotation (`say` output is not byte-identical across macOS versions).
    out = args.work / "audio/tw-tts"
    out.mkdir(parents=True, exist_ok=True)
    for item in (i for i in mixed if i["corpus"] in ("tw-tts", "tw-tts-meijia")):
        wav = out / f"{item['id']}.wav"
        subprocess.run(["/usr/bin/say", "-v", taiwan_voice(item["voice"]), "--file-format=WAVE", "--data-format=LEI16@16000",
                        "-o", str(wav), item["reference"]], check=True)
        items.append(item | {"language": "zh", "path": str(wav)})

    (args.work / "corpus.json").write_text(json.dumps(items, ensure_ascii=False, indent=1) + "\n")
    print({c: sum(i["corpus"] == c for i in items) for c in sorted({i["corpus"] for i in items})})


if __name__ == "__main__":
    main()
