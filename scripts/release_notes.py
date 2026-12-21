#!/usr/bin/env python3
"""Release notes from the website changelog (AD-222).

The English entry for the released version in
apps/marketing/src/data/changelog.ts is the one source: this module renders it
as the GitHub release notes (Markdown) and the in-app update notes (HTML for
Sparkle's appcast). Test scope, acceptance gaps and build commits stay in
release.json and the vault, never in public notes.

Outside contributors are found in the release's commits (authors other than
the maintainer, `Contributed-by: Name <login>` trailers, merged pull requests)
and must each have a `thanks` item in the entry, which words the credit.

    python3 scripts/release_notes.py <version> [--previous TAG --tag TAG] [--html]
"""
import argparse
import html
import json
from pathlib import Path
import re
import shutil
import subprocess

REPO = "ixchen0123/glyvox"
ROOT = Path(__file__).resolve().parents[1]
CHANGELOG = Path("apps/marketing/src/data/changelog.ts")
KINDS = (("new", "New"), ("improved", "Improved"), ("fixed", "Fixed"))
# Commits by these authors need no thanks; Co-Authored-By trailers (coding
# agents) are never read.
MAINTAINER_EMAILS = {"77297401+ixchen0123@users.noreply.github.com"}
MAINTAINER_LOGINS = {"ixchen0123"}
INSTALL = ("Download Glyvox.dmg, open it, and drag Glyvox into Applications.\n"
           "Requires Apple Silicon and macOS 15 or later. Notarized by Apple.")
CONTRIBUTED_BY = re.compile(r"^\s*(?P<name>.+?)\s*<(?P<login>[A-Za-z0-9](?:[A-Za-z0-9-]{0,38}))>\s*$")
LOGIN = re.compile(r"^[A-Za-z0-9](?:[A-Za-z0-9-]{0,38})$")
NOREPLY = re.compile(r"^(?:\d+\+)?(?P<login>[A-Za-z0-9-]+)@users\.noreply\.github\.com$")
MERGE_PR = re.compile(r"^Merge pull request #(?P<pr>\d+) from (?P<login>[A-Za-z0-9-]+)/")
SQUASH_PR = re.compile(r"\(#(?P<pr>\d+)\)\s*$")


class NotesError(RuntimeError):
    pass


def load_changelog(source=ROOT):
    """The English changelog entries, read by Node from the committed TypeScript."""
    node = shutil.which("node")
    if not node:
        raise NotesError("Release notes need Node.js to read apps/marketing/src/data/changelog.ts")
    path = (Path(source) / CHANGELOG).resolve()
    if not path.is_file():
        raise NotesError(f"Missing {CHANGELOG}")
    script = ("const {changelog} = await import(process.argv[1]);"
              "process.stdout.write(JSON.stringify(changelog));")
    result = subprocess.run([node, "--input-type=module", "--no-warnings", "-e", script, path.as_uri()],
                            capture_output=True, text=True)
    if result.returncode:
        raise NotesError(f"Could not read {CHANGELOG}: {result.stderr.strip()}")
    return json.loads(result.stdout)


def entry_for(changelog, version):
    """The released version's entry, complete enough to publish."""
    matches = [entry for entry in changelog if entry.get("version") == version]
    if not matches:
        raise NotesError(f"{CHANGELOG} has no entry for {version}: add one (title, changes with a kind) "
                         "before releasing; it is the release notes.")
    if len(matches) > 1:
        raise NotesError(f"{CHANGELOG} has {len(matches)} entries for {version}")
    entry = matches[0]
    if not entry.get("title", "").strip():
        raise NotesError(f"The {version} changelog entry needs a title")
    changes = entry.get("changes") or []
    if not changes:
        raise NotesError(f"The {version} changelog entry lists no changes")
    kinds = {kind for kind, _ in KINDS}
    for change in changes:
        if change.get("kind") not in kinds:
            raise NotesError(f"Give the {version} change {change.get('title')!r} a kind: new, improved or fixed")
        if not change.get("title", "").strip() or not change.get("description", "").strip():
            raise NotesError(f"Every {version} change needs a title and a description")
    for person in entry.get("thanks") or []:
        if not LOGIN.match(person.get("login", "")) or not person.get("name") or not person.get("for"):
            raise NotesError(f"Every {version} thanks item needs a name, a GitHub login and what they did")
    return entry


def git(*args, cwd=ROOT):
    return subprocess.run(["git", *args], cwd=cwd, check=True, capture_output=True, text=True).stdout


def github_login(sha):
    """The GitHub account GitHub linked to a commit's author, or None."""
    result = subprocess.run(["gh", "api", f"repos/{REPO}/commits/{sha}", "--jq", ".author.login // empty"],
                            capture_output=True, text=True)
    return result.stdout.strip() or None if result.returncode == 0 else None


