#!/usr/bin/env python3
"""Tests for parallel_work.py against disposable git repositories with worktrees."""
from contextlib import redirect_stdout
from pathlib import Path
from unittest.mock import patch
import fcntl
import io
import json
import multiprocessing
import os
import shutil
import subprocess
import tempfile
import unittest

import parallel_work


def run(*args, cwd):
    subprocess.run(args, cwd=cwd, check=True, capture_output=True, text=True)


def pause_before_publish(root, argv, ready, resume):
    """Hold one writer at the atomic replace until its peer tries the lock."""
    replace = os.replace
    path = parallel_work.claims_path(root)

    def publish(source, destination):
        if Path(destination) == path:
            ready.set()
            if not resume.wait(10):
                raise TimeoutError("No competing writer arrived")
        return replace(source, destination)

    with patch.object(os, "replace", publish), redirect_stdout(io.StringIO()):
        if parallel_work.main(argv, root=root):
            raise RuntimeError("Writer failed")


class ParallelWorkTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        base = Path(self.temporary.name)
        self.main = base / "repo"
        self.main.mkdir()
        run("git", "init", "-q", "-b", "main", cwd=self.main)
        run("git", "config", "user.email", "test@example.com", cwd=self.main)
        run("git", "config", "user.name", "Test", cwd=self.main)
        (self.main / "apps/site").mkdir(parents=True)
        (self.main / "apps/site/page.txt").write_text("one\n")
        (self.main / "Sources").mkdir()
        (self.main / "Sources/App.swift").write_text("// app\n")
        run("git", "add", ".", cwd=self.main)
        run("git", "commit", "-q", "-m", "init", cwd=self.main)
        self.other = base / "other"
        run("git", "worktree", "add", "-q", "-b", "claude/web", str(self.other), cwd=self.main)

    def tearDown(self):
        self.temporary.cleanup()

    def status(self, *argv, root=None):
        output = io.StringIO()
        with redirect_stdout(output):
            code = parallel_work.main(["status", "--json", *argv], root=root or self.main)
        return code, json.loads(output.getvalue())

    def test_clean_repository_has_no_overlap(self):
        code, report = self.status("--paths", "apps/site")
        self.assertEqual(code, 0)
        self.assertEqual(report["overlaps"], [])
        self.assertEqual(len(report["worktrees"]), 2)

    def test_uncommitted_change_in_another_worktree_overlaps(self):
        (self.other / "apps/site/page.txt").write_text("two\n")
        code, report = self.status("--paths", "apps/site")
        self.assertEqual(code, 2)
        self.assertIn("apps/site/page.txt", [o["file"] for o in report["overlaps"]])
        code, _ = self.status("--paths", "Sources")
        self.assertEqual(code, 0, "Unrelated paths must not overlap")

    def test_finished_unmerged_branch_overlaps_and_blocks_release(self):
        (self.other / "apps/site/page.txt").write_text("two\n")
        run("git", "commit", "-q", "-am", "web", cwd=self.other)
        code, report = self.status("--paths", "apps")
        self.assertEqual(code, 2)
        self.assertEqual(report["unmerged"][0]["branch"], "claude/web")
        code, report = self.status("--release")
        self.assertEqual(code, 2)
        self.assertEqual(report["releaseBlockers"], ["claude/web"])

    def test_parked_branch_does_not_block_release(self):
        (self.other / "apps/site/page.txt").write_text("two\n")
        run("git", "commit", "-q", "-am", "web", cwd=self.other)
        with redirect_stdout(io.StringIO()):
            parallel_work.main(["claim", "AD-1", "--branch", "claude/web", "--parked"], root=self.other)
        code, report = self.status("--release")
        self.assertEqual(code, 0)
        self.assertTrue(report["unmerged"][0]["parked"])
        code, report = self.status("--paths", "apps/site")
        self.assertEqual(code, 0, "A parked branch informs but never blocks new work")
        self.assertEqual([o["file"] for o in report["parkedOverlaps"]], ["apps/site/page.txt"])

    def test_claims_are_shared_between_worktrees_and_released(self):
        with redirect_stdout(io.StringIO()):
            parallel_work.main(["claim", "AD-2", "--paths", "apps/site", "--note", "copy"], root=self.other)
        code, report = self.status("--paths", "apps/site/page.txt")
        self.assertEqual(code, 2, "A claim from another worktree must be visible here")
        self.assertEqual(report["claims"][0]["task"], "AD-2")
        code, _ = self.status("--paths", "apps/site", root=self.other)
        self.assertEqual(code, 0, "Your own claim is not an overlap")
        with redirect_stdout(io.StringIO()):
            parallel_work.main(["release", "AD-2"], root=self.main)
        code, report = self.status("--paths", "apps/site")
        self.assertEqual((code, report["claims"]), (0, []))

    def race_writers(self, first, second):
        # No timing sleeps: the second command must contend on the same inode,
        # then read the first command's update after it wins the lock.
        context = multiprocessing.get_context("spawn")
        ready, resume = context.Event(), context.Event()
        writer = context.Process(target=pause_before_publish, args=(self.other, first, ready, resume))
        writer.start()
        flock = fcntl.flock

        def contend(lock, operation):
            if operation == fcntl.LOCK_EX:
                with self.assertRaises(BlockingIOError):
                    flock(lock, operation | fcntl.LOCK_NB)
                resume.set()
            return flock(lock, operation)

        try:
            self.assertTrue(ready.wait(10), "First writer did not reach publication")
            with patch.object(fcntl, "flock", contend), redirect_stdout(io.StringIO()):
                self.assertEqual(parallel_work.main(second, root=self.main), 0)
            self.assertTrue(resume.is_set(), "Second writer did not acquire the lock")
        finally:
            resume.set()
            writer.join(10)
            if writer.is_alive():
                writer.kill()
                writer.join()
        self.assertEqual(writer.exitcode, 0)
        return {c["task"]: c for c in parallel_work.load_claims(self.main)}

    def test_parallel_claims_from_distinct_worktrees_both_survive(self):
        claims = self.race_writers(["claim", "AD-11", "--paths", "apps/site"],
                                   ["claim", "AD-12", "--paths", "Sources"])
        self.assertEqual(claims["AD-11"]["branch"], "claude/web")
        self.assertEqual(claims["AD-12"]["branch"], "main")

    def test_release_does_not_overwrite_concurrent_claim(self):
        with redirect_stdout(io.StringIO()):
            parallel_work.main(["claim", "AD-11"], root=self.main)
        claims = self.race_writers(["claim", "AD-12"], ["release", "AD-11"])
        self.assertEqual(set(claims), {"AD-12"})

    def test_cleanup_keeps_reassigned_claim_and_drops_only_unchanged_stale_claim(self):
        with redirect_stdout(io.StringIO()):
            for task in ("AD-11", "AD-12"):
                parallel_work.main(["claim", task, "--branch", "gone", "--note", "retained"], root=self.main)
        claims = self.race_writers(["claim", "AD-11", "--paths", "Sources"],
                                   ["cleanup", "--apply", "--no-prune"])
        self.assertEqual(set(claims), {"AD-11"})
        self.assertEqual(claims["AD-11"]["branch"], "claude/web")
        self.assertEqual(claims["AD-11"]["note"], "retained")
        self.assertEqual(claims["AD-11"]["paths"], ["Sources"])

    def test_failed_publish_keeps_existing_claims_and_releases_the_lock(self):
        with redirect_stdout(io.StringIO()):
            parallel_work.main(["claim", "AD-14"], root=self.other)
        path = parallel_work.claims_path(self.main)
        before = path.read_bytes()
        with patch.object(os, "replace", side_effect=OSError("failed publication")):
            with self.assertRaisesRegex(OSError, "failed publication"):
                parallel_work.main(["release", "AD-14"], root=self.main)
        self.assertEqual(path.read_bytes(), before)
        self.assertFalse(list(path.parent.glob("glyvox-claims*.tmp")))
        with path.with_suffix(".lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)

    def test_cleanup_rechecks_a_worktree_claimed_after_planning(self):
        plan = parallel_work.cleanup_plan

        def claim_after_plan(args, root):
            result = plan(args, root)
            self.assertTrue(result["worktrees"])
            parallel_work.main(["claim", "AD-13"], root=self.other)
            return result

        with patch.object(parallel_work, "cleanup_plan", claim_after_plan):
            self.cleanup("--apply", "--no-prune")
        self.assertTrue(self.other.exists())
        self.assertEqual(parallel_work.current_branch(self.other), "claude/web")

    def test_claim_for_a_removed_worktree_is_stale(self):
        with redirect_stdout(io.StringIO()):
            parallel_work.main(["claim", "AD-3", "--paths", "apps/site"], root=self.other)
        run("git", "worktree", "remove", "--force", str(self.other), cwd=self.main)
        code, report = self.status("--paths", "apps/site")
        self.assertEqual(code, 0, "A stale claim must not block")
        self.assertTrue(report["claims"][0]["stale"])

    def test_claim_for_another_branch_belongs_to_its_worktree(self):
        with redirect_stdout(io.StringIO()):
            parallel_work.main(["claim", "AD-4", "--branch", "claude/web", "--paths", "apps"], root=self.main)
            parallel_work.main(["claim", "AD-5", "--branch", "wip/none", "--parked"], root=self.main)
        claims = {c["task"]: c for c in parallel_work.load_claims(self.main)}
        self.assertEqual(Path(claims["AD-4"]["worktree"]), self.other.resolve())
        self.assertEqual(claims["AD-5"]["worktree"], "")

    def cleanup(self, *argv, root=None):
        output = io.StringIO()
        with redirect_stdout(output):
            parallel_work.main(["cleanup", "--idle-hours", "0", *argv], root=root or self.main)
        return output.getvalue()

    def test_cleanup_removes_merged_clean_worktree_and_keeps_its_evidence(self):
        (self.other / "dist/validation/run").mkdir(parents=True)
        (self.other / "dist/validation/run/result.json").write_text("{}")
        report = self.cleanup()
        self.assertIn("Would remove worktree", report)
        self.assertTrue(self.other.exists(), "Dry run must not remove anything")
        self.cleanup("--apply")
        self.assertFalse(self.other.exists())
        branches = subprocess.run(["git", "branch"], cwd=self.main, capture_output=True, text=True).stdout
        self.assertNotIn("claude/web", branches)
        self.assertTrue((self.main / "dist/validation/other/run/result.json").exists())

    def test_cleanup_deletes_a_branch_merged_locally_but_not_pushed(self):
        remote = Path(self.temporary.name) / "remote.git"
        run("git", "init", "-q", "--bare", str(remote), cwd=self.main)
        run("git", "remote", "add", "origin", str(remote), cwd=self.main)
        run("git", "push", "-q", "-u", "origin", "main", cwd=self.main)
        (self.other / "apps/site/page.txt").write_text("two\n")
        run("git", "commit", "-q", "-am", "web", cwd=self.other)
        run("git", "merge", "-q", "--ff-only", "claude/web", cwd=self.main)
        self.cleanup("--apply")
        branches = subprocess.run(["git", "branch"], cwd=self.main, capture_output=True, text=True).stdout
        self.assertNotIn("claude/web", branches)

    def test_cleanup_keeps_unmerged_dirty_claimed_and_recent_work(self):
        (self.other / "apps/site/page.txt").write_text("two\n")
        self.assertIn("uncommitted", self.cleanup("--apply"))
        run("git", "commit", "-q", "-am", "web", cwd=self.other)
        self.assertIn("commits not on main", self.cleanup("--apply"))
        self.assertTrue(self.other.exists())
        third = Path(self.temporary.name) / "third"
        run("git", "worktree", "add", "-q", "-b", "claude/new", str(third), cwd=self.main)
        output = io.StringIO()
        with redirect_stdout(output):
            parallel_work.main(["cleanup", "--apply"], root=self.main)
        self.assertTrue(third.exists(), "A freshly created worktree belongs to a session that just started")
        with redirect_stdout(io.StringIO()):
            parallel_work.main(["claim", "AD-9", "--branch", "claude/new"], root=self.main)
        self.assertIn("claimed", self.cleanup("--apply"))
        self.assertTrue(third.exists())

    def test_cleanup_drops_claims_for_merged_or_missing_branches(self):
        with redirect_stdout(io.StringIO()):
            parallel_work.main(["claim", "AD-7", "--branch", "claude/gone"], root=self.main)
            parallel_work.main(["claim", "AD-8", "--branch", "claude/web", "--parked"], root=self.main)
        run("git", "branch", "claude/merged", cwd=self.main)
        with redirect_stdout(io.StringIO()):
            parallel_work.main(["claim", "AD-6", "--branch", "claude/merged"], root=self.main)
        self.cleanup("--apply")
        tasks = {c["task"] for c in parallel_work.load_claims(self.main)}
        self.assertNotIn("AD-7", tasks)
        self.assertNotIn("AD-6", tasks)

    def test_cleanup_removes_only_the_record_of_a_deleted_worktree(self):
        shutil.rmtree(self.other)
        self.assertIn("missing worktree", self.cleanup("--no-prune"))
        self.assertEqual(len(parallel_work.worktrees(self.main)), 2, "Dry run must not remove anything")
        self.cleanup("--apply", "--no-prune")
        self.assertEqual(len(parallel_work.worktrees(self.main)), 1)

    def test_worktree_on_an_unmounted_volume_keeps_its_record_branch_and_claim(self):
        with redirect_stdout(io.StringIO()):
            parallel_work.main(["claim", "AD-15", "--branch", "claude/web", "--paths", "apps/site"], root=self.main)
        deleted = Path(self.temporary.name) / "deleted"
        run("git", "worktree", "add", "-q", "-b", "claude/deleted", str(deleted), cwd=self.main)
        shutil.rmtree(deleted)
        away = str(self.other.resolve())
        shutil.move(away, away + ".away")
        with patch.object(parallel_work, "on_unmounted_volume", lambda path: path == away):
            report = self.cleanup("--apply", "--no-prune")
            _, status = self.status()
        self.assertIn("not mounted", report)
        entry = next(t for t in status["worktrees"] if t["path"] == away)
        self.assertTrue(entry["unmounted"])
        self.assertEqual([c["task"] for c in parallel_work.load_claims(self.main)], ["AD-15"])
        shutil.move(away + ".away", away)
        self.assertEqual(parallel_work.current_branch(self.other), "claude/web")
        self.assertEqual({t["branch"] for t in parallel_work.worktrees(self.main)}, {"main", "claude/web"})

    def test_only_paths_below_an_absent_mount_point_are_unmounted(self):
        self.assertTrue(parallel_work.on_unmounted_volume("/Volumes/Glyvox Absent Volume/work/topic"))
        self.assertFalse(parallel_work.is_gone("/Volumes/Glyvox Absent Volume/work/topic"))
        missing = str(Path(self.temporary.name) / "never")
        self.assertFalse(parallel_work.on_unmounted_volume(missing))
        self.assertTrue(parallel_work.is_gone(missing))
        with patch.object(os, "stat", side_effect=PermissionError):
            self.assertFalse(parallel_work.is_gone(missing), "Denied access says nothing about the folder")

    def test_cleanup_keeps_a_worktree_whose_evidence_could_not_be_copied(self):
        (self.other / "dist/validation/run").mkdir(parents=True)
        (self.other / "dist/validation/run/result.json").write_text("{}")
        target = self.main / "dist/validation/other"
        target.mkdir(parents=True)
        (target / "run").write_text("a file where the folder should go")
        self.assertIn("left in place", self.cleanup("--apply", "--no-prune"))
        self.assertTrue((self.other / "dist/validation/run/result.json").exists())
        self.assertEqual(parallel_work.current_branch(self.other), "claude/web")

    def test_overlap_matches_parents_and_children(self):
        self.assertEqual(parallel_work.overlaps(["apps"], ["apps/site/page.txt"]), ["apps/site/page.txt"])
        self.assertEqual(parallel_work.overlaps(["apps/site/page.txt"], ["apps/site"]), ["apps/site"])
        self.assertEqual(parallel_work.overlaps(["apps/site"], ["apps/sitemap.txt"]), [])


if __name__ == "__main__":
    unittest.main()
