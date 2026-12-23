#!/usr/bin/env python3
"""Losing an address or a counted control, or linking to a version that does not exist, must fail."""

import copy
import importlib.util
import re
import tempfile
import unittest
from pathlib import Path

spec = importlib.util.spec_from_file_location("contract", Path(__file__).with_name("check-contract.py"))
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)

ACTIONS = ["visit", "github", "guide", "copy", "faq"]
HOME = """<main id="main"><section id="try"><h2 id="try-heading">Try</h2></section><section id="more"></section>
<a href="/download/{code}/hero">Get</a><button data-growth="copy">Copy</button>
<details><summary data-growth="faq">1</summary></details><details><summary data-growth="faq">2</summary></details>
<a href="{prefix}/guides/one/">Guide</a><a href="https://github.com/ixchen0123/glyvox">Source</a></main>
<script type="module" src="/_astro/page.js"></script>"""
GUIDE = '<section id="guide"><h2 id="setup">Set up</h2></section><script type="module" src="/_astro/page.js"></script>'


class ContractTest(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.dist = Path(folder.name)
        (self.dist / "_astro").mkdir()
        (self.dist / "_astro/page.js").write_text('import"./growth.js";')
        (self.dist / "_astro/growth.js").write_text('fetch("/api/growth")')
        for code, prefix in (("en", ""), ("ja", "/ja")):
            self.write(f"{prefix}/index.html", HOME.format(code=code, prefix=prefix))
            self.write(f"{prefix}/guides/one/index.html", GUIDE)
        self.write("/404.html", '<meta name="robots" content="noindex">')
        self.write("/robots.txt", "")
        self.write("/_redirects", "# note\n/pricing /#try 301\n/guides/one /guides/one/ 301\n")
        self.contract = {"languages": ["en", "ja"], "pages": {}, "files": [], "redirects": {}, "retired": {}}
        module.record(self.contract, self.dist)
        module.loads_counter.__defaults__[0].clear()

    def write(self, name, text):
        path = self.dist / name.lstrip("/")
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)

    def edit(self, name, old, new):
        path = self.dist / name.lstrip("/")
        self.assertIn(old, path.read_text())
        self.write(name, path.read_text().replace(old, new, 1))
        module.loads_counter.__defaults__[0].clear()

    def problems(self):
        return module.check(self.contract, self.dist, ACTIONS)[0]

    def test_records_the_site_and_keeps_it(self):
        home = self.contract["pages"]["/"]
        self.assertEqual(home["anchors"], ["try", "more"])
        self.assertEqual(home["counted"], {"visit": 1, "copy": 1, "faq": 2, "download/hero": 1, "guide": 1, "github": 1})
        self.assertEqual(module.check(self.contract, self.dist, ACTIONS), ([], []))

    def test_every_loss_fails(self):
        losses = {
            "page": (lambda: (self.dist / "ja/guides/one/index.html").unlink(), "page /ja/guides/one/ is gone"),
            "anchor": (lambda: self.edit("/ja/index.html", 'id="try"', ""), "anchor /ja/#try is gone"),
            "file": (lambda: (self.dist / "robots.txt").unlink(), "file /robots.txt is gone"),
            "redirect": (lambda: self.edit("/_redirects", "/pricing /#try 301\n", ""), "redirect /pricing → /#try 301 is gone"),
            "changed redirect": (lambda: self.edit("/_redirects", "/#try 301", "/ 301"), "is now / 301"),
            "button": (lambda: self.edit("/index.html", ' data-growth="copy"', ""), "copy on /: 0 of 1"),
            "one of several": (lambda: self.edit("/index.html", ' data-growth="faq"', ""), "faq on /: 1 of 2"),
            "download": (lambda: self.edit("/index.html", "/download/en/hero", "/"), "download/hero on /: 0 of 1"),
            "guide link": (lambda: self.edit("/ja/index.html", "/ja/guides/one/", "/ja/"), "guide on /ja/: 0 of 1"),
            "GitHub link": (lambda: self.edit("/index.html", "ixchen0123/glyvox", "someone/else"), "github on /: 0 of 1"),
            "counting script": (lambda: self.write("/_astro/growth.js", ""), "visit on /: 0 of 1"),
            "unknown action": (lambda: self.edit("/index.html", 'data-growth="copy"', 'data-growth="copy"><i data-growth="other"></i'), "other is not an action"),
        }
        for name, (lose, message) in losses.items():
            with self.subTest(name):
                self.setUp()
                lose()
                module.loads_counter.__defaults__[0].clear()
                self.assertTrue(any(message in problem for problem in self.problems()), self.problems())

    def test_retiring_needs_a_destination_that_exists(self):
        for route in ("/index.html", "/ja/index.html"):
            self.edit(route, '<section id="more"></section>', "")
        self.contract["pages"]["/"]["anchors"].remove("more")
        for entry, message in (({"why": "Merged"}, "say where"), ({"to": "/#try"}, "say why"), ({"to": "/#gone", "why": "Merged"}, "/#gone does not exist")):
            self.contract["retired"] = {"anchors": {"/#more": entry}}
            self.assertTrue(any(message in problem for problem in self.problems()), self.problems())
        self.contract["retired"] = {"anchors": {"/#more": {"to": "/#try", "why": "Merged"}}}
        self.assertEqual(self.problems(), [])

    def test_a_retired_page_must_redirect(self):
        kept = copy.deepcopy(self.contract)
        for route in ("/guides/one/index.html", "/ja/guides/one/index.html"):
            (self.dist / route.lstrip("/")).unlink()
        del kept["pages"]["/guides/one/"], kept["redirects"]["/guides/one"]
        kept["retired"] = {"pages": {"/guides/one/": {"to": "/", "why": "Merged"}}}
        self.contract = kept
        self.assertTrue(any("_redirects must send /ja/guides/one/ to /ja/ 301" in problem for problem in self.problems()))
        self.write("/_redirects", "/pricing /#try 301\n" + "".join(f"{p}/guides/one{s} {p}/ 301\n" for p in ("", "/ja") for s in ("", "/")))
        self.assertEqual(self.problems(), [])

    def test_recording_adds_and_never_removes(self):
        self.edit("/index.html", 'id="try"', 'id="new"')
        self.edit("/ja/index.html", 'id="try"', 'id="new"')
        self.assertIn("/#new", module.check(self.contract, self.dist, ACTIONS)[1])
        module.record(self.contract, self.dist)
        self.assertEqual(self.contract["pages"]["/"]["anchors"], ["try", "more", "new"])
        self.assertTrue(any(re.search("#try is gone", problem) for problem in self.problems()))


