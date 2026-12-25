#!/usr/bin/env python3
"""Verify the real updater in a temporary app, without changing Glyvox's data."""

import argparse
import functools
import http.server
import os
import pathlib
import plistlib
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import uuid

from standalone_sources import OFFSCREEN_WINDOWS, compile_fixture
from release_signing import DEVELOPMENT, designated_requirement, inspect_app, preflight, release_keychain


def run(*args, **kwargs):
    kwargs.setdefault("timeout", 120)
    return subprocess.run([str(arg) for arg in args], check=True, **kwargs)


def compile_app(root, framework, binary):
    return compile_fixture("-swift-version", "5", "-F", framework.parent,
        "-framework", "Sparkle", "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
        *OFFSCREEN_WINDOWS, root / "Sources/App/App/AppUpdater.swift", root / "scripts/verify-updater.swift", binary=binary, timeout=120)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sparkle", type=pathlib.Path, required=True,
                        help="Extracted Sparkle distribution with Sparkle.framework and bin")
    parser.add_argument("--legacy-source", action="store_true",
                        help="Also cover migration from the former ad-hoc app identity")
    parser.add_argument("--development-source", action="store_true",
                        help="Cover an update from the Apple Development certificate and its team to the release Developer ID")
    parser.add_argument("--ephemeral-key", action="store_true",
                        help="Use a disposable fixture signing seed, without reading Sparkle's Keychain item")
    parser.add_argument("--scenario", choices=("tampered", "install"), help=argparse.SUPPRESS)
    args = parser.parse_args()
    root = pathlib.Path(__file__).resolve().parent.parent
    if os.environ.get("GLYVOX_TYPECHECK_ONLY") == "1":  # No signing, no server, no Keychain.
        compile_app(root, args.sparkle.resolve() / "Sparkle.framework", None)
        return
    if args.scenario is None:
        # A rejected archive can leave Sparkle's installer helper tearing down
        # after the fixture exits. Give each download scenario its own bundle
        # identity and temporary state rather than resuming that failed update.
        for scenario in ("tampered", "install"):
            command = [sys.executable, pathlib.Path(__file__).resolve(),
                       "--sparkle", args.sparkle, "--scenario", scenario]
            if args.legacy_source:
                command.append("--legacy-source")
            if args.development_source:
                command.append("--development-source")
            if args.ephemeral_key:
                command.append("--ephemeral-key")
            run(*command, timeout=240)
        return
    identity = preflight()
    migrates = args.legacy_source or args.development_source
    source_identity = ("-" if args.legacy_source else preflight(DEVELOPMENT) if args.development_source
                       else identity)
    sparkle = args.sparkle.resolve()
    framework = sparkle / "Sparkle.framework"
    if not framework.exists():
        framework = sparkle / "Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"
    if not framework.is_dir():
        parser.error("Sparkle distribution has no macOS framework")
    account = os.environ.get("GLYVOX_SPARKLE_ACCOUNT", "com.ixchen.glyvox.sparkle")
    public_key = None
    if not args.ephemeral_key:
        public_key = run(sparkle / "bin/generate_keys", "--account", account, "-p",
                         capture_output=True, text=True).stdout.strip()
    bundle_id = "com.ixchen.glyvox.updater-test." + uuid.uuid4().hex
    with tempfile.TemporaryDirectory(prefix="glyvox-updater-test-") as temp:
        work = pathlib.Path(temp)
        signing_arguments = ["--account", account]
        if args.ephemeral_key:
            seed = work / "fixture-signing-seed"
            generator = work / "fixture-signing-seed.swift"
            generator.write_text('''import Foundation
import CryptoKit
let key = Curve25519.Signing.PrivateKey()
let file = URL(fileURLWithPath: CommandLine.arguments[1])
try Data(key.rawRepresentation.base64EncodedString().utf8).write(to: file)
try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
print(key.publicKey.rawRepresentation.base64EncodedString())
''')
            public_key = run("swift", generator, seed, capture_output=True, text=True).stdout.strip()
            signing_arguments = ["--ed-key-file", seed]
        app = work / "UpdaterTest.app"
        macos = app / "Contents/MacOS"
        macos.mkdir(parents=True)
        embedded_framework = app / "Contents/Frameworks/Sparkle.framework"
        run("ditto", framework, embedded_framework)
        # Match Xcode's embed-and-sign step. Hardened library validation requires
        # the loaded framework and fixture executable to share a team identity.
        run("codesign", "--force", "--options", "runtime", "--sign",
            identity if args.legacy_source else source_identity, embedded_framework)
        compile_app(root, framework, macos / "UpdaterTest")
        server = http.server.ThreadingHTTPServer(("127.0.0.1", 0),
            functools.partial(http.server.SimpleHTTPRequestHandler, directory=str(work)))
        threading.Thread(target=server.serve_forever, daemon=True).start()
        feed = work / "appcast.xml"
        feed.write_text('''<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
<channel><title>Updater verification</title><item><title>Version 2</title>
<sparkle:version>2</sparkle:version><sparkle:shortVersionString>0.1.1</sparkle:shortVersionString>
<enclosure url="https://example.invalid/update.zip" length="1" type="application/octet-stream"
sparkle:edSignature="AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=="/>
</item></channel></rss>''')
        # This probe never downloads the archive. Its feed signature is real.
        newer_feed = work / "appcast-newer.xml"
        newer_feed.write_text(feed.read_text().replace("Version 2", "Version 3").replace(
            "<sparkle:version>2<", "<sparkle:version>3<").replace("0.1.1", "0.1.2"))
        for file in (feed, newer_feed):
            run(sparkle / "bin/sign_update", *signing_arguments, file)
        first_feed = feed.read_bytes()
        info = {"CFBundleIdentifier": bundle_id, "CFBundleExecutable": "UpdaterTest",
                "CFBundleName": "UpdaterTest", "CFBundlePackageType": "APPL",
                "CFBundleVersion": "1", "CFBundleShortVersionString": "0.1.0",
                "LSMinimumSystemVersion": "15.0",
                "SUFeedURL": f"http://127.0.0.1:{server.server_port}/appcast.xml",
                "SUPublicEDKey": public_key, "SURequireSignedFeed": True,
                "SUVerifyUpdateBeforeExtraction": True, "SUEnableAutomaticChecks": False,
                "SUAutomaticallyUpdate": False,
                "NSAppTransportSecurity": {"NSAllowsLocalNetworking": True}}
        (app / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
        source_runtime = [] if args.legacy_source else ["--options", "runtime"]
        run("codesign", "--force", *source_runtime, "--sign", source_identity, app)
        old_requirement = None if migrates else designated_requirement(app)
        if args.legacy_source:
            try:
                inspect_app(app)
            except RuntimeError as error:
                if "ad-hoc" not in str(error):
                    raise
            else:
                raise RuntimeError("Release gate accepted an ad-hoc app")
        try:
            for mode in ("policy", "valid-feed", "newer-feed", "tampered-feed"):
                if mode == "tampered-feed":
                    feed.write_bytes(first_feed.replace(b"Version 2", b"Version 3"))
                run(macos / "UpdaterTest", mode, timeout=60 if mode == "newer-feed" else 25)

            # Build an actual certificate-signed update and exercise Sparkle's
            # downloader and out-of-process installer, entirely inside temp.
            target = work / "new/UpdaterTest.app"
            run("ditto", app, target)
            target_info = dict(info, CFBundleVersion="2", CFBundleShortVersionString="0.1.1")
            (target / "Contents/Info.plist").write_bytes(plistlib.dumps(target_info))
            run("codesign", "--force", "--options", "runtime", "--sign", identity,
                target / "Contents/Frameworks/Sparkle.framework")
            run("codesign", "--force", "--options", "runtime", "--sign", identity, target)
            target_requirement = designated_requirement(target)
            if old_requirement:
                if target_requirement != old_requirement:
                    raise RuntimeError("Update changed the original app's designated requirement")
                run("codesign", "--verify", "--strict", "-R", "=" + old_requirement, target)
            archives = work / "updates"
            archives.mkdir()
            archive = archives / "update.zip"
            run("ditto", "-c", "-k", "--keepParent", target, archive)
            feed.unlink()
            run(sparkle / "bin/generate_appcast", *signing_arguments,
                "--download-url-prefix", f"http://127.0.0.1:{server.server_port}/updates/",
                "--maximum-deltas", "0", "-o", feed, archives)
            if args.scenario == "tampered":
                changed = bytearray(archive.read_bytes())
                changed[len(changed) // 2] ^= 1
                archive.write_bytes(changed)
                run(macos / "UpdaterTest", "tampered-download", timeout=40)
                if plistlib.loads((app / "Contents/Info.plist").read_bytes())["CFBundleVersion"] != "1":
                    raise RuntimeError("Tampered archive replaced the app")
                print("PASS: tampered archive rejected; original app remains version 1", flush=True)
                return
            run(macos / "UpdaterTest", "install", timeout=40)
            deadline = time.monotonic() + 20
            while time.monotonic() < deadline:
                try:
                    installed = plistlib.loads((app / "Contents/Info.plist").read_bytes())
                    if installed["CFBundleVersion"] == "2":
                        break
                except FileNotFoundError:
                    pass
                time.sleep(0.2)
            else:
                raise RuntimeError("Sparkle did not replace the fixture app after quit")
            run("codesign", "--verify", "--deep", "--strict", app)
            run("codesign", "--verify", "--strict", "-R", "=" + target_requirement, app)
            if designated_requirement(app) != target_requirement:
                raise RuntimeError("Sparkle installation changed the app identity")
            migration = ("ad-hoc → certificate migration" if args.legacy_source
                         else "Apple Development → Developer ID migration" if args.development_source
                         else "stable certificate identity")
            print(f"PASS: version 1 → 2 installed on quit; {migration}", flush=True)
            print("NOTE: this verifies signing continuity, not a granted TCC permission on another Mac.", flush=True)
            run(macos / "UpdaterTest", "installed", timeout=25)
        finally:
            server.shutdown()
            subprocess.run(["defaults", "delete", bundle_id], capture_output=True)
            library = pathlib.Path.home() / "Library"
            # `defaults delete` only empties the file. The name is new each run, so remove what is left.
            (library / "Preferences" / f"{bundle_id}.plist").unlink(missing_ok=True)
            for folder in ("Caches", "HTTPStorages"):
                shutil.rmtree(library / folder / bundle_id, ignore_errors=True)


if __name__ == "__main__":
    with release_keychain():
        main()
