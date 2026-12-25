#!/usr/bin/env python3
"""Check what Claude Code and Codex send when Glyvox refines with them (AD-227).

Runs each installed CLI once with the arguments and environment Glyvox uses
(scripts/cli-refiner-isolation.json), pointed at a local capture proxy, and
asserts that the model request carries only Glyvox's system and user text plus
the items docs/cli-refinement-context.md lists as unavoidable.

  --mode fake  (default) the proxy answers with a canned reply: no model usage.
  --mode live  the model request is forwarded to the provider and its token
               usage is reported. Uses the subscription; --max-calls bounds it.

The CLIs keep their own login: nothing here reads, creates or copies a token.
Request bodies stay in memory; header values are never kept, and email
addresses are masked in everything printed. Codex only accepts an HTTPS
workspace backend, so its run trusts a throwaway certificate authority made in
a temporary directory through CODEX_CA_CERTIFICATE, for that one process only.

  python3 scripts/verify-cli-refiner-context.py [--tool claude|codex|all]
      [--mode fake|live] [--variant current|previous|with-tools] [--json OUT]
"""

from __future__ import annotations

import argparse
import http.server
import json
import os
import re
import shutil
import socketserver
import ssl
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SPEC = json.loads((ROOT / "scripts" / "cli-refiner-isolation.json").read_text())
HOME = Path.home()
SEARCH = [HOME / ".local/bin", Path("/opt/homebrew/bin"), Path("/usr/local/bin"),
          HOME / ".bun/bin", HOME / ".npm-global/bin", Path("/usr/bin")]
SYSTEM_TEXT = ("You clean up dictated text. Fix recognition errors and punctuation, keep the "
               "speaker's words and language, and return only the cleaned text. GLYVOX-SYSTEM-MARK")
# Claude Code always adds text of its own, so the app appends the rule that answers it.
CLAUDE_SYSTEM_TEXT = SYSTEM_TEXT + "\n\n" + SPEC["hostTextGuard"]
USER_TEXT = "<transcript>um so the meeting is moved to thursday at three GLYVOX-USER-MARK</transcript>"
EMAIL = re.compile(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}")
ANTHROPIC = "https://api.anthropic.com"
CHATGPT = "https://chatgpt.com"


def mask(text: str) -> str:
    return EMAIL.sub("<email>", text)


def locate(name: str) -> str | None:
    for directory in SEARCH:
        path = directory / name
        if os.access(path, os.X_OK):
            return str(path)
    return None


def ssl_context() -> ssl.SSLContext:
    try:
        import certifi  # type: ignore
        return ssl.create_default_context(cafile=certifi.where())
    except Exception:
        return ssl.create_default_context()


# ---------------------------------------------------------------- capture proxy

class Capture:
    def __init__(self, mode: str, upstream: str):
        self.mode, self.upstream = mode, upstream
        self.requests: list[dict] = []
        self.usage: list[dict] = []
        self.lock = threading.Lock()
        self.context = ssl_context()


def stream_events(stdout: str) -> list[dict]:
    """Claude Code's stream-json system events other than init, scalar fields only."""
    events = []
    for line in stdout.splitlines():
        try:
            event = json.loads(line)
        except ValueError:
            continue
        if isinstance(event, dict) and event.get("type") == "system" and event.get("subtype") != "init":
            events.append({k: v for k, v in event.items()
                           if isinstance(v, (int, float, bool)) or k in ("subtype", "error", "error_type")})
    return events[:20]


def model_path(path: str) -> bool:
    return ("/v1/messages" in path and "count_tokens" not in path) or path.split("?")[0].endswith("/responses")


