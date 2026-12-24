"""Prepare private input copies and a catalogue-bound Lightroom Classic script."""
import argparse
from hashlib import sha256
import json
from pathlib import Path
import re
import shutil


def digest(path):
    with path.open("rb") as stream:
        checksum = sha256()
        for chunk in iter(lambda: stream.read(1 << 20), b""):
            checksum.update(chunk)
        return checksum.hexdigest()


def prepare(root, frames, lightroom, process):
    if not frames or not all(re.fullmatch(r"\d+\.\d+", v) for v in (lightroom, process)):
        raise ValueError("Specify frames and major.minor versions")
    root = root.resolve()
    if not str(root).isprintable():
        raise ValueError("Invalid root")
    sources = []
    for index, (file, profile) in enumerate(frames, 1):
        source = Path(file).resolve(strict=True)
        if not source.is_file() or source.suffix.lower() not in {".dng", ".cr3", ".arw", ".nef"}:
            raise ValueError("Expected a DNG, CR3, ARW or NEF file")
        if not profile.strip() or not profile.isprintable():
            raise ValueError("Specify a profile without control characters")
        sources.append((source, f"Frame{index:03}{source.suffix}", profile))

    root.mkdir(parents=True, exist_ok=False)
    for directory in ("inputs", "imported", "imported_repeat", "neutral", "perturbed", "repeat"):
        (root / directory).mkdir()
    manifest = dict(lightroom=lightroom, process=process, frames=[])
    for source, name, profile in sources:
        copy = root / "inputs" / name
        shutil.copyfile(source, copy)
        checksum = digest(copy)
        if checksum != digest(source):
            raise ValueError("Input copy mismatch")
        manifest["frames"].append(dict(file=name, sha256=checksum, profile=profile))
    (root / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")

    # Only our generated names and escaped string literals enter the Lua script.
    def quote(value):
        return json.dumps(value, ensure_ascii=False)

    rows = ",\n".join("    {" + quote(name) + ", " + quote(profile) + "}" for _, name, profile in sources)
    header = (f"local root = {quote(str(root) + '/')}\n"
              f"local release, process = {quote(lightroom)}, {quote(process)}\n"
              "local frames = {\n" + rows + "\n}\n")
    script = Path(__file__).with_name("reference_capture.lua").read_text()
    (root / "SilvergrainReference.lua").write_text(header + script)
    return manifest


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path)
    parser.add_argument("--frame", nargs=2, action="append", metavar=("RAW", "PROFILE"), required=True)
    parser.add_argument("--lightroom", required=True)
    parser.add_argument("--process", required=True)
    args = parser.parse_args()
    prepare(args.root, args.frame, args.lightroom, args.process)
