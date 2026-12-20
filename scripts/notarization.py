"""Developer ID signing and Apple notarization for release artifacts.

Xcode signs the app and the frameworks it embeds, but leaves helper programs inside
them (Sparkle's Autoupdate, Updater.app and XPC services) with the ad-hoc signature
they shipped with, which Apple's notary service rejects. `sign_app` signs every piece
of code from the inside out; `notarize` submits an app or DMG and staples the ticket.

Credentials stay on the release Mac. GLYVOX_NOTARY_CONFIG (default
~/.config/glyvox/notary.json) is a JSON file with KEY_ID and ISSUER_ID of an App Store
Connect API key; its .p8 is read by notarytool from ~/.appstoreconnect/private_keys.
Nothing here prints them, including in errors.
"""
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile
import time

from release_signing import command, validate_runtime

CONFIG = "~/.config/glyvox/notary.json"
KEYS = "~/.appstoreconnect/private_keys"
COMMAND = "Contents/Helpers/glyvox"
BUNDLES = (".app", ".framework", ".xpc", ".appex")
MACH_O = {bytes.fromhex(magic) for magic in ("cffaedfe", "cefaedfe", "cafebabe", "cafebabf")}


def is_mach_o(path):
    with path.open("rb") as source:
        return source.read(4) in MACH_O


def bundle_executable(bundle):
    """The main executable codesign seals as part of signing the bundle itself."""
    for info in (bundle / "Contents/Info.plist", bundle / "Resources/Info.plist", bundle / "Info.plist"):
        if info.is_file():
            name = plistlib.loads(info.read_bytes()).get("CFBundleExecutable")
            break
    else:
        raise RuntimeError(f"Nested bundle has no Info.plist: {bundle}")
    folder = bundle / "Contents/MacOS" if (bundle / "Contents").is_dir() else bundle
    return (folder / name).resolve()


def nested_code(app):
    """Every separately signed piece of code inside the app, deepest first."""
    app = Path(app).resolve()
    paths = [path for path in app.rglob("*") if path.resolve() == path]
    bundles = [path for path in paths if path.is_dir() and path.suffix in BUNDLES]
    sealed = {bundle_executable(bundle) for bundle in [app, *bundles]}
    loose = [path for path in paths if path.is_file() and path not in sealed and is_mach_o(path)]
    return sorted(bundles + loose, key=lambda path: (-len(path.parts), str(path)))


def sign_app(app, identity):
    """Sign all code with `identity`, Hardened Runtime and a secure timestamp."""
    tool = Path(app).resolve() / COMMAND
    for code in [*nested_code(app), Path(app)]:
        # Xcode gives a standalone tool an application identifier, a restricted
        # entitlement that only a provisioning profile may grant. The command needs none.
        keep = "identifier" if code == tool else "identifier,entitlements"
        command("codesign", "--force", "--sign", identity, "--options", "runtime", "--timestamp",
                f"--preserve-metadata={keep}", code)


def validate_code_signature(output, team):
    """What Apple's notary service requires of each piece of code."""
    if "Authority=Developer ID Application:" not in output:
        raise RuntimeError("Public distribution requires a Developer ID Application signature")
    if f"TeamIdentifier={team}" not in output.splitlines():
        raise RuntimeError("Code is signed by another team")
    if not re.search(r"^Timestamp=", output, re.MULTILINE):
        raise RuntimeError("Signature has no secure timestamp")


def inspect_code(app, team):
    for code in [*nested_code(app), Path(app)]:
        output = command("codesign", "-d", "--verbose=4", code).stderr.decode()
        try:
            validate_code_signature(output, team)
            validate_runtime(output)
        except RuntimeError as error:
            raise RuntimeError(f"{error}: {code}") from None


