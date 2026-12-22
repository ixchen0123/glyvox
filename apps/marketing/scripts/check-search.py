#!/usr/bin/env python3
"""Check the shipped search contract, optionally against a local HTTP preview.

No network requests unless --base-url is supplied. Uses only Python's stdlib.
"""

import argparse
import json
import re
import struct
from html.parser import HTMLParser
from pathlib import Path
from urllib.error import HTTPError
from urllib.parse import unquote, urljoin, urlsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener
from urllib.robotparser import RobotFileParser
from unicodedata import east_asian_width
from xml.etree import ElementTree as ET


ROOT = Path(__file__).resolve().parents[1]
DIST = ROOT / "dist"
# The site's languages (src/i18n/index.ts reads the same file): English at the
# root, every other language under /<code>/ with the English slug.
LANGUAGES = json.loads((ROOT / "src" / "i18n" / "locales.json").read_text())


# Search results cut titles and descriptions by width; a wide (CJK)
# character takes about two Latin ones.
TITLE_WIDTH = 60
DESCRIPTION_WIDTH = 160


def width(text):
    return sum(2 if east_asian_width(char) in "WF" else 1 for char in text)


class Page(HTMLParser):
    def __init__(self, source):
        super().__init__(convert_charrefs=True)
        self.meta = {}
        self.links = []
        self.anchors = []
        self.ids = set()
        self.h1_count = 0
        self.title = ""
        self.in_title = False
        self.in_schema = False
        self.schemas = []
        self.schema = ""
        self.language = None
        self.direction = None
        self.og_alternates = []
        self.feed(source)

    def handle_starttag(self, tag, attributes):
        attrs = dict(attributes)
        if attrs.get("id"):
            self.ids.add(attrs["id"])
        if tag == "html":
            self.language = attrs.get("lang")
            self.direction = attrs.get("dir")
        if tag == "meta":
            self.meta[attrs.get("name", attrs.get("property"))] = attrs.get("content", "")
            if attrs.get("property") == "og:locale:alternate":
                self.og_alternates.append(attrs.get("content", ""))
        if tag == "link":
            self.links.append(attrs)
        if tag == "a" and "href" in attrs:
            self.anchors.append(attrs["href"])
        if tag == "h1":
            self.h1_count += 1
        if tag == "title":
            self.in_title = True
        if tag == "script" and attrs.get("type") == "application/ld+json":
            self.in_schema = True
            self.schema = ""

    def handle_endtag(self, tag):
        if tag == "title":
            self.in_title = False
        if tag == "script" and self.in_schema:
            self.schemas.append(json.loads(self.schema))
            self.in_schema = False

    def handle_data(self, value):
        if self.in_title:
            self.title += value
        if self.in_schema:
            self.schema += value

    def hrefs(self, relation):
        return [link["href"] for link in self.links if link.get("rel") == relation]


def page_alternate_locales(page):
    return set(page.og_alternates)


def graph_nodes(value):
    if isinstance(value, dict):
        yield value
        for child in value.values():
            yield from graph_nodes(child)
    elif isinstance(value, list):
        for child in value:
            yield from graph_nodes(child)


