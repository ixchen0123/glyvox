#!/usr/bin/env python3
"""Build committed sources locally before a main push; publish that draft after push."""
import argparse
import contextlib
import fcntl
import functools
import hashlib
import io
import json
import os
from pathlib import Path
import plistlib
import re
import runpy
import shutil
import subprocess
import sys
import tarfile
import tempfile
import xml.etree.ElementTree as ET

from release_notes import NotesError, notes as changelog_notes
from notarization import check_login, inspect_code, inspect_command, sign_app
from process_tree import stop_tree
from release_signing import (DEVELOPMENT, POLICY, build_settings as signing_settings, inspect_app,
                             inspect_dmg, preflight, release_keychain, validate_metadata)
from reproducible import archive_symbols, local_zone, prefix_map_settings, problems, strip_debug_map
from swiftpm_lock import restore as restore_resolution, verify as verify_resolution

REPO = "ixchen0123/glyvox"
# Keychain account of the Sparkle key. A release Mac whose item has another
# account name sets GLYVOX_SPARKLE_ACCOUNT; the public key is always checked.
ACCOUNT = os.environ.get("GLYVOX_SPARKLE_ACCOUNT", "com.ixchen.glyvox.sparkle")
ROOT = Path(__file__).resolve().parents[1]
ZERO = "0" * 40
LSREGISTER = ("/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework"
              "/Support/lsregister")
XCODEGEN_VERSION = "2.46.0"
XCODEGEN_URL = f"https://github.com/yonaskolb/XcodeGen/releases/download/{XCODEGEN_VERSION}/xcodegen.zip"
XCODEGEN_SHA256 = "4d9e34b62172d645eed6457cac13fc222569974098ef4ee9c3368bedf0196806"
# Digest of the extracted xcodegen/ tree (binary and SettingPresets), see xcodegen_tree_digest.
XCODEGEN_TREE_SHA256 = "5bfb20739477e4fea4498ebf319da56f4250acdf366798f2bbcd0ece2979e8f9"
TEST_SCOPES = ("full", "credential-free")
# About 40 seconds on the release Mac.
SHORT_TEST_SECONDS = 600
# About 6 minutes there. One check may take 10 before it is stopped and the rest go on.
NATIVE_CHECK_SECONDS = 1800
# Release builds are the official distribution: Sparkle updates.
OFFICIAL_DISTRIBUTION = "GLYVOX_DISTRIBUTION=official"
# A byte-identical copy of the versioned DMG under a fixed name, so
# releases/latest/download/Glyvox.dmg always fetches the current app.
STABLE_DMG = "Glyvox.dmg"
STABLE_DMG_SINCE = (0, 26, 0)
# Releases signed with Developer ID and notarized by Apple (AD-004).
NOTARIZED_SINCE = (0, 28, 1)
# The reviewed changes of signer, each from one exact release (docs/updates.md):
# Apple Development to Developer ID, then Developer ID to the current team.
DEVELOPER_ID_MIGRATION = {
    "tag": "v0.28.0-build.643",
    "commit": "7f44ff2bacef7e6296df889be471c03c1d7b9db6",
    "signing": {
        "bundleID": "com.ixchen.glyvox",
        "teamID": "WTUFL68AK9",
        "certificateSHA1": "DE7400E0AF5764542237B43160374111F700367E",
        "designatedRequirement": 'identifier "com.ixchen.glyvox" and anchor apple generic and certificate leaf[subject.CN] = "Apple Development: Liang Zhen Chen (U2HTFLS8K5)" and certificate 1[field.1.2.840.113635.100.6.2.1] /* exists */',
    },
}
TEAM_MIGRATION = {
    "tag": "v0.28.1-build.647",
    "commit": "d856fc253e1ed946674e359828ae1695e74c548a",
    "signing": {
        "bundleID": "com.ixchen.glyvox",
        "teamID": "WTUFL68AK9",
        "certificateSHA1": "2FE8A7ED09C274C2214F15DB1E9816798539EB34",
        "designatedRequirement": 'identifier "com.ixchen.glyvox" and anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] /* exists */ and certificate leaf[field.1.2.840.113635.100.6.1.13] /* exists */ and certificate leaf[subject.OU] = WTUFL68AK9',
    },
}


def verification_for(scope):
    if scope not in TEST_SCOPES:
        raise RuntimeError(f"Unknown release test scope: {scope}")
    return {"testScope": scope, "excluded":
            ["api-key-cloud-tests", "credential-storage-tests", "cross-identity-keychain-fixture"]
            if scope == "credential-free" else []}


def core_test_selection(source, scope):
    verification_for(scope)
    if scope == "full":
        return []
    selection = runpy.run_path(str(source / "scripts/test-local-e2e.py"))
    return selection["credential_free_selection"]()


def local_test_environment():
    names = ("HOME", "PATH", "TMPDIR", "USER", "LOGNAME", "LANG", "DEVELOPER_DIR",
             "GLYVOX_PARAKEET_TEST_MODEL_DIR", "TEST_RUNNER_GLYVOX_PARAKEET_TEST_MODEL_DIR")
    return {name: os.environ[name] for name in names if name in os.environ}


def run(*args, cwd=ROOT, capture=False, **kwargs):
    result = subprocess.run([str(a) for a in args], cwd=cwd, check=True,
                            stdout=subprocess.PIPE if capture else None, text=True, **kwargs)
    return result.stdout.strip() if capture else None


def clone(source, target):
    """An identical, independent file. On APFS its bytes are not written again; elsewhere cp copies them."""
    run("/bin/cp", "-c", source, target)


def gh(*args, capture=False):
    return run("gh", *args, capture=capture, env=owner_environment())


@functools.cache
def owner_environment():
    """The repository owner's saved `gh` login, whichever account is active.

    This Mac may hold several GitHub accounts, and the active one signs the
    release. None keeps the caller's environment: CI passes GH_TOKEN, and a Mac
    without the owner's login fails at GitHub as before."""
    if os.environ.get("GH_TOKEN"):
        return None
    result = subprocess.run(["gh", "auth", "token", "--user", REPO.split("/")[0]],
                            capture_output=True, text=True)
    token = result.stdout.strip()
    return os.environ | {"GH_TOKEN": token} if result.returncode == 0 and token else None


