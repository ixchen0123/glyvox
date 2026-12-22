#!/usr/bin/env python3
"""Fail the build when a public address or a counted control disappears.

site-contract.json lists what the published site already promises: every page
in every language, the anchors people link to, the discovery files, every
_redirects rule, and the controls the anonymous totals depend on (GROWTH.md).
Pages and anchors are named by their English path and hold in every language.

A missing entry fails. To take one away on purpose, move it to "retired" and
say where its visitors go ("to") and why ("why"); see README.md, Site contract.
--record adds what is new. It never removes or changes an entry.
Uses only Python's stdlib and the built site; no network requests.
"""

import argparse
import json
import re
import sys
from html.parser import HTMLParser
from pathlib import Path
from urllib.parse import unquote, urljoin, urlsplit


ROOT = Path(__file__).resolve().parents[1]
ORIGIN = "https://glyvox.com"
REPOSITORY = "/ixchen0123/glyvox"
KINDS = ("pages", "anchors", "files", "redirects", "counted")
# Not promises: names for assistive technology, and the page chrome.
PRIVATE_ID = re.compile(r"(^|-)(heading|title|summary|hint|label)$|^stage-")
ANCHOR_TAGS = {"section", "article", "div", "form", "p", "h2", "h3"}
# Feedback pages never count anything (src/lib/growth.ts).
UNCOUNTED = {"/feedback/"}


class Page(HTMLParser):
    def __init__(self, source):
        super().__init__(convert_charrefs=True)
        self.ids, self.anchors, self.links = set(), [], []
        self.growth, self.scripts, self.noindex = [], [], False
        self.feed(source)

    def handle_starttag(self, tag, attributes):
        attrs = dict(attributes)
        name = attrs.get("id")
        if name:
            self.ids.add(name)
            if tag in ANCHOR_TAGS and not PRIVATE_ID.search(name):
                self.anchors.append(name)
        if tag == "a" and attrs.get("href"):
            self.links.append(attrs["href"])
        if attrs.get("data-growth"):
            self.growth.append(attrs["data-growth"])
        if tag == "script" and attrs.get("src"):
            self.scripts.append(attrs["src"])
        if tag == "meta" and attrs.get("name") == "robots":
            self.noindex = "noindex" in attrs.get("content", "")


def loads_counter(dist, page, cache={}):
    """Whether the page's own scripts include the one that counts."""
    pending, seen = list(page.scripts), set()
    while pending:
        name = pending.pop().rsplit("/", 1)[-1]
        if name in seen:
            continue
        seen.add(name)
        path = dist / "_astro" / name
        if path not in cache:
            cache[path] = path.read_text() if path.is_file() else ""
        if "/api/growth" in cache[path]:
            return True
        pending += re.findall(r'(?:from|import)\s*"\./([^"]+)"', cache[path])
    return False


def counted(dist, path, page):
    """What each control on the page adds to, and how many controls do."""
    if path in UNCOUNTED or not loads_counter(dist, page):
        return {}
    found = {"visit": 1}
    for action in page.growth:
        found[action] = found.get(action, 0) + 1
    for href in page.links:
        link = urlsplit(urljoin(ORIGIN + path, href))
        parts = link.path.split("/")
        if link.netloc == "github.com" and (link.path + "/").startswith(REPOSITORY + "/"):
            found["github"] = 1
        elif link.netloc == urlsplit(ORIGIN).netloc and link.path.startswith("/download/"):
            found["download/" + parts[-1]] = 1
        elif link.netloc == urlsplit(ORIGIN).netloc and "guides" in parts[:-2] and parts[-2] != path.split("/")[-2]:
            found["guide"] = 1
    return found


def read_site(dist, languages):
    """The built site in the contract's terms, before languages are merged."""
    pages = {}
    for file in sorted(dist.rglob("*.html")):
        route = "/" + file.relative_to(dist).as_posix().removesuffix("index.html")
        page = Page(file.read_text())
        if page.noindex:
            continue
        code = next((c for c in languages if route.startswith(f"/{c}/")), "en")
        english = route if code == "en" else route[len(code) + 1:]
        pages[code, english] = page
    redirects = {}
    for line in (dist / "_redirects").read_text().splitlines():
        if line.strip() and not line.lstrip().startswith("#"):
            source, target, status = line.split()
            redirects[source] = f"{target} {status}"
    return pages, redirects


def discovery_files(dist):
    return sorted(
        "/" + file.relative_to(dist).as_posix()
        for pattern in ("*.xml", "*.txt", "*.png", "*/changelog.xml")
        for file in dist.glob(pattern)
        if not re.fullmatch(r"sitemap-\d+\.xml", file.name)
    )


def localized(code, path):
    return path if code == "en" else f"/{code}{path}"


