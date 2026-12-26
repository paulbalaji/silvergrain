"""Prepare private input copies and a catalogue-bound Lightroom Classic script."""
import argparse
from hashlib import sha256
import json
from pathlib import Path
import re
import shutil

RAW_SUFFIXES = {".dng", ".cr2", ".cr3", ".arw", ".nef"}
LENS_SWITCHES = ("10", "00", "01", "11")


def digest(path):
    with path.open("rb") as stream:
        checksum = sha256()
        for chunk in iter(lambda: stream.read(1 << 20), b""):
            checksum.update(chunk)
        return checksum.hexdigest()


def valid_bases(profiles, allow_chart, checksum):
    if all(p in ("Adobe Standard", "Adobe Standard v2") for p in profiles):
        return True
    if not allow_chart or len(profiles) != 1:
        return False
    if __package__:
        from . import mono_response
    else:
        import mono_response
    return profiles[0] == mono_response.PROFILE and checksum() == mono_response.chart_digest()


def quote(value):
    return json.dumps(value, ensure_ascii=False)


def lens_line(switches):
    table = "{" + ", ".join(map(quote, switches)) + "}" if switches else "nil"
    return f"local lensSwitches = {table}"


def script_header(root, manifest):
    rows = ",\n".join("    {" + quote(f["file"]) + ", " + quote(f["profile"]) + "}"
                      for f in manifest["frames"])
    return (f"local root = {quote(str(root) + '/')}\n"
            f"local release, process = {quote(manifest['lightroom'])}, {quote(manifest['process'])}\n"
            "local frames = {\n" + rows + "\n}\n")


def verified_catalogue(base, lightroom, process):
    base = Path(base).absolute()

    def checked(path):
        if path.resolve() != path or not path.is_file() or path.stat().st_nlink != 1:
            raise ValueError("Expected an unaliased Silvergrain test run")
        return path

    manifest = json.loads(checked(base / "manifest.json").read_text())
    frames = manifest.get("frames")
    if (not frames or manifest.get("reuse_catalogue") or manifest.get("lightroom") != lightroom
            or manifest.get("process") != process
            or checked(base / "complete").read_text().strip() != str(len(frames))):
        raise ValueError("Expected a completed original run with matching versions")
    for index, frame in enumerate(frames, 1):
        name = frame["file"]
        if (Path(name).suffix.lower() not in RAW_SUFFIXES or name != f"Frame{index:03}{Path(name).suffix}"
                or digest(checked(base / "inputs" / name)) != frame["sha256"]):
            raise ValueError("Invalid original input")
    script = checked(base / "SilvergrainReference.lua").read_text()
    if not script.startswith(script_header(base, manifest)):
        raise ValueError("Original script and manifest disagree")
    catalogue = checked(base / "SilvergrainReference" / "SilvergrainReference.lrcat")
    with catalogue.open("rb") as stream:
        if stream.read(16) != b"SQLite format 3\0":
            raise ValueError("Invalid Lightroom catalogue file")
    return catalogue


def adobe_look(path, *, mono):
    """Lightroom needs the local parameters as well as the Look name."""
    if __package__:
        from .enhanced_profile import read_monochrome, read_profile
    else:
        from enhanced_profile import read_monochrome, read_profile

    if mono:
        info, _ = read_monochrome(path)
        treatment = "ConvertToGrayscale = true, Clarity2012 = 8"
    else:
        info, _ = read_profile(path)
        if (info["name"] != "Adobe Color" or info["camera_profile"] != "Adobe Standard"
                or not info["compatible"] or info["grayscale"] or info["supports_amount"]
                or not re.fullmatch(r"[0-9A-Fa-f]{32}", info["uuid"] or "")
                or info["adjustments"] or not info["tone_curve"]):
            raise ValueError("Expected the fixed Adobe Color profile")
        treatment = "ConvertToGrayscale = false"
    points = ", ".join(str(value) for point in info["tone_curve"] for value in point)
    look = ('{Name = ' + quote(info["name"]) + ', Amount = 1, SupportsAmount = false, '
            f'UUID = {quote(info["uuid"])}, Parameters = {{CameraProfile = "Adobe Standard", '
            f'LookTable = {quote(info["look_table"])}, {treatment}, '
            'ToneCurvePV2012 = {' + points + '}}}')
    return info["sha256"], look