class ReleaseLinkTest(unittest.TestCase):
    TAGS = {"v0.33.3-build.832", "v0.34.0-build.861", "v0.34.0-build.863"}
    CURRENT = [("0.34.0", "/releases/tag/v0.34.0-build.863"), ("0.33.3", "/tree/v0.33.3-build.832")]

    def check(self, entries, tags=TAGS, name="changelog/index.html"):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        page = Path(folder.name) / name
        page.parent.mkdir(exist_ok=True)
        links = [(version, module.GITHUB + path) for version, path in entries]
        page.write_text("".join(f'<a href="{url}">{version}</a>' for version, url in links))
        changelog = "".join(f'  {{\n    version: "{version}",\n    source: {{\n      url: "{url}",\n    }},\n  }},\n' for version, url in links)
        return module.check_releases(Path(folder.name), changelog, tags)

    def test_existing_versions_pass(self):
        self.assertEqual(self.check(self.CURRENT), ([], []))

    def test_a_version_that_does_not_exist_fails(self):
        for path in ("/releases/tag/v0.34.0", "/tree/v0.34.0-build.99", "/releases/download/v0.34.1-build.870/Glyvox.dmg"):
            with self.subTest(path):
                problems, _ = self.check([("0.34.0", path), self.CURRENT[1]])
                self.assertIn("which is not on GitHub", problems[0])
        problems, _ = self.check([("0.34.0", "/releases/tag/v0.34.0")], name="changelog.xml")
        self.assertIn("/changelog.xml links to v0.34.0,", problems[0])

    def test_another_versions_page_fails(self):
        problems, _ = self.check([("0.34.0", "/releases/tag/v0.33.3-build.832")])
        self.assertIn("which is not that version (v0.34.0-build.863)", problems[0])

    def test_an_unreleased_version_links_to_the_list(self):
        problems, notes = self.check([("0.35.0", "/releases"), *self.CURRENT])
        self.assertEqual(problems, [])
        self.assertIn("0.35.0 is not released yet", notes[0])
        problems, _ = self.check([("0.35.0", "/releases/tag/v0.35.0"), *self.CURRENT])
        self.assertTrue(any("link its entry to" in problem for problem in problems), problems)
        problems, _ = self.check([self.CURRENT[0], ("0.33.9", "/releases")])
        self.assertIn("0.33.9 is not on GitHub", problems[0])

    def test_a_released_version_names_the_link_it_needs(self):
        problems, notes = self.check([("0.34.0", "/releases"), self.CURRENT[1]])
        self.assertEqual(problems, [])
        self.assertIn("/releases/tag/v0.34.0-build.863", notes[0])
        problems, _ = self.check([self.CURRENT[0], ("0.33.3", "/releases")])
        self.assertIn("0.33.3 is out", problems[0])

    def test_without_tags_only_the_form_counts(self):
        problems, notes = self.check(self.CURRENT, tags=set())
        self.assertEqual(problems, [])
        self.assertIn("only their form was checked", notes[0])
        self.assertTrue(self.check([("0.34.0", "/releases/tag/v0.34.0")], tags=set())[0])


if __name__ == "__main__":
    unittest.main()
