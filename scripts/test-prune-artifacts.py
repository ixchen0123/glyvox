#!/usr/bin/env python3
"""Tests for prune_artifacts.py against a disposable dist/ tree."""
from pathlib import Path
import io
import json
import os
import tempfile
import time
import unittest

import prune_artifacts

DAY = 86400


class PruneArtifactsTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.root = Path(self.temporary.name)
        self.dist = self.root / "dist"

    def tearDown(self):
        self.temporary.cleanup()

    def write(self, relative, data=b"x", days=30):
        path = self.root / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data)
        stamp = time.time() - days * DAY
        os.utime(path, (stamp, stamp))
        return path

    def prune(self, *argv):
        options = prune_artifacts.parser().parse_args(["--json", *argv])
        output = io.StringIO()
        code = prune_artifacts.run(options, self.root, out=output)
        return code, json.loads(output.getvalue())

    def test_removes_reproducible_bulk_and_keeps_evidence(self):
        run = "dist/validation/old-run"
        self.write(f"{run}/report.json", b"{}")
        self.write(f"{run}/renders/home-light.png", b"png")
        self.write(f"{run}/models/whisper.mlmodelc/weights.bin", b"w" * 100)
        self.write(f"{run}/models/qwen.gguf", b"g" * 100)
        self.write(f"{run}/Glyvox.app/Contents/MacOS/Glyvox", b"a")
        self.write(f"{run}/export/node_modules/pkg/index.js", b"js")
        self.write(f"{run}/export/Sources/App.swift", b"// app")
        code, report = self.prune("--apply")
        self.assertEqual(code, 0)
        base = self.root / run
        self.assertTrue((base / "report.json").exists())
        self.assertTrue((base / "renders/home-light.png").exists())
        self.assertTrue((base / "export/Sources/App.swift").exists())
        for gone in ("models/whisper.mlmodelc", "models/qwen.gguf", "Glyvox.app", "export/node_modules"):
            self.assertFalse((base / gone).exists(), gone)
        manifest = (base / prune_artifacts.MANIFEST).read_text()
        self.assertIn("models/qwen.gguf", manifest)
        self.assertGreater(report["freedBytes"], 200)

    def test_dry_run_changes_nothing(self):
        model = self.write("dist/validation/old/model.onnx", b"m" * 10)
        _, report = self.prune()
        self.assertTrue(model.exists())
        self.assertEqual(report["actions"], 1)
        self.assertFalse((model.parent / prune_artifacts.MANIFEST).exists())

    def test_active_run_is_left_alone_even_with_old_bulk(self):
        self.write("dist/validation/live/model.onnx", days=30)
        self.write("dist/validation/live/progress.json", days=0)
        _, report = self.prune("--apply")
        self.assertTrue((self.dist / "validation/live/model.onnx").exists())
        self.assertEqual(report["active"], ["dist/validation/live"])

    def test_finder_metadata_does_not_keep_a_run_active(self):
        self.write("dist/validation/browsed/model.onnx", days=30)
        self.write("dist/validation/browsed/.DS_Store", days=0)
        self.prune("--apply")
        self.assertFalse((self.dist / "validation/browsed/model.onnx").exists())

    def test_dmgs_and_test_bundles_stay_only_in_newest_releases(self):
        for build in (10, 11, 12, 13):
            tag = f"dist/releases/v0.{build}.0-build.{build}"
            self.write(f"{tag}/Glyvox-{build}.dmg", b"d" * 10)
            self.write(f"{tag}/Glyvox-{build}-dSYMs.zip", b"s" * 10)
            self.write(f"{tag}/release.json", b"{}")
            self.write(f"{tag}/core-tests/tests.xcresult/Info.plist", b"p")
        self.prune("--apply", "--keep-releases", "2")
        releases = self.dist / "releases"
        self.assertFalse((releases / "v0.10.0-build.10/Glyvox-10.dmg").exists())
        self.assertFalse((releases / "v0.10.0-build.10/Glyvox-10-dSYMs.zip").exists())
        self.assertFalse((releases / "v0.11.0-build.11/core-tests/tests.xcresult").exists())
        self.assertTrue((releases / "v0.10.0-build.10/release.json").exists())
        for build in (12, 13):
            self.assertTrue((releases / f"v0.{build}.0-build.{build}/Glyvox-{build}.dmg").exists())
            self.assertTrue((releases / f"v0.{build}.0-build.{build}/Glyvox-{build}-dSYMs.zip").exists())
            self.assertTrue((releases / f"v0.{build}.0-build.{build}/core-tests/tests.xcresult").exists())

    def test_test_bundles_wait_for_their_retention(self):
        self.write("dist/validation/recent/tests.xcresult/Info.plist", days=5)
        self.write("dist/validation/old/tests.xcresult/Info.plist", days=20)
        self.prune("--apply")
        self.assertTrue((self.dist / "validation/recent/tests.xcresult").exists())
        self.assertFalse((self.dist / "validation/old/tests.xcresult").exists())

    def test_logs_and_renders_are_never_touched(self):
        log = self.write("dist/releases/v0.1.0-build.1/build.log", b"line\n" * 400000, days=400)
        render = self.write("dist/validation/old/home.png", b"p" * 1000, days=400)
        self.prune("--apply", "--keep-releases", "0")
        self.assertTrue(log.exists())
        self.assertTrue(render.exists())

    def test_pinned_tools_are_exempt(self):
        self.write("dist/tools/xcodegen.tar.gz", b"z")
        self.prune("--apply")
        self.assertTrue((self.dist / "tools/xcodegen.tar.gz").exists())

    def test_symlinks_are_never_followed(self):
        outside = self.root / "outside"
        self.write("outside/precious.gguf", b"keep")
        self.write("dist/validation/old/report.json", b"{}")
        os.symlink(outside, self.dist / "validation/old/linked.app")
        os.symlink(outside / "precious.gguf", self.dist / "validation/old/linked.gguf")
        self.prune("--apply")
        self.assertTrue((outside / "precious.gguf").exists())

    def test_old_design_review_scratch_is_removed(self):
        self.write(".impeccable/review/old-pass/shot.png", days=40)
        self.write(".impeccable/review/new-pass/shot.png", days=2)
        self.prune("--apply")
        self.assertFalse((self.root / ".impeccable/review/old-pass").exists())
        self.assertTrue((self.root / ".impeccable/review/new-pass").exists())

    def test_reports_largest_runs_when_over_budget(self):
        self.write("dist/validation/renders/big.png", b"p" * 2000)
        _, report = self.prune("--budget-gb", "0.000001")
        self.assertTrue(report["overBudget"])
        self.assertEqual(report["largest"][0]["path"], "dist/validation/renders")


if __name__ == "__main__":
    unittest.main()
