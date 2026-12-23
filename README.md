# Silvergrain

A local photography workstation for macOS. Reference a folder or copy a card, cull a shoot, make reversible edits and deliver developed JPEGs or original RAWs.

Early source preview. Keep a separate backup of your originals. The catalogue format is still evolving.

## Run

Use macOS 14 or later with the Swift 6 toolchain and macOS SDK.

```sh
git clone https://github.com/paulbalaji/silvergrain.git
cd silvergrain
Scripts/package.sh
open .build/Silvergrain.app
```

The script makes an ad hoc signed local build. There is no notarised distribution yet.

## First shoot

1. Press ⌘I. Choose files or folders. Reference a library in place or copy a mounted card to a folder you choose. Set a photographer for the batch or leave the field blank to use the embedded artist.
2. Click a thumbnail. Use ← and → to navigate, 1 to 5 to rate, 0 to clear, P to pick, X to reject and U to unflag. Space switches between Library and Develop. G opens the grid, D opens Develop, F toggles both panels, Z zooms the preview and B compares the original in Develop.
3. Filter by rating, camera or photographer. Search filenames, EXIF, collections and suggested tags. Use Command-click, Shift-click or ⌘A to select multiple frames. Use the + beside Collections to group them or drag the selection into a collection. Click Capture in Metadata to shift the selection by a signed number of minutes or align it to a reference time.
4. Adjust exposure, contrast, saturation, vibrance, warmth, tint, rotation and crop on the active frame. Double-click a slider to reset it. Lens correction is available when the RAW decoder exposes it. Toggle Original to compare. Ratings, flags and photographer changes apply to the selection.
5. Press ⌘E to deliver JPEGs, unchanged original RAWs or both. Choose quality, maximum long edge and an optional numbered prefix. JPEGs are sRGB without source EXIF. RAWs retain original metadata, including location. Only selected files are included. To deliver picks, open Picks and press ⌘A first.

When both files in a same-folder RAW and JPEG pair are selected, Silvergrain plans one delivery for matching stems and compatible capture metadata. It develops the JPEG unless only the RAW has edits. Repeated stems get numeric suffixes. Existing destination files are skipped.

Copy mode flattens folders into the chosen destination. It checks sizes and SHA-256 hashes against the destination tree and skips byte-identical files already readable elsewhere in the catalogue. A reference to the source card itself does not prevent a copy. Different files with the same destination name are reported as conflicts. In-place import keeps distinct paths and groups byte-identical photos under Duplicates. Automatic card detection, folder watching and relinking are pending.

## Lightroom presets

Develop scans `~/Library/Application Support/Adobe/CameraRaw/Settings` for XMP presets. Use + under Presets to add files or folders. Refresh rescans all locations. Pick a preset, review its unmapped controls and apply it to the selection. ⌘Z undoes the change.

The current mappings cover exposure, contrast, saturation, vibrance, temperature, tint and lens correction where available. These are approximations using Core Image. Unsupported controls are listed and skipped. [Lightroom compatibility](https://github.com/paulbalaji/silvergrain/issues/25) remains in progress, including legacy `.lrtemplate` files, profiles and tone curves.

## Data and processing

- Originals remain ordinary files. The app stores paths, metadata, tags, credits, ratings, collection membership and edit settings as JSON records in SQLite. Back up `~/Library/Application Support/Silvergrain/Catalogue.sqlite` with the app closed. The adjacent `Previews` folder is disposable when originals are available. It currently has no automatic size limit.
- Set `SILVERGRAIN_HOME` to use a separate catalogue directory. Paths are absolute. Moving a source can leave a cached image visible while export fails. Export checks the source hash before rendering.
- SwiftUI and AppKit provide the UI. Core Image uses Metal when available. Browsing uses cached JPEG previews up to 2048 px. Export renders the original again, so RAW highlights and colour can differ from the preview.
- Vision supplies local subject labels when available. Sharpness uses edge variance on a reduced image. Compare similar compositions. Texture and noise can score highly. The app never rejects a photo automatically.
- RAW decoding depends on the installed macOS version. Leica Q3 DNG, Canon EOS R6 Mark III CR3 and Nikon ZR NEF stills need [real camera verification](https://github.com/paulbalaji/silvergrain/issues/3). No video workflow is included.

## Check

```sh
swift run Checks
```

The executable creates temporary fixtures, checks the catalogue, image processing, copy and export paths, and exits nonzero on failure. Pass local image paths after `Checks` for additional decode and classification smoke tests. Keep camera files and personal catalogues out of git.

[Project tracker](https://github.com/paulbalaji/silvergrain/issues) · [Shoot workflow](https://github.com/paulbalaji/silvergrain/issues/9) · [MIT licence](LICENSE)