def sha256(path):
    with path.open("rb") as source:
        return hashlib.file_digest(source, "sha256").hexdigest()


def version_at_least(version, minimum):
    parts = tuple(map(int, version.split(".")))
    return parts + (0,) * (3 - len(parts)) >= minimum


def has_stable_dmg(version):
    return version_at_least(version, STABLE_DMG_SINCE)


def verify_app_distribution(app):
    with (Path(app) / "Contents/Info.plist").open("rb") as source:
        info = plistlib.load(source)
    if info.get("GlyvoxDistribution") != "official":
        raise RuntimeError("Official artifact must declare GlyvoxDistribution official")


def version_for(project, build):
    match = re.search(r'CFBundleShortVersionString: "([0-9]+(?:\.[0-9]+)*)"', project)
    if not match:
        raise RuntimeError("project.yml needs a numeric CFBundleShortVersionString")
    version = match.group(1)
    return version, f"v{version}-build.{build}"


def pushed_commit(lines):
    commits = []
    for line in lines.splitlines():
        local_ref, local_sha, remote_ref, remote_sha = line.split()
        if remote_ref != "refs/heads/main":
            continue
        if local_sha == ZERO:
            raise RuntimeError("The release hook refuses deletion of main")
        if not re.fullmatch(r"[0-9a-f]{40}", local_sha):
            raise RuntimeError("Invalid pushed commit")
        commits.append((local_sha, remote_sha))
    if len(commits) > 1:
        raise RuntimeError("Expected a single main update")
    return commits[0] if commits else None


def releases():
    pages = json.loads(gh("api", "--paginate", "--slurp", f"repos/{REPO}/releases?per_page=100", capture=True))
    return [release for page in pages for release in page]


def release_for(tag):
    return next((r for r in releases() if r["tag_name"] == tag), None)


def validate_continuity(previous):
    # The one known ad-hoc -> certificate migration. No future unsigned baseline
    # is accepted, even if someone accidentally omits signing metadata again.
    if (previous.get("tag") == "v0.1.4-build.6"
            and previous.get("commit") == "5f4462bfa63d5e2042be022f4a881b2f326fc5bc"
            and "signing" not in previous):
        return
    # The reviewed signer changes, before any user had this app: those exact published
    # releases, never another with an old certificate.
    for reviewed in (DEVELOPER_ID_MIGRATION, TEAM_MIGRATION):
        if all(previous.get(key) == value for key, value in reviewed.items()):
            return
    signing = previous.get("signing")
    identity_fields = ("bundleID", "teamID", "designatedRequirement")
    if not isinstance(signing, dict) or any(signing.get(key) != POLICY[key] for key in identity_fields):
        raise RuntimeError("Latest published release has a different permission identity. "
                           "Refusing to publish an incompatible update.")


def latest_release_tag():
    """The latest published release's tag, or None before the first one.

    Only an empty release list means none: a failed request still raises."""
    if not any(not r["draft"] and not r["prerelease"] for r in releases()):
        return None
    return gh("api", f"repos/{REPO}/releases/latest", "--jq", ".tag_name", capture=True)


def check_previous_release():
    tag = latest_release_tag()
    if tag is None:
        print("No published release yet: this is the first, so there is no identity to continue.", flush=True)
        return None
    with tempfile.TemporaryDirectory(prefix="glyvox-previous-release-") as temporary:
        gh("release", "download", tag, "--repo", REPO, "--dir", temporary,
           "--pattern", "release.json")
        validate_continuity(json.loads((Path(temporary) / "release.json").read_text()))
    return tag


def is_app_path(path):
    """Whether a changed path can reach the app bundle or its release gates.

    The marketing website (deployed separately), the iOS app (shipped through
    App Store Connect, never a GitHub Release, which Sparkle's feed would read)
    and Markdown guidance outside the source trees never ship in the Mac app:
    the root guidance files (CLAUDE.md, AGENTS.md, README.md…) and docs/.
    Everything else, including scripts, tests, project files, resources and the
    shared packages iOS builds from, counts as an app change; `app_changes` lets
    through a lockfile change that only the website made.
    """
    if path.startswith(("apps/marketing/", "apps/ios/")):
        return False
    if path.endswith(".md") and ("/" not in path or path.startswith("docs/")):
        return False
    return True


def latest_release_commit():
    """The commit the latest published release was built from (its release.json),
    or None before the first release."""
    tag = latest_release_tag()
    if tag is None:
        return None
    with tempfile.TemporaryDirectory(prefix="glyvox-latest-release-") as temporary:
        gh("release", "download", tag, "--repo", REPO, "--dir", temporary, "--pattern", "release.json")
        commit = json.loads((Path(temporary) / "release.json").read_text()).get("commit", "")
    if not re.fullmatch(r"[0-9a-f]{40}", commit):
        raise RuntimeError(f"Latest release {tag} has no valid source commit")
    return tag, commit


def app_changes(commit, released):
    """Paths that can reach the app, changed from the released commit to `commit`.

    A released commit that is not an ancestor (rewritten history, a release
    from another line) counts as an app change, so it can only add releases."""
    ancestor = subprocess.run(["git", "merge-base", "--is-ancestor", released, commit], cwd=ROOT)
    if ancestor.returncode:
        return [f"(history: {released[:12]} is not an ancestor of {commit[:12]})"]
    names = run("git", "diff", "--name-only", "--no-renames", released, commit, cwd=ROOT, capture=True)
    changes = [name for name in names.splitlines() if name and is_app_path(name)]
    # The pnpm workspace holds only apps/*; the app's tooling installs just the
    # root importer (moon). A lockfile change that leaves it alone is the website's.
    if LOCKFILE in changes and root_importer(released) == root_importer(commit):
        changes.remove(LOCKFILE)
    return changes


LOCKFILE = "pnpm-lock.yaml"