def contributors(revisions, cwd=ROOT, resolve_login=github_login):
    """Outside contributors in a revision range: {login: {"name", "pr", "commits"}}.

    Reads commit authors, `Contributed-by:` trailers and pull request numbers in
    merge and squash subjects. An author with no GitHub account is reported
    under their name in angle brackets so the release still stops for thanks."""
    fields = "%H%x1f%an%x1f%ae%x1f%s%x1f%(trailers:key=Contributed-by,valueonly,separator=%x1d)%x1e"
    found = {}

    def add(login, name, sha, pr=None):
        if login in MAINTAINER_LOGINS:
            return
        person = found.setdefault(login, {"name": name, "pr": None, "commits": []})
        if sha not in person["commits"]:
            person["commits"].append(sha)
        person["pr"] = person["pr"] or pr

    for record in git("log", "--reverse", "--no-show-signature", f"--format={fields}", revisions, cwd=cwd).split("\x1e"):
        if not record.strip():
            continue
        sha, name, email, subject, trailers = record.strip("\n").split("\x1f")
        merge, squash = MERGE_PR.match(subject), SQUASH_PR.search(subject)
        pr = int((merge or squash).group("pr")) if (merge or squash) else None
        if merge:
            add(merge.group("login"), merge.group("login"), sha, pr)
        for value in filter(None, (part.strip() for part in trailers.split("\x1d"))):
            match = CONTRIBUTED_BY.match(value)
            if not match:
                raise NotesError(f"Commit {sha[:8]} has a malformed trailer: Contributed-by: {value} "
                                 "(write Contributed-by: Name <github-login>)")
            add(match.group("login"), match.group("name"), sha, pr)
        if email in MAINTAINER_EMAILS or merge:
            continue
        noreply = NOREPLY.match(email)
        login = noreply.group("login") if noreply else resolve_login(sha)
        add(login or f"<{name}>", name, sha, pr)
    return found


def thanks_for(entry, found):
    """The entry's thanks, with detected pull requests; every contributor must be thanked."""
    thanked = {person["login"].lower(): dict(person) for person in entry.get("thanks") or []}
    missing = []
    for login, person in found.items():
        if login.lower() in thanked:
            known = thanked[login.lower()]
            known["pr"] = known.get("pr") or person["pr"]
        else:
            commits = ", ".join(sha[:8] for sha in person["commits"])
            missing.append(f"{person['name']} ({'@' + login if LOGIN.match(login) else 'no GitHub account found'}; {commits})")
    if missing:
        raise NotesError(f"Thank every outside contributor in the {entry['version']} changelog entry "
                         f"(`thanks`): {'; '.join(missing)}")
    return list(thanked.values())


def _sentence(title):
    title = title.strip()
    return title if title[-1:] in ".!?" else title + "."


def compare_url(previous, tag):
    return f"https://github.com/{REPO}/compare/{previous}...{tag}" if previous and tag else None


def markdown(entry, thanks=(), previous=None, tag=None):
    lines = [f"## {entry['title']}", ""]
    for kind, heading in KINDS:
        changes = [change for change in entry["changes"] if change["kind"] == kind]
        if changes:
            lines += [f"### {heading}", ""]
            lines += [f"- **{_sentence(change['title'])}** {change['description']}" for change in changes]
            lines.append("")
    if thanks:
        lines += ["### Thanks", ""]
        for person in thanks:
            pr = f" (#{person['pr']})" if person.get("pr") else ""
            lines.append(f"- @{person['login']} for {person['for']}{pr}")
        lines.append("")
    lines += ["---", INSTALL]
    url = compare_url(previous, tag)
    if url:
        lines.append(f"Full changelog: {url}")
    return "\n".join(lines) + "\n"


def html_notes(entry, thanks=(), previous=None, tag=None):
    """Embedded appcast notes: an HTML fragment (no DOCTYPE or body), every value escaped."""
    e = lambda text: html.escape(str(text), quote=True)
    parts = [f"<h2>{e(entry['title'])}</h2>"]
    for kind, heading in KINDS:
        changes = [change for change in entry["changes"] if change["kind"] == kind]
        if changes:
            items = "".join(f"<li><strong>{e(_sentence(change['title']))}</strong> {e(change['description'])}</li>"
                            for change in changes)
            parts.append(f"<h3>{heading}</h3><ul>{items}</ul>")
    if thanks:
        items = []
        for person in thanks:
            profile = f"https://github.com/{person['login']}"
            pr = (f' (<a href="https://github.com/{REPO}/pull/{int(person["pr"])}">#{int(person["pr"])}</a>)'
                  if person.get("pr") else "")
            items.append(f'<li><a href="{e(profile)}">@{e(person["login"])}</a> for {e(person["for"])}{pr}</li>')
        parts.append(f"<h3>Thanks</h3><ul>{''.join(items)}</ul>")
    url = compare_url(previous, tag)
    if url:
        parts.append(f'<p><a href="{e(url)}">Full changelog</a></p>')
    return "\n".join(parts) + "\n"


def notes(version, source=ROOT, previous=None, tag=None, revisions=None, resolve_login=github_login):
    """(markdown, html) for a release; raises NotesError when the changelog is not ready."""
    entry = entry_for(load_changelog(source), version)
    found = contributors(revisions, resolve_login=resolve_login) if revisions else {}
    thanks = thanks_for(entry, found)
    return markdown(entry, thanks, previous, tag), html_notes(entry, thanks, previous, tag)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("version")
    parser.add_argument("--previous", help="Previous release tag, for the compare link and contributors")
    parser.add_argument("--tag", help="This release's tag (or a commit for a preview)")
    parser.add_argument("--html", action="store_true", help="Print the appcast HTML instead of Markdown")
    args = parser.parse_args()
    revisions = f"{args.previous}..{args.tag}" if args.previous and args.tag else None
    text, fragment = notes(args.version, previous=args.previous, tag=args.tag, revisions=revisions)
    print(fragment if args.html else text, end="")


if __name__ == "__main__":
    try:
        main()
    except NotesError as error:
        raise SystemExit(f"error: {error}")
