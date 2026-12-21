#!/usr/bin/env python3
"""Transcribe the prepared corpus with one local engine and dump word cues.

Runs `WordConfidenceTests.testDumpCuesForEvaluation` through the Debug test
bundle (build it first with `xcodebuild ... build-for-testing`), so the
production transcribers decode the recordings. Models load from a model root
filled with `cp -c` clones of installed models; nothing is downloaded.

    python3 eval/asr-confidence/run.py --work "$TMPDIR/asr-confidence" \
        --models "$TMPDIR/asr-confidence/models" \
        --engine whisperkit:large-v3-v20240930_turbo --corpora en_us cmn_hans_cn

Writes <work>/dumps/<engine>.jsonl, one JSON object per recording.
"""
from __future__ import annotations

import argparse
import json
import pathlib
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--work", required=True, type=pathlib.Path)
    parser.add_argument("--models", required=True, type=pathlib.Path)
    parser.add_argument("--engine", required=True)
    parser.add_argument("--corpora", nargs="*")
    args = parser.parse_args()
    work = args.work.resolve()
    dumps = work / "dumps"
    dumps.mkdir(parents=True, exist_ok=True)
    name = args.engine.replace(":", "__").replace("/", "_")
    output = dumps / f"{name}.jsonl"
    job = work / "jobs" / f"{name}.json"
    job.parent.mkdir(parents=True, exist_ok=True)
    job.write_text(json.dumps({
        "engine": args.engine,
        "corpus": str(work / "corpus.json"),
        "output": str(output),
        "corpora": args.corpora or None,
    }))
    env = {
        "TEST_RUNNER_GLYVOX_CONFIDENCE_EVAL": str(job),
        "TEST_RUNNER_GLYVOX_E2E_MODEL_ROOT": str(args.models.resolve()),
    }
    command = [
        "xcodebuild", "-project", "glyvox.xcodeproj", "-scheme", "glyvox", "-configuration", "Debug",
        "-skipPackagePluginValidation", "-skipMacroValidation", "test-without-building",
        "-parallel-testing-enabled", "NO",
        "-only-testing:GlyvoxCoreTests/WordConfidenceTests/testDumpCuesForEvaluation",
    ]
    import os
    result = subprocess.run(command, cwd=ROOT, env={**os.environ, **env}, capture_output=True, text=True)
    tail = "\n".join(line for line in result.stdout.splitlines() if "error" in line.lower() or "Test Case" in line)
    print(tail[-3000:])
    rows = [json.loads(line) for line in output.read_text().splitlines()] if output.exists() else []
    errors = sum(1 for row in rows if row.get("error"))
    print(f"{args.engine}: {len(rows)} recordings, {errors} errors -> {output}")
    return 0 if result.returncode == 0 and rows else 1


if __name__ == "__main__":
    sys.exit(main())