def check(base_url=None):
    errors = []

    def require(condition, message):
        if not condition:
            errors.append(message)

    files = sorted(DIST.rglob("*.html"))
    require(bool(files), "No built HTML. Run astro build first.")
    pages = {}
    for path in files:
        relative = path.relative_to(DIST).as_posix()
        route = "/" + relative.removesuffix("index.html") if relative.endswith("index.html") else "/" + relative
        try:
            pages[route] = Page(path.read_text())
        except (ValueError, UnicodeError) as error:
            errors.append(f"{route}: invalid HTML/JSON-LD: {error}")
    if "/" not in pages:
        raise AssertionError("Built homepage missing.")
    home = pages["/"]
    origin = urlsplit(home.hrefs("canonical")[0])._replace(path="", query="", fragment="").geturl()
    require(origin.startswith("https://"), "Canonical origin must use HTTPS.")
    indexable = {route: page for route, page in pages.items() if "noindex" not in page.meta.get("robots", "")}
    require("/design/" in pages and "/design/" not in indexable, "Design reference must remain noindex.")
    require("/404.html" in pages and "/404.html" not in indexable, "404 must remain noindex.")
    require(not pages.get("/404.html", home).hrefs("canonical"), "404 must not canonicalize missing paths.")
    titles, descriptions = set(), set()
    adjacency = {}
    prefixed = [language for language in LANGUAGES if language["code"] != "en"]
    def locale_of(route):
        return next((language for language in prefixed if route.startswith(f"/{language['code']}/")), LANGUAGES[0])
    def language_of(route):
        return locale_of(route)["tag"]
    feature_sets = set()
    # Every hreflang value of a language: its tag and, for Chinese, the script
    # alone, which serves readers outside the tag's region.
    hreflangs = {language["tag"]: {language["tag"], language["script"]} if "script" in language else {language["tag"]} for language in LANGUAGES}
    tag_of = {value: tag for tag, values in hreflangs.items() for value in values}
    require({"zh-Hant", "zh-Hans"} <= set(tag_of), "Chinese must be offered by script, not only by region.")
    og_locales = {language["tag"]: language["og"] for language in LANGUAGES}
    readme = (ROOT.parent.parent / "README.md").read_text()
    repo = "https://github.com/ixchen0123/glyvox"
    build = repo + "#build-from-source"
    require("## Build from source" in readme.splitlines(), "README build heading changed.")
    version = re.search(r'version: "([0-9.]+)"', (ROOT / "src/data/changelog.ts").read_text()).group(1)
    download_routes = set()
    for route, page in pages.items():
        require(page.language == language_of(route), f"{route}: expected lang {language_of(route)}, got {page.language}.")
        require(page.direction == locale_of(route)["dir"], f"{route}: expected dir {locale_of(route)['dir']}, got {page.direction}.")
        require(page.h1_count == 1, f"{route}: expected one H1, got {page.h1_count}.")
        adjacency[route] = set()
        for href in page.anchors:
            if href.startswith(repo + "#build"):
                require(href == build, f"{route}: broken GitHub build anchor {href}.")
            link = urlsplit(urljoin(origin + route, href))
            if link.netloc != urlsplit(origin).netloc or link.scheme not in ("http", "https"):
                continue
            target = unquote(link.path)
            if target.startswith("/download/"):
                code = locale_of(route)["code"]
                download_routes.add(target)
                slug = route.rstrip("/").split("/")[-1]
                slots = ["hero", "footer"] if route in ("/", f"/{code}/") else [slug]
                require(target in [f"/download/{code}/{slot}" for slot in slots]
                        and not link.query and not link.fragment, f"{route}: invalid DMG link {href}.")
                continue
            exists = target in pages or (DIST / target.lstrip("/")).is_file()
            require(exists, f"{route}: broken internal link {href}.")
            if target in pages:
                adjacency[route].add(target)
                if link.fragment:
                    require(unquote(link.fragment) in pages[target].ids, f"{route}: missing anchor {href}.")
        if route not in indexable:
            continue
        require(route.endswith("/"), f"{route}: HTML canonical routes must use trailing slashes.")
        require(page.hrefs("canonical") == [origin + route], f"{route}: canonical must match sitemap URL.")
        require(page.title.strip() and page.title not in titles, f"{route}: missing/duplicate title.")
        titles.add(page.title)
        require(width(page.title) <= TITLE_WIDTH, f"{route}: title wider than {TITLE_WIDTH} ({width(page.title)}).")
        description = page.meta.get("description", "")
        require(description.strip() and description not in descriptions, f"{route}: missing/duplicate description.")
        require(width(description) <= DESCRIPTION_WIDTH, f"{route}: description wider than {DESCRIPTION_WIDTH} ({width(description)}).")
        descriptions.add(description)
        require(page.meta.get("og:url") == origin + route, f"{route}: OG URL mismatch.")
        require(page.meta.get("og:locale") == og_locales[language_of(route)], f"{route}: OG locale mismatch.")
        require(page.meta.get("og:title") == page.title, f"{route}: OG title mismatch.")
        require(page.meta.get("og:description") == description, f"{route}: OG description mismatch.")
        require(page.meta.get("og:site_name") == "Glyvox", f"{route}: missing site name.")
        require(page.meta.get("twitter:card") == "summary_large_image", f"{route}: missing large social preview.")
        require(page.meta.get("og:image:width") == "1200" and page.meta.get("og:image:height") == "630", f"{route}: social image dimensions.")
        require(page.meta.get("og:image:alt"), f"{route}: social image alt missing.")
        card = "/social-card.png" if locale_of(route)["code"] == "en" else f"/social-card-{locale_of(route)['code']}.png"
        require(page.meta.get("og:image") == origin + card, f"{route}: social image URL mismatch.")
        robots = page.meta.get("robots", "")
        require("max-image-preview:large" in robots, f"{route}: large preview permission missing.")
        require(not re.search(r"nosnippet|noai|max-snippet:0", robots), f"{route}: unexpected snippet restriction.")
        feed_path = ("/" if locale_of(route)["code"] == "en" else f"/{locale_of(route)['code']}/") + "changelog.xml"
        require(any(link.get("type") == "application/rss+xml" and urljoin(origin, link.get("href", "")) == origin + feed_path for link in page.links), f"{route}: RSS discovery missing.")
        nodes = [node for schema in page.schemas for node in graph_nodes(schema)]
        require(any(node.get("@type") == "WebPage" and node.get("url") == origin + route and node.get("inLanguage") == language_of(route) for node in nodes), f"{route}: WebPage structured data missing or in the wrong language.")
        require(not any("aggregateRating" in node or "review" in node for node in nodes), f"{route}: unsupported review claim.")
        # Glyvox is free: every offer is the download or the source build at
        # no cost, never a paid plan.
        for node in nodes:
            for offer in node.get("offers", []) if isinstance(node.get("offers"), list) else [node["offers"]] if "offers" in node else []:
                require(offer.get("price") == "0" and offer.get("priceCurrency") == "USD", f"{route}: offer must be free (price 0, USD).")
        is_home = route == "/" or route in {f"/{language['code']}/" for language in prefixed}
        if "/guides/" in route and not route.endswith("/guides/"):
            article = next((node for node in nodes if node.get("@type") == "TechArticle"), {})
            require(article.get("author", {}).get("name") == "Glyvox" and article.get("inLanguage") == language_of(route), f"{route}: article author or language missing.")
            require(article.get("mainEntityOfPage", {}).get("@id") == origin + route + "#webpage", f"{route}: article page mismatch.")
        if is_home:
            require(any(node.get("@type") == "SoftwareSourceCode" and node.get("codeRepository") == repo for node in nodes), f"{route}: source repository missing.")
            app = next((node for node in nodes if node.get("@type") == "SoftwareApplication"), {})
            features = app.get("featureList", [])
            require(isinstance(features, list) and len(features) >= 5 and all(isinstance(f, str) and f.strip() for f in features), f"{route}: missing application features.")
            require(tuple(features) not in feature_sets, f"{route}: duplicate feature list across languages.")
            feature_sets.add(tuple(features))
            require(app.get("softwareVersion") == version and app.get("releaseNotes") == origin + route + "changelog/", f"{route}: release metadata mismatch.")
            require(app.get("downloadUrl") == repo + "/releases/latest/download/Glyvox.dmg", f"{route}: stale download URL.")
            require(build in page.anchors and repo in page.anchors, f"{route}: GitHub links missing.")
            require(route + "guides/review-dictation-before-pasting/" in adjacency[route], f"{route}: review guide unreachable.")
            require(any(node.get("@type") == "SoftwareApplication" and node.get("inLanguage") == language_of(route) for node in nodes), f"{route}: homepage SoftwareApplication missing or in the wrong language.")
            require(any(node.get("@type") == "SoftwareApplication" and node.get("offers") for node in nodes), f"{route}: homepage SoftwareApplication has no free offer.")
    root_nodes = [node for schema in home.schemas for node in graph_nodes(schema)]
    require(any(node.get("@type") == "WebSite" and node.get("name") == "Glyvox" and node.get("url") == origin + "/" for node in root_nodes), "Homepage WebSite identity missing.")
    require(any(node.get("@type") == "SoftwareApplication" and node.get("name") == "Glyvox" for node in root_nodes), "Homepage software identity missing.")
    reachable, pending = set(), ["/"]
    while pending:
        route = pending.pop()
        if route not in reachable:
            reachable.add(route)
            pending.extend(adjacency.get(route, set()) - reachable)
    require(set(indexable) <= reachable, f"Orphan pages: {set(indexable) - reachable}")
    # Translated pages: every alternate set names each language version once,
    # includes the page itself, points x-default at the English page, and is
    # identical on every member (reciprocal). Every page under a language
    # prefix is a translation listed in locales.json, and every listed
    # translation exists.
    alternate_sets = {}
    for route, page in indexable.items():
        alternates = {link["hreflang"]: link.get("href", "") for link in page.links if link.get("rel") == "alternate" and link.get("hreflang")}
        require(len(alternates) == len([link for link in page.links if link.get("rel") == "alternate" and link.get("hreflang")]), f"{route}: duplicate hreflang.")
        locale = locale_of(route)
        if locale["code"] != "en":
            require(bool(alternates), f"{route}: translated page without hreflang alternates.")
            require(route[len(locale["code"]) + 1:] in locale["paths"], f"{route}: translated page missing from locales.json.")
        if not alternates:
            continue
        alternate_sets[route] = alternates
        require(alternates.get(language_of(route)) == origin + route, f"{route}: hreflang set must include the page itself.")
        require({"en", "x-default"} <= set(alternates) and len(alternates) >= 3, f"{route}: hreflang set must name en, x-default and at least one translation.")
        english_route = route[len(locale["code"]) + 1:] if locale["code"] != "en" else route
        expected_languages = {"en", "x-default"}.union(*(hreflangs[language["tag"]] for language in prefixed if english_route in language["paths"]))
        require(set(alternates) == expected_languages, f"{route}: hreflang set {sorted(alternates)} differs from locales.json {sorted(expected_languages)}.")
        require(alternates.get("x-default") == alternates.get("en"), f"{route}: x-default must be the English page.")
        for language, target in alternates.items():
            path = urlsplit(target).path
            require(target.startswith(origin + "/") and path in indexable, f"{route}: hreflang {language} targets a non-indexable page {target}.")
            if language != "x-default":
                require(language_of(path) == tag_of.get(language), f"{route}: hreflang {language} targets a {language_of(path)} page.")
    for route, alternates in alternate_sets.items():
        for language, target in alternates.items():
            path = urlsplit(target).path
            require(alternate_sets.get(path) == alternates, f"{route}: hreflang alternates are not reciprocal with {path}.")
        require(page_alternate_locales(indexable[route]) == {og_locales[tag_of[language]] for language in alternates if tag_of.get(language, language_of(route)) != language_of(route)}, f"{route}: og:locale:alternate must list the other languages.")
    namespace = {"s": "http://www.sitemaps.org/schemas/sitemap/0.9", "x": "http://www.w3.org/1999/xhtml"}
    sitemap_index = ET.parse(DIST / "sitemap-index.xml")
    sitemap_urls = []
    sitemap_alternates = {}
    for loc in sitemap_index.findall("s:sitemap/s:loc", namespace):
        require(loc.text.startswith(origin + "/"), "Sitemap index origin mismatch.")
        sitemap = ET.parse(DIST / urlsplit(loc.text).path.lstrip("/"))
        sitemap_urls.extend(element.text for element in sitemap.findall("s:url/s:loc", namespace))
        for entry in sitemap.findall("s:url", namespace):
            location = entry.findtext("s:loc", "", namespace)
            sitemap_alternates[location] = {link.get("hreflang"): link.get("href") for link in entry.findall("x:link", namespace)}
    require(set(sitemap_urls) == {origin + route for route in indexable}, "Sitemap must contain exactly the indexable canonical HTML pages.")
    for language in prefixed:
        for path in language["paths"]:
            require(f"/{language['code']}{path}" in indexable, f"locales.json lists /{language['code']}{path}, which was not built.")
    require(len(sitemap_urls) == len(set(sitemap_urls)), "Duplicate sitemap URL.")
    for route in indexable:
        expected = {language: target for language, target in alternate_sets.get(route, {}).items() if language != "x-default"}
        require(sitemap_alternates.get(origin + route, {}) == expected, f"{route}: sitemap alternates differ from the page's hreflang links.")
    redirects = {}
    for line in (DIST / "_redirects").read_text().splitlines():
        if line.strip() and not line.lstrip().startswith("#"):
            source, target, status = line.split()
            redirects[source] = (target, status)
    for route in indexable:
        require(redirects.get(route + "index.html") == (route, "301"), f"{route}: missing permanent index.html redirect.")
        if route != "/":
            require(redirects.get(route.rstrip("/")) == (route, "301"), f"{route}: missing permanent slashless redirect.")
    robots_text = (DIST / "robots.txt").read_text()
    robots_parser = RobotFileParser()
    robots_parser.parse(robots_text.splitlines())
    require(robots_parser.site_maps() == [origin + "/sitemap-index.xml"], "Robots sitemap mismatch.")
    for bot in ["Googlebot", "Bingbot", "OAI-SearchBot", "Claude-SearchBot", "PerplexityBot", "ChatGPT-User", "Claude-User", "Perplexity-User", "GPTBot", "ClaudeBot", "ExampleBot"]:
        for url in sitemap_urls:
            require(robots_parser.can_fetch(bot, url), f"{bot} blocked from {url}.")
    # One feed per language, each linking to that language's changelog.
    feed_count = 0
    for language in LANGUAGES:
        prefix = "/" if language["code"] == "en" else f"/{language['code']}/"
        feed = ET.parse(DIST / prefix.lstrip("/") / "changelog.xml")
        require(feed.findtext("channel/language") == language["tag"], f"{prefix}changelog.xml: wrong language.")
        items = feed.findall("channel/item")
        feed_count += len(items)
        require(bool(items), f"{prefix}changelog.xml has no entries.")
        guids = []
        for item in items:
            link = item.findtext("link", "")
            target = urlsplit(link)
            require(target.netloc == urlsplit(origin).netloc and target.path == prefix + "changelog/" and target.fragment in pages[prefix + "changelog/"].ids, f"RSS entry target missing: {link}.")
            require(item.findtext("pubDate") and item.findtext("description"), f"RSS entry incomplete: {link}.")
            guids.append(item.findtext("guid"))
        require(len(guids) == len(set(guids)), f"{prefix}changelog.xml GUIDs must be unique.")
    for name in ("llms.txt", "llms-full.txt"):
        directory = (DIST / name).read_text()
        require(build in directory and version in directory and "/guides/review-dictation-before-pasting/" in directory, f"{name}: stale release, review or build information.")
        linked_pages = set()
        for link in re.findall(r"\]\((https://[^)]+)\)", directory):
            target = urlsplit(link)
            if target.netloc == urlsplit(origin).netloc:
                linked_pages.add(target.path)
                require(target.path in indexable, f"{name} links to non-indexable page {link}.")
                if target.fragment and target.path in pages:
                    require(target.fragment in pages[target.path].ids, f"{name}: broken fragment {link}.")
        if name == "llms.txt":
            require(linked_pages == set(indexable), f"{name}: missing pages {set(indexable) - linked_pages}")
        else:
            for language in LANGUAGES:
                prefix = "/" if language["code"] == "en" else f"/{language['code']}/"
                require(f"({origin}{prefix}#questions)" in directory, f"{name}: missing answer source {prefix}.")
            require(directory.count("\n### ") == 8 * len(LANGUAGES), f"{name}: incomplete localized questions.")
    for language in LANGUAGES:
        name = "social-card.png" if language["code"] == "en" else f"social-card-{language['code']}.png"
        image = (DIST / name).read_bytes()
        require(image[:8] == b"\x89PNG\r\n\x1a\n" and struct.unpack(">II", image[16:24]) == (1200, 630), f"{name}: social preview must be a real 1200x630 PNG.")
    require(re.fullmatch(r"[A-Za-z0-9-]{8,128}", (DIST / "indexnow-key.txt").read_text().strip()), "Invalid IndexNow key.")
    # Chrome drops an `animation` shorthand that names a scroll timeline, so
    # a minifier folding animation-timeline into it silently removes every
    # scroll-driven animation from the build (astro.config.mjs).
    for sheet in sorted((DIST / "_astro").glob("*.css")):
        for value in re.findall(r"animation:([^;}]*)", sheet.read_text()):
            require(not re.search(r"view\(|scroll\(|(?:^|[\s,])--[\w-]+", value), f"{sheet.name}: animation shorthand carries a timeline: {value.strip()[:80]}")
    expected_downloads = {f"/download/{language['code']}/{slot}" for language in LANGUAGES
                          for slot in ("hero", "footer", "support", "free-source-or-official-app", "let-ai-agents-use-glyvox")}
    require(download_routes == expected_downloads, "Missing or unexpected download placement.")
    if base_url:
        class NoRedirect(HTTPRedirectHandler):
            def redirect_request(self, *args, **kwargs):
                return None
        opener = build_opener(NoRedirect())
        # Identify this site checker to Cloudflare rather than using the generic urllib signature.
        opener.addheaders = [
            ("User-Agent", "GlyvoxSearchCheck/1.0 (+https://github.com/ixchen0123/glyvox)"),
            ("Accept", "*/*"),
        ]
        def fetch(route, **options):
            try:
                response = opener.open(Request(base_url.rstrip("/") + route, **options), timeout=15)
            except HTTPError as error:
                response = error
            with response:
                return response.code, response.headers, response.read()
        for path in sorted(download_routes | {"/download/readme"}):
            status, headers, _ = fetch(path, headers={"Sec-Fetch-Mode": "navigate", "DNT": "1"})
            require(status == 302 and headers.get("Location") == repo + "/releases/latest/download/Glyvox.dmg"
                    and "no-store" in headers.get("Cache-Control", ""), f"HTTP {path}: invalid DMG redirect.")
        status, _, _ = fetch("/api/growth", method="POST", data=b"", headers={
            "Origin": "https://glyvox.com", "X-Glyvox-Action": "visit/en/home", "DNT": "1"})
        require(status == 204, "Anonymous action endpoint must accept an empty POST with DNT.")
        for route in indexable:
            status, headers, body = fetch(route)
            require(status == 200 and "text/html" in headers.get("Content-Type", ""), f"HTTP {route}: expected HTML 200, got {status}.")
            require(not re.search(r"noindex|none|nosnippet|max-snippet:\s*0", headers.get("X-Robots-Tag", ""), re.I), f"HTTP {route}: restrictive X-Robots-Tag.")
            require(Page(body.decode()).hrefs("canonical") == [origin + route], f"HTTP {route}: canonical changed.")
            # Cloudflare adds its own measuring script to pages (see Privacy).
            body = re.sub(rb'<script[^>]+src="https://static\.cloudflareinsights\.com/[^>]*></script>\n?', b"", body)
            require(body == (DIST / route.lstrip("/") / "index.html").read_bytes(), f"HTTP {route}: served HTML differs from the checked build.")
            if route != "/":
                status, headers, _ = fetch(route.rstrip("/"))
                require(status in (301, 308) and urlsplit(headers.get("Location", "")).path == route, f"HTTP {route}: trailing slash redirect missing.")
            status, headers, _ = fetch(route + "index.html")
            require(status in (301, 308) and urlsplit(headers.get("Location", "")).path == route, f"HTTP {route}: index.html redirect missing.")
        discovery_assets = [("/robots.txt", "text/plain"), ("/llms.txt", "text/plain"), ("/llms-full.txt", "text/plain"), ("/sitemap-index.xml", "application/xml"), ("/indexnow-key.txt", "text/plain")]
        for language in LANGUAGES:
            code = language["code"]
            prefix = "/" if code == "en" else f"/{code}/"
            card = "/social-card.png" if code == "en" else f"/social-card-{code}.png"
            discovery_assets.extend([(prefix + "changelog.xml", "application/rss+xml"), (card, "image/png")])
        discovery_assets.extend((urlsplit(loc.text).path, "application/xml") for loc in sitemap_index.findall("s:sitemap/s:loc", namespace))
        for route, mime in discovery_assets:
            status, headers, body = fetch(route)
            require(status == 200 and mime in headers.get("Content-Type", ""), f"HTTP {route}: expected {mime} 200, got {status} {headers.get('Content-Type')}.")
            require(body == (DIST / route.lstrip("/")).read_bytes(), f"HTTP {route}: served discovery asset differs from the checked build.")
        status, _, body = fetch("/__search-check-missing__/")
        require(status == 404 and "noindex" in Page(body.decode()).meta.get("robots", ""), "Missing path must return HTTP 404 with noindex.")
    if errors:
        raise AssertionError("\n".join(errors))
    print(f"Search checks passed: {len(indexable)} indexable pages ({len(alternate_sets)} with language alternates), canonical/sitemap parity, crawlable internal links, AI/search permissions, structured data, {feed_count} entries across {len(LANGUAGES)} feeds and social images" + (", HTTP routes." if base_url else "."))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base-url", help="Preview or published origin for HTTP, content and redirect checks")
    args = parser.parse_args()
    check(args.base_url)
