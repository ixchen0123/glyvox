#!/usr/bin/env python3
"""Notarize the signed app, then create its notarized DMG and signed Sparkle appcast.

Sends the app and DMG to Apple's notary service; does not publish anything."""

import argparse
import json
import os
import pathlib
import plistlib
import re
import subprocess
import sys
import urllib.parse
import xml.etree.ElementTree as ET

from appcast_cache import prune
from notarization import inspect_code, notarize
from release_signing import POLICY, inspect_app, inspect_dmg, preflight, release_keychain


def run(*args, capture=False):
    # Sparkle writes each item's date, and the DMG its volume date, in the process's time zone.
    return subprocess.run([str(arg) for arg in args], check=True, text=True, env=os.environ | {"TZ": "UTC"},
                          stdout=subprocess.PIPE if capture else None)


def release_notes_fragment(path):
    """The notes must stay an HTML fragment: a DOCTYPE or body makes Sparkle link instead of embed."""
    text = pathlib.Path(path).read_text()
    if not text.strip():
        raise SystemExit("error: the release notes are empty")
    if re.search(r"<!DOCTYPE|<\s*/?\s*(?:html|body|script)\b", text, re.IGNORECASE):
        raise SystemExit("error: release notes must be an HTML fragment without DOCTYPE, html, body or script")
    return text


def check_embedded_notes(feed_path, build, expected):
    """The signed feed's new item carries the notes as its description."""
    ns = {"sparkle": "http://www.andymatuschak.org/xml-namespaces/sparkle"}
    for item in ET.parse(feed_path).getroot().iter("item"):
        if item.findtext("sparkle:version", namespaces=ns) == build:
            if (item.findtext("description") or "").strip() != expected.strip():
                raise SystemExit("error: the appcast item does not embed the release notes")
            return
    raise SystemExit(f"error: the appcast has no item for build {build}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=pathlib.Path, required=True, help="Release glyvox.app")
    parser.add_argument("--sparkle-bin", type=pathlib.Path, required=True,
                        help="bin directory from the pinned Sparkle distribution")
    parser.add_argument("--download-url-prefix", required=True,
                        help="HTTPS release asset directory, ending with /")
    parser.add_argument("--output", type=pathlib.Path, default=pathlib.Path("dist/updates"))
    parser.add_argument("--release-notes", type=pathlib.Path,
                        help="HTML fragment from release_notes.py, embedded as the update's description")
    parser.add_argument("--rehearse", action="store_true",
                        help="Skip Apple's notary service and the public distribution gate; the result cannot be released")
    parser.add_argument("--account", default=os.environ.get("GLYVOX_SPARKLE_ACCOUNT", "com.ixchen.glyvox.sparkle"))
    args = parser.parse_args()
    app = args.app.resolve()
    tools = args.sparkle_bin.resolve()
    output = args.output.resolve()
    prefix = urllib.parse.urlsplit(args.download_url_prefix)
    if prefix.scheme != "https" or not prefix.hostname or prefix.query or prefix.fragment or prefix.username is not None:
        parser.error("--download-url-prefix must be an HTTPS directory URL without credentials, query, or fragment")
    if not args.download_url_prefix.endswith("/"):
        parser.error("--download-url-prefix must end with /")
    for tool in ("generate_keys", "generate_appcast", "sign_update"):
        if not (tools / tool).is_file():
            parser.error(f"Missing Sparkle tool: {tools / tool}")

    with (app / "Contents/Info.plist").open("rb") as source:
        info = plistlib.load(source)
    if info.get("CFBundleIdentifier") != "com.ixchen.glyvox":
        parser.error("Expected Glyvox's bundle identifier")
    version, build = info["CFBundleShortVersionString"], info["CFBundleVersion"]
    if not re.fullmatch(r"[0-9]+(?:\.[0-9]+)*", version) or not re.fullmatch(r"[0-9]+", build):
        parser.error("Use a numeric dotted version and an increasing integer build number")
    if not info.get("SURequireSignedFeed") or not info.get("SUVerifyUpdateBeforeExtraction"):
        parser.error("The app must require signed feeds and verify updates before extraction")
    feed = urllib.parse.urlsplit(info.get("SUFeedURL", ""))
    if feed.scheme != "https" or not feed.hostname:
        parser.error("The app must contain an HTTPS SUFeedURL")
    public_key = run(tools / "generate_keys", "--account", args.account, "-p", capture=True).stdout.strip()
    if public_key != info.get("SUPublicEDKey"):
        parser.error("The Keychain signing key does not match the public key embedded in the app")
    inspect_app(app)
    inspect_code(app, POLICY["teamID"])
    executable = app / "Contents/MacOS" / info["CFBundleExecutable"]
    if run("lipo", "-archs", executable, capture=True).stdout.strip() != "arm64":
        parser.error("This release workflow currently supports Apple Silicon builds only")
    if not (app / "Contents/Resources/mlx-swift_Cmlx.bundle/Contents/Resources/default.metallib").is_file():
        parser.error("Missing MLX Metal library; build the app with Xcode")

    output.mkdir(parents=True, exist_ok=True)
    feed_path = output / "appcast.xml"
    if feed_path.exists():
        run(tools / "sign_update", "--account", args.account, "--verify", feed_path)
        ns = {"sparkle": "http://www.andymatuschak.org/xml-namespaces/sparkle"}
        previous = ET.parse(feed_path).findall(".//sparkle:version", ns)
        if any(int(item.text) >= int(build) for item in previous):
            parser.error("Increment CFBundleVersion before packaging a new update")
    archive = output / f"Glyvox-{version}-{build}-arm64.dmg"
    if archive.exists():
        parser.error(f"Refusing to overwrite {archive}")

    submissions = {} if args.rehearse else {"app": notarize(app)}
    run("uv", "run", "--locked", pathlib.Path(__file__).with_name("build-dmg.py"),
        "--app", app, "--output", archive)
    # Stapling rewrites the DMG, so it comes before the feed signs and measures it.
    run("codesign", "--force", "--sign", preflight(), "--timestamp", archive)
    if not args.rehearse:
        submissions["dmg"] = notarize(archive)
    inspect_dmg(archive)
    if not args.rehearse:
        run(sys.executable, pathlib.Path(__file__).with_name("verify-public-distribution.py"), archive)
        (output / "notarization.json").write_text(json.dumps(submissions, indent=2) + "\n")
    # generate_appcast embeds a same-named .html beside the archive as the
    # item's description; the feed signature then covers the notes too.
    notes = archive.with_suffix(".html")
    if args.release_notes:
        notes.write_text(release_notes_fragment(args.release_notes))
    run(tools / "generate_appcast", "--account", args.account,
        "--download-url-prefix", args.download_url_prefix, "--embed-release-notes",
        "--maximum-deltas", "0", "--versions", build, "-o", feed_path, output)
    run(tools / "sign_update", "--account", args.account, "--verify", feed_path)
    if args.release_notes:
        check_embedded_notes(feed_path, build, notes.read_text())
    prune()
    print(f"Prepared {archive}\nSigned feed: {feed_path}\nNothing has been uploaded.")


if __name__ == "__main__":
    with release_keychain():
        main()