def root_importer(commit):
    """The lockfile's settings and root importer at `commit`, or None without one."""
    shown = subprocess.run(["git", "show", f"{commit}:{LOCKFILE}"], cwd=ROOT, capture_output=True, text=True)
    if shown.returncode:
        return None
    lines = shown.stdout.splitlines()
    if "  .:" not in lines:
        return None
    start = lines.index("  .:")
    end = next((index for index in range(start + 1, len(lines))
                if lines[index].startswith("  ") and not lines[index].startswith("   ")), len(lines))
    return "\n".join(lines[:end]).rstrip()


def needs_app_release(commit):
    """False when everything since the latest published release is website or
    Markdown guidance. GLYVOX_RELEASE_FORCE=1 always releases."""
    if os.environ.get("GLYVOX_RELEASE_FORCE") == "1":
        return True
    latest = latest_release_commit()
    if latest is None:
        return True
    tag, released = latest
    changes = app_changes(commit, released)
    if changes:
        return True
    print(f"Only the website and Markdown guidance changed since {tag} ({released[:12]}); "
          "no app release for this push. Deploy the website separately "
          "(pnpm --dir apps/marketing run deploy).", flush=True)
    return False


def validate_manifest(manifest, commit, tag):
    validate_metadata(manifest.get("signing"))
    if manifest.get("commit") != commit or manifest.get("tag") != tag:
        raise RuntimeError("Release manifest does not match the pushed commit/tag")
    build = manifest.get("build")
    if type(build) is not int or build < 1:
        raise RuntimeError("Invalid release build")
    version = manifest.get("version", "")
    if not re.fullmatch(r"[0-9]+(?:\.[0-9]+)*", version):
        raise RuntimeError("Invalid release version")
    if tag != f"v{version}-build.{build}":
        raise RuntimeError("Release version/build does not match its tag")
    archive = f"Glyvox-{version}-{build}-arm64.dmg"
    expected = {archive, "appcast.xml"} | ({STABLE_DMG} if has_stable_dmg(version) else set())
    if set(manifest.get("sha256", {})) != expected:
        raise RuntimeError("Release must contain exactly the expected DMG and appcast hashes")
    if any(not isinstance(value, str) or not re.fullmatch(r"[0-9a-f]{64}", value)
           for value in manifest["sha256"].values()):
        raise RuntimeError("Invalid asset checksum")
    if STABLE_DMG in expected and manifest["sha256"][STABLE_DMG] != manifest["sha256"][archive]:
        raise RuntimeError(f"{STABLE_DMG} must be byte-identical to {archive}")
    if version_at_least(version, NOTARIZED_SINCE):
        notarization = manifest.get("notarization")
        if (not isinstance(notarization, dict) or set(notarization) != {"app", "dmg"}
                or any(not isinstance(value, str) or not re.fullmatch(r"[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}", value)
                       for value in notarization.values())):
            raise RuntimeError("Release requires Apple's notarization of its app and DMG")
    if "verification" in manifest:
        verification = manifest["verification"]
        if not isinstance(verification, dict) or verification != verification_for(verification.get("testScope")):
            raise RuntimeError("Invalid release verification scope")
    if tuple(map(int, version.split('.'))) >= (0, 4, 2):
        evidence = manifest.get('liveInsertion', {})
        if not isinstance(evidence, dict):
            raise RuntimeError('Release requires valid live insertion evidence')
        required = [[app, method] for app in ('com.apple.TextEdit', 'com.google.Chrome')
                    for method in ('auto', 'paste')]
        hashes = evidence.get('binarySHA256', {})
        if evidence.get('status') == 'unverified':
            if (set(evidence) != {'status', 'commit', 'reason', 'releasePolicy'}
                    or evidence.get('commit') != commit
                    or evidence.get('releasePolicy') != 'report-unverified-after-release'
                    or not isinstance(evidence.get('reason'), str) or not evidence['reason'].strip()):
                raise RuntimeError('Unverified insertion evidence requires a commit-bound reason and release policy')
        elif (not isinstance(hashes, dict) or evidence.get('status') != 'passed' or evidence.get('commit') != commit
                or type(evidence.get('cases')) is not int or evidence['cases'] < 4
                or any(case not in evidence.get('verifiedTargets', []) for case in required)
                or set(hashes) != {'Glyvox Debug', 'Glyvox Debug.debug.dylib', 'GlyvoxCore'}
                or any(not isinstance(value, str) or not re.fullmatch(r'[0-9a-f]{64}', value)
                       for value in hashes.values())):
            raise RuntimeError('Release requires native/web insertion evidence from its committed Debug build')
    return archive


def download_and_verify(tag, commit, directory):
    gh("release", "download", tag, "--repo", REPO, "--dir", directory,
       "--pattern", "release.json", "--pattern", "appcast.xml", "--pattern", "*.dmg")
    manifest = json.loads((directory / "release.json").read_text())
    archive = validate_manifest(manifest, commit, tag)
    # From 0.26.0 this includes Glyvox.dmg, whose digest must equal the versioned DMG's.
    for name, digest in manifest["sha256"].items():
        if not (directory / name).is_file():
            raise RuntimeError(f"Missing uploaded asset: {name}")
        if sha256(directory / name) != digest:
            raise RuntimeError(f"Uploaded asset checksum mismatch: {name}")
    ns = {"sparkle": "http://www.andymatuschak.org/xml-namespaces/sparkle"}
    items = ET.parse(directory / "appcast.xml").findall("./channel/item")
    current = next((item for item in items if item.findtext("sparkle:version", namespaces=ns) == str(manifest["build"])), None)
    enclosure = current.find("enclosure") if current is not None else None
    url = f"https://github.com/{REPO}/releases/download/{tag}/{archive}"
    if enclosure is None or enclosure.get("url") != url or not enclosure.get(f'{{{ns["sparkle"]}}}edSignature'):
        raise RuntimeError("Feed does not describe this release's signed DMG")
    if int(enclosure.get("length", "0")) != (directory / archive).stat().st_size:
        raise RuntimeError("Feed archive length mismatch")
    if sys.platform == "darwin":
        if inspect_dmg(directory / archive) != manifest["signing"]:
            raise RuntimeError("DMG signature differs from its release manifest")
        if version_at_least(manifest["version"], NOTARIZED_SINCE):
            run(sys.executable, Path(__file__).with_name("verify-public-distribution.py"), directory / archive)
    return manifest


