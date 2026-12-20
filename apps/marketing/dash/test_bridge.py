"""Exercise hourly fallback without calling GitHub or Cloudflare."""
import sqlite3
import unittest

from bridge import HERE, statement


class BridgeTest(unittest.TestCase):
    def test_cloud_snapshot_is_replaced_only_after_a_new_failure(self):
        db = sqlite3.connect(":memory:")
        self.addCleanup(db.close)
        db.executescript((HERE / "schema.sql").read_text())

        def write(minute, origin):
            stamp = f"2026-12-20T17:{minute}:00Z"
            db.execute(statement("repo", stamp, {"stars": 6}, origin))
            return db.execute("SELECT origin FROM snapshots").fetchone()[0]

        self.assertEqual(write(26, "cloud"), "cloud")
        self.assertEqual(write(28, "bridge"), "cloud")
        db.execute("INSERT INTO sync_state VALUES ('repo','2026-12-20T17:34:00.000Z','failed:403')")
        self.assertEqual(write(30, "bridge"), "cloud")
        self.assertEqual(write(35, "archive"), "cloud")
        self.assertEqual(write(35, "bridge"), "bridge")
        self.assertEqual(write(25, "archive"), "bridge")


if __name__ == "__main__":
    unittest.main()