def check(contract, dist, actions):
    """Every broken promise, and the count of public things not yet listed."""
    problems, unlisted = [], []
    languages = contract["languages"]
    pages, redirects = read_site(dist, languages)
    retired = contract["retired"]

    def arrives(code, to):
        route, _, anchor = to.partition("#")
        page = pages.get((code, route))
        return page is not None and (not anchor or unquote(anchor) in page.ids)

    for kind in retired:
        if kind not in KINDS:
            problems.append(f"retired: unknown kind {kind}.")
    for kind in KINDS:
        for name, entry in retired.get(kind, {}).items():
            if not str(entry.get("why", "")).strip():
                problems.append(f"retired {kind} {name}: say why.")
            if kind != "counted" and not str(entry.get("to", "")).startswith("/"):
                problems.append(f'retired {kind} {name}: say where its visitors go ("to").')
            elif kind in ("anchors", "pages", "redirects"):
                for code in languages if kind != "redirects" else ["en"]:
                    if not arrives(code, entry["to"]):
                        problems.append(f"retired {kind} {name}: {localized(code, entry['to'])} does not exist.")

    for path, promise in contract["pages"].items():
        if path in retired.get("pages", {}):
            problems.append(f"page {path} is both listed and retired.")
        for code in languages:
            where = localized(code, path)
            page = pages.get((code, path))
            if page is None:
                problems.append(f"page {where} is gone.")
                continue
            for anchor in promise["anchors"]:
                if anchor not in page.ids:
                    problems.append(f"anchor {where}#{anchor} is gone.")
            found = counted(dist, path, page)
            for marker, least in promise["counted"].items():
                if found.get(marker, 0) < least:
                    problems.append(f"counted control {marker} on {where}: {found.get(marker, 0)} of {least}.")
            for marker in found:
                action = marker.split("/")[0]
                if action != "download" and action not in actions:
                    problems.append(f"{where}: {marker} is not an action in src/lib/growth.ts.")
    for path in retired.get("pages", {}):
        for code in languages:
            where = localized(code, path)
            if (code, path) in pages:
                problems.append(f"page {where} is retired but still built.")
            target = f"{localized(code, retired['pages'][path].get('to', ''))} 301"
            for source in {where, where.rstrip("/")}:
                if redirects.get(source) != target:
                    problems.append(f"retired page {where}: _redirects must send {source} to {target}.")
    for name in retired.get("anchors", {}):
        path, _, anchor = name.partition("#")
        if anchor in contract["pages"].get(path, {}).get("anchors", []):
            problems.append(f"anchor {name} is both listed and retired.")
        for code in languages:
            if (code, path) in pages and anchor in pages[code, path].ids:
                problems.append(f"anchor {localized(code, name)} is retired but still built.")
    for name in contract["files"]:
        if not (dist / name.lstrip("/")).is_file():
            problems.append(f"file {name} is gone.")
    for source, target in contract["redirects"].items():
        if redirects.get(source) != target:
            problems.append(f"redirect {source} → {target} is {'gone' if source not in redirects else 'now ' + redirects[source]}.")

    for (code, path), page in pages.items():
        promise = contract["pages"].get(path)
        if promise is None:
            unlisted.append(localized(code, path))
        elif code == "en":
            unlisted += [f"{path}#{anchor}" for anchor in page.anchors if anchor not in promise["anchors"]]
            unlisted += [f"{path} counts {marker}" for marker in counted(dist, path, page) if marker not in promise["counted"]]
    unlisted += [name for name in discovery_files(dist) if name not in contract["files"]]
    unlisted += [source for source in redirects if source not in contract["redirects"]]
    return problems, unlisted


def record(contract, dist):
    """Add what the build has and the contract lacks, in every language."""
    languages = contract["languages"]
    pages, redirects = read_site(dist, languages)
    for path in sorted({path for _, path in pages}):
        versions = [pages.get((code, path)) for code in languages]
        if None in versions:
            sys.exit(f"{path} is not built in every language.")
        promise = contract["pages"].setdefault(path, {"anchors": [], "counted": {}})
        shared = set.intersection(*(set(page.anchors) for page in versions))
        promise["anchors"] += [a for a in versions[0].anchors if a in shared and a not in promise["anchors"]]
        totals = [counted(dist, path, page) for page in versions]
        for marker in totals[0]:
            promise["counted"].setdefault(marker, min(total.get(marker, 0) for total in totals))
    contract["files"] += [name for name in discovery_files(dist) if name not in contract["files"]]
    for source, target in redirects.items():
        contract["redirects"].setdefault(source, target)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--record", action="store_true", help="Add new pages, anchors, files, redirects and counted controls")
    args = parser.parse_args()
    dist, file = ROOT / "dist", ROOT / "site-contract.json"
    contract = json.loads(file.read_text())
    if args.record:
        record(contract, dist)
        file.write_text(json.dumps(contract, indent=2, ensure_ascii=False) + "\n")
    source = (ROOT / "src/lib/growth.ts").read_text()
    actions = re.findall(r'"([a-z-]+)"', re.search(r"export const actions = \[(.*?)\]", source, re.S)[1])
    problems, unlisted = check(contract, dist, actions)
    if problems:
        sys.exit("Site contract broken (site-contract.json; README.md, Site contract):\n  " + "\n  ".join(problems))
    pages = contract["pages"].values()
    print(f"Site contract kept: {len(pages)} pages in {len(contract['languages'])} languages, {sum(len(p['anchors']) for p in pages)} anchors, {sum(len(p['counted']) for p in pages)} counted controls, {len(contract['files'])} files, {len(contract['redirects'])} redirects.")
    if unlisted:
        print(f"Not listed yet ({len(unlisted)}): {', '.join(unlisted[:8])}{' …' if len(unlisted) > 8 else ''}. Run pnpm --filter @glyvox/marketing contract:record in the same change.")


if __name__ == "__main__":
    main()