def xcodegen_tree_digest(tree):
    """SHA-256 over every file's relative path and content digest in an XcodeGen tree."""
    digest = hashlib.sha256()
    for path in sorted(item for item in Path(tree).rglob("*") if item.is_file()):
        digest.update(path.relative_to(tree).as_posix().encode() + b"\0" + sha256(path).encode() + b"\n")
    return digest.hexdigest()


def pinned_xcodegen(executable):
    """True only for <tree>/bin/xcodegen whose whole tree and version match the release pin."""
    path = Path(executable).resolve()
    if path.name != "xcodegen" or path.parent.name != "bin" or not path.is_file():
        return False
    if xcodegen_tree_digest(path.parent.parent) != XCODEGEN_TREE_SHA256:
        return False
    version = subprocess.run([str(path), "--version"], capture_output=True, text=True, timeout=60)
    return version.returncode == 0 and version.stdout.split() == ["Version:", XCODEGEN_VERSION]


def xcodegen():
    """Return the pinned XcodeGen; never an arbitrary installed copy.

    An XcodeGen on PATH is used only when it is the verified release tree (CI
    puts the checksum-verified download there). Otherwise the pinned archive is
    downloaded into dist/tools, checked against XCODEGEN_SHA256 and extracted;
    the extracted tree must match XCODEGEN_TREE_SHA256 and report the version.
    """
    directory = ROOT / "dist/tools"
    executable = directory / "xcodegen/bin/xcodegen"
    installed = shutil.which("xcodegen")
    if installed and pinned_xcodegen(installed):
        return Path(installed)
    if installed:
        print(f"Ignoring {installed}: not the pinned XcodeGen {XCODEGEN_VERSION} release tree.", flush=True)
    if executable.exists():
        if pinned_xcodegen(executable):
            return executable
        raise RuntimeError(f"{executable.parent.parent} is not the pinned XcodeGen {XCODEGEN_VERSION}; "
                           "remove it so release preparation can download the verified copy")
    directory.mkdir(parents=True, exist_ok=True)
    archive = directory / f"xcodegen-{XCODEGEN_VERSION}.zip"
    if not archive.exists():
        run("curl", "--fail", "--location", "--proto", "=https", "--proto-redir", "=https",
            "--retry", "3", "--output", archive, XCODEGEN_URL)
    if sha256(archive) != XCODEGEN_SHA256:
        raise RuntimeError("XcodeGen download checksum mismatch")
    run("ditto", "-xk", archive, directory)
    if not pinned_xcodegen(executable):
        raise RuntimeError("Extracted XcodeGen does not match its pinned tree digest or version")
    return executable


def release_notes(commit, version, tag, previous):
    """(markdown, html) from the committed changelog entry for this version (AD-222).

    Runs before any build, so a release without its changelog entry, a change
    without a kind or an unthanked outside contributor stops at once."""
    with tempfile.TemporaryDirectory(prefix="glyvox-notes-") as temporary:
        path = Path(temporary) / "apps/marketing/src/data/changelog.ts"
        path.parent.mkdir(parents=True)
        path.write_text(run("git", "show", f"{commit}:apps/marketing/src/data/changelog.ts", capture=True) + "\n")
        revisions = f"{previous}..{commit}" if previous else commit
        try:
            return changelog_notes(version, source=temporary, previous=previous, tag=tag, revisions=revisions)
        except NotesError as error:
            raise RuntimeError(str(error)) from None


def export_snapshot(commit):
    # Stable path gives Xcode one reusable DerivedData tree. Never includes dirty files.
    destination = ROOT / "dist/release-source"
    if destination.exists():
        shutil.rmtree(destination)
    destination.mkdir(parents=True)
    archive = subprocess.check_output(["git", "archive", "--format=tar", commit], cwd=ROOT)
    with tarfile.open(fileobj=io.BytesIO(archive)) as source:
        source.extractall(destination, filter="data")
    vendor = ROOT / "Packages/SherpaOnnxKit/Vendor"
    if not vendor.is_dir():
        raise RuntimeError("Run moon run glyvox:prepare once to install the native speech libraries")
    run(sys.executable, destination / "scripts/native_inputs.py", "verify", "--vendor", vendor,
        cwd=destination)
    (destination / "Packages/SherpaOnnxKit/Vendor").symlink_to(vendor, target_is_directory=True)
    return destination


def logged(args, source, log, *, env=None, timeout=None):
    print(f"Running {args[-1]}; log: {log}", flush=True)
    with log.open("a") as output:
        process = subprocess.Popen([str(a) for a in args], cwd=source, env=env, stdout=output,
                                   stderr=subprocess.STDOUT, start_new_session=timeout is not None)
        try:
            code = process.wait(timeout=timeout)
        except BaseException as error:
            stop_tree(process)
            if isinstance(error, subprocess.TimeoutExpired):
                raise RuntimeError(f"Local validation exceeded {timeout} seconds; see {log}") from None
            raise
    if code:
        print("\n".join(log.read_text(errors="replace").splitlines()[-70:]), file=sys.stderr)
        raise RuntimeError(f"Local validation failed; see {log}")


def run_short_tests(debug_build, source, output, long_results, scope, env, local_tests):
    """Run the length-dependent tests again as GitHub does, from the products of the long run (AD-333).

    Their short version has checks of its own, which otherwise fail only after the push."""
    selection = local_tests["short_test_selection"](source, scope == "credential-free")
    results = long_results.parent / "short-tests.xcresult"
    short_env = {name: value for name, value in env.items()
                 if name not in ("GLYVOX_LONG_TESTS", "TEST_RUNNER_GLYVOX_LONG_TESTS")}
    logged(debug_build + ["-configuration", "Debug", "test-without-building", "-parallel-testing-enabled", "YES",
                          "-collect-test-diagnostics", "never", "-resultBundlePath", results] + selection,
           source, output / "build.log", env=short_env, timeout=SHORT_TEST_SECONDS)
    tree = local_tests["test_tree"]
    report = local_tests["verify_short_tests"](tree(results), tree(long_results), selection)
    print(f"PASS: {report['passed']} short tests in {len(report['suites'])} classes", flush=True)
    return report