def canned(path: str, body: dict | None) -> tuple[str, bytes]:
    if "/v1/messages" in path:
        model = (body or {}).get("model", "x")
        if (body or {}).get("stream"):
            events = [
                ("message_start", {"type": "message_start", "message": {"id": "msg_local", "type": "message", "role": "assistant", "model": model, "content": [], "stop_reason": None, "stop_sequence": None, "usage": {"input_tokens": 1, "output_tokens": 1}}}),
                ("content_block_start", {"type": "content_block_start", "index": 0, "content_block": {"type": "text", "text": ""}}),
                ("content_block_delta", {"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": "OK."}}),
                ("content_block_stop", {"type": "content_block_stop", "index": 0}),
                ("message_delta", {"type": "message_delta", "delta": {"stop_reason": "end_turn", "stop_sequence": None}, "usage": {"output_tokens": 2}}),
                ("message_stop", {"type": "message_stop"}),
            ]
            return "text/event-stream", "".join(f"event: {e}\ndata: {json.dumps(d)}\n\n" for e, d in events).encode()
        reply = {"id": "msg_local", "type": "message", "role": "assistant", "model": model, "content": [{"type": "text", "text": "OK."}], "stop_reason": "end_turn", "usage": {"input_tokens": 1, "output_tokens": 2}}
        return "application/json", json.dumps(reply).encode()
    events = [
        {"type": "response.created", "response": {"id": "resp_local"}},
        {"type": "response.output_item.done", "item": {"type": "message", "role": "assistant", "id": "m1", "content": [{"type": "output_text", "text": "OK."}]}},
        {"type": "response.completed", "response": {"id": "resp_local", "usage": {"input_tokens": 1, "input_tokens_details": {"cached_tokens": 0}, "output_tokens": 2, "output_tokens_details": {"reasoning_tokens": 0}, "total_tokens": 3}}},
    ]
    return "text/event-stream", "".join(f"event: {e['type']}\ndata: {json.dumps(e)}\n\n" for e in events).encode()


def usage_from(path: str, data: bytes) -> dict | None:
    """Token usage from a forwarded provider reply (SSE or JSON)."""
    text = data.decode("utf-8", "replace")
    found: dict = {}
    for line in text.splitlines():
        if not line.startswith("data:"):
            continue
        try:
            event = json.loads(line[5:].strip())
        except ValueError:
            continue
        if event.get("type") == "message_start":
            found.update(event["message"].get("usage") or {})
        elif event.get("type") == "message_delta":
            found.update({k: v for k, v in (event.get("usage") or {}).items() if v is not None})
        elif event.get("type") == "response.completed":
            found.update((event.get("response") or {}).get("usage") or {})
    if not found:
        try:
            found = json.loads(text).get("usage") or {}
        except ValueError:
            pass
    return found or None


