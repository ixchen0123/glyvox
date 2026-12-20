"""Stage local files for a separately authorized deployment. Never provisions or publishes."""
import argparse
import json
from pathlib import Path
from urllib.error import HTTPError
from urllib.request import HTTPRedirectHandler, Request, build_opener
from uuid import UUID

ROOT = Path(__file__).resolve().parents[2]
DIRECT = "https://github.com/ixchen0123/glyvox/releases/latest/download/Glyvox.dmg"
ENTRY = "https://glyvox.com/download/readme"
MARKER = "// GROWTH binding goes here after the private D1 is provisioned."


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, *args):
        return None


def bind(config, database_id):
    if MARKER not in config:
        raise ValueError("Check the existing GROWTH configuration first")
    binding = dict(binding="GROWTH", database_name="glyvox-growth", database_id=str(UUID(database_id)))
    return config.replace(MARKER, '"d1_databases": [' + json.dumps(binding) + '],')


def main():
    parser = argparse.ArgumentParser()
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument("--database-id")
    group.add_argument("--readme", action="store_true")
    args = parser.parse_args()
    config = ROOT / "wrangler.jsonc"
    if args.database_id:
        config.write_text(bind(config.read_text(), args.database_id))
        return
    if '"binding": "GROWTH"' not in config.read_text():
        raise SystemExit("Missing database binding")
    request = Request(ENTRY, method="HEAD", headers={"DNT": "1", "User-Agent": "GlyvoxSearchCheck"})
    try:
        with build_opener(NoRedirect()).open(request, timeout=15):
            raise SystemExit("Expected a redirect")
    except HTTPError as response:
        if response.code != 302 or response.headers.get("Location") != DIRECT:
            raise SystemExit("Production redirect has not been verified")
    readme = ROOT.parents[1] / "README.md"
    text = readme.read_text()
    if text.count(DIRECT) != 1:
        raise SystemExit("Review the current README download link")
    readme.write_text(text.replace(DIRECT, ENTRY))


if __name__ == "__main__":
    main()
