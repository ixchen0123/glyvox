"""Fail closed if a release would change the app identity used by macOS privacy grants.

The requirement is captured from Apple's default certificate signature. This
module validates it; it never replaces the app's designated requirement.
"""
from contextlib import contextmanager
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile

POLICY = json.loads(Path(__file__).with_name("release-signing.json").read_text())
# Debug builds and their test fixtures keep the Apple Development certificate, so the
# macOS permissions granted to Glyvox Debug survive. It never signs a release.
DEVELOPMENT = json.loads(Path(__file__).with_name("development-signing.json").read_text())


# Optional JSON on the release Mac: "keychain" and "passwordFile" paths of a dedicated
# keychain that holds the distribution identity (docs/updates.md).
SIGNING_CONFIG = "~/.config/glyvox/signing.json"


def command(*args):
    return subprocess.run([str(a) for a in args], check=True, capture_output=True)


def search_list():
    output = command("security", "list-keychains", "-d", "user").stdout.decode()
    return [line.strip().strip('"') for line in output.splitlines() if line.strip()]


@contextmanager
def release_keychain(environ=os.environ):
    """Make the dedicated release keychain available to codesign while the block runs.

    It stays out of the search list otherwise, and the login keychain and its trust
    settings never change. Without a config the identity must be in a listed keychain.
    """
    config = Path(environ.get("GLYVOX_SIGNING_CONFIG") or SIGNING_CONFIG).expanduser()
    if not config.is_file():
        yield
        return
    try:
        settings = json.loads(config.read_text())
        keychain = str(Path(settings["keychain"]).expanduser().resolve(strict=True))
        password = Path(settings["passwordFile"]).expanduser().read_text().strip()
        # An error must never carry the command line, which holds the password.
        command("security", "unlock-keychain", "-p", password, keychain)
    except (OSError, ValueError, KeyError, TypeError, subprocess.CalledProcessError):
        raise RuntimeError(f"The release keychain named in {config} cannot be unlocked") from None
    listed = search_list()
    if keychain in listed:  # An enclosing release already added it.
        yield
        return
    command("security", "list-keychains", "-d", "user", "-s", *listed, keychain)
    try:
        yield
    finally:
        command("security", "list-keychains", "-d", "user", "-s",
                *[path for path in search_list() if path != keychain])


def preflight(policy=POLICY):
    identities = command("security", "find-identity", "-v", "-p", "codesigning").stdout.decode()
    if policy["certificateSHA1"] not in identities:
        raise RuntimeError("The pinned release signing identity is unavailable or expired. "
                           "Restore its certificate/private key; never fall back to ad-hoc signing.")
    return policy["certificateSHA1"]


def build_settings(identity, policy=POLICY):
    """Command-line signing for release runs; overrides any local xcconfig team."""
    return [f"CODE_SIGN_IDENTITY={identity}", "CODE_SIGN_STYLE=Manual",
            f"DEVELOPMENT_TEAM={policy['teamID']}", "ENABLE_HARDENED_RUNTIME=YES"]


def designated_requirement(app):
    output = command("codesign", "-d", "-r-", app)
    text = (output.stdout + output.stderr).decode()
    match = re.search(r"^designated => (.+)$", text, re.MULTILINE)
    if not match:
        raise RuntimeError("App has no certificate-bound designated requirement (possibly ad-hoc)")
    return match.group(1)


def validate_metadata(metadata):
    if metadata != POLICY:
        raise RuntimeError("Release signing identity differs from the approved policy. "
                           "A signer change requires an explicit permission-migration review.")


def validate_runtime(output):
    flags = re.search(r"flags=0x([0-9a-fA-F]+)", output)
    if not flags or not int(flags.group(1), 16) & 0x10000:
        raise RuntimeError("Release is missing Hardened Runtime; rebuild with ENABLE_HARDENED_RUNTIME=YES")


def inspect_app(app):
    app = Path(app)
    command("codesign", "--verify", "--deep", "--strict", app)
    output = command("codesign", "-d", "--verbose=4", app).stderr.decode()
    if "Signature=adhoc" in output:
        raise RuntimeError("Refusing an ad-hoc release: updates would invalidate macOS permissions")
    validate_runtime(output)
    with (app / "Contents/Info.plist").open("rb") as source:
        info = plistlib.load(source)
    team = re.search(r"^TeamIdentifier=(.+)$", output, re.MULTILINE)
    with tempfile.TemporaryDirectory(prefix="glyvox-certificate-") as temp:
        prefix = Path(temp) / "certificate"
        command("codesign", "-d", "--extract-certificates=" + str(prefix), app)
        leaf = Path(str(prefix) + "0")
        fingerprint = command("openssl", "x509", "-inform", "DER", "-in", leaf,
                              "-noout", "-fingerprint", "-sha1").stdout.decode()
        # Stop well before expiry. Certificate renewal must preserve the old DR.
        command("openssl", "x509", "-inform", "DER", "-in", leaf,
                "-noout", "-checkend", str(30 * 24 * 60 * 60))
    metadata = {
        "bundleID": info.get("CFBundleIdentifier"),
        "teamID": team.group(1) if team else None,
        "certificateSHA1": fingerprint.strip().split("=")[-1].replace(":", "").upper(),
        "designatedRequirement": designated_requirement(app),
    }
    validate_metadata(metadata)
    command("codesign", "--verify", "--strict", "-R", "=" + POLICY["designatedRequirement"], app)
    entitlements = command("codesign", "-d", "--entitlements", ":-", app).stdout
    if entitlements and plistlib.loads(entitlements).get("com.apple.security.get-task-allow"):
        raise RuntimeError("Release must not allow debugger attachment")
    if (app / "Contents/embedded.provisionprofile").exists():
        raise RuntimeError("Release unexpectedly requires a device provisioning profile")
    return metadata


def inspect_dmg(archive):
    with tempfile.TemporaryDirectory(prefix="glyvox-dmg-check-") as temp:
        command("hdiutil", "attach", archive, "-readonly", "-nobrowse", "-mountpoint", temp)
        try:
            apps = list(Path(temp).glob("*.app"))
            if len(apps) != 1:
                raise RuntimeError("Release DMG must contain exactly one app")
            return inspect_app(apps[0])
        finally:
            command("hdiutil", "detach", temp)
