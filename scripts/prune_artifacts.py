#!/usr/bin/env python3
"""Keep dist/ and design-review scratch from growing without bound.

Validation and releases write into the ignored dist/ folder. What is worth
keeping there is evidence: reports, JSON, logs, renders, notes and audio
fixtures, which vault records cite and which are small. What made dist/ reach
22 GB was reproducible bulk copied into each run: downloaded speech models,
built apps, exported source trees with node_modules and vendored frameworks,
test bundles and the DMG of every release since 0.1 (all published on GitHub).

This tool removes that bulk once a run has been idle for the grace period and
never touches evidence:

  * Each run is a direct child of dist/validation, dist/releases or dist/
    (the pinned XcodeGen in dist/tools is exempt). A run with any file modified in
    the last --grace-days (default 3; Finder's .DS_Store does not count) is
    in progress and left alone.
  * Always reproducible, removed from idle runs: model weights (.mlmodelc,
    .mlpackage, .gguf, .onnx, .safetensors, .bin, .npz, .pt, .ckpt, model
    archives), built products (.app, .xcarchive, .framework, .xcframework,
    .dSYM, .a, .dylib, .o, .node) and dependency trees (node_modules,
    DerivedData, SourcePackages, .build, ModuleCache.noindex, .astro,
    .wrangler).
  * DMGs and dSYM archives are kept only in the newest --keep-releases (default 3)
    release directories; every other DMG was published as a GitHub release asset,
    and older crash reports still resolve function names without a dSYM.
  * Test result bundles (.xcresult) are removed from runs idle for
    --xcresult-days (default 14), except in the newest release directories.
    Scripts extract what they assert into JSON beside the bundle.
  * Children of .impeccable/review and .impeccable/build (design-review
    screenshots) idle for --scratch-days (default 30) are removed.

Evidence is never removed, renamed or compressed, so every path a vault
record cites keeps working; only the reproducible bulk above goes. Every run
that loses something gets a PRUNED.txt listing what was removed, when and
how large it was, so a citation of a removed file explains itself. Without --apply nothing changes and the plan is
printed. `parallel_work.py cleanup --apply` runs this at the start of every
task, so dist/ stays bounded without anyone remembering to clean it.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import sys
import time
from dataclasses import dataclass, field
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
DAY = 86400
MANIFEST = "PRUNED.txt"
IGNORED_FILES = {".DS_Store", MANIFEST}
EXEMPT_TOP = {"tools", "release.lock"}
CONTAINERS = ("validation", "releases")

BULK_DIR_SUFFIXES = (".app", ".xcarchive", ".mlmodelc", ".mlpackage", ".framework", ".xcframework", ".dSYM")
BULK_DIR_NAMES = {"node_modules", "DerivedData", "SourcePackages", ".build", "ModuleCache.noindex", ".astro", ".wrangler"}
BULK_FILE_SUFFIXES = (".gguf", ".onnx", ".safetensors", ".bin", ".npz", ".pt", ".ckpt", ".a", ".dylib", ".o", ".node",
                      ".tar.bz2", ".tar.gz", ".tgz", ".tar.zst")
BUILD_NUMBER = re.compile(r"-build\.(\d+)$")


@dataclass
class Action:
    kind: str  # remove
    path: Path
    size: int
    reason: str


@dataclass
class Plan:
    actions: list[Action] = field(default_factory=list)
    active: list[Path] = field(default_factory=list)
    runs: dict[Path, list[Action]] = field(default_factory=dict)

    def add(self, run: Path | None, action: Action) -> None:
        self.actions.append(action)
        if run is not None:
            self.runs.setdefault(run, []).append(action)

    @property
    def freed(self) -> int:
        return sum(a.size for a in self.actions)


def tree_size(path: Path) -> int:
    if path.is_symlink() or path.is_file():
        try:
            return path.lstat().st_size
        except OSError:
            return 0
    total = 0
    for base, _dirs, files in os.walk(path):
        for name in files:
            try:
                total += os.lstat(os.path.join(base, name)).st_size
            except OSError:
                pass
    return total


def newest_mtime(path: Path) -> float:
    """Newest modification of any real file: directory mtimes change when
    Finder writes .DS_Store, so only files count."""
    if path.is_file() or path.is_symlink():
        return path.lstat().st_mtime
    newest = 0.0
    for base, _dirs, files in os.walk(path):
        for name in files:
            if name in IGNORED_FILES:
                continue
            try:
                newest = max(newest, os.lstat(os.path.join(base, name)).st_mtime)
            except OSError:
                pass
    return newest


def runs(dist: Path) -> list[Path]:
    found = []
    if not dist.is_dir():
        return found
    for child in sorted(dist.iterdir()):
        if child.name in EXEMPT_TOP or child.name in IGNORED_FILES:
            continue
        if child.name in CONTAINERS and child.is_dir() and not child.is_symlink():
            found.extend(sorted(c for c in child.iterdir() if c.name not in IGNORED_FILES))
        else:
            found.append(child)
    return found


def newest_releases(dist: Path, keep: int) -> set[Path]:
    releases = dist / "releases"
    if not releases.is_dir():
        return set()
    numbered = []
    for child in releases.iterdir():
        match = BUILD_NUMBER.search(child.name)
        if child.is_dir() and match:
            numbered.append((int(match.group(1)), child))
    return {path for _, path in sorted(numbered, reverse=True)[:keep]}


def is_bulk_dir(name: str) -> bool:
    return name in BULK_DIR_NAMES or name.endswith(BULK_DIR_SUFFIXES)


def plan_run(run: Path, age_days: float, recent_release: bool, args, plan: Plan) -> None:
    def consider_file(path: Path) -> None:
        name = path.name
        if name.endswith(BULK_FILE_SUFFIXES):
            plan.add(run, Action("remove", path, tree_size(path), "reproducible binary"))
        elif name.endswith(".dmg") and not recent_release:
            plan.add(run, Action("remove", path, tree_size(path), "DMG published on GitHub"))
        elif name.endswith("-dSYMs.zip") and not recent_release:
            plan.add(run, Action("remove", path, tree_size(path), "debug symbols past retention"))

    if run.is_symlink():
        return
    if run.is_file():
        consider_file(run)
        return
    for base, dirs, files in os.walk(run):
        here = Path(base)
        keep_dirs = []
        for name in dirs:
            path = here / name
            if path.is_symlink():
                continue
            if is_bulk_dir(name):
                plan.add(run, Action("remove", path, tree_size(path), "reproducible build or model"))
            elif name.endswith(".xcresult"):
                if age_days >= args.xcresult_days and not recent_release:
                    plan.add(run, Action("remove", path, tree_size(path), "test bundle past retention"))
            else:
                keep_dirs.append(name)
        dirs[:] = keep_dirs
        for name in files:
            if name not in IGNORED_FILES:
                consider_file(here / name)


def build_plan(root: Path, args) -> Plan:
    plan = Plan()
    now = time.time()
    dist = root / "dist"
    recent = newest_releases(dist, args.keep_releases)
    for run in runs(dist):
        age_days = (now - newest_mtime(run)) / DAY
        if age_days < args.grace_days:
            plan.active.append(run)
            continue
        plan_run(run, age_days, run in recent, args, plan)
    for scratch in (root / ".impeccable/review", root / ".impeccable/build"):
        if not scratch.is_dir():
            continue
        for child in sorted(scratch.iterdir()):
            if child.name in IGNORED_FILES or child.is_symlink():
                continue
            if (now - newest_mtime(child)) / DAY >= args.scratch_days:
                plan.add(None, Action("remove", child, tree_size(child), "design-review scratch"))
    return plan


def apply(plan: Plan, root: Path) -> list[str]:
    errors = []
    stamp = time.strftime("%Y-%m-%d")
    for action in plan.actions:
        path = action.path
        try:
            if path.is_dir() and not path.is_symlink():
                shutil.rmtree(path)
            else:
                path.unlink()
        except OSError as error:
            errors.append(f"{path}: {error}")
            action.reason += " (FAILED)"
    for run, actions in plan.runs.items():
        if not run.is_dir():
            continue
        lines = [f"{stamp}\tremoved\t{human(a.size)}\t"
                 f"{a.path.relative_to(run)}\t{a.reason}" for a in actions]
        with open(run / MANIFEST, "a", encoding="utf-8") as manifest:
            if manifest.tell() == 0:
                manifest.write("# Reproducible bulk removed by scripts/prune_artifacts.py; evidence kept.\n"
                               "# date\taction\tsize\tpath\treason\n")
            manifest.write("\n".join(lines) + "\n")
    return errors


def human(size: int) -> str:
    value = float(size)
    for unit in ("B", "KB", "MB", "GB"):
        if value < 1024 or unit == "GB":
            return f"{value:.0f} {unit}" if unit in ("B", "KB") else f"{value:.1f} {unit}"
        value /= 1024
    return f"{value:.1f} GB"


def report(plan: Plan, root: Path, args, applied: bool, errors: list[str]) -> dict:
    dist = root / "dist"
    total = tree_size(dist) if dist.exists() else 0
    largest = sorted(((tree_size(r), r) for r in runs(dist)), reverse=True)[:5] if total > args.budget_gb * 1e9 else []
    return {
        "applied": applied,
        "actions": len(plan.actions),
        "freedBytes": plan.freed,
        "distBytes": total,
        "overBudget": total > args.budget_gb * 1e9,
        "largest": [{"path": str(p.relative_to(root)), "bytes": s} for s, p in largest],
        "active": [str(p.relative_to(root)) for p in plan.active],
        "errors": errors,
    }


def run(args, root: Path = ROOT, out=None) -> int:
    out = out or sys.stdout
    root = root.resolve()
    plan = build_plan(root, args)
    errors = apply(plan, root) if args.apply else []
    summary = report(plan, root, args, args.apply, errors)
    if args.json:
        json.dump(summary, out, indent=2)
        out.write("\n")
        return 1 if errors else 0
    verb = "Pruned" if args.apply else "Would prune"
    if args.verbose or not args.apply:
        for action in plan.actions:
            print(f"  remove {human(action.size):>9}  {action.path.relative_to(root)}  ({action.reason})", file=out)
    if plan.actions:
        print(f"{verb} {len(plan.actions)} item(s), about {human(plan.freed)}; evidence kept, "
              f"PRUNED.txt in each run lists them.", file=out)
    else:
        print("dist/ tidy: no reproducible bulk past retention.", file=out)
    if plan.active:
        print(f"Skipped {len(plan.active)} run(s) active in the last {args.grace_days:g} day(s).", file=out)
    print(f"dist/ is {human(summary['distBytes'])} (budget {args.budget_gb:g} GB).", file=out)
    if summary["overBudget"]:
        print("Over budget; largest runs:", file=out)
        for item in summary["largest"]:
            print(f"  {human(item['bytes']):>9}  {item['path']}", file=out)
    for error in errors:
        print(f"  could not prune {error}", file=out)
    if not args.apply and plan.actions:
        print("Run again with --apply to prune.", file=out)
    return 1 if errors else 0


def parser() -> argparse.ArgumentParser:
    parse = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    add_arguments(parse)
    parse.add_argument("--root", type=Path, default=ROOT, help="Checkout whose dist/ to prune")
    parse.add_argument("--json", action="store_true")
    parse.add_argument("--verbose", action="store_true", help="List every item, also with --apply")
    return parse


def add_arguments(parse: argparse.ArgumentParser) -> None:
    parse.add_argument("--apply", action="store_true", help="Prune; default lists only")
    parse.add_argument("--grace-days", type=float, default=3, help="Leave runs touched this recently (default 3)")
    parse.add_argument("--keep-releases", type=int, default=3, help="Newest release dirs that keep DMG, dSYMs and xcresult")
    parse.add_argument("--xcresult-days", type=float, default=14)
    parse.add_argument("--scratch-days", type=float, default=30)
    parse.add_argument("--budget-gb", type=float, default=5, help="Warn when dist/ stays above this")


def main(argv: list[str] | None = None) -> int:
    args = parser().parse_args(argv)
    return run(args, args.root)


if __name__ == "__main__":
    sys.exit(main())
