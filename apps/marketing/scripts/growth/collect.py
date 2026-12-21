"""Daily, private counters. Never export visitor, actor, or issue records."""
import argparse
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
import fcntl
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
HOME = Path.home() / "Library/Application Support/Glyvox Growth"
REPO = "ixchen0123/glyvox"
ENV = dict(os.environ, GH_PROMPT_DISABLED="1", GIT_TERMINAL_PROMPT="0",
           WRANGLER_SEND_METRICS="false", CI="true")


def run(*args):
    return json.loads(subprocess.run(args, cwd=ROOT, env=ENV, stdin=subprocess.DEVNULL,
                                     capture_output=True, check=True, timeout=50).stdout)


def github(path):
    return run("gh", "api", f"repos/{REPO}/{path}")


def project():
    query = """{repository(owner:"ixchen0123", name:"glyvox"){
      stargazerCount forkCount issues(states:OPEN){totalCount}
      pullRequests(states:OPEN){totalCount}}}"""
    repo = run("gh", "api", "graphql", "-f", "query=" + query)["data"]["repository"]
    return dict(stars=repo["stargazerCount"], forks=repo["forkCount"],
                issues=repo["issues"]["totalCount"], prs=repo["pullRequests"]["totalCount"])


def releases():
    pages = run("gh", "api", "--paginate", "--slurp", f"repos/{REPO}/releases?per_page=100")
    return [dict(tag=r["tag_name"], id=a["id"], name=a["name"], count=a["download_count"],
                 published=r.get("published_at"))
            for page in pages for r in page if not r["draft"] for a in r["assets"]
            if a["name"].lower().endswith(".dmg")]


def top(kind):
    def label(row):
        if kind == "paths":
            path = row["path"].split("?")[0].removeprefix("/" + REPO)
            if path in ("", "/", "/blob/main/CONTRIBUTING.md", "/blob/main/docs/cli.md"):
                return path or "/"
            return next((p for p in ["issues", "pulls", "releases", "stargazers", "tree", "blob", "edit"]
                         if path.split("/")[1:2] == [p]), "其他")
        domain = row["referrer"].lower()
        return domain if re.fullmatch(r"[a-z0-9.-]{1,80}", domain) else "其他"
    return [dict(label=label(row), count=row["count"], uniques=row["uniques"])
            for row in github("traffic/popular/" + kind)]


def website():
    # Fetch only aggregates. Omit small country names even from the local archive.
    sql = """SELECT day,event,dimension,
      CASE WHEN dimension IN ('country','source','device','os','browser','locale') AND n<5 THEN 'other' ELSE bucket END AS label,
      SUM(n) AS n FROM growth GROUP BY 1,2,3,4 ORDER BY day"""
    data = run(str(ROOT / "node_modules/.bin/wrangler"), "d1", "execute", "glyvox-growth",
               "--remote", "--command", sql, "--json")
    if not data[0]["success"]:
        raise ValueError("D1")
    return data[0]["results"]


def save(path, content):
    with tempfile.NamedTemporaryFile(dir=path.parent, mode="w", delete=False) as f:
        f.write(content)
    os.replace(f.name, path)


def update(history, key, value, stamp):
    day = stamp[:10]
    if key in ("views", "clones"):
        series = history.setdefault("daily_" + key, {})
        series.update({row["timestamp"][:10]: [row["count"], row["uniques"]] for row in value[key]})
        value = {k: value[k] for k in ("count", "uniques")}
    if key == "site":
        history["site"] = value
    else:
        history.setdefault(key, {})[day] = value
    history.setdefault("updated", {})[key] = stamp


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--site", action="store_true", help="include the production D1 binding")
    parser.add_argument("--render", action="store_true", help="offline rebuild only")
    args = parser.parse_args()
    os.umask(0o077)
    HOME.mkdir(parents=True, exist_ok=True, mode=0o700)
    lock = (HOME / ".lock").open("a")
    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    archive = HOME / "history.json"
    history = json.loads(archive.read_text()) if archive.exists() else {}
    if not args.render:
        stamp = datetime.now(timezone.utc).isoformat(timespec="seconds")
        jobs = {}
        try:
            if run("gh", "api", "user")["login"] != "ixchen0123":
                raise ValueError()
            jobs.update(repo=project, assets=releases, views=lambda: github("traffic/views"),
                        clones=lambda: github("traffic/clones"), paths=lambda: top("paths"),
                        sources=lambda: top("referrers"))
            failed = []
        except (OSError, ValueError, KeyError, subprocess.SubprocessError):
            failed = ["GitHub"]
        if args.site or '"binding": "GROWTH"' in (ROOT / "wrangler.jsonc").read_text():
            jobs["site"] = website
        with ThreadPoolExecutor(max_workers=4) as pool:
            tasks = {key: pool.submit(fn) for key, fn in jobs.items()}
            for key, task in tasks.items():
                try:
                    update(history, key, task.result(), stamp)
                except (OSError, ValueError, KeyError, TypeError, IndexError, subprocess.SubprocessError):
                    failed.append(key)
        history.update(attempt=stamp, failed=failed)
        save(archive, json.dumps(history, ensure_ascii=False, sort_keys=True))
    template = Path(__file__).with_name("dashboard.html").read_text()
    data = json.dumps(history, ensure_ascii=False).replace("<", r"\u003c")
    save(HOME / "index.html", template.replace("__HISTORY__", data))
    print(HOME / "index.html", history.get("updated"), history.get("failed"))
    if history.get("failed"):
        raise SystemExit(1)


if __name__ == "__main__":
    main()
