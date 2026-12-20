"""Import aggregate history or refresh private or failed GitHub sources via local gh."""
import argparse
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
import json
from pathlib import Path
import subprocess
import sys

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / "scripts/growth"))
import collect

TRAFFIC = ("views", "clones", "paths", "sources")


def statement(source, stamp, value, origin):
    when = datetime.fromisoformat(stamp).astimezone(timezone.utc)
    iso = when.isoformat(timespec="milliseconds").replace("+00:00", "Z")
    payload = json.dumps(value, ensure_ascii=False, separators=(",", ":")).replace("'", "''")
    return (f"INSERT INTO snapshots(source,hour,stamp,payload,origin) VALUES "
            f"('{source}','{iso[:13]}','{iso}','{payload}','{origin}') "
            "ON CONFLICT(source,hour) DO UPDATE SET stamp=excluded.stamp,"
            "payload=excluded.payload,origin=excluded.origin "
            "WHERE excluded.stamp>snapshots.stamp AND (snapshots.origin!='cloud' "
            "OR (excluded.origin='bridge' AND EXISTS (SELECT 1 FROM sync_state "
            "WHERE source=excluded.source AND status LIKE 'failed%' "
            "AND attempt>snapshots.stamp AND attempt<excluded.stamp)));")


def execute(sql):
    result = collect.run(str(collect.ROOT / "node_modules/.bin/wrangler"),
                         "d1", "execute", "glyvox-dashboard", "--config",
                         str(HERE / "wrangler.jsonc"), "--remote", "--command", sql, "--json")
    if not result or not all(r["success"] for r in result):
        raise RuntimeError("D1 rejected aggregate import")
    return result[0]["results"]


def snapshot(archive):
    for source in (*TRAFFIC, "repo", "assets"):
        for day, value in archive.get(source, {}).items():
            stamp = archive["updated"][source]
            if stamp[:10] != day:
                stamp = day + "T00:00:00Z"
            if source in ("views", "clones"):
                daily = {d: counts for d, counts in archive["daily_" + source].items()
                         if 0 <= (datetime.fromisoformat(day)-datetime.fromisoformat(d)).days <= 14}
                value = dict(value, daily=daily)
            yield statement(source, stamp, value, "archive")


def refresh():
    if collect.run("gh", "api", "user")["login"] != "ixchen0123":
        raise RuntimeError("Unexpected GitHub identity")
    states = execute("SELECT source,status FROM sync_state")
    done = {r["source"] for r in states if r["status"] == "ok"}
    getters = dict(views=lambda: collect.github("traffic/views"),
                   clones=lambda: collect.github("traffic/clones"),
                   paths=lambda: collect.top("paths"), sources=lambda: collect.top("referrers"))
    for row in states:
        if row["status"].startswith("failed") and row["source"] in ("repo", "assets"):
            getters[row["source"]] = collect.project if row["source"] == "repo" else collect.releases
    stamp = datetime.now(timezone.utc).isoformat(timespec="seconds")
    failed = []
    with ThreadPoolExecutor(4) as pool:
        tasks = {k: pool.submit(fn) for k, fn in getters.items() if k not in done}
        for source, task in tasks.items():
            try:
                history = {}
                collect.update(history, source, task.result(), stamp)
                value = history[source][stamp[:10]]
                if source in ("views", "clones"):
                    value = dict(value, daily=history["daily_" + source])
                execute(statement(source, stamp, value, "bridge"))
            except (OSError, ValueError, KeyError, RuntimeError, subprocess.SubprocessError):
                failed.append(source)
    print("Synced", sorted(set(tasks)-set(failed)), "failed", failed)
    return bool(failed)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--seed", action="store_true", help="one-time private aggregate import")
    if parser.parse_args().seed:
        for sql in snapshot(json.loads((collect.HOME / "history.json").read_text())):
            execute(sql)
        print("Imported local aggregate snapshots")
    else:
        sys.exit(refresh())