def run_native_checks(source, output, debug_app):
    """Run every native check against the Debug app the tests just built (AD-333).

    They use no keys and only data of their own, so both test scopes run them all."""
    script = source / "scripts/verify-native-checks.py"
    checks = runpy.run_path(str(script))
    expected = [*checks["FIXTURES"], *checks["APP_SCRIPTS"], *checks["PAGES"]]
    print(f"Running {len(expected)} native checks", flush=True)
    # Images and sample data go; the release keeps the log and the log of each check that did not pass.
    with tempfile.TemporaryDirectory(prefix="glyvox-native-checks-") as temporary:
        folder, stopped = Path(temporary), None
        try:
            logged([sys.executable, "-B", script, "--output", folder, "--app", debug_app], source, output / "native-checks.log",
                   env={**local_test_environment(), "GLYVOX_RENDER_OFFSCREEN": "1"}, timeout=NATIVE_CHECK_SECONDS)
        except RuntimeError as error:
            stopped = error
        report = folder / "report.json"
        results = {result["check"]: result for result in json.loads(report.read_text())} if report.is_file() else {}
        failed = [name for name, result in results.items() if not result["passed"]]
        missing = [name for name in expected if name not in results]
        unfinished = [name for name in missing if (folder / name / "log.txt").is_file()]
        unrun = [name for name in missing if name not in unfinished]
        for name in failed + unfinished:
            shutil.copyfile(folder / name / "log.txt", output / f"native-check-{name}.log")
    if stopped or failed or missing:
        reasons = [*(f"{name} failed" for name in failed), *(f"{name} did not finish" for name in unfinished)]
        if unrun:
            reasons.append(f"{len(unrun)} did not run ({', '.join(unrun)})")
        raise RuntimeError(f"Native checks: {', '.join(reasons) or 'no check failed'}. {stopped or ''}".strip()) from stopped
    print(f"PASS: {len(results)} native checks", flush=True)
    return {"passed": len(results), "seconds": round(sum(result["seconds"] for result in results.values())), "checks": expected}


def live_insertion_evidence(source, output, debug_app, commit, unverified_reason=None):
    if unverified_reason is not None and not unverified_reason.strip():
        raise RuntimeError('Unverified live insertion requires a nonempty reason')
    report = output / 'insertion-e2e.json'
    try:
        logged([sys.executable, source / 'scripts/verify-live-insertion.py', '--app', debug_app,
                '--reports', output / 'insertion-e2e', '--report', report], source, output / 'insertion.log')
    except RuntimeError:
        if unverified_reason is None:
            raise
        print(f'Live insertion remains unverified: {unverified_reason}. Continuing the requested release.', flush=True)
        return {'status': 'unverified', 'commit': commit, 'reason': unverified_reason.strip(),
                'releasePolicy': 'report-unverified-after-release'}
    return json.loads(report.read_text()) | {'commit': commit}


MATRIX_TARGETS = "TextEdit,Chrome,Safari,VS Code,Zed,Terminal"


def insertion_matrix(source, output, debug_app, commit):
    """Optional live matrix across installed editors; never replaces the mandatory gate.

    Its TextEdit/Chrome cases are written into insertion-e2e/, where
    verify-live-insertion.py then applies the unchanged four-case gate. The
    summary is recorded separately; an incomplete matrix does not stop prepare.
    release.json publishes it, so nothing in it may name a folder on this Mac.
    """
    directory = Path(tempfile.mkdtemp(prefix="insertion-matrix-", dir=output)) / "evidence"
    print(f"Optional insertion matrix for {debug_app}; evidence: {directory}", flush=True)
    code = subprocess.run([sys.executable, source / "scripts/verify-insertion-matrix.py", "--app", debug_app,
                           "--output", directory, "--gate-reports", output / "insertion-e2e",
                           # Launched through LaunchServices, the release build's probe hung
                           # (0.12.0); a direct child runs it reliably. Editors that need a
                           # manually prepared field would only wait out the focus timeout.
                           "--launch", "direct", "--targets", MATRIX_TARGETS,
                           "--focus-timeout", "45"], cwd=source).returncode
    try:
        summary = json.loads((directory / "matrix.json").read_text())
    except (OSError, ValueError):
        return {"status": "failed", "commit": commit, "error": f"matrix exited {code} without matrix.json"}
    cases = [{key: case.get(key) for key in ("target", "bundleID", "method", "expectation", "status", "reason")}
             for case in summary.get("cases", [])]
    for case in cases:
        if problems(str(case["reason"]).encode(), zone=local_zone()):
            case["reason"] = "names a folder or time on the release Mac; see the evidence"
    return {"status": summary.get("status"), "commit": commit, "evidence": str(directory.relative_to(output)),
            "accessibilityTrusted": summary.get("accessibilityTrusted"), "cases": cases}


def check_published(source, output, files):
    """Read everything published back from its final form: a build folder or a local
    time in any of it stops the release here."""
    logged([sys.executable, source / "scripts/reproducible.py", "check", *files],
           source, output / "build.log")


