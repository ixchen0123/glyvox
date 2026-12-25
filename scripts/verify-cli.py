#!/usr/bin/env python3
"""Run the bundled `glyvox` command against an isolated Debug app over its real socket.

Every command in the catalog is either run here or listed in NOT_RUN with its reason,
so a new command cannot be forgotten. The app uses a disposable data directory, an
in-memory key store and a disposable settings suite; nothing plays sound, records,
asks for a permission, or touches an installed Glyvox. Windows open only with
--windows. Refinement talks to a fake server inside this script.

Transcription needs an installed model. --model-root names a Models folder that holds
SenseVoice; its files are cloned, never downloaded. Without it those commands are
reported as unverified.
"""
import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import plistlib
import secrets
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import threading
import time
import wave

from startup_disk import on_startup_disk


SPEECH_FOLDER = "sherpa-onnx/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2024-07-17"
SPEECH_MODEL = "sherpa:senseVoiceMultilingual"
SENTENCE = "Please send the report to the design team before noon tomorrow."
# Long enough that a fast model is still working when the app is interrupted.
LONG_SECONDS = 900
REFINED = "Refined by the fixture server."
# The app discards an answer that lost most of a longer text, as REFINED would.
SAMPLE = "um so please send the report to the design team before noon tomorrow and uh ask them to reply by Friday"
SAMPLE_REFINED = "Please send the report to the design team before noon tomorrow, and ask them to reply by Friday."
BACKGROUND = "--background"

# Commands this run never sends, and why. Each has a router test in GlyvoxAppTests.
NOT_RUN = {
    "models download": "only its refusal of an unknown model runs; downloads are covered by the downloader's tests",
    "dictate start": "only its refusal runs; recording needs the microphone",
    "record start": "only its refusal runs; recording needs the microphone",
    "refinement load": "only its refusal runs; it needs LM Studio",
    "refinement unload": "only its refusal runs; it needs LM Studio",
    "models test": "only its refusal runs; it would contact a provider",
    "updates check": "only its answer in a Debug build runs; Debug builds never update",
}


class Failure(Exception):
    pass


class Provider(BaseHTTPRequestHandler):
    """An OpenAI-compatible server on loopback that answers with fixed text."""

    answer = REFINED

    def log_message(self, *_):
        pass

    def reply(self, body):
        data = json.dumps(body).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        self.reply({"object": "list", "data": [{"id": "fixture-model", "object": "model"}]})

    def do_POST(self):
        self.rfile.read(int(self.headers.get("Content-Length", 0)))
        self.reply({"id": "fixture", "object": "chat.completion", "model": "fixture-model", "choices": [
            {"index": 0, "finish_reason": "stop", "message": {"role": "assistant", "content": Provider.answer}}]})


