"""Build a separate local Silvergrain project from a Lightroom Classic snapshot."""

import argparse
from collections import Counter
import json
import os
from pathlib import Path
import subprocess
import tempfile

from catalogue import prepare

ROOT = Path(__file__).resolve().parents[1]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("catalogue", type=Path)
    parser.add_argument("raw", type=Path)
    parser.add_argument("project", type=Path)
    parser.add_argument("--inspect", action="store_true", help="Check matches without decoding or creating a project")
    args = parser.parse_args()
    os.umask(0o077)
    project = args.project.resolve()
    report = project.with_suffix(".report.json")
    if project.suffix != ".silvergrain" or not args.raw.is_dir() or not args.catalogue.is_file():
        parser.error("Expected a catalogue, original folder and new .silvergrain file.")
    if args.raw.resolve() in project.parents or args.catalogue.resolve().parent in project.parents:
        parser.error("Choose a project outside the original and source catalogue folders.")
    if not args.inspect and (project.exists() or report.exists() or args.project.is_symlink()):
        parser.error("Choose a fresh project and report path.")
    with tempfile.TemporaryDirectory(prefix="silvergrain-mirror-") as temp:
        scratch = Path(temp)
        rows = prepare(args.catalogue, args.raw, scratch)
        inventory = {k: sum(bool(row.get(k)) for row in rows) for k in
                     ("master", "settings", "mono", "crop", "masks", "profile")}
        inventory["versions"] = len(rows)
        inventory["collections"] = len({album for row in rows for album in row["albums"]})
        inventory["originals"] = len(rows) - inventory.pop("master")
        print(json.dumps(inventory, indent=2), flush=True)
        if args.inspect:
            return
        project.parent.mkdir(parents=True, exist_ok=True)
        home = Path(os.getenv("SILVERGRAIN_HOME", Path.home() / "Library/Application Support/Silvergrain"))
        manifest = scratch / "inputs.json"
        manifest.write_text(json.dumps(rows))
        subprocess.run(["Scripts/zig.sh", "render", "--", "--mirror", manifest, project, home.resolve()],
                       cwd=ROOT, check=True)
        results = json.loads((scratch / "mirror-report.json").read_text())
        failed = sum(not r["success"] for r in results)
        unsupported = Counter(key for r in results for key in r["unsupported"])
        with report.open("x") as stream:
            json.dump(dict(inventory=inventory, failed=failed, unsupported=unsupported, records=results), stream, indent=2)
        print(f"Saved {len(results) - failed} versions. {failed} failed. See {report.name}.")
        if failed:
            raise SystemExit(1)


if __name__ == "__main__":
    main()
