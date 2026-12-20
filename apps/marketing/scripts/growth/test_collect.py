import sqlite3
import unittest
from unittest.mock import patch

import collect


class GrowthTests(unittest.TestCase):
    def test_daily_replacement_and_partial_failure(self):
        state = {}
        day = "2026-12-20"
        def sample(count):
            return dict(count=count, uniques=3, views=[
                dict(timestamp=day+"T00:00:00Z", count=count, uniques=3)])
        for n in (5, 5, 6):
            collect.update(state, "views", sample(n), day + "T12:00:00Z")
        collect.update(state, "views", sample(7), "2026-12-21T00:00:00Z")
        self.assertEqual(state["daily_views"], {day: [7, 3]})
        self.assertEqual(len(state["views"]), 2)
        self.assertEqual(state["views"][day]["uniques"], 3)
        self.assertNotIn("clones", state)
        self.assertNotIn("site", state)

    def test_suppression_before_local_storage(self):
        db = sqlite3.connect(":memory:")
        db.row_factory = sqlite3.Row
        db.executescript((collect.ROOT / "worker/growth.sql").read_text())
        db.executemany("INSERT INTO growth VALUES ('2026-12-20','download','country',?,?)",
                       [("TW", 5), ("JP", 1), ("FR", 4)])
        def execute(*args):
            sql = args[args.index("--command")+1]
            return [dict(success=True, results=[dict(r) for r in db.execute(sql)])]
        with patch.object(collect, "run", execute):
            rows = collect.website()
        self.assertEqual({r["label"]: r["n"] for r in rows}, {"TW": 5, "other": 5})
        db.close()

    def test_no_drafts_or_authors(self):
        release = {"draft": False, "tag_name": "v1", "published_at": "2026-12-20T01:00:00Z",
                   "author": {"login": "hidden"},
                   "assets": [{"name": "Glyvox.dmg", "id": 7, "download_count": 8},
                              {"name": "release.json"}]}
        with patch.object(collect, "run", return_value=[[release], [dict(release, draft=True)]]):
            self.assertEqual(collect.releases(), [dict(tag="v1", name="Glyvox.dmg", id=7, count=8,
                                                       published="2026-12-20T01:00:00Z")])


if __name__ == "__main__":
    unittest.main()