class Session:
    """One isolated app, the tool inside it and everything the tool printed."""

    def __init__(self, app, root):
        self.app, self.root = app, root
        self.tool = app / "Contents/Helpers/glyvox"
        self.info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
        self.binary = app / "Contents/MacOS" / self.info["CFBundleExecutable"]
        self.data = root / "data"
        self.work = root / "work"
        for folder in (self.data, self.work):
            folder.mkdir()
        self.suite = str(self.data / "preferences")
        self.env = {name: os.environ[name] for name in ("HOME", "PATH", "TMPDIR", "USER", "LOGNAME", "LANG") if name in os.environ}
        self.env["GLYVOX_CONTROL_DATA_DIRECTORY"] = str(self.data)
        self.commands = self.run("commands")["commands"]
        self.names = sorted((c["command"] for c in self.commands), key=len, reverse=True)
        self.used, self.printed = {"commands"}, []

    def switch(self, name, on):
        """What the person does in Settings; no command can."""
        subprocess.run(["/usr/bin/defaults", "write", self.suite, f"settings.{name}", "-data",
                        (b"true" if on else b"false").hex()], check=True)

    def raw(self, *args, stdin=None, timeout=240):
        process = subprocess.run([self.tool, *map(str, args)], cwd=self.work, env=self.env, capture_output=True,
                                 text=True, timeout=timeout, **({"input": stdin} if stdin is not None else {"stdin": subprocess.DEVNULL}))
        if hasattr(self, "printed"):
            self.printed.append(process.stdout + process.stderr)
        return process

    def run(self, *args, stdin=None, code=0, error=None, timeout=240):
        """Run with --json, check the envelope and the exit code, and return data or the error."""
        line = " ".join(map(str, args))
        process = self.raw(*args, "--json", stdin=stdin, timeout=timeout)
        if process.returncode != code:
            raise Failure(f"`{line}` exited with {process.returncode}, not {code}: {process.stdout}{process.stderr}")
        try:
            reply = json.loads(process.stdout)
        except ValueError:
            raise Failure(f"`{line}` did not print exactly one JSON object: {process.stdout[:300]}") from None
        command = next((n for n in getattr(self, "names", []) if line == n or line.startswith(n + " ")), None)
        if reply.get("schema") != 1 or (command and reply.get("command") != command):
            raise Failure(f"`{line}` has the wrong envelope: {process.stdout[:300]}")
        if command:
            self.used.add(command)
        if error:
            if reply.get("error", {}).get("code") != error:
                raise Failure(f"`{line}` did not fail with {error}: {process.stdout[:500]}")
            return reply["error"]
        return reply["data"]

    def pids(self):
        found = subprocess.run(["/usr/bin/pgrep", "-f", f"e2e-local {self.data}"], capture_output=True, text=True).stdout
        return [int(pid) for pid in found.split()]

    def quit(self):
        for pid in self.pids():
            os.kill(pid, signal.SIGTERM)
        wait(lambda: not self.pids(), 20, "the app to quit")

    def seed(self, audio):
        """Fixture history and one dictionary entry, written by the app itself."""
        process = subprocess.Popen([self.binary, BACKGROUND, "--e2e-local", str(self.data), "--e2e-seed", *(["--e2e-audio", str(audio)] if audio else [])],
                                   env=self.env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        try:
            wait(lambda: (self.data / "dictionary.json").exists() or process.poll() is not None, 60, "fixture data")
            if process.poll() is not None:
                raise Failure(f"The fixture app ended with {process.returncode}")
        finally:
            process.terminate()
            process.wait(30)


def wait(condition, seconds, what):
    deadline = time.monotonic() + seconds
    while not condition():
        if time.monotonic() > deadline:
            raise Failure(f"Timed out waiting for {what}")
        time.sleep(0.05)


def expect(condition, message):
    if not condition:
        raise Failure(message)


def switched_off(s):
    """The switch is off: nothing starts, and only local commands work."""
    version = s.run("version")
    expect([version["version"], version["build"], version["bundleID"]] == [
        s.info["CFBundleShortVersionString"], s.info["CFBundleVersion"], s.info["CFBundleIdentifier"]], f"version describes another app: {version}")
    error = s.run("status", code=3, error="cli_disabled")
    expect("Settings" in error["details"]["next"], "cli_disabled names no page")
    expect(not s.pids(), "A command started the app while the switch was off")
    s.run("status", "--nonsense", code=2, error="invalid_argument")
    expect(s.raw("nonsense").returncode == 2, "An unknown command must exit with 2")
    expect("profiles" in s.raw("--help").stdout, "Help lists no commands")


def install(s):
    folder = s.root / "bin"
    folder.mkdir()
    first = s.run("install", "--directory", folder)
    link = folder / "glyvox"
    expect(first["state"] == "installed" and link.resolve() == s.tool.resolve(), f"install made no link: {first}")
    expect(s.run("install", "--directory", folder)["state"] == "unchanged", "A second install changed something")
    linked = subprocess.run([link, "version"], env=s.env, capture_output=True, text=True)
    expect(linked.returncode == 0 and s.info["CFBundleShortVersionString"] in linked.stdout, "The installed link does not run")
    s.run("install", "--directory", folder, "--remove")
    expect(not link.is_symlink(), "install --remove left the link")
    skills = s.root / "skills"
    skills.mkdir()
    s.run("skill", "install", "--directory", skills)
    source = Path(s.run("skill", "path")["path"])
    expect((source / "SKILL.md").is_file(), "skill path has no SKILL.md")
    copies = list(skills.rglob("SKILL.md"))
    expect(len(copies) == 1, f"skill install wrote {len(copies)} skills")
    expect("glyvox" in s.run("skill", "print")["text"], "skill print is empty")


def connection(s):
    """The first command starts the app in the background; the socket is private."""
    started = time.monotonic()
    status = s.run("status")
    s.launch_seconds = round(time.monotonic() - started, 2)
    expect(len(s.pids()) == 1, "The command did not start exactly one app")
    expect(status["version"] == s.info["CFBundleShortVersionString"], "status describes another app")
    expect(status["recordingAllowed"] is False, "Starting recordings must be off by default")
    expect(status["refinement"]["name"] == "Off" if isinstance(status["refinement"], dict) else True, f"Refinement is not named in English: {status['refinement']}")
    sockets = [p for p in s.data.rglob("*") if stat.S_ISSOCK(p.lstat().st_mode)]
    if sockets:
        expect(stat.S_IMODE(sockets[0].lstat().st_mode) == 0o600, "The socket is readable by others")
        expect(stat.S_IMODE(sockets[0].parent.lstat().st_mode) == 0o700, "The socket's folder is readable by others")
    doctor = s.run("doctor")
    expect(doctor["checks"] and all(c["state"] in ("ok", "warning", "problem") for c in doctor["checks"]), "doctor has no checks")
    s.run("permissions")
    s.run("microphones", "list")
    s.run("microphones", "use", "no such microphone", code=4, error="not_found")
    s.run("stats", "--period", "all")
    s.run("updates", "status")
    s.run("updates", "set", "--no-automatic-checks", code=1, error="unsupported")
    s.run("updates", "check", code=1, error="unsupported")


def profiles(s):
    made = s.run("profiles", "create", "Interviews", "--from", "Clean", "--instructions-file", "-",
                 stdin="Keep the questions.\n")["profile"]
    expect("Keep the questions." in made["instructions"], "--instructions-file - was not read")
    stored = json.loads((s.data / "profiles.json").read_text())
    expect("Interviews" in json.dumps(stored), "The app did not save the new profile")
    s.run("profiles", "create", "Interviews", code=2, error="invalid_argument")
    s.run("profiles", "edit", "Interviews", "--task", "List the open questions.", "--send-to", "copy", "--review")
    shown = s.run("profiles", "show", made["id"])["profile"]
    expect(shown["sendTo"] == "copy" and shown["review"] and shown["task"] == "List the open questions.", f"edit was not saved: {shown}")
    s.run("profiles", "duplicate", "Interviews", "Interviews 2")
    s.run("profiles", "rename", "Interviews 2", "Notes")
    s.run("profiles", "use", "Notes")
    expect(s.run("profiles", "list")["active"] == s.run("profiles", "show", "Notes")["profile"]["id"], "use did not change the active profile")
    target = s.work / "profiles.json"
    s.run("profiles", "export", "Interviews", "Notes", "--output", target)
    expect(target.is_file(), "profiles export wrote no file")
    s.run("profiles", "export", "Notes", "--output", target, code=2, error="invalid_argument")
    error = s.run("profiles", "delete", "Notes", code=8, error="confirmation_required")
    expect(error["details"]["preview"]["removed"][0]["name"] == "Notes", "The refusal has no preview")
    s.run("profiles", "delete", "Notes", "--yes")
    s.run("profiles", "show", "Notes", code=4, error="not_found")
    actions = {i["name"]: i["action"] for i in s.run("profiles", "import", target, "--on-conflict", "skip")["imported"]}
    expect(actions == {"Interviews": "skipped", "Notes": "created"}, f"import did {actions}")
    s.run("profiles", "use", "Clean")
    s.run("profiles", "edit", "Clean", "--no-review")
    s.run("profiles", "reset", "Clean", "--yes")

    rule = s.run("rules", "add", "--family", "email", "--profile", "Interviews")["rule"]["id"]
    s.run("rules", "set", rule, "--profile", "Clean")
    s.run("rules", "enable")
    expect(s.run("rules", "list")["enabled"] is True, "rules enable did nothing")
    s.run("rules", "disable")
    s.run("rules", "remove", rule, "--yes")
    expect(not s.run("rules", "list")["rules"], "The rule is still there")

    s.run("prompts", "set", "en", "Keep contractions.")
    expect(s.run("prompts", "show", "en")["prompts"][0]["text"] == "Keep contractions.", "The note was not saved")
    expect("Keep the questions." in s.run("prompts", "show", "--profile", "Interviews")["text"], "The whole prompt lacks the profile")
    s.run("prompts", "reset", "en", "--yes")
    expect(s.run("prompts", "show", "en")["prompts"][0]["customized"] is False, "The note was not reset")


def settings(s):
    listed = {item["key"]: item for item in s.run("settings", "list")["settings"]}
    described = {item["key"]: item for item in s.run("settings", "describe")["settings"]}
    expect(set(listed) == set(described), "list and describe disagree")
    # Writing each setting's own value must be accepted and must change nothing.
    for key, item in listed.items():
        if described[key]["writable"] and not key.startswith("updates.") and not isinstance(item["value"], (list, dict)) and item["value"] not in (None, ""):
            value = {True: "on", False: "off"}.get(item["value"], item["value"]) if isinstance(item["value"], bool) else item["value"]
            s.run("settings", "set", key, value, "--yes")
    after = {item["key"]: item["value"] for item in s.run("settings", "list")["settings"]}
    expect(after == {k: v["value"] for k, v in listed.items()}, "Writing a setting's own value changed it")
    s.run("settings", "set", "updates.automatic-checks", "on", "--yes", code=1, error="unsupported")
    number = next(k for k, d in described.items() if d["writable"] and d.get("minimum") is not None and d.get("maximum") is not None)
    s.run("settings", "set", number, described[number]["maximum"] + 1, code=2, error="invalid_argument")
    s.run("settings", "set", number, described[number]["minimum"], "--yes")
    expect(s.run("settings", "get", number)["value"] == described[number]["minimum"], "The setting was not saved")
    s.run("settings", "reset", number, "--yes")
    expect(s.run("settings", "get", number)["changed"] is False, "The setting was not reset")
    s.run("settings", "get", "no.such.setting", code=4, error="not_found")
    for key, value in (("command-line.enabled", "off"), ("command-line.recording", "on")):
        refused = s.raw("settings", "set", key, value, "--yes", "--json")
        expect(refused.returncode != 0, f"A command may change {key}: {refused.stdout}")
        expect(s.raw("settings", "reset", key, "--yes").returncode != 0, f"A command may reset {key}")
        expect(s.run("settings", "get", key)["value"] is listed[key]["value"], f"A command changed {key}")
    experiments = s.run("experiments", "list")["experiments"]
    if experiments:
        first = experiments[0]["id"]
        expect(s.run("experiments", "set", first, "on")["experiment"]["enabled"], "The experiment is still off")
        s.run("experiments", "set", first, "off")
    s.run("cleanup", "preview", "history")


def models(s):
    listed = s.run("models", "list", "--all")["models"]
    expect(any(m["id"] == SPEECH_MODEL for m in listed) and any(m["location"] == "cloud" for m in listed), "The model list is incomplete")
    s.run("models", "show", SPEECH_MODEL)
    s.run("models", "pin", SPEECH_MODEL)
    expect(s.run("models", "show", SPEECH_MODEL)["model"]["pinned"], "The model is not pinned")
    s.run("models", "unpin", SPEECH_MODEL)
    s.run("models", "show", "no such model", code=4, error="not_found")
    s.run("models", "download", "no such model", code=4, error="not_found")
    s.run("models", "unload")
    cloud = next(m["id"] for m in listed if m["location"] == "cloud")
    s.run("models", "test", cloud, code=5, error="setup_required")


def keys(s):
    """The secret goes in over stdin and never comes out, in a reply or in the log."""
    s.secret = "sk-fixture-" + secrets.token_hex(16)
    saved = s.run("keys", "set", "openai", "--for", "refinement", stdin=s.secret + "\n")
    expect(saved["state"] == "saved", "The key was not saved")
    expect(any(k["id"] == saved["id"] and k["state"] == "saved" for k in s.run("keys", "list")["keys"]), "keys list misses the key")
    s.run("keys", "set", "openai", s.secret, code=2, error="invalid_argument")
    s.run("keys", "remove", "openai", "--for", "refinement", code=8, error="confirmation_required")
    s.run("keys", "remove", "openai", "--for", "refinement", "--yes")
    expect(all(k["id"] != saved["id"] or k["state"] == "missing" for k in s.run("keys", "list")["keys"]), "The key is still saved")


def refinement(s, port):
    s.run("refine", "um hello", code=5, error="setup_required")
    s.run("refinement", "providers")
    custom = s.run("refinement", "set", "--provider", "openAICompatible", "--base-url", f"http://127.0.0.1:{port}/v1",
                   "--model", "fixture-model", "--minimum-words", "0")
    expect(custom["model"] == "fixture-model", f"The custom server was not saved: {custom}")
    s.run("refinement", "show")
    s.run("refinement", "models")
    Provider.answer = SAMPLE_REFINED
    try:
        expect(s.run("refinement", "test", "--text", SAMPLE)["text"] == SAMPLE_REFINED, "refinement test returned something else")
    finally:
        Provider.answer = REFINED
    lost = s.run("refinement", "test", "--text", SAMPLE, code=1, error="internal")
    expect("left out most of the text" in lost["message"], f"A lost text was not explained: {lost}")
    expect(s.run("refine", "-", "--profile", "Interviews", stdin="um hello there everyone")["text"] == REFINED, "refine returned something else")
    s.run("refinement", "load", code=1, error="unsupported")
    s.run("refinement", "unload", code=1, error="unsupported")


def dictionary(s):
    entry = s.run("dictionary", "add", "Kubernetes", "--misheard", "cooper netties")["entry"]
    s.run("dictionary", "edit", entry["id"], "--case-sensitive")
    expect(any(e["term"] == "Kubernetes" and e["caseSensitive"] for e in s.run("dictionary", "list")["entries"]), "The entry was not saved")
    target = s.work / "dictionary.json"
    s.run("dictionary", "export", "--output", target)
    s.run("dictionary", "remove", "Kubernetes", "--yes")
    s.run("dictionary", "import", target, "--on-conflict", "skip")
    expect(any(e["term"] == "Kubernetes" for e in s.run("dictionary", "list")["entries"]), "import did not restore the entry")


def history(s, audio):
    listed = s.run("history", "list", "--limit", "5")
    expect(listed["total"] == 160 and len(listed["dictations"]) == 5, f"History has {listed['total']} entries")
    first, last = listed["dictations"][0]["id"], listed["dictations"][-1]["id"]
    s.run("history", "show", first)
    expect(s.run("history", "search", "report", "--limit", "1")["total"] > 0, "search found nothing")
    target = s.work / "history.csv"
    s.run("history", "export", "--format", "csv", "--output", target)
    expect(target.stat().st_size > 1000, "history export is too short")
    s.run("history", "audio", first, "--output", s.work / "dictation.wav")
    expect((s.work / "dictation.wav").read_bytes()[:4] == b"RIFF", "history audio wrote no recording")
    s.run("history", "delete", last, code=8, error="confirmation_required")
    s.run("history", "delete", last, "--yes")
    expect(s.run("history", "list", "--limit", "1")["total"] == 159, "The entry is still there")


def recording(s):
    """Nothing here may open a microphone: the second switch is off."""
    s.run("dictate", "start", code=3, error="recording_disabled")
    s.run("record", "start", code=3, error="recording_disabled")
    s.run("record", "status")
    s.run("record", "sources")
    expect(s.run("record", "drafts")["drafts"] == [], "There are recording drafts")
    s.run("record", "recover", code=4, error="not_found")
    s.run("dictate", "recordings", "list")
    s.run("dictate", "recordings", "retry", code=4, error="not_found")
    s.run("dictate", "recordings", "discard", "none", "--yes", code=4, error="not_found")
    expect(s.run("dictate", "last")["delivered"] is False, "dictate last is not the fixture's last entry")
    for words in (("dictate", "stop"), ("dictate", "cancel"), ("record", "stop")):
        process = s.raw(*words, "--json")
        expect(process.returncode in (0, 4), f"`{' '.join(words)}` with nothing running exited with {process.returncode}: {process.stdout}")
        s.used.add(" ".join(words))


def own_result(s, audio, model_root):
    """The same file through the app's own import, in separate data."""
    data = s.root / "own"
    data.mkdir()
    subprocess.run([s.binary, "--e2e-local", data, "--e2e-action", "media", "--e2e-audio", audio,
                    "--e2e-media-model", "senseVoiceMultilingual", "--e2e-language", "en", "--e2e-speakers", "off"],
                   env=s.env | {"GLYVOX_E2E_MODEL_ROOT": str(model_root)}, capture_output=True, timeout=300)
    report = json.loads((data / "result.json").read_text())
    expect(report["status"] == "passed", f"The app's own import failed: {report.get('error') or report.get('documentIssue')}")
    return report["text"]


def transcription(s, audio, own):
    s.run("models", "use", SPEECH_MODEL, "--language", "en")
    expect(s.run("models", "show", SPEECH_MODEL)["model"]["installed"], "The cloned model is not installed")
    s.run("models", "load", SPEECH_MODEL)
    folder = s.work / "recordings/week 1"
    folder.mkdir(parents=True)
    shutil.copy(audio, folder / "first.wav")
    shutil.copy(audio, folder.parent / "second.wav")
    output = s.work / "out"
    data = s.run("transcribe", "recordings", "--recursive", "--no-refine", "--format", "txt,srt,vtt,json", "--output-dir", output)
    items = data["job"]["items"]
    expect([i["state"] for i in items] == ["done", "done"], f"The folder did not finish: {items}")
    files = sorted(p.relative_to(output).as_posix() for p in output.rglob("*") if p.is_file())
    expect(files == sorted(f"{n}.{e}" for n in ("second", "week 1/first") for e in ("txt", "srt", "vtt", "json")), f"transcribe wrote {files}")
    written = (output / "second.txt").read_text().strip()
    expect(written == own.strip(), f"The command wrote {written!r}; the app's own import has {own!r}")
    expect("-->" in (output / "second.srt").read_text(), "The subtitles have no times")
    expect((output / "second.vtt").read_text().startswith("WEBVTT"), "The vtt file has no header")
    s.run("transcribe", "recordings/second.wav", "--no-refine", "--output-dir", output, code=2, error="invalid_argument")

    (s.work / "broken.wav").write_bytes(b"not audio")
    process = s.raw("transcribe", "broken.wav", "recordings/second.wav", "--no-refine", "--json")
    expect(process.returncode == 7, f"A file that failed must exit with 7, not {process.returncode}: {process.stdout}{process.stderr}")
    partly = json.loads(process.stdout)["data"]["job"]["id"]
    expect(s.run("jobs", "show", partly[:8])["job"]["id"] == partly, "jobs show did not find the job")
    s.run("jobs", "retry", partly)
    s.raw("jobs", "wait", partly, "--json")

    named = folder.parent / "訪談 第一集.wav"
    shutil.copy(audio, named)
    job = s.run("transcribe", named, "--no-refine", "--timestamps", "--detach")["job"]["id"]
    s.run("jobs", "wait", job, "--timeout", "120", "--format", "srt,txt", "--output-dir", s.work / "waited")
    collected = sorted(p.name for p in (s.work / "waited").iterdir())
    expect(collected == ["訪談 第一集.srt", "訪談 第一集.txt"], f"jobs wait wrote {collected}")
    s.run("jobs", "export", job, "--format", "srt", "--output-dir", s.work / "job")
    expect(list((s.work / "job").glob("*.srt")), "jobs export wrote nothing")
    stopped = s.run("transcribe", "recordings/second.wav", "recordings/week 1/first.wav", "--no-refine", "--detach")["job"]["id"]
    state = s.run("jobs", "cancel", stopped)["job"]["state"]
    if state == "cancelled":
        s.run("jobs", "resume", stopped)
        s.run("jobs", "wait", stopped)
    else:
        s.run("jobs", "resume", stopped, code=2, error="invalid_argument")
    expect(s.run("jobs", "list")["jobs"], "jobs list is empty")
    s.run("jobs", "remove", stopped, "--yes")

    transcript = items[0]["transcript"]
    s.run("transcripts", "list")
    s.run("transcripts", "rename", transcript, "Weekly report")
    shown = s.run("transcripts", "show", "Weekly report", "--timestamps")["transcript"]
    passage = shown["passages"][0]["id"]
    s.run("transcripts", "edit", transcript, passage, "An edited passage.")
    expect("An edited passage." in s.run("transcripts", "show", transcript)["transcript"]["text"], "The edit was not saved")
    expect("An edited passage." not in s.run("transcripts", "show", transcript, "--original")["transcript"]["text"], "The original changed")
    s.run("transcripts", "speakers", transcript, "--add", "Ana", "--assign", f"{passage}=Ana")
    expect(any(p["name"] == "Ana" for p in s.run("transcripts", "speakers", transcript)["speakers"]), "The speaker was not saved")
    s.run("transcripts", "speaker-names", "list")
    s.run("transcripts", "speaker-names", "forget", "--yes")
    s.run("transcripts", "export", transcript, "--format", "txt", "--output-dir", s.work / "transcript")
    s.run("transcripts", "audio", transcript, "--output", s.work / "transcript.wav")
    s.run("transcripts", "transcribe", transcript, "--no-refine")
    expect(s.run("transcripts", "summarize", transcript, "--template", "brief")["summary"]["text"] == REFINED, "The summary is not the server's")
    s.run("transcripts", "delete", transcript, "--yes")
    s.run("transcripts", "show", transcript, code=4, error="not_found")

    dictation = s.run("history", "list", "--limit", "1")["dictations"][0]["id"]
    again = s.run("history", "retranscribe", dictation, "--no-refine")
    expect(again["text"], "retranscribe returned no text")
    s.run("models", "delete", SPEECH_MODEL, code=2, error="invalid_argument")
    interruptions(s, audio)
    s.run("models", "unload", SPEECH_MODEL)
    s.run("models", "use", "apple")
    s.run("models", "delete", SPEECH_MODEL, "--yes")
    expect(not (s.data / "Models" / SPEECH_FOLDER).exists(), "The model's files are still there")
    s.run("models", "cancel", SPEECH_MODEL, code=2, error="invalid_argument")


def interruptions(s, audio):
    """Control-C cancels the job; a killed app picks its job up again."""
    long = s.work / "long.wav"
    with wave.open(str(audio)) as source:
        shape, frames = source.getparams(), source.readframes(source.getnframes())
    copies = int(LONG_SECONDS * shape.framerate * shape.nchannels * shape.sampwidth / len(frames)) + 1
    with wave.open(str(long), "wb") as target:
        target.setparams(shape)
        target.writeframes(frames * copies)
    s.run("models", "use", SPEECH_MODEL, "--language", "en")

    def state(job):
        return s.run("jobs", "show", job)["job"]["state"]

    before = {j["id"] for j in s.run("jobs", "list")["jobs"]}
    process = subprocess.Popen([s.tool, "transcribe", long, "--no-refine", "--json"], cwd=s.work, env=s.env, text=True,
                               stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    started = []

    def running():
        started[:] = [j for j in s.run("jobs", "list")["jobs"] if j["id"] not in before]
        return process.poll() is not None or (started and started[0]["state"] == "running")

    try:
        wait(running, 60, "the job to start")
        expect(process.poll() is None, "The long file finished before Control-C")
        process.send_signal(signal.SIGINT)
        out, err = process.communicate(timeout=30)
    finally:
        if process.poll() is None:
            process.kill()
    s.printed.append(out + err)
    expect(process.returncode == 130, f"Control-C exited with {process.returncode}, not 130: {out}{err}")
    expect(json.loads(out)["error"]["code"] == "cancelled", f"Control-C did not report cancelled: {out}")
    expect(state(started[0]["id"]) == "cancelled", f"Control-C left the job {state(started[0]['id'])}")

    # The same file without an interruption says what the resumed one must hold.
    whole = s.run("transcribe", long, "--no-refine", "--model", SPEECH_MODEL)["job"]["items"][0]["text"]
    expect(len(whole) > len(SENTENCE) * 10, f"The long file has too little text: {whole}")
    job = s.run("transcribe", long, "--no-refine", "--model", SPEECH_MODEL, "--detach")["job"]["id"]
    s.run("models", "use", "apple")
    busy = s.run("models", "delete", SPEECH_MODEL, "--yes", code=6, error="busy")
    expect((s.data / "Models" / SPEECH_FOLDER).is_dir(), f"A model a job needs was deleted: {busy}")
    wait(lambda: state(job) != "queued", 60, "the job to run")
    expect(state(job) == "running", "The long file finished before the app was killed")
    killed = s.pids()
    for pid in killed:
        os.kill(pid, signal.SIGKILL)
    wait(lambda: not set(killed) & set(s.pids()), 20, "the app to be killed")
    item = s.run("jobs", "wait", job, "--timeout", "240")["job"]["items"][0]
    expect(s.pids() and not set(killed) & set(s.pids()), "The next command did not start the app again")
    expect(item["state"] == "done" and item["text"] == whole,
           f"The resumed file has {len(item['text'])} of {len(whole)} characters")


def windows(s):
    for page in next(a["choices"] for c in s.commands if c["command"] == "open" for a in c["arguments"]):
        expect(s.run("open", page)["page"] == page, f"open {page} answered something else")
    total = s.run("history", "list", "--limit", "1")["total"]
    expect(s.run("cleanup", "request", "history")["requested"], "The app did not open its confirmation")
    expect(s.run("history", "list", "--limit", "1")["total"] == total > 0, "cleanup deleted without asking")


def switched_off_again(s):
    s.quit()
    s.switch("commandLineEnabled", False)
    s.run("status", code=3, error="cli_disabled")
    expect(not s.pids(), "The app started again")


def private_log(s, started):
    """No key, transcript or refined text in what the app logged."""
    seconds = int(time.monotonic() - started) + 5
    shown = subprocess.run(["/usr/bin/log", "show", "--last", f"{seconds}s", "--info", "--debug", "--style", "compact", "--predicate",
                            'subsystem BEGINSWITH "com.ixchen.glyvox"'], capture_output=True, text=True, timeout=240).stdout
    for text in (s.secret, REFINED, "design team before noon", "Keep the questions."):
        expect(text not in shown, "The app logged a key or text")
    return len(shown.splitlines())


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--app", required=True, type=Path, help="a Debug build")
    parser.add_argument("--model-root", type=Path, help="a Models folder that holds SenseVoice")
    parser.add_argument("--windows", action="store_true", help="also run commands that open the app's window")
    parser.add_argument("--output", type=Path, help="folder for report.json")
    args = parser.parse_args()
    app = args.app.resolve(strict=True)
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    if not str(info.get("CFBundleIdentifier", "")).startswith("com.ixchen.glyvox.debug"):
        parser.error("Use a Debug build, which can keep its data apart.")
    if not on_startup_disk(app):
        parser.error("Use a build on the startup disk: the command starts the app with `open`, and macOS then asks for access to the other disk.")
    if args.model_root and not (args.model_root / SPEECH_FOLDER).is_dir():
        parser.error(f"{args.model_root} has no SenseVoice model.")

    started = time.monotonic()
    # Foundation names this folder /var, not /private/var, and the settings are found by that name.
    root = Path(tempfile.mkdtemp(prefix="glyvox-cli-"))
    root = Path(str(root.resolve()).removeprefix("/private"))
    server = ThreadingHTTPServer(("127.0.0.1", 0), Provider)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    report = {"status": "failed", "version": info["CFBundleShortVersionString"], "passed": []}
    session = None
    try:
        session = s = Session(app, root)
        audio = root / "speech.wav"
        subprocess.run(["/usr/bin/say", "-o", audio, "--data-format=LEI16@16000", SENTENCE], check=True)
        own = None
        if args.model_root:
            models_folder = s.data / "Models"
            (models_folder / SPEECH_FOLDER).parent.mkdir(parents=True)
            subprocess.run(["/bin/cp", "-cR", args.model_root / SPEECH_FOLDER, models_folder / SPEECH_FOLDER], check=True)
            own = own_result(s, audio, models_folder)
        s.seed(audio)

        steps = [("switch off", lambda: switched_off(s)), ("install", lambda: install(s)),
                 ("switch on", lambda: s.switch("commandLineEnabled", True)),
                 ("connection", lambda: connection(s)), ("profiles", lambda: profiles(s)), ("settings", lambda: settings(s)),
                 ("models", lambda: models(s)), ("keys", lambda: keys(s)), ("refinement", lambda: refinement(s, server.server_port)),
                 ("dictionary", lambda: dictionary(s)), ("history", lambda: history(s, audio)), ("recording", lambda: recording(s))]
        if own is not None:
            steps.append(("transcription", lambda: transcription(s, audio, own)))
        steps.append(("refinement off", lambda: s.run("refinement", "off")))
        if args.windows:
            steps.append(("windows", lambda: windows(s)))
        steps += [("switch off again", lambda: switched_off_again(s)),
                  ("log", lambda: report.update(logLines=private_log(s, started)))]
        failures = []
        for name, step in steps:
            try:
                step()
                report["passed"].append(name)
                print(f"PASS: {name}", flush=True)
            except (Failure, KeyError, IndexError, TypeError, ValueError, OSError, StopIteration, subprocess.SubprocessError) as error:
                failures.append({"step": name, "error": f"{type(error).__name__}: {error}"})
                print(f"FAIL: {name}: {type(error).__name__}: {error}", flush=True)
        if any(s.secret in text for text in s.printed if hasattr(s, "secret")):
            failures.append({"step": "keys", "error": "A command printed the key"})
        missing = [c["command"] for c in s.commands if c["command"] not in s.used]
        # Left out by choice on this run, not forgotten: the options that would run them are off.
        optional = set() if args.windows else {"open", "cleanup request"}
        if own is None:
            optional |= {n for n in missing if n.split()[0] in ("transcribe", "jobs", "transcripts")} | {
                "models use", "models load", "models delete", "models cancel", "history retranscribe"}
        forgotten = sorted(set(missing) - optional)
        if forgotten and not failures:
            failures.append({"step": "coverage", "error": f"Never ran: {', '.join(forgotten)}"})
        report.update(failures=failures, commandsRun=sorted(s.used), unverified=sorted(optional & set(missing)), refusalOnly=NOT_RUN,
                      launchSeconds=getattr(s, "launch_seconds", None), seconds=round(time.monotonic() - started, 1),
                      status="failed" if failures else "passed")
    finally:
        server.shutdown()
        if session:
            for pid in session.pids():
                os.kill(pid, signal.SIGKILL)
        shutil.rmtree(root, ignore_errors=True)
        if args.output:
            args.output.mkdir(parents=True, exist_ok=True)
            (args.output / "report.json").write_text(json.dumps(report, indent=2, ensure_ascii=False) + "\n")
    if report["unverified"]:
        print(f"Unverified on this run: {', '.join(report['unverified'])}")
    print(f"{report['status'].upper()}: {len(report['commandsRun'])} of {len(session.commands)} commands in {report['seconds']} s")
    return 0 if report["status"] == "passed" else 1


if __name__ == "__main__":
    sys.exit(main())