def prepare(root, frames, lightroom, process, *, lens_sweep=False, reuse_catalogue=None,
            look_pair=None, color=None, monochrome=None, reverse_lens_sweep=False,
            look_plus_one=False, isolate_clarity=False, paired_look=False, isolate_color_noise=False,
            detail_grid=False):
    if detail_grid:
        if color is None:
            raise ValueError("--detail-grid requires --color")
        isolate_color_noise = True
    if paired_look:
        if reuse_catalogue is None or color is None or monochrome is None or look_pair != "Adobe Color":
            raise ValueError("--paired-look requires --reuse-catalogue, --look-pair 'Adobe Color', --color and --monochrome")
        if look_plus_one or lens_sweep or reverse_lens_sweep:
            raise ValueError("--paired-look excludes --look-plus-one and lens sweeps")
    if isolate_color_noise and color is None:
        raise ValueError("--isolate-color-noise requires --color")
    if isolate_clarity and monochrome is None:
        raise ValueError("--isolate-clarity requires --monochrome")
    if look_plus_one and (color is None or monochrome is None):
        raise ValueError("--look-plus-one requires both --color and --monochrome")
    if lens_sweep and reverse_lens_sweep:
        raise ValueError("Choose one lens sweep order")
    switches = LENS_SWITCHES[::-1] if reverse_lens_sweep else LENS_SWITCHES if lens_sweep else ()
    if not frames or not all(re.fullmatch(r"\d+\.\d+", v) for v in (lightroom, process)):
        raise ValueError("Specify frames and major.minor versions")
    if look_pair is not None and (switches or not look_pair.strip() or not look_pair.isprintable() or look_pair == "-"):
        raise ValueError("Expected a named Look and no lens sweep")
    root = root.resolve()
    if not str(root).isprintable():
        raise ValueError("Invalid root")
    catalogue = verified_catalogue(reuse_catalogue, lightroom, process) if reuse_catalogue is not None else None
    sources = []
    for index, (file, profile) in enumerate(frames, 1):
        source = Path(file).resolve(strict=True)
        if not source.is_file() or source.suffix.lower() not in RAW_SUFFIXES:
            raise ValueError("Expected a DNG, CR2, CR3, ARW or NEF file")
        if not profile.strip() or not profile.isprintable():
            raise ValueError("Specify a profile without control characters")
        sources.append((source, f"Frame{index:03}{source.suffix}", profile))

    color_look = mono_look = "nil"
    if color is not None or monochrome is not None:
        if look_pair != "Adobe Color" or not valid_bases(
                [p for _, _, p in sources], isolate_clarity and not (look_plus_one or paired_look), lambda: digest(sources[0][0])):
            raise ValueError("Local profiles require an Adobe Color pair with an Adobe Standard base or hue chart")
    if color is not None:
        color_sha, color_look = adobe_look(color, mono=False)
    if monochrome is not None:
        mono_sha, mono_look = adobe_look(monochrome, mono=True)

    root.mkdir(parents=True, exist_ok=False)
    outputs = (root / "ev0", root / "ev1") if paired_look else (root,)
    stages = ["inputs", "imported", "imported_repeat", "neutral", "perturbed", "repeat"]
    manifest = dict(lightroom=lightroom, process=process, frames=[])
    if catalogue:
        manifest["reuse_catalogue"] = True
    if look_pair:
        manifest["look_pair"] = look_pair
        stages.extend(("look", "look_repeat"))
    if look_plus_one:
        manifest["look_exposure_ev"] = 1
    if color is not None:
        manifest["color"] = color_sha
    if monochrome is not None:
        manifest["monochrome"] = mono_sha
        stages.extend(("mono", "mono_repeat"))
    if isolate_color_noise:
        manifest["isolate_color_noise"] = True
        stages.extend(("colour", "colour_repeat"))
    if detail_grid:
        manifest["detail_grid"] = True
        stages.extend(("sharp", "sharp_repeat", "both", "both_repeat"))
    if isolate_clarity:
        manifest["isolate_clarity"] = True
        stages.extend(("off", "off_repeat"))
    if switches:
        manifest["lens_sweep"] = True
        for prefix in ("I", "N"):
            for flags in switches:
                for repeat in "abc":
                    stages.append(prefix + flags + repeat)
    for output in outputs:
        if paired_look:
            output.mkdir()
        for stage in stages:
            (output / stage).mkdir()
    for source, name, profile in sources:
        checksum = digest(source)
        for output in outputs:
            copy = output / "inputs" / name
            shutil.copyfile(source, copy)
            if digest(copy) != checksum:
                raise ValueError("Input copy mismatch")
        manifest["frames"].append(dict(file=name, sha256=checksum, profile=profile))
    for index, output in enumerate(outputs):
        arm = dict(manifest, look_exposure_ev=1) if index else manifest
        (output / "manifest.json").write_text(json.dumps(arm, indent=2) + "\n")

    header = script_header(outputs[0], manifest)
    header += f"local reuseCatalogue = {quote(str(catalogue)) if catalogue else 'nil'}\n"
    header += f"local lookPair = {quote(look_pair) if look_pair else 'nil'}\n"
    header += f"local lookExposure = {int(look_plus_one)}\n"
    header += f"local colorLook = {color_look}\n"
    header += f"local monochrome = {mono_look}\n"
    header += f"local isolateClarity = {'true' if isolate_clarity else 'false'}\n"
    header += f"local isolateColorNoise = {'true' if isolate_color_noise else 'false'}\n"
    header += f"local detailGrid = {'true' if detail_grid else 'false'}\n"
    header += lens_line(switches) + "\n"
    header += "local outputs = {root" + (", " + quote(str(outputs[1]) + "/") if paired_look else "") + "}\n"
    script = Path(__file__).with_name("reference_capture.lua").read_text()
    (root / "SilvergrainReference.lua").write_text(header + script)
    return manifest


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path)
    parser.add_argument("--frame", nargs=2, action="append", metavar=("RAW", "PROFILE"), required=True)
    parser.add_argument("--lightroom", required=True)
    parser.add_argument("--process", required=True)
    parser.add_argument("--look-pair", help="Also export neutral controls retaining this exact imported Look")
    parser.add_argument("--paired-look", action="store_true",
                        help="Export ev0 and ev1 from one import with explicit Adobe Color and Monochrome in a reused catalogue")
    parser.add_argument("--look-plus-one", action="store_true",
                        help="Set +1 EV for the explicit Adobe Color and Monochrome pairs only")
    parser.add_argument("--color", type=Path, metavar="XMP",
                        help="Set Adobe Color explicitly for --look-pair 'Adobe Color' when import uses another Look")
    parser.add_argument("--monochrome", type=Path, metavar="XMP",
                        help="Add a controlled Adobe Monochrome pair using a local profile with --look-pair 'Adobe Color'")
    parser.add_argument("--isolate-color-noise", action="store_true",
                        help="Repeat Adobe Color with colour noise reduction 25 and sharpening 0")
    parser.add_argument("--detail-grid", action="store_true",
                        help="With --color, repeat Adobe Color at sharpening 0 and 40 with colour noise reduction 0 and 25")
    parser.add_argument("--isolate-clarity", action="store_true",
                        help="Also export Monochrome twice with Develop Clarity -8 to cancel the profile's +8")
    sweep = parser.add_mutually_exclusive_group()
    sweep.add_argument("--lens-sweep", action="store_true",
                       help="Diagnostic run with 24 additional lens and lateral CA exports per frame")
    sweep.add_argument("--reverse-lens-sweep", action="store_true",
                       help="Repeat the lens diagnostic in reverse switch order")
    parser.add_argument("--reuse-catalogue", type=Path, metavar="BASE_RUN",
                        help="Use the SilvergrainReference catalogue from a completed original run")
    args = parser.parse_args()
    prepare(args.root, args.frame, args.lightroom, args.process, lens_sweep=args.lens_sweep,
            reverse_lens_sweep=args.reverse_lens_sweep, look_plus_one=args.look_plus_one,
            isolate_color_noise=args.isolate_color_noise, detail_grid=args.detail_grid,
            isolate_clarity=args.isolate_clarity, paired_look=args.paired_look,
            reuse_catalogue=args.reuse_catalogue, look_pair=args.look_pair, color=args.color, monochrome=args.monochrome)