@contextlib.contextmanager
def temporary_release_app(app):
    """Keep the built release app from ever being opened as an installed copy.

    It carries the shipped bundle ID, and Xcode registers it with Launch Services,
    so Spotlight could open it from DerivedData. The next release then replaced it
    on disk while it ran: Sparkle's installer checks the running app against the
    team of the app on disk, so every update from that copy failed (AD-186)."""
    def unregister():
        # Launch Services records the real path, which differs when the build folder is a
        # link to another volume. Exits nonzero when the app was never registered.
        subprocess.run([LSREGISTER, "-u", app.resolve()], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

    def discard():
        unregister()
        if app.exists():
            shutil.rmtree(app)

    discard()
    try:
        yield unregister
    finally:
        discard()


def prepare(commit, test_scope="full", unverified_live_insertion=None, run_insertion_matrix=False, rehearse=False):
    """Build, verify and package `commit`, then upload it as a draft.

    A rehearsal runs the same steps but sends nothing to Apple or GitHub: its DMG
    carries no notarization ticket and it writes no release.json, so nothing can publish it."""
    verification = verification_for(test_scope)
    if sys.platform != "darwin":
        raise RuntimeError("Release preparation requires the signing Mac")
    if run("git", "rev-parse", "--is-shallow-repository", capture=True) != "false":
        raise RuntimeError("Fetch complete Git history before deriving release build numbers")
    commit = run("git", "rev-parse", f"{commit}^{{commit}}", capture=True)
    build = int(run("git", "rev-list", "--count", commit, capture=True))
    project = run("git", "show", f"{commit}:project.yml", capture=True)
    version, tag = version_for(project, build)
    previous = check_previous_release()
    existing = None if rehearse else release_for(tag)
    if existing:
        with tempfile.TemporaryDirectory(prefix="glyvox-release-check-") as temporary:
            manifest = download_and_verify(tag, commit, Path(temporary))
        if test_scope == "full" and manifest.get("verification", {}).get("testScope", "full") != "full":
            raise RuntimeError("Existing assets used credential-free tests; cannot claim full verification")
        print(f"Verified existing release assets for {tag}; push may continue.", flush=True)
        return
    notes_markdown, notes_html = release_notes(commit, version, tag, previous)
    source = export_snapshot(commit)
    run(sys.executable, source / "scripts/reproducible.py", "check", "--source", source)
    identity = preflight()
    development = preflight(DEVELOPMENT)
    check_login()
    check_update_key()
    project = re.sub(r'CFBundleVersion: "[0-9]+"', f'CFBundleVersion: "{build}"', project)
    (source / "project.yml").write_text(project + "\n")
    output = ROOT / "dist" / (f"rehearsal-{tag}" if rehearse else f"releases/{tag}")
    output.mkdir(parents=True, exist_ok=True)
    notes = output / "notes.md"
    notes.write_text(notes_markdown)
    (output / "notes.html").write_text(notes_html)
    logged([sys.executable, source / "scripts/test-prompt-gate.py"], source, output / "prompt.log")
    logged([sys.executable, source / "scripts/verify-prompt.py"], source, output / "prompt.log")
    logged([sys.executable, source / "scripts/test-release.py"], source, output / "build.log")
    logged([sys.executable, source / "scripts/verify-native-checks.py", "--typecheck"], source, output / "build.log")
    logged([sys.executable, source / "scripts/test-release-notes.py"], source, output / "build.log")
    logged([sys.executable, source / "scripts/test-acknowledgements.py"], source, output / "build.log")
    logged([sys.executable, source / "scripts/test-insertion-regressions.py"], source, output / "insertion.log")
    logged([sys.executable, source / "scripts/test-live-insertion.py"], source, output / "insertion.log")
    if test_scope == "full":
        logged([sys.executable, source / "scripts/verify-keychain.py"], source, output / "keychain.log")
    else:
        print("Credential-free scope: API-key/cloud and credential tests, including the Keychain fixture, are excluded.", flush=True)
    run(xcodegen(), "generate", cwd=source)
    restore_resolution(source)
    common = ["xcodebuild", "-project", "glyvox.xcodeproj", "-scheme", "glyvox",
              "-skipPackagePluginValidation", "-skipMacroValidation",
              "-packageAuthorizationProvider", "netrc", "-onlyUsePackageVersionsFromResolvedFile"]
    # Debug tests and the live insertion fixture keep the development identity and its
    # macOS permissions; only the Release app carries the distribution identity.
    debug_build = [*common, *signing_settings(development, DEVELOPMENT)]
    release_build = [*common, *signing_settings(identity), OFFICIAL_DISTRIBUTION]
    core_results = Path(tempfile.mkdtemp(prefix="core-tests-", dir=output)) / "tests.xcresult"
    # Releases also run the full-length tests (two-hour capture and media files)
    # that everyday runs shorten; see `LongTests` in the test target.
    test_env = dict(local_test_environment() if test_scope == "credential-free" else os.environ)
    test_env["TEST_RUNNER_GLYVOX_LONG_TESTS"] = "1"
    # Parallel test clones on the release Mac: the same 891 cases in about a
    # third of the serial time (57 s against 190 s, three clean runs,
    # 2026-10-26). CI keeps test-local-e2e.py serial on its smaller runners.
    logged(debug_build + ["-configuration", "Debug", "test", "-parallel-testing-enabled", "YES",
                     # A failing run otherwise archives the whole system log, about 0.6 GB.
                     "-collect-test-diagnostics", "never",
                     "-resultBundlePath", core_results] +
           core_test_selection(source, test_scope), source, output / "build.log", env=test_env)
    verify_resolution(source)
    local_tests = runpy.run_path(str(source / "scripts/test-local-e2e.py"))
    local_tests["verify_app_result"](core_results, core_results.parent)
    logged([sys.executable, source / "scripts/verify-insertion-regressions.py", core_results,
            "--report", core_results.parent / "insertion-regressions.json"], source, output / "insertion.log")
    short_tests = run_short_tests(debug_build, source, output, core_results, test_scope, test_env, local_tests)
    raw = run(*debug_build, '-configuration', 'Debug', '-showBuildSettings', '-json', cwd=source, capture=True)
    debug = next(item['buildSettings'] for item in json.loads(raw) if item['target'] == 'glyvox')
    debug_app = Path(debug['TARGET_BUILD_DIR']) / debug['FULL_PRODUCT_NAME']
    # After the tests, whose deadlines a busy Mac could miss, and before the live check needs the screen.
    native_checks = run_native_checks(source, output, debug_app)
    print(f'Live insertion fixture: {debug_app}; reports: {output / "insertion-e2e"}', flush=True)
    matrix = insertion_matrix(source, output, debug_app, commit) if run_insertion_matrix else None
    live_insertion = live_insertion_evidence(source, output, debug_app, commit, unverified_live_insertion)
    raw = run(*release_build, "-configuration", "Release", "-showBuildSettings", "-json", cwd=source, capture=True)
    settings = next(item["buildSettings"] for item in json.loads(raw) if item["target"] == "glyvox")
    app = Path(settings["TARGET_BUILD_DIR"]) / settings["FULL_PRODUCT_NAME"]
    derived = Path(settings["BUILD_DIR"]).parents[1]
    release_build += prefix_map_settings(source, derived)
    with temporary_release_app(app) as unregister_app:
        logged(release_build + ["-configuration", "Release", "-destination", "generic/platform=macOS", "ARCHS=arm64", "build"], source, output / "build.log")
        unregister_app()
        run(sys.executable, source / "scripts/native_inputs.py", "verify", "--vendor",
            source / "Packages/SherpaOnnxKit/Vendor", cwd=source)
        shutil.copy2(verify_resolution(source), output / "Package.resolved")
        verify_app_distribution(app)
        # The bundled notices must match the exact SwiftPM checkouts this release linked.
        logged([sys.executable, source / "scripts/acknowledgements.py", "check",
                "--source-packages", derived / "SourcePackages"], source, output / "build.log")
        logged([sys.executable, source / "scripts/acknowledgements.py", "check-app", "--app", app],
               source, output / "build.log")
        tools = derived / "SourcePackages/artifacts/sparkle/Sparkle/bin"
        # The dSYMs stay on this Mac; the published binaries keep only function names.
        strip_debug_map(app)
        archive_symbols(app.parent, output / f"Glyvox-{version}-{build}-dSYMs.zip")
        sign_app(app, identity)
        signing = inspect_app(app)
        logged([sys.executable, source / "scripts/reproducible.py", "check", app], source, output / "build.log")
        inspect_code(app, POLICY["teamID"])
        inspect_command(app)
        logged([sys.executable, source / "scripts/verify-updater.py", "--sparkle", tools.parent, "--ephemeral-key"],
               source, output / "updater.log")
        logged([sys.executable, source / "scripts/verify-updater.py", "--sparkle", tools.parent,
                "--ephemeral-key", "--legacy-source"], source, output / "updater.log")
        # Package to a fresh directory, then replace only our generated local output.
        with tempfile.TemporaryDirectory(prefix="glyvox-package-", dir=output) as temporary:
            artifacts = Path(temporary)
            logged([sys.executable, source / "scripts/package-update.py", "--app", app,
                    "--sparkle-bin", tools, "--output", artifacts, "--release-notes", output / "notes.html",
                    "--download-url-prefix", f"https://github.com/{REPO}/releases/download/{tag}/",
                    *(["--rehearse"] if rehearse else [])], source, output / "build.log")
            for asset in list(artifacts.iterdir()):
                if asset.is_file() and asset.suffix in (".xml", ".dmg", ".json"):
                    asset.replace(output / asset.name)  # Same volume, so nothing is written again.
    archive = output / f"Glyvox-{version}-{build}-arm64.dmg"
    assets = [archive, output / "appcast.xml"]
    stable = output / STABLE_DMG
    stable.unlink(missing_ok=True)
    if has_stable_dmg(version) and not rehearse:
        # The appcast keeps pointing at the versioned DMG; this copy only serves fixed links.
        clone(archive, stable)
        assets.append(stable)
    manifest = {"commit": commit, "tag": tag, "version": version, "build": build, "signing": signing,
                "verification": verification, "shortTests": short_tests,
                "nativeChecks": native_checks, "liveInsertion": live_insertion,
                "sha256": {p.name: sha256(p) for p in assets}}
    if matrix is not None:
        manifest["insertionMatrix"] = matrix
    if rehearse:
        # The same record under a name that can never pass for a release.
        (output / "rehearsal.json").write_text(json.dumps(manifest, indent=2) + "\n")
        check_published(source, output, [archive, output / "appcast.xml", output / "rehearsal.json", notes])
        print(f"Rehearsed {tag} without notarization or upload: {output}", flush=True)
        return
    manifest["notarization"] = json.loads((output / "notarization.json").read_text())
    validate_manifest(manifest, commit, tag)
    (output / "release.json").write_text(json.dumps(manifest, indent=2) + "\n")
    check_published(source, output, [archive, output / "appcast.xml", output / "release.json", notes])
    # Public notes come from the changelog only; test scope, acceptance gaps and
    # the build commit stay in release.json (and the vault).
    gh("release", "create", tag, *assets, output / "release.json",
       "--repo", REPO, "--draft", "--target", "main", "--title", f"Glyvox {version} (build {build})",
       "--notes-file", notes)
    with tempfile.TemporaryDirectory(prefix="glyvox-upload-check-") as temporary:
        download_and_verify(tag, commit, Path(temporary))
    print(f"Verified draft {tag}. GitHub will publish it after this commit reaches main.", flush=True)


def publish(commit):
    # Runs in GitHub Actions or explicitly after a successful push for recovery.
    actual = gh("api", f"repos/{REPO}/git/ref/heads/main", "--jq", ".object.sha", capture=True)
    if actual != commit:
        raise RuntimeError("main has moved; refusing to publish an older build as latest")
    build = int(run("git", "rev-list", "--count", commit, capture=True))
    project = run("git", "show", f"{commit}:project.yml", capture=True)
    _, tag = version_for(project, build)
    release = release_for(tag)
    if not release:
        # The hook skips website/guidance-only pushes; so does publication.
        if not needs_app_release(commit):
            return
        raise RuntimeError("No locally built draft. Run the release hook on the signing Mac, then rerun this workflow.")
    with tempfile.TemporaryDirectory(prefix="glyvox-publish-") as temporary:
        manifest = download_and_verify(tag, commit, Path(temporary))
    if manifest["build"] != build:
        raise RuntimeError("Release build does not match commit history")
    check_previous_release()
    if not release["draft"]:
        target = gh("api", f"repos/{REPO}/git/ref/tags/{tag}", "--jq", ".object.sha", capture=True)
        if target != commit:
            raise RuntimeError("Published release tag points at another commit")
        print(f"Already published: https://github.com/{REPO}/releases/tag/{tag}")
        return
    # Recheck immediately before publication after potentially slow downloads.
    if gh("api", f"repos/{REPO}/git/ref/heads/main", "--jq", ".object.sha", capture=True) != commit:
        raise RuntimeError("main moved during validation; refusing stale publication")
    gh("release", "edit", tag, "--repo", REPO, "--target", commit, "--draft=false", "--latest")
    print(f"Published: https://github.com/{REPO}/releases/tag/{tag}")


def install_hook():
    hook = Path(run("git", "rev-parse", "--git-path", "hooks/pre-push", capture=True))
    if not hook.is_absolute():
        hook = ROOT / hook
    content = (ROOT / ".githooks/pre-push").read_bytes()
    if hook.exists() and b"Glyvox local release hook" not in hook.read_bytes():
        raise RuntimeError(f"Existing hook at {hook}; integrate .githooks/pre-push without overwriting it")
    hook.parent.mkdir(parents=True, exist_ok=True)
    hook.write_bytes(content)
    hook.chmod(0o755)
    print(f"Installed {hook}. Every push to origin/main now prepares a local DMG.")


def check_update_key():
    """Fail before the long build when the Sparkle key's Keychain item has another name.

    Looks the item up without reading it, so macOS never asks. Packaging still compares
    the public keys."""
    found = subprocess.run(["security", "find-generic-password", "-s", "https://sparkle-project.org", "-a", ACCOUNT],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    if found.returncode:
        raise RuntimeError(f"The Keychain has no Sparkle key for account {ACCOUNT}; "
                           "set GLYVOX_SPARKLE_ACCOUNT to the existing item's account (docs/updates.md)")


def check_commit_dates(previous, commit):
    """Refuse new commits made on this Mac outside UTC; published history cannot change.

    Git's configured identity tells which commits those are. An outside contributor's
    dates stay as they wrote them."""
    own = run("git", "config", "user.email", capture=True)
    log = run("git", "log", "--format=%h%x09%ae%x09%ce%x09%ai%x09%ci", f"{previous}..{commit}", capture=True)
    local = []
    for line in log.splitlines():
        name, author, committer, authored, committed = line.split("\t")
        if committer != own:
            continue
        dates = [committed] + ([authored] if author == own else [])
        if any(not date.endswith("+0000") for date in dates):
            local.append(name)
    if local:
        raise RuntimeError(f"Commits dated outside UTC: {', '.join(local)}. Commit with TZ=UTC "
                           "and rewrite these before pushing (docs/updates.md)")


def warn_unmerged_work():
    """List branches with commits main lacks, so a release never silently leaves
    finished work behind (.agents/skills/parallel-work). Informational: other
    sessions' in-progress branches must not block this push."""
    script = ROOT / "scripts/parallel_work.py"
    if not script.exists():
        return
    result = subprocess.run([sys.executable, str(script), "status", "--release"],
                            capture_output=True, text=True)
    blockers = [line.strip() for line in result.stdout.splitlines() if line.strip().startswith("BLOCKER")]
    if blockers:
        print("Unmerged work not in this release (merge it, report it, or park it):", file=sys.stderr)
        for line in blockers:
            print(f"  {line.removeprefix('BLOCKER ')}", file=sys.stderr)
    tidy = subprocess.run([sys.executable, str(script), "cleanup"], capture_output=True, text=True)
    removable = [line for line in tidy.stdout.splitlines() if line.startswith("Would remove")]
    if removable:
        print("Merged worktrees or branches to tidy (run `parallel_work.py cleanup --apply`):", file=sys.stderr)
        for line in removable:
            print(f"  {line.removeprefix('Would remove ')}", file=sys.stderr)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=["install-hook", "pre-push", "prepare", "publish", "rehearse"])
    parser.add_argument("arguments", nargs="*")
    parser.add_argument("--test-scope", choices=TEST_SCOPES,
                        default=os.environ.get("GLYVOX_RELEASE_TEST_SCOPE", "full"),
                        help="Use credential-free only when API-key/credential testing is excluded")
    parser.add_argument('--unverified-live-insertion', metavar='REASON',
                        default=os.environ.get('GLYVOX_UNVERIFIED_LIVE_INSERTION'),
                        help='Apply the user release policy: record incomplete live insertion checks and continue')
    parser.add_argument('--insertion-matrix', action='store_true',
                        default=os.environ.get('GLYVOX_INSERTION_MATRIX') == '1',
                        help='Also run the optional live insertion matrix (verify-insertion-matrix.py)')
    args = parser.parse_args()
    verification_for(args.test_scope)
    if args.command == "install-hook":
        install_hook()
        return
    if args.command == "publish":
        publish(args.arguments[0] if args.arguments else run("git", "rev-parse", "HEAD", capture=True))
        return
    commit = args.arguments[0] if args.arguments else "HEAD"
    if args.command == "pre-push":
        pushed = pushed_commit(sys.stdin.read())
        if not pushed:
            return
        if not args.arguments or args.arguments[0] != "origin":
            return
        url = args.arguments[1] if len(args.arguments) > 1 else ""
        if url not in (f"https://github.com/{REPO}.git", f"git@github.com:{REPO}.git", f"https://github.com/{REPO}"):
            raise RuntimeError("origin does not match the configured release repository")
        commit, previous = pushed
        if previous != ZERO:
            run("git", "merge-base", "--is-ancestor", previous, commit)
            check_commit_dates(previous, commit)
        warn_unmerged_work()
        if not needs_app_release(commit):
            return
    lock_path = ROOT / "dist/release.lock"
    lock_path.parent.mkdir(parents=True, exist_ok=True)
    with lock_path.open("w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        with release_keychain():
            prepare(commit, args.test_scope, args.unverified_live_insertion, args.insertion_matrix,
                    rehearse=args.command == "rehearse")


if __name__ == "__main__":
    try:
        main()
    except (RuntimeError, subprocess.CalledProcessError, OSError, ValueError) as error:
        print(f"Release failed: {error}", file=sys.stderr)
        sys.exit(1)