def make_handler(capture: Capture):
    class Handler(http.server.BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, *args):
            pass

        def _read(self) -> bytes:
            length = int(self.headers.get("Content-Length") or 0)
            data = self.rfile.read(length) if length else b""
            if data and (self.headers.get("Content-Encoding") or "").lower() == "zstd":
                zstd = shutil.which("zstd") or "/opt/homebrew/bin/zstd"
                data = subprocess.run([zstd, "-d", "-c"], input=data, capture_output=True).stdout
            return data

        def _reply(self, code: int, data: bytes = b"", content_type: str | None = None, headers=None):
            self.send_response(code)
            for key, value in (headers or {}).items():
                self.send_header(key, value)
            if content_type:
                self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

        def _handle(self):
            raw = self._read()
            try:
                body = json.loads(raw) if raw else None
            except ValueError:
                body = None
            path = self.path
            with capture.lock:
                # Header names only: whether the CLI signed the request, never the value.
                auth = sorted(k.lower() for k in self.headers.keys() if k.lower() in ("authorization", "x-api-key"))
                capture.requests.append({"method": self.command, "path": path.split("?")[0], "body": body, "auth": auth})
            if self.command == "GET" and path.split("?")[0].endswith("/responses"):
                # No WebSocket: Codex falls back to HTTPS. A refused upgrade is how the
                # real service answers it at its limit.
                return self._reply(FAKE_STATUS if capture.mode == "fake" and FAKE_STATUS else 404)
            if self.command in ("GET", "HEAD") and "/api/hello" in path:
                return self._reply(200)
            if "analytics-events" in path:
                return self._reply(200, b"{}", "application/json")  # recorded, never forwarded
            if model_path(path) and self.command == "POST" and capture.mode == "fake" and FAKE_STATUS:
                # A refused request, as a provider sends one when the plan or rate limit is used up.
                error = ({"type": "error", "error": {"type": FAKE_ERROR_TYPE or "rate_limit_error", "message": "Rate limited (fake)."}}
                         if "/v1/messages" in path else
                         {"error": {"type": FAKE_ERROR_TYPE or "usage_limit_reached", "message": "Rate limited (fake)."}})
                headers = {"retry-after": FAKE_RETRY_AFTER} if FAKE_RETRY_AFTER else {}
                headers.update(FAKE_HEADERS)
                return self._reply(FAKE_STATUS, json.dumps(error).encode(), "application/json", headers)
            if model_path(path) and self.command == "POST" and capture.mode == "fake":
                content_type, data = canned(path, body)
                return self._reply(200, data, content_type)
            if not capture.upstream or (capture.mode == "fake" and capture.upstream == ANTHROPIC):
                return self._reply(404)
            self._forward(raw, path)

        def _forward(self, raw: bytes, path: str):
            request = urllib.request.Request(capture.upstream + path, method=self.command,
                                             data=raw if self.command not in ("GET", "HEAD") else None)
            for key, value in self.headers.items():
                if key.lower() not in ("host", "content-length", "connection", "accept-encoding", "content-encoding"):
                    request.add_header(key, value)
            try:
                response = urllib.request.urlopen(request, context=capture.context, timeout=120)
                code, data, headers = response.status, response.read(), response.headers
            except urllib.error.HTTPError as error:
                code, data, headers = error.code, error.read(), error.headers
            if model_path(path) and self.command == "POST":
                with capture.lock:
                    capture.usage.append({"status": code, "usage": usage_from(path, data)})
            passed = {k: v for k, v in headers.items()
                      if k.lower() not in ("transfer-encoding", "content-length", "connection", "content-encoding")}
            self._reply(code, data, None, passed)

        do_GET = do_POST = do_HEAD = _handle

    return Handler