def inspect_command(app):
    """The bundled `glyvox` must run where it stands, for this app, with no rights of its own."""
    app = Path(app).resolve()
    tool = app / COMMAND
    if not tool.is_file() or not os.access(tool, os.X_OK):
        raise RuntimeError("The app has no command-line tool")
    if not (app / "Contents/Resources/skills/glyvox/SKILL.md").is_file():
        raise RuntimeError("The app has no agent skill")
    entitlements = command("codesign", "-d", "--entitlements", ":-", tool).stdout
    if entitlements.strip() and plistlib.loads(entitlements):
        raise RuntimeError("The command-line tool must not carry entitlements")
    # `version` answers inside the tool, so this never opens or contacts an app.
    reply = json.loads(command(tool, "version", "--json").stdout)["data"]
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    expected = [info["CFBundleShortVersionString"], info["CFBundleVersion"], info["CFBundleIdentifier"]]
    if [reply["version"], reply["build"], reply["bundleID"]] != expected:
        raise RuntimeError(f"The command-line tool describes another app: {reply}")


def credentials(environ=os.environ):
    path = Path(environ.get("GLYVOX_NOTARY_CONFIG") or CONFIG).expanduser()
    try:
        config = json.loads(path.read_text())
        key_id, issuer = config["KEY_ID"], config["ISSUER_ID"]
    except (OSError, ValueError, KeyError, TypeError):
        raise RuntimeError(f"Notarization needs {path} with KEY_ID and ISSUER_ID; see docs/updates.md") from None
    key = Path(KEYS).expanduser() / f"AuthKey_{key_id}.p8"
    if not key.is_file():
        raise RuntimeError(f"The notarization API key is missing from {KEYS}")
    return ["--key", str(key), "--key-id", key_id, "--issuer", issuer]


def notarytool(*args, login):
    """Run notarytool without ever putting the account's identifiers in an error."""
    result = subprocess.run(["xcrun", "notarytool", *map(str, args), *login], capture_output=True, text=True)
    if result.returncode and not result.stdout.strip():
        message = result.stderr.strip()
        for value in login[1::2]:
            message = message.replace(value, "<redacted>")
        raise RuntimeError(f"notarytool {args[0]} failed: {message}")
    return result.stdout


def check_login():
    """Fail before the long build when Apple would refuse the submission."""
    notarytool("history", "--output-format", "json", login=credentials())


def wait(submission, login, timeout=24 * 3600, pause=60, clock=time.monotonic, sleep=time.sleep):
    """Apple's final answer. A lost connection must not waste a finished build."""
    deadline = clock() + timeout
    while True:
        try:
            result = json.loads(notarytool("info", submission, "--output-format", "json", login=login))
            if result.get("status") != "In Progress":
                return result
        except (RuntimeError, ValueError) as error:
            print(f"Could not read the notarization status, trying again: {error}", flush=True)
        if clock() >= deadline:
            raise RuntimeError(f"Apple has not answered submission {submission} in {timeout // 3600} hours")
        sleep(pause)


def notarize(artifact):
    """Submit an app or DMG, wait for Apple's verdict and staple the ticket."""
    artifact, login = Path(artifact), credentials()
    with tempfile.TemporaryDirectory(prefix="glyvox-notary-") as temporary:
        upload = artifact
        if artifact.suffix == ".app":
            upload = Path(temporary) / f"{artifact.stem}.zip"
            command("ditto", "-c", "-k", "--keepParent", artifact, upload)
        print(f"Submitting {upload.name} to Apple for notarization", flush=True)
        submission = json.loads(notarytool("submit", upload, "--output-format", "json", login=login))["id"]
    print(f"Waiting for Apple's verdict on {submission}", flush=True)
    result = wait(submission, login)
    if result.get("status") != "Accepted":
        log = notarytool("log", submission, login=login)
        raise RuntimeError(f"Apple did not accept {artifact.name} ({result.get('status')}):\n{log}")
    command("xcrun", "stapler", "staple", artifact)
    command("xcrun", "stapler", "validate", artifact)
    print(f"Notarized and stapled {artifact.name} ({submission})", flush=True)
    return submission
