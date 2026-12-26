# Silvergrain

A photo workspace for the Mac, for people who know Lightroom. Import a shoot, cull it, make reversible edits and deliver JPEGs or the original RAWs. The layout, most shortcuts and slider names follow Lightroom Classic. Your catalogue, edits and originals stay on your Mac.

**This is an early preview.** The catalogue format can still change. Keep a separate backup of your originals.

**[Download the latest version](https://github.com/paulbalaji/silvergrain/releases/latest)** or [build it yourself](#build). [What changed](CHANGELOG.md)

[![Develop workspace with the histogram, tone controls and filmstrip around a Glacier National Park landscape](website/screenshots/develop.jpg)](website/screenshots/develop.jpg)

<details>
<summary>Library view with ratings, collections and camera metadata</summary>

[![Library workspace with an expanded folder tree and a grid of twelve photographs](website/screenshots/library.jpg)](website/screenshots/library.jpg)

</details>

Photos from Glacier National Park, National Park Service. [Credits](docs/screenshots.md)

## Before you rely on it

- **Colour in Develop does not match Lightroom.** Develop and standard JPEG export use Apple’s RAW decoder. Adobe Color is not available in Develop.
- **Two exports get close to Lightroom.** [Match Lightroom](#match-lightroom-in-jpegs) makes JPEGs from photos with no edits beyond crop and quarter turns. [Export Unedited TIFF](#export-an-unedited-tiff) ignores all edits. Both need Lightroom Classic installed and accept only the files listed below.
- **Presets are approximate.** Develop has no masks, healing or Adobe profiles.

## Required RAW cameras

Support focuses on these seven cameras. Other files macOS can decode may open, but we do not test or tune for them. RAW decoding also depends on your macOS version.

On macOS 27.3, at least one original from each camera exported a full-size JPEG. Two kinds of file did not open: Nikon ZR High Efficiency★ and Canon 5D Mark IV multiple exposures. Plain High Efficiency from the ZR is untested.

Match Lightroom and Export Unedited TIFF accept these files:

| Camera | ISO | File | Orientation |
|---|---|---|---|
| Leica Q3 | 100 to 500 | Full-size 60 MP DNG. Not the Q3 43 | Landscape, or portrait rotated 90° anticlockwise (EXIF orientation 8) |
| Canon EOS R6 Mark III | 100 | Full-size RAW CR3, or a lossless DNG made from it in Lightroom Classic. No C-RAW | Landscape |
| Canon EOS 5D Mark IV | 100 | Full-size CR2, including Dual Pixel. No mRAW, sRAW or multiple exposures | Landscape |
| Nikon ZR | 100 | Lossless 14-bit NEF with Nikon’s lens data. No High Efficiency | Landscape |
| Sony α7 IV | 100 | Full-size lossless ARW | Landscape |
| Sony α7 IV | 250 | Full-size compressed ARW | Landscape |
| Ricoh GR III | Any, tested at 100 to 500 | Original DNG. Not the GR IIIx | Landscape or portrait |
| iPhone 18 Pro | Any | 48 MP ProRAW DNG from any rear camera | Upright portrait only (EXIF orientation 6) |

Two cameras also depend on the lens:

- **R6 Mark III**: RF20mm F1.4 L VCM, RF45mm F1.2 STM or RF50mm F1.4 L VCM only.
- **α7 IV**: The file must contain the camera’s chromatic aberration data. Sharpening, noise reduction and lens corrections need the FE 24-105mm F4 G OSS at ISO 100 or the FE 50mm F2.5 G at ISO 250, plus distortion data in the file and that lens’s profile in Lightroom Classic.

These limits reflect what we have measured. See the [results by camera](docs/reference-rendering.md#results-by-camera).

## Match Lightroom in JPEGs

Turn on **Match Lightroom** under **File Settings** in **Export** to render a supported RAW the way Lightroom Classic opens it before any edits. It uses Adobe Color for most cameras and the embedded profile for iPhone ProRAW. The result is close, not identical.

- It is off by default. Silvergrain remembers your choice when you export.
- Lightroom Classic must be installed. Silvergrain reads its profiles and includes none of its own.
- **Develop does not preview it.** These JPEGs will look different.
- Crops, quarter turns, crop angles imported from Lightroom, long edge and file size limits still apply. Any other active edit, including **Transform → Rotate**, sends the photo to the standard export.
- Unsupported files, RAWs over 256 MiB and RAW and JPEG pairs developed from the JPEG also use the standard export. The status bar counts these as not matched.
- If a supported photo fails, for example because a profile is missing, it is reported and the rest of the batch continues. Turn the option off to export it if the RAW is intact.

**Enable Profile Corrections** under Lens Corrections in Develop also matters:

| Camera | Corrections on | Corrections off |
|---|---|---|
| Leica Q3, Nikon ZR | Matched | Standard export |
| R6 Mark III, CR3 | Matched | Matched with colour fringing correction only |
| R6 Mark III, converted DNG | Standard export | Matched with colour fringing correction only |
| α7 IV, the two lenses above | Matched | Standard export |
| α7 IV, other lenses | Standard export | Matched with colour fringing correction only |
| 5D Mark IV, GR III, iPhone 18 Pro | Matched | No switch for these files |

“Colour fringing correction only” means no distortion or shading correction, sharpening or noise reduction. A GR III file with no recorded ISO also has no sharpening or noise reduction.

## Export an unedited TIFF

Use this to start from Lightroom’s colour in another editor. Select one supported original and choose **File → Export Unedited TIFF**:

- **Adobe Color…** or **Adobe Monochrome…** applies the profile without Lightroom’s default sharpening or noise reduction. Monochrome approximates the profile’s Clarity. On the GR III it does so only at ISO 320 to 500. R6 Mark III and α7 IV files get no distortion or shading correction here.
- **Adobe Color with Sharpening and Noise Reduction…** gets closer to an untouched Lightroom import. It is not available for the R6 Mark III or iPhone, a GR III file with no recorded ISO or other α7 IV lenses.

**File → Export Unedited ProRAW TIFF…** uses the profile inside a supported iPhone file and does not need Lightroom.

Every TIFF is full size, 16-bit ProPhoto RGB with As Shot white balance. Your edits and crops are ignored. Silvergrain exports one photo at a time and never replaces an existing file.

## Install

You need an Apple Silicon Mac with macOS 14 or later.

1. Download `Silvergrain-<version>.zip` from the [latest release](https://github.com/paulbalaji/silvergrain/releases/latest), open it and move Silvergrain to Applications.
2. Open Silvergrain. macOS blocks it the first time, because the app isn't notarised by Apple yet.
3. Go to **System Settings → Privacy & Security**, scroll down to **Security** and click **Open Anyway**. You only do this once per download. [Apple's guide](https://support.apple.com/en-gb/102445)

Apple can't vouch for an app that isn't notarised, so only use downloads from this repository. Each one has a SHA-256 checksum next to it.

### Build

To build it yourself you also need Swift 6, the macOS SDK, Git and Python 3. These commands install [Zig 0.17.1](https://ziglang.org/download/) inside the project folder. Skip the two Python lines if you already have that version.

```sh
git clone https://github.com/paulbalaji/silvergrain.git
cd silvergrain
python3 -m venv .build/toolchain
.build/toolchain/bin/python -m pip install ziglang==0.17.1
Scripts/package.sh
open .build/Silvergrain.app
```

Run `Scripts/install.sh` to install or update the copy in `/Applications`.

## First shoot

1. **Import** with ⇧⌘I. **Add** leaves files where they are. **Copy** puts them in one folder, checks each copy and skips exact duplicates. Silvergrain also offers to import when you insert a card.
2. **Cull** in Grid (G) or Loupe (E). Press 1 to 5 to rate, 0 to clear, P to pick, X to reject and U to unflag. Hold Shift to move to the next photo. Filter by rating, camera, lens, exposure or time, then drag photos into collections or save the search as a smart collection.
3. **Develop** with D. Press R to crop, W for white balance, V for Monochrome, J for clipping, `\` for the original and Y for before and after. Click a slider’s name, then use `+` and `−` to change it. Double-click the name to reset it.
4. **Export** with ⇧⌘E. Choose JPEGs, original RAWs or both. Only selected photos are exported.

F shows the photo full view, Tab hides the side panels and F5 to F8 toggle each panel. Right-click the photo in Loupe or Develop to change the **Background Colour**. See the [full shortcut list](docs/lightroom-coverage.md#mac-shortcuts).

Crops use fixed shapes such as 3:2, 4:5, 16:9 and square. Press X while cropping to swap orientation and **Return** to apply. Changing photo or tool first discards the crop. You cannot resize a crop freely yet, and the crop tool has no straighten control. **Transform → Rotate** can level a photo. Imported crops and angles are kept.

If two cameras disagree on the time, right-click selected photos and choose **Adjust capture time…**. The originals’ EXIF does not change.

### Share Develop settings

Copy with ⇧⌘C, paste with ⇧⌘V or sync the selection with ⇧⌘S. You choose which settings to include and can save that list as a subset. Lens corrections, Transform, crop and rotation start unchecked. **Auto Sync** applies each change to every selected photo. **Match Total Exposures** (⌥⇧⌘M) evens out a sequence using shutter speed, aperture and ISO. It skips photos with missing data or whose Exposure would pass ±5, and cannot account for changing light. One Undo restores the whole batch.

### Name, size and post-process exports

- Exports render from the original, so highlights and colour can differ from the preview.
- Set a prefix and starting number, or keep the original names. Existing files are skipped.
- Set the long edge. Smaller photos are not enlarged.
- Set a size limit in KB. Silvergrain lowers quality to as little as 10% to fit. If that is not enough, the photo fails and its dimensions stay the same.
- JPEGs are sRGB and leave out the camera’s EXIF and your Develop settings. RAWs are exact copies, including any location or edits already inside them.
- For a selected RAW and JPEG pair, Silvergrain develops the JPEG unless only the RAW has edits.
- With JPEGmini Pro installed, you can open finished JPEGs there. Silvergrain remembers this choice and cannot confirm the compression. **Check JPEGmini’s save settings first**, because it may replace your exports.

## Projects and backups

Work in the default catalogue or make a separate `.silvergrain` project with ⌘N. Edits save as you work, only in the catalogue. If something else changes an open project, saving stops until you reopen it. Silvergrain never writes sidecars or changes your originals.

**File → Back Up Catalogue…** saves edits, ratings and collections, **not your photographs**. **File → Restore Catalogue…** opens a backup as a new project. Opening the backup with ⌘O edits the backup itself. Close a project before moving its file. **Export Catalogue Metadata** writes every photo’s details, even those hidden by filters, and cannot be restored. Keep both files private. They contain file paths and can include camera serial numbers. A catalogue that a newer Silvergrain has updated won’t open in this version, so back up before you update.

### Track a shoot folder

Expand **Folders** in the sidebar to browse by folder, even when a drive is offline. Choose **File → Track Folder…** to watch a folder and its subfolders. New photos wait for your review before import. Finish copying before you import them. Hidden files, links and photos stored only in the cloud are skipped.

### Locate a moved original

You can browse offline photos from saved previews, but exporting needs the original. When only an older preview is left, it is marked **Preview out of date**. The **Unavailable** filter shows files that are missing, changed or unreadable. Right-click one and choose **Locate Original…**, or select several and choose **File → Find Originals…**. Silvergrain compares file contents, so names can change. Your edits stay attached.

## Bring presets and catalogues from Lightroom

Silvergrain finds your installed Lightroom presets, both XMP and older `.lrtemplate` files. Use + under **Presets** to add others. It lists settings it cannot apply before you use them. Masks, Adobe profiles and automatic B&W mixes are not supported. [How settings are mapped](docs/lightroom-coverage.md#preset-mapping).

### Try a Classic catalogue locally

An experimental command-line tool copies collections, ratings, flags, virtual copies and supported edits into a new project. Smart collections, masks, profiles and edit history do not transfer. Back up first, close Lightroom Classic and use an originals folder where every filename is unique.

```sh
catalogue=~/Pictures/Lightroom/Shoot.lrcat
originals=~/Pictures/Shoot
project=~/Documents/Silvergrain/Shoot.silvergrain
python3 Scripts/mirror.py "$catalogue" "$originals" "$project" --inspect
python3 Scripts/mirror.py "$catalogue" "$originals" "$project"
```

Use your own three paths. Keep the project outside the originals and the catalogue’s folder. `--inspect` only checks for matches. After importing, read `Shoot.report.json` beside the project for failures and skipped settings. Keep both private. [What transfers](docs/lightroom-coverage.md#catalogue-import).

## Not done yet

**Planned:** [one Zig renderer](https://github.com/paulbalaji/silvergrain/issues/74) for Develop, previews and export, with our own colour and no need for Adobe software or Apple’s RAW decoder. Match Lightroom is temporary and will go when this lands.

Also open:

- Wider ISO, compression and lens coverage on the seven cameras.
- [Masks](https://github.com/paulbalaji/silvergrain/issues/52), [healing](https://github.com/paulbalaji/silvergrain/issues/22), and [free crop and a straighten tool](https://github.com/paulbalaji/silvergrain/issues/51).
- [Compare and Survey](https://github.com/paulbalaji/silvergrain/issues/46), [colour labels](https://github.com/paulbalaji/silvergrain/issues/47) and [saved edit history](https://github.com/paulbalaji/silvergrain/issues/50).
- [Export presets, batch TIFFs, output sharpening and watermarks](https://github.com/paulbalaji/silvergrain/issues/55).
- [Tethering](https://github.com/paulbalaji/silvergrain/issues/57), [HDR and panorama merging](https://github.com/paulbalaji/silvergrain/issues/56).

There is no video support. The [Lightroom comparison](docs/lightroom-coverage.md) covers each workflow in detail.

## Technical documentation

[App structure, data and tests](docs/zig.md) · [Compare with Lightroom](docs/lightroom-rendering.md#compare-with-lightroom-locally) · [Reference tests](docs/reference-rendering.md) · [RAW renderers](docs/raw-profiles.md) · [Apple silicon](docs/apple-silicon.md) · [Screenshots and website](docs/screenshots.md)

[Issues](https://github.com/paulbalaji/silvergrain/issues) · [MIT licence](LICENSE)
