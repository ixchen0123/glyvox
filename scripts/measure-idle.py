#!/usr/bin/env python3
"""Measure what a Debug build of Glyvox costs while nobody uses it.

    python3 scripts/measure-idle.py --app "<Glyvox Debug.app>" [--only idle|repeat] [--seconds 6]

Runs the app's executable on throwaway data with `--e2e-quiet` (Sources/App/Debug/IdleResources.swift):
its windows are transparent, click-through and never take focus, and recording and speech
recognition are fakes. Prints processor time as a share of one core, instructions and wake-ups
per second, and memory. Compare versions by their instructions: processor time also moves with
the kind of core and its clock. A Debug build is slower than a release, so compare numbers only with each other.
Numbers with windows count as shown on screen, but leave out what macOS spends drawing them.
"""
import argparse
import ctypes
import json
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import time

LIBPROC = ctypes.CDLL("/usr/lib/libproc.dylib")
TICKS = (ctypes.c_uint32 * 2)()
ctypes.CDLL(None).mach_timebase_info(TICKS)
# ⌃⌥⇧⌘F19: nobody presses it by accident, and unlike the default it needs no event tap.
UNUSED_SHORTCUT = {"keyCode": 80, "modifiers": 1 << 17 | 1 << 18 | 1 << 19 | 1 << 20, "isModifierOnly": False}


def usage(pid):
    """rusage_info_v4: the uuid, then 64-bit counters. Needs no permission for one's own processes."""
    data = (ctypes.c_uint64 * 64)()
    if LIBPROC.proc_pid_rusage(pid, 4, ctypes.byref(data)):
        raise SystemExit("Glyvox ended during the measurement")
    seconds = (data[2] + data[3]) * TICKS[0] / TICKS[1] / 1e9
    return {"at": time.monotonic(), "cpu": seconds, "wakeups": data[4] + data[5], "megabytes": data[9] / 1048576,
            "instructions": data[31] / 1e6}


class Glyvox:
    def __init__(self, app, folder, style):
        self.folder = folder
        folder.mkdir(parents=True)
        saved = {"settings.hotkey": UNUSED_SHORTCUT, "settings.interfaceStyle": style, "settings.livePreviewEnabled": True}
        with open(folder / "preferences.plist", "wb") as file:
            plistlib.dump({key: json.dumps(value).encode() for key, value in saved.items()}, file)
        self.pipe = folder / "commands"
        os.mkfifo(self.pipe)
        executable = app / "Contents/MacOS" / plistlib.loads((app / "Contents/Info.plist").read_bytes())["CFBundleExecutable"]
        self.log = open(folder / "log.txt", "w+")
        self.process = subprocess.Popen(
            [executable, "--e2e-local", folder, "--e2e-quiet", self.pipe, "--background",
             "-AppleLanguages", "(en)", "-AppleLocale", "en_US"],
            env={**os.environ, "GLYVOX_E2E_MODEL_ROOT": str(folder / "Models")}, stdout=self.log, stderr=subprocess.STDOUT)
        time.sleep(3)

    def answers(self):
        return [line for line in (self.folder / "log.txt").read_text(errors="replace").splitlines() if line.startswith("DONE ")]

    def do(self, command, timeout=240):
        """Returns the app's one-line answer once the command has finished."""
        before = len(self.answers())
        with open(self.pipe, "w") as pipe:
            pipe.write(command + "\n")
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline and self.process.poll() is None:
            answers = self.answers()
            if len(answers) > before:
                if "front=true" in answers[-1]:
                    raise SystemExit("Glyvox took the focus; stopped")
                return answers[-1]
            time.sleep(0.05)
        raise SystemExit(f"No answer to {command}:\n" + (self.folder / "log.txt").read_text(errors="replace")[-800:])

    def measure(self, label, seconds, settle=3):
        time.sleep(settle)
        first = usage(self.process.pid)
        time.sleep(seconds)
        last = usage(self.process.pid)
        spent = last["at"] - first["at"]
        result = {"state": label, "cpuPercent": round(100 * (last["cpu"] - first["cpu"]) / spent, 2),
                  "millionInstructionsPerSecond": round((last["instructions"] - first["instructions"]) / spent, 1),
                  "wakeupsPerSecond": round((last["wakeups"] - first["wakeups"]) / spent, 1),
                  "megabytes": round(last["megabytes"], 1)}
        print(f"{label:<42}{result['cpuPercent']:>7.2f}% {result['millionInstructionsPerSecond']:>8.1f} M/s {result['wakeupsPerSecond']:>8.1f}/s {result['megabytes']:>8.1f} MB", flush=True)
        return result

    def stop(self):
        self.process.terminate()
        try:
            self.process.wait(5)
        except subprocess.TimeoutExpired:
            self.process.kill()
            self.process.wait()
        self.log.close()


def idle(app, folder, style, seconds):
    glyvox = Glyvox(app, folder, style)
    results = []

    def measure(label, *commands):
        for command in commands:
            answer = glyvox.do(command)
        results.append({**glyvox.measure(f"{style}: {label}", seconds), "windows": answer.split(" state=")[-1]})

    try:
        measure("no window", "active|0")
        measure("Home", "active|1", "history|2000", "page|home")
        measure("History, 2,000 dictations", "page|history")
        measure("Settings, top", "page|configuration")
        measure("Recording window previews", "scroll|200")
        measure("The same, another app in front", "active|0")
        measure("The same, in front again", "active|1")
        measure("Text animation previews", "scroll|2400")
        measure("The same, another app in front", "active|0")
        measure("Settings, window closed", "active|1", "close")
    finally:
        glyvox.stop()
    check_previews_moved(results)
    return results


def check_previews_moved(results):
    """Resting behind another app proves nothing unless the previews move in front."""
    for state in results:
        if state["state"].endswith(("previews", "in front again")) and state["cpuPercent"] < 1:
            sys.exit(f"{state['state']}: the previews did not move, so this run cannot show that they rest")


def repeat(app, folder, seconds):
    glyvox = Glyvox(app, folder, "flat")
    results = []
    try:
        glyvox.do("history|200")
        pages = ["home", "profiles", "vocabulary", "history", "meetings", "models", "configuration"]
        for label, commands in (
            ("20 windows opened and closed", ["page|home", "close"] * 20),
            ("70 page changes, then closed", [f"page|{page}" for page in pages] * 10 + ["close"]),
            ("40 dictations", ["dictate|40"]),
        ):
            # The first round fills caches; growth from the second to the third is what counts.
            for attempt in range(1, 4):
                for command in commands:
                    glyvox.do(command)
                results.append(glyvox.measure(f"{label}, round {attempt}", seconds, settle=4))
    finally:
        glyvox.stop()
    return results


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--app", type=Path, required=True)
    parser.add_argument("--only", choices=("idle", "repeat"))
    parser.add_argument("--seconds", type=float, default=6)
    parser.add_argument("--output", type=Path, help="Write the numbers to this JSON file")
    args = parser.parse_args()
    results = []
    with tempfile.TemporaryDirectory(prefix="glyvox-idle-") as temporary:
        root = Path(temporary).resolve()
        if args.only != "repeat":
            for style in ("flat", "neumorphism"):
                results += idle(args.app.resolve(), root / style, style, args.seconds)
        if args.only != "idle":
            results += repeat(args.app.resolve(), root / "repeat", args.seconds)
    if args.output:
        args.output.write_text(json.dumps(results, indent=2) + "\n")


if __name__ == "__main__":
    main()