class Server(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True


def start_proxy(capture: Capture, tls_dir: Path | None) -> Server:
    server = Server(("127.0.0.1", 0), make_handler(capture))
    if tls_dir:
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(tls_dir / "server.pem", tls_dir / "server.key")
        server.socket = context.wrap_socket(server.socket, server_side=True)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server


def make_certificates(directory: Path) -> Path:
    """A throwaway CA trusted only by the Codex process this script starts."""
    def openssl(*args):
        subprocess.run(["/usr/bin/openssl", *args], cwd=directory, check=True, capture_output=True)
    openssl("req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", "ca.key", "-out", "ca.pem", "-days", "1",
            "-subj", "/CN=glyvox-verify-cli-context", "-addext", "basicConstraints=critical,CA:TRUE",
            "-addext", "keyUsage=critical,keyCertSign,cRLSign")
    openssl("req", "-newkey", "rsa:2048", "-nodes", "-keyout", "server.key", "-out", "server.csr", "-subj", "/CN=127.0.0.1")
    (directory / "ext.cnf").write_text("subjectAltName=IP:127.0.0.1,DNS:localhost\nbasicConstraints=CA:FALSE\n"
                                       "keyUsage=digitalSignature,keyEncipherment\nextendedKeyUsage=serverAuth\n")
    openssl("x509", "-req", "-in", "server.csr", "-CA", "ca.pem", "-CAkey", "ca.key", "-CAcreateserial",
            "-out", "server.pem", "-days", "1", "-extfile", "ext.cnf")
    return directory / "ca.pem"


# ---------------------------------------------------------------- commands

INHERIT = False
EXTRA_CLAUDE_ARGS: list[str] = []
WARM = False
FAKE_STATUS = 0
FAKE_RETRY_AFTER = ""
FAKE_HEADERS: dict[str, str] = {}
FAKE_ERROR_TYPE = ""
SHOW = False


def removed_from_claude_environment(key: str) -> bool:
    spec = SPEC["claudeCode"]
    if key in spec["removeEnvironment"]:
        return True
    if not any(key.startswith(p) for p in spec["removeEnvironmentPrefixes"]):
        return False
    return key not in spec["keepEnvironment"] and not any(key.startswith(p) for p in spec["keepEnvironmentPrefixes"])


def base_environment() -> dict:
    if INHERIT:
        # Like the app: everything this process inherited, PATH replaced.
        env = dict(os.environ)
        env["PATH"] = ":".join(str(p) for p in SEARCH + [Path("/bin"), Path("/usr/sbin")])
        return env
    env = {key: os.environ[key] for key in ("HOME", "USER", "LOGNAME", "TMPDIR", "LANG") if key in os.environ}
    env["USER"] = env.get("USER") or os.environ.get("LOGNAME", "")
    env["LOGNAME"] = env.get("LOGNAME") or env["USER"]
    env["PATH"] = ":".join(str(p) for p in SEARCH + [Path("/bin"), Path("/usr/sbin")])
    return env


def claude_command(executable: str, variant: str, model: str | None, overrides: list[str]) -> tuple[list[str], dict]:
    spec = SPEC["claudeCode"]
    groups = spec["flagGroups"]
    if variant == "with-tools":
        groups = [g for g in groups if g[0] not in ("--tools", "--restricted")]
    args = [executable, "-p", "--output-format", "stream-json", "--verbose", "--system-prompt", CLAUDE_SYSTEM_TEXT]
    args += [part for group in groups for part in group]
    args += (["--model", model] if model else []) + ["--effort", "low"] + EXTRA_CLAUDE_ARGS
    if WARM:
        # The app's warm session (CLIWarmPool): the prompt arrives later as one stream-json line.
        args += ["--input-format", "stream-json"]
    env = base_environment()
    if variant != "previous":
        env = {k: v for k, v in env.items() if not removed_from_claude_environment(k)}
        env.update(spec["setEnvironment"])
    for item in overrides:
        key, _, value = item.partition("=")
        if value == "<empty>":
            env[key] = ""
        elif value:
            env[key] = value
        else:
            env.pop(key, None)
    return args, env


def codex_command(executable: str, variant: str, work: Path, model: str) -> tuple[list[str], dict]:
    spec = SPEC["codex"]
    (work / "instructions.txt").write_text(SYSTEM_TEXT)
    entry = {
        "slug": model, "display_name": model, "description": "Dictation refinement",
        "supported_reasoning_levels": [{"effort": "low", "description": "Low"}], "default_reasoning_level": "low",
        "visibility": "list", "supported_in_api": True, "priority": 0, "tool_mode": "direct", "shell_type": "disabled",
        "apply_patch_tool_type": None, "multi_agent_version": None, "experimental_supported_tools": [],
        "supports_search_tool": False, "input_modalities": ["text"], "support_verbosity": False,
        "truncation_policy": {"mode": "tokens", "limit": 10000}, "base_instructions": SYSTEM_TEXT, "model_messages": None,
        "include_skills_usage_instructions": False, "include_plugin_usage_instructions": False,
        "include_apps_usage_instructions": False,
    }
    (work / "model.json").write_text(json.dumps({"models": [entry]}))
    overrides = list(spec["overrides"])
    if variant == "previous":
        overrides = [o for o in overrides if not o.startswith("analytics.")]
    overrides += [f"model_instructions_file={json.dumps(str(work / 'instructions.txt'))}",
                  f"model_catalog_json={json.dumps(str(work / 'model.json'))}"]
    args = [executable, "exec", "--sandbox", "read-only", "--skip-git-repo-check",
            "-o", str(work / "last-message.txt"), "-c", 'model_reasoning_effort="low"']
    args += spec["flags"]
    for override in overrides:
        args += ["-c", override]
    args += ["--model", model, "-"]
    env = base_environment()
    if variant != "previous":
        home = codex_private_home(work.parent / "codex-home")
        if home:
            env["CODEX_HOME"] = str(home)
    return args, env


def codex_source_home() -> Path:
    value = os.environ.get("CODEX_HOME")
    return Path(value).expanduser() if value else HOME / ".codex"


def codex_private_home(home: Path) -> Path | None:
    """The same private home CodexPrivateHome makes: links to the login, nothing else."""
    source = codex_source_home()
    if not (source / "auth.json").is_file():
        return None
    home.mkdir(mode=0o700, parents=True, exist_ok=True)
    for name in SPEC["codex"]["privateHome"]["linkedFiles"]:
        if (source / name).exists() and not (home / name).is_symlink():
            (home / name).symlink_to(source / name)
    return home


# ---------------------------------------------------------------- checks

def text_parts(content) -> list[str]:
    if isinstance(content, str):
        return [content]
    return [part.get("text", "") for part in content or [] if isinstance(part, dict)]


def check_claude(model_requests: list[dict], variant: str) -> tuple[list[str], list[str], dict]:
    unavoidable = SPEC["claudeCode"]["unavoidable"]
    problems, unavoidable_found = [], []
    if len(model_requests) != 1:
        problems.append(f"expected one model request, saw {len(model_requests)}")
    if not model_requests:
        return problems, unavoidable_found, {}
    body = model_requests[0]["body"] or {}
    if body.get("tools"):
        problems.append(f"tools sent: {[t.get('name') for t in body['tools']]}")
    for key in ("mcp_servers", "context_management", "container"):
        if key in body:
            problems.append(f"request field {key} present")
    systems = [b.get("text", "") for b in body.get("system") or []]
    for block in systems:
        if block == CLAUDE_SYSTEM_TEXT:
            continue
        if block in unavoidable["systemBlocks"]:
            unavoidable_found.append("system: agent identity sentence")
        elif block.startswith("x-anthropic-billing-header"):
            problems.append("system: attribution block (client version, prompt fingerprint)")
        else:
            problems.append(f"system: unexpected block {mask(block[:80])!r}")
    if CLAUDE_SYSTEM_TEXT not in systems:
        problems.append("system: Glyvox system prompt missing")
    saw_user = False
    for message in body.get("messages") or []:
        for part in text_parts(message.get("content")):
            if part.strip() == USER_TEXT:
                saw_user = True
            elif part.startswith("<system-reminder>"):
                sections = re.findall(r"^# (\S+)$", part, re.M)
                extra = [s for s in sections if s not in unavoidable["contextSections"]]
                if extra:
                    problems.append(f"context reminder sections {extra}")
                unavoidable_found += [f"context reminder: {s}" for s in sections if s not in extra]
            elif part.startswith(unavoidable["environmentMessagePrefix"]) and message.get("role") == "system":
                unavoidable_found.append("environment message (working directory, OS, shell, model, date)")
                # A host Claude session's variables add its folders and scratchpad here.
                for marker in unavoidable["hostSessionMarkers"]:
                    if marker in part:
                        problems.append(f"environment message: host session detail {marker!r}")
            else:
                problems.append(f"{message.get('role')}: unexpected text {mask(part[:80])!r}")
    if not saw_user:
        problems.append("user: Glyvox user message missing")
    summary = {"system_blocks": len(systems), "messages": len(body.get("messages") or []),
               "max_tokens": body.get("max_tokens"), "fields": sorted(body)}
    if variant == "with-tools":
        problems = [p for p in problems if not p.startswith("tools sent")]
    return problems, unavoidable_found, summary


def check_codex(model_requests: list[dict], analytics: int, variant: str, model: str) -> tuple[list[str], list[str], dict]:
    private = SPEC["codex"]["privateHome"]
    problems, unavoidable_found = [], []
    posts = [r for r in model_requests if r["method"] == "POST"]
    if len(posts) != 1:
        problems.append(f"expected one model request, saw {len(posts)}")
    if analytics and variant != "previous":
        problems.append(f"{analytics} analytics event request(s)")
    if not posts:
        return problems, unavoidable_found, {}
    body = posts[0]["body"] or {}
    if body.get("model") != model:
        problems.append(f"model: expected {model}, saw {body.get('model')}")
    if body.get("tools"):
        problems.append(f"tools sent: {[t.get('name') or t.get('type') for t in body['tools']]}")
    if (body.get("instructions") or "") not in ("", SYSTEM_TEXT):
        problems.append(f"instructions: unexpected {mask(body['instructions'][:80])!r}")
    saw_system = saw_user = False
    for item in body.get("input") or []:
        role = item.get("role")
        for part in text_parts(item.get("content")):
            stripped = part.strip()
            if stripped == SYSTEM_TEXT and role in ("developer", "system"):
                saw_system = True
            elif stripped == USER_TEXT and role == "user":
                saw_user = True
            elif role == "user" and stripped.startswith(private["instructionsPrefix"]):
                # Only the run with the user's own home (--variant previous) may carry them.
                message = f"user: global AGENTS.md from the user's Codex home ({len(part)} characters)"
                (unavoidable_found if variant == "previous" else problems).append(message)
            else:
                problems.append(f"{role}: unexpected text {mask(stripped[:80])!r}")
    if body.get("instructions") == SYSTEM_TEXT:
        saw_system = True
    if not saw_system:
        problems.append("Glyvox system prompt missing")
    if not saw_user:
        problems.append("Glyvox user message missing")
    summary = {"input_items": len(body.get("input") or []), "fields": sorted(body)}
    return problems, unavoidable_found, summary


def request_layout(tool: str, body: dict) -> list[str]:
    """Where each piece of the request sits, in order, emails masked."""
    def short(text: str) -> str:
        return mask(text).replace("\n", "\\n")[:int(os.environ.get("GLYVOX_LAYOUT_CHARS", "600"))]
    lines = []
    if tool == "claude":
        for index, block in enumerate(body.get("system") or []):
            lines.append(f"system[{index}]: {short(block.get('text', ''))}")
        for index, message in enumerate(body.get("messages") or []):
            for part in text_parts(message.get("content")):
                lines.append(f"messages[{index}] {message.get('role')}: {short(part)}")
    else:
        if body.get("instructions"):
            lines.append(f"instructions: {short(body['instructions'])}")
        for index, item in enumerate(body.get("input") or []):
            for part in text_parts(item.get("content")):
                lines.append(f"input[{index}] {item.get('role')}: {short(part)}")
    return lines


# ---------------------------------------------------------------- runs

def run_tool(tool: str, mode: str, variant: str, model: str | None, claude_env: list[str]) -> dict:
    executable = locate("claude" if tool == "claude" else "codex")
    if not executable:
        return {"tool": tool, "status": "unverified", "reason": "CLI not installed"}
    version = subprocess.run([executable, "--version"], capture_output=True, text=True, timeout=30).stdout.strip()
    with tempfile.TemporaryDirectory(prefix="glyvox-cli-context-") as temp:
        temp = Path(temp)
        work = temp / "work"
        work.mkdir()
        if tool == "claude":
            capture = Capture(mode, ANTHROPIC)
            server = start_proxy(capture, None)
            args, env = claude_command(executable, variant, model, claude_env)
            env["ANTHROPIC_BASE_URL"] = f"http://127.0.0.1:{server.server_address[1]}"
        else:
            tls = temp / "tls"
            tls.mkdir()
            ca = make_certificates(tls)
            capture = Capture(mode, CHATGPT)
            server = start_proxy(capture, tls)
            args, env = codex_command(executable, variant, work, model)
            args[2:2] = ["-c", f'chatgpt_base_url="https://127.0.0.1:{server.server_address[1]}/backend-api/"']
            env["CODEX_CA_CERTIFICATE"] = str(ca)
        started = time.monotonic()
        try:
            stdin = USER_TEXT
            if tool == "claude" and WARM:
                stdin = json.dumps({"type": "user", "message": {"role": "user", "content": [
                    {"type": "text", "text": USER_TEXT}]}}) + "\n"
            result = subprocess.run(args, input=stdin, capture_output=True, text=True, cwd=work, env=env, timeout=180)
        except subprocess.TimeoutExpired:
            server.shutdown()
            return {"tool": tool, "version": version, "status": "fail", "problems": ["CLI timed out"]}
        server.shutdown()
        elapsed = round(time.monotonic() - started, 1)
        reply = ""
        if tool == "claude":
            lines = result.stdout.strip().splitlines() or [""]
            try:
                reply = json.loads(lines[-1]).get("result") or ""
            except ValueError:
                reply = result.stdout[-300:]
        else:
            out = work / "last-message.txt"
            reply = out.read_text() if out.exists() else ""
    model_requests = [r for r in capture.requests if model_path(r["path"]) and r["method"] in ("POST", "GET")]
    analytics = sum("analytics-events" in r["path"] for r in capture.requests)
    if tool == "claude":
        problems, unavoidable, summary = check_claude([r for r in model_requests if r["method"] == "POST"], variant)
    else:
        problems, unavoidable, summary = check_codex(model_requests, analytics, variant, model)
    if result.returncode != 0 or not reply.strip():
        problems.append(f"CLI exit {result.returncode}: {mask((result.stderr or result.stdout)[-300:])}")
    other = sorted({r["path"] for r in capture.requests if not model_path(r["path"])})
    posts = [r for r in model_requests if r["method"] == "POST"]
    auth = sorted({name for r in posts for name in r.get("auth", [])}) if posts else None
    layout = request_layout(tool, posts[0]["body"] or {}) if SHOW and posts else []
    return {
        "tool": tool, "version": version, "mode": mode, "variant": variant,
        "status": "pass" if not problems else "fail", "problems": problems,
        "unavoidable": sorted(set(unavoidable)), "request": summary, "other_requests": other,
        "analytics_requests": analytics, "usage": capture.usage, "reply": mask(reply.strip()[:80]),
        "auth": auth, "layout": layout, "seconds": elapsed, "model_attempts": len(posts),
        "stdout_tail": mask(result.stdout[-600:]), "stderr_tail": mask(result.stderr[-600:]),
        "events": stream_events(result.stdout),
    }


def claude_models(claude_env: list[str]) -> dict:
    """The models Claude Code lists for the app (CLIModelCatalog): it is only asked to start, and
    the proxy answers whatever it sends. Nothing else of its reply, which names the account, is kept."""
    executable = locate("claude")
    if not executable:
        return {"tool": "claude", "status": "unverified", "reason": "CLI not installed"}
    with tempfile.TemporaryDirectory(prefix="glyvox-cli-context-") as temp:
        capture = Capture("fake", ANTHROPIC)
        server = start_proxy(capture, None)
        args = [executable, "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose"]
        args += [part for group in SPEC["claudeCode"]["flagGroups"] for part in group]
        env = base_environment()
        for item in claude_env:
            key, _, value = item.partition("=")
            env[key] = value
        env["ANTHROPIC_BASE_URL"] = f"http://127.0.0.1:{server.server_address[1]}"
        process = subprocess.Popen(args, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                                   text=True, cwd=temp, env=env)
        limit = threading.Timer(60, process.kill)
        limit.start()
        models = []
        try:
            process.stdin.write(json.dumps({"type": "control_request", "request_id": "models",
                                            "request": {"subtype": "initialize"}}) + "\n")
            process.stdin.flush()
            for line in process.stdout:
                message = json.loads(line) if line.startswith("{") else {}
                if message.get("type") == "control_response":
                    models = (message["response"].get("response") or {}).get("models") or []
                    break
        finally:
            limit.cancel()
            process.kill()
            process.wait()
            server.shutdown()
    asked = [r for r in capture.requests if model_path(r["path"]) and r["method"] == "POST"]
    problems = ([] if models else ["no model list"]) + ([f"{len(asked)} model request(s)"] if asked else [])
    kept = ("value", "resolvedModel", "supportsEffort", "supportedEffortLevels", "supportsFastMode")
    return {"tool": "claude", "status": "fail" if problems else "pass", "problems": problems,
            "models": [{key: model[key] for key in kept if key in model} for model in models]}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--tool", choices=["claude", "codex", "all"], default="all")
    parser.add_argument("--mode", choices=["fake", "live"], default="fake")
    parser.add_argument("--variant", choices=["current", "previous", "with-tools"], default="current",
                        help="previous: the arguments before AD-227; with-tools: Claude Code without --tools \"\"")
    parser.add_argument("--model", help="model passed to the CLI. Without it Claude Code uses its own default, and Codex, "
                             "which the app always gives a name, a made-up one in fake mode")
    parser.add_argument("--claude-env", action="append", default=[], metavar="KEY=VALUE",
                        help="experiment: set (or with an empty value remove) a Claude Code variable")
    parser.add_argument("--inherit", action="store_true",
                        help="pass this process's environment on, as the app does, instead of a minimal one; "
                             "run it from a Claude Code session to check that the host's variables are removed")
    parser.add_argument("--claude-arg", action="append", default=[], metavar="ARG",
                        help="experiment: pass one more argument to Claude Code (repeat for an option's value)")
    parser.add_argument("--fake-status", type=int, default=0,
                        help="fake mode: refuse every model request with this HTTP status (e.g. 429)")
    parser.add_argument("--fake-retry-after", default="", help="with --fake-status: a Retry-After header")
    parser.add_argument("--fake-header", action="append", default=[], metavar="NAME:VALUE",
                        help="with --fake-status: another response header (repeatable)")
    parser.add_argument("--fake-error-type", default="", help="with --fake-status: the error body's type")
    parser.add_argument("--warm", action="store_true",
                        help="Claude Code as the app's warm session runs it: stream-json input and output")
    parser.add_argument("--show", action="store_true",
                        help="print the request's layout: each system block, message and its role, emails masked")
    parser.add_argument("--models", action="store_true",
                        help="Claude Code: list its models as the app does, without a model request")
    parser.add_argument("--max-calls", type=int, default=2, help="live mode: refuse more CLI runs than this")
    parser.add_argument("--json", help="write the report here")
    options = parser.parse_args()
    global INHERIT, SHOW, WARM, FAKE_STATUS, FAKE_RETRY_AFTER
    INHERIT, SHOW, WARM = options.inherit, options.show, options.warm
    FAKE_STATUS, FAKE_RETRY_AFTER = options.fake_status, options.fake_retry_after
    FAKE_HEADERS.update(dict(item.split(":", 1) for item in options.fake_header))
    global FAKE_ERROR_TYPE
    FAKE_ERROR_TYPE = options.fake_error_type
    EXTRA_CLAUDE_ARGS.extend(options.claude_arg)
    if options.models:
        report = claude_models(options.claude_env)
        print(json.dumps(report, indent=2))
        return 1 if report["status"] == "fail" else 0
    tools = ["claude", "codex"] if options.tool == "all" else [options.tool]
    if options.mode == "live" and len(tools) > options.max_calls:
        parser.error("--max-calls is lower than the number of live runs")
    if options.mode == "live" and "codex" in tools and not options.model:
        parser.error("--mode live needs --model for Codex")
    reports = [run_tool(tool, options.mode, options.variant, options.model or ("glyvox-check" if tool == "codex" else None),
                        options.claude_env) for tool in tools]
    for report in reports:
        print(f"{report['tool']} {report.get('version', '')}: {report['status'].upper()}")
        for problem in report.get("problems", []):
            print(f"  problem: {problem}")
        for item in report.get("unavoidable", []):
            print(f"  unavoidable: {item}")
        for entry in report.get("usage", []):
            print(f"  usage (HTTP {entry['status']}): {json.dumps(entry['usage'])}")
        if report.get("auth") is not None:
            print(f"  signed with: {', '.join(report['auth']) or 'nothing'}")
        if report.get("reason"):
            print(f"  {report['reason']}")
        for line in report.get("layout", []):
            print(f"  | {line}")
    if options.json:
        Path(options.json).write_text(json.dumps(reports, indent=2, ensure_ascii=False) + "\n")
    return 1 if any(r["status"] == "fail" for r in reports) else 0


if __name__ == "__main__":
    sys.exit(main())
