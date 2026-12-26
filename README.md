# Silvergrain

A local photography workstation for macOS. Reference a folder or copy a card, cull a shoot, make reversible edits and deliver developed JPEGs or original RAWs.

Early source preview. Keep a separate backup of your originals. The catalogue format is still evolving.

[Lightroom workflow and shortcut audit](docs/lightroom-coverage.md) · [Roadmap](https://github.com/paulbalaji/silvergrain/issues/42) · [Zig architecture and measurements](docs/zig.md)

[![Develop workspace with the histogram, tone controls and filmstrip around a Glacier National Park landscape](website/screenshots/develop.jpg)](website/screenshots/develop.jpg)

<details>
<summary>Library view with ratings, collections and camera metadata</summary>

[![Library workspace with an expanded folder tree and a grid of twelve photographs](website/screenshots/library.jpg)](website/screenshots/library.jpg)

</details>

Photos from Glacier National Park, National Park Service. [Credits and screenshot refresh](docs/screenshots.md)

## Run

Use an Apple Silicon Mac running macOS 14 or later with Swift 6, the macOS SDK and [Zig 0.17.1](https://ziglang.org/download/). The example installs Zig locally using Python 3. Skip the two Python commands if that version of Zig is already on your path.

```sh
git clone https://github.com/paulbalaji/silvergrain.git
cd silvergrain
python3 -m venv .build/toolchain
.build/toolchain/bin/python -m pip install ziglang==0.17.1
Scripts/package.sh
open .build/Silvergrain.app
```

The script makes an ad hoc signed local build. There is no notarised distribution yet. To install or update the local copy in `/Applications`, run `Scripts/install.sh` from this checkout.

## Projects

Start in the default catalogue or use **File → New Project** (⌘N) for a separate `.silvergrain` file. Switch with ⌘O or the project menu in the header. Each project saves edits, ratings, credits, time corrections and collections independently. Two projects can reference the same original. The app saves changes as you work. Close the project before moving it. Keep its linked originals in place. A change from another writer blocks further saves until you reopen.

Choose **File → Back Up Catalogue…** to save the default catalogue or current project as a new `.silvergrain` file. Silvergrain checks the SQLite copy and reads its photo records, tracked folders and saved filters before saving it. The copy includes edits, collections and private paths, even for offline photos. **Back up the original photographs separately.**

To recover, choose **File → Restore Catalogue…**, select the backup, then choose a new project name. Silvergrain opens the restored project and leaves the backup and existing catalogues in place. Opening a backup directly with ⌘O would edit that copy.

**Export Catalogue Metadata** writes a private JSON snapshot of the entire project, including images hidden by filters. Version 1 has `version`, `photos` and `filters` at the top level. Each photo includes its file URL, digest, metadata, tags, albums and edits. Filters contain the saved queries. This is a portable metadata export with no image bytes. It can expose paths, serial numbers and personal information. Keep the SQLite project and originals for recovery.

## First shoot

1. Press ⇧⌘I. Browse a source folder or card, or drop files on the preview area. Click **Use** for the folder already shown. Click thumbnails to include or exclude frames, or start with **All** or **None**. Choose **Add** to reference originals, or **Copy** to choose a destination on the right. Set a photographer for the batch or leave the field blank to use the embedded artist.
2. Click a thumbnail. Use ← and → to navigate, 1 to 5 to rate, 0 to clear, P to pick, X to reject and U to unflag. G opens the grid, E opens Loupe and D opens Develop. Space zooms a single frame. F toggles the full view, Tab hides the side panels and F5 through F8 toggle individual panels.
3. Filter by rating, camera or photographer. Search filenames, EXIF, collections and suggested tags. Use Command-click, Shift-click or ⌘A to select multiple frames. Use the + beside Collections to group them or drag the selection into a collection. Click Capture in Metadata to shift the selection by a signed number of minutes or align it to a reference time.
4. Use R for crop, W for white balance, J for clipping in Develop, V for Monochrome, `\` for the original and Y for a before/after comparison. Showing the original closes the white balance sampler. Click a setting **label** to target it with `=` or `+` and `−`. Dragging or typing in another setting leaves the target alone. Double-click a label to reset it. Choose settings with ⇧⌘C and paste with ⇧⌘V. Ratings and flags affect the selection in Grid and the active frame in Loupe and Develop. Hold Shift while marking to advance. Photographer changes apply to the selection.
5. Press ⇧⌘E to deliver JPEGs, unchanged original RAWs or both. Choose quality, maximum long edge and an optional numbered prefix. Silvergrain keeps Develop settings in its catalogue. It writes no sidecars and omits source EXIF and Develop XMP from rendered sRGB JPEGs. RAW delivery is a byte-for-byte copy, including any embedded edits and location already in the file. Only selected files are included. To deliver picks, open Picks and press ⌘A first.

Press Esc or click the dimmed workspace to cancel an open Silvergrain dialog. **Choose files** and **Choose other folder** open the macOS picker for individual files, multiple locations, new folders and access grants.

In Monochrome, **B&W Mix** replaces **Colour Mixer**. Adjust any of eight colours from −100 to +100. For example, lower Blue to darken a blue sky. Press V again to restore Colour Mixer, Vibrance and Saturation. Silvergrain keeps both mixes. If switching profiles hides the targeted slider, + and − pause until you switch back.

Option-click **Tone** or **Presence** in Basic to reset that group. With Auto Sync enabled, each selected photo keeps its other adjustments. One Undo restores the batch. The last slider label you clicked still controls + and −.

The RGB histogram uses the edited sRGB preview. Its shared square-root scale keeps shadows and highlights readable. The edge bars show levels 0 and 255 separately so clipping cannot flatten the rest of the graph. Hover for the percentage of each channel at those levels. Display smoothing leaves counts and exported pixels unchanged.

The filmstrip numbers follow the current sort and filters. The lightest tile is the active photo. Badges mark crops and Develop adjustments. The grid and filmstrip crop the saved preview before resizing it, so tight crops keep their detail even when the drive is offline. Click **1** above the filmstrip for full view, or **2** for a separate preview that follows the active photo. It opens on another display when available. Press F6 to hide or show the filmstrip.

When both files in a same-folder RAW and JPEG pair are selected, Silvergrain plans one delivery for matching stems and compatible capture metadata. It develops the JPEG unless only the RAW has edits that affect rendering. A JPEG crop that keeps the full frame leaves the edited RAW in use. A neutral preset can turn off RAW sharpening or noise reduction while leaving the JPEG unchanged. In that case Silvergrain develops the RAW. Repeated stems get numeric suffixes. Silvergrain writes each file beside its destination and publishes it only when complete. Existing files are skipped. If the volume cannot guarantee exclusive publication, choose another destination.

Copy mode flattens folders into the chosen destination. It checks sizes and SHA-256 hashes against the destination tree and skips byte-identical files already readable elsewhere in the catalogue. A reference to the source card itself does not prevent a copy. Different files with the same destination name are reported as conflicts. In-place import keeps distinct paths and groups byte-identical photos under Duplicates. When a removable camera volume with a DCIM folder mounts, Silvergrain offers to import it. Review the source and destination, then choose whether to put each photographer’s files in their own subfolder. A cancelled import keeps finished files. Reconnect and retry with the same destination and photographer. If the exact filename and bytes are already there but the catalogue entry is missing, Silvergrain adds the verified copy in place. Renamed duplicates still skip.

### Frame a photo

Press **R** and choose a fixed aspect. Drag the thirds grid to reposition the crop, or use Horizontal and Vertical. Press **X** to swap 3:2, 4:5 or 16:9 with its opposite orientation. The original and square stay unchanged. For an imported crop, choose a replacement aspect first.

**Return**, **Done** or **R** applies the crop and quarter turns together. **Escape** or **Cancel** discards them while keeping other edits. Finish before switching photos or tools to keep your framing. With Auto Sync on, changes also apply to the selection.

### Share Develop settings

- **Copy…** (⇧⌘C) takes a snapshot of the checked settings. **Paste** (⇧⌘V) applies them to the selection in Grid or the active photo in Develop and Loupe. Auto Sync extends Paste to the selection.
- **Sync…** (⇧⌘S) sends the active photo’s checked settings to the other selected photos. Check the source and recipient count before syncing. ⌥⌘S skips the dialog and applies the last confirmed field selection from the current photo. Unchecked settings stay intact. A checked setting also transfers zeroes and resets. Undo once to restore the batch.
- **Modified** selects settings that differ from Silvergrain’s defaults. **Default** checks 24 of 29 settings and leaves lens corrections, transform, crop and rotation alone. Copy and Sync remember the last confirmed choices for the open project. Sync leaves your copied settings available for Paste.
- **B&W Mix** copies all eight bands independently of **Colour Mixer**. Include **Profile** to copy the Monochrome treatment too. With Auto Sync, changing one band leaves the other seven alone.
- **Subsets** in either picker saves a named list of checked fields on this Mac. Choose a name to recall the fields across projects. Rename and Delete are in the same menu. Each Copy or Sync still reads values from its active photo.
- **Match Total Exposures** (⌥⇧⌘M) is in the Settings menu in Library and Develop. Select a sequence shot in consistent light and make the reference frame active. Silvergrain sets each other frame’s Exposure using the reference edit and differences in shutter speed, aperture and ISO. It reports missing metadata and adjustments outside ±5 EV and skips those frames. Undo once to restore the batch. Lighting changes and differences between cameras can still affect brightness.
- **Previous** (⌥⌘V) applies all settings, including crop, from the last different photo you viewed in Develop. Select just one photo to use it.
- **Auto Sync** applies subsequent adjustments as you make them. Select multiple photos in Develop and use the checkbox or Command-click Sync to toggle it. ⌥⇧⌘A enables it. Click the Auto Sync indicator above the filmstrip to turn it off.

### Export an unedited ProRAW TIFF

Select one 48 MP iPhone 18 Pro DNG and choose **File → Export Unedited ProRAW TIFF…**. Choose a new filename. Silvergrain reads the original’s embedded profile and writes an upright 6048 × 8064, 16-bit ProPhoto RGB TIFF. It skips Develop edits, including crops. Use the regular JPEG export to include edits.

This command supports the [tested linear DNG layout](docs/raw-profiles.md#compare-an-untouched-iphone-18-pro-import) from the three rear cameras, with orientation 6. It requires the original and stops if the file changed, the layout is unsupported or the destination exists. It needs no external profile. Develop uses Apple RAW. JPEG export does too unless you turn on [Match Lightroom](#match-lightroom-in-jpegs).

### Export Adobe Color with import detail

To approximate Lightroom Classic’s default sharpening and colour noise reduction, select one supported original and choose **File → Export Unedited TIFF → Adobe Color with Sharpening and Noise Reduction…**. This option is available for Leica Q3 DNGs at ISO 100–500, Ricoh GR III DNGs with a recorded ISO, upright full-size Canon EOS 5D Mark IV CR2s at ISO 100, upright lossless Nikon ZR NEFs at ISO 100 and [Sony α7 IV ARWs with a matching lens profile](#export-a-sony-α7-iv-profile-tiff).

Like **Adobe Color…**, it uses the local Lightroom Classic profiles, As Shot white balance and 0 EV. The full-size ProPhoto RGB16 TIFF ignores edits and crops. Choose **Adobe Color…** for the [controlled comparison without import detail](docs/raw-profiles.md#export-adobe-color-with-import-detail). This choice has no effect on import, Develop or JPEG export. JPEGs have a separate [Match Lightroom](#match-lightroom-in-jpegs) option.

### Export an iPhone profile TIFF

Select one [supported 48 MP iPhone 18 Pro DNG](docs/raw-profiles.md#render-an-iphone-18-pro-sdr-comparison). Choose **File → Export Unedited TIFF → Adobe Color…** or **Adobe Monochrome…** and a new filename. Silvergrain reads the original to identify the main, ultra wide or telephoto camera. It uses the matching Adobe Standard camera profile and the selected Adobe Color or Adobe Monochrome profile from a local installation of Lightroom Classic. Lightroom can stay closed.

The full-size 16-bit ProPhoto RGB TIFF uses As Shot white balance at 0 EV and skips Develop edits and crops. Monochrome [approximates +8 Clarity](docs/raw-profiles.md#check-iphone-monochrome-contrast). For the original’s embedded profile, use [Export Unedited ProRAW TIFF](#export-an-unedited-proraw-tiff). Develop uses Apple RAW. JPEG export does too unless you turn on [Match Lightroom](#match-lightroom-in-jpegs), which uses the embedded profile.

### Export a 5D Mark IV profile TIFF

Select one upright, full-size Canon EOS 5D Mark IV CR2 at ISO 100. Choose **File → Export Unedited TIFF → Adobe Color…** or **Adobe Monochrome…**, then choose a new filename. Silvergrain reads the matching camera profile and the selected Adobe Color or Adobe Monochrome profile from the local Lightroom Classic installation.

The [16-bit ProPhoto RGB TIFF](docs/raw-profiles.md#export-a-controlled-5d-mark-iv-tiff) uses As Shot white balance at 0 EV and skips edits and crops. Dual Pixel RAW uses the primary image. When the frame contains enough [fine shadow detail](docs/raw-profiles.md#recover-shadow-detail-on-the-5d-mark-iv), Silvergrain combines two estimates of the missing colours. Monochrome [approximates +8 Clarity](docs/raw-profiles.md#check-5d-mark-iv-monochrome-contrast). This command excludes mRAW, sRAW and multiple exposures.

### Export an R6 Mark III profile TIFF

Select one upright, full-size Canon EOS R6 Mark III **RAW CR3** or its lossless DNG conversion from Lightroom Classic. This export supports ISO 100 with the RF20mm F1.4 L VCM, RF45mm F1.2 STM or RF50mm F1.4 L VCM. C-RAW is unsupported. Choose **File → Export Unedited TIFF → Adobe Color…** or **Adobe Monochrome…**, then choose a new filename.

Silvergrain reads either file directly and uses the matching profiles from Lightroom Classic on this Mac. The [6960 × 4640 ProPhoto RGB16 export](docs/raw-profiles.md#export-a-controlled-r6-mark-iii-tiff) uses As Shot white balance at 0 EV and skips edits and crops. Monochrome [approximates +8 Clarity](docs/raw-profiles.md#check-r6-mark-iii-monochrome-contrast). RenderPairs also applies it when comparing [both formats at +1 EV](docs/raw-profiles.md#compare-an-original-r6-mark-iii-cr3).

### Export a Leica Q3 profile TIFF

Select one full-size 60 MP Leica Q3 DNG at ISO 100–500. Choose **File → Export Unedited TIFF → Adobe Color…** or **Adobe Monochrome…** and a new filename. This command requires the matching Adobe Standard v2 camera profile and the selected Adobe Color or Adobe Monochrome profile from Lightroom Classic on this Mac.

The export uses As Shot white balance at 0 EV. It writes a 16-bit ProPhoto RGB TIFF and skips edits and crops. The [tested Q3 layout](docs/raw-profiles.md#export-a-controlled-q3-tiff) supports EXIF orientations 1 and 8. The Q3 43 is unsupported. Monochrome approximates the profile’s local contrast. Bright highlights can stay just below white where Lightroom clips them. Develop uses Apple RAW. JPEG export does too unless you turn on [Match Lightroom](#match-lightroom-in-jpegs).

### Export a GR III profile TIFF

Select one original Ricoh GR III DNG. Choose **File → Export Unedited TIFF → Adobe Color…** or **Adobe Monochrome…**, then choose a new filename. Silvergrain reads the matching Adobe Standard camera profile and the selected Adobe Color or Adobe Monochrome profile from Lightroom Classic installed on this Mac. Lightroom can stay closed. Silvergrain bundles no Adobe profiles.

This export uses As Shot white balance at 0 EV and skips Develop edits and crops. Monochrome approximates the profile’s +8 Clarity at ISO 320 to 500 and omits it otherwise. The 16-bit ProPhoto RGB TIFF measures 6000 × 4000 or 4000 × 6000. Only the [tested original GR III layout](docs/raw-profiles.md#render-a-gr-iii-sdr-comparison) is supported. If the source has changed or the profiles are unavailable, the export stops. Develop uses Apple RAW. JPEG export does too unless you turn on [Match Lightroom](#match-lightroom-in-jpegs).

### Export a Nikon ZR profile TIFF

Select one upright, lossless 14-bit Nikon ZR NEF at ISO 100. Choose **File → Export Unedited TIFF → Adobe Color…** or **Adobe Monochrome…**, then choose a new filename. Silvergrain reads the installed Lightroom Classic profiles locally. Lightroom can stay closed.

The 6048 × 4032 ProPhoto RGB16 TIFF uses As Shot white balance at 0 EV and the embedded lens and shading corrections. It skips edits and crops. Monochrome approximates the profile’s local contrast. The [tested layout](docs/raw-profiles.md#render-a-nikon-zr-sdr-comparison) excludes HE, HE★ and rotated NEFs. Develop uses Apple RAW. JPEG export does too unless you turn on [Match Lightroom](#match-lightroom-in-jpegs).

### Export a Sony α7 IV profile TIFF

Select one upright, full-size Sony α7 IV ARW with embedded lateral correction data. Use compressed at ISO 250 or lossless at ISO 100. Choose **File → Export Unedited TIFF → Adobe Color…** or **Adobe Monochrome…** and a new filename. Silvergrain reads Adobe Standard and the selected Adobe Color or Adobe Monochrome profile from the local Lightroom Classic installation.

The [7008 × 4672 ProPhoto RGB16 TIFF](docs/raw-profiles.md#render-a-sony-sdr-comparison) uses As Shot white balance at 0 EV and the original’s lateral chromatic aberration correction. Both choices skip edits, crops, distortion correction and lens shading. Monochrome approximates +8 Clarity on compressed ISO 250 and lossless ISO 100. Develop uses Apple RAW. JPEG export does too unless you turn on [Match Lightroom](#match-lightroom-in-jpegs).

For [Adobe Color with Sharpening and Noise Reduction](#export-adobe-color-with-import-detail), use a compressed ISO 250 ARW with the FE 50mm F2.5 G or a lossless ISO 100 ARW with the FE 24–105mm F4 G OSS. Silvergrain checks the lens and ISO in the catalogue, then verifies the original before export. It uses the ARW’s distortion data and the matching local Lightroom Classic RAW lens profile for shading. If the lens calibration is missing, the export stops. You can still choose Adobe Color or Adobe Monochrome.

### Name, size and post-process exports

Open **Export** (⇧⌘E) and choose a destination. Under **File Naming**, enter a prefix and a positive starting number. Turn off **Pad to four digits** for names such as `concert-1.jpg` instead of `concert-0001.jpg`. A selected JPEG and RAW pair shares one number. Leave the prefix blank to keep original stems.

Under **Image Sizing**, choose a long edge or select **Custom…** and enter a pixel count. Smaller photos keep their original dimensions.

For a file size requirement, enable **Limit to** in **File Settings**. The limit applies per JPEG before post-processing. For example, enter `250` for 250,000 bytes. Silvergrain tries your chosen quality first, then tests lower qualities down to 10% using the same rendered pixels. If it cannot fit the JPEG, it reports a failure and leaves the dimensions alone. Increase the limit or choose a shorter long edge. Paired RAW copies are unaffected.

**After Export** defaults to **Do Nothing**. If macOS detects JPEGmini Pro, choose **Open in JPEGmini Pro** once. Silvergrain remembers the choice when you export and sends only newly rendered JPEGs at the end of a completed batch. It excludes skipped files, RAW copies and failed outputs. Cancel before handoff to keep completed files in place without opening them.

**Check JPEGmini’s save settings first.** It may replace the exported JPEGs or create smaller copies. Silvergrain reports the handoff and cannot confirm compression or cancel work already sent. JPEGmini is optional and installed separately.

### Match Lightroom in JPEGs

Turn on **Match Lightroom** under **File Settings** in **Export** to render supported RAWs with Lightroom Classic’s default profile. For most cameras that is the Adobe Color profile installed on this Mac. For [supported iPhone 18 Pro DNGs](#export-an-unedited-proraw-tiff) it is the profile embedded in the file. The option needs Lightroom Classic on this Mac. It is off by default. Silvergrain remembers the choice when you export. **Develop still previews with Apple RAW, so these JPEGs will look different from what you see there.**

Each photo must be from one of the cameras below and meet the format, ISO and lens limits listed for its TIFF export above. Rotation, crop, straightening, long edge and file size limits still apply. Any other active edit keeps the photo on the standard export. So does a file Match Lightroom does not support yet, a RAW over 256 MiB, or a RAW and JPEG pair when Silvergrain develops the camera JPEG. The status bar counts these JPEGs as not matched.

Once Match Lightroom accepts a file, any error fails that photo and the rest of the batch continues. Missing or unreadable Lightroom profiles, a damaged RAW and a changed original all fail with the reason. If the photo itself is intact, turn the option off to export it with Apple RAW.

Lens corrections follow the switch in Develop:

| Camera | Lens corrections on | Lens corrections off |
|---|---|---|
| Leica Q3, Nikon ZR | Matched with the corrections in the file | Standard export |
| Sony α7 IV | Matched for the [two measured lenses](#export-a-sony-α7-iv-profile-tiff). Standard export for others | Standard export for the two measured lenses. Matched without distortion or shading correction for others |
| R6 Mark III | Matched on CR3 with [distortion, shading, sharpening and noise reduction](docs/raw-profiles.md#correct-r6-lens-distortion-and-shading-from-the-cr3). Standard export for converted DNGs | Matched without distortion, shading, sharpening or noise reduction |
| 5D Mark IV, GR III, iPhone 18 Pro | Matched. These files have no lens switch | No lens switch |

The Q3, ZR, 5D Mark IV, GR III and the two measured α7 IV lenses include [sharpening and noise reduction](#export-adobe-color-with-import-detail). A GR III file without a recorded ISO omits both.

### Change the canvas background

In Library Loupe (E) or Develop (D), right-click or Control-click the photo canvas. Under **Background Colour**, choose White, Light Grey, Medium Grey (default), Dark Grey, Darker Grey or Black. The same shade surrounds both images in Before/After (Y).

Silvergrain remembers your choice across projects and launches. Full view (F) and Lights Out (L) temporarily override it. The grid, photo edits and exports stay unchanged.

### Browse folders

Expand **Folders** in the sidebar and select a folder to show its photos in the grid and filmstrip. The tree uses paths already in the catalogue, so you can browse offline drives. Hover over a folder to see its full path.

**Include subfolders** is on by default. Turn it off to see only photos directly in the selected folder. The counts include virtual copies and follow this setting. Ratings, search and metadata filters narrow the view without changing those counts. After a verified move, the tree updates and follows the active photo if it leaves the selected folder.

### Track a shoot folder

Choose **File → Track Folder…** or use **+** beside **Folders** in the sidebar. Select a local folder to watch it and its subfolders. The project and its backups remember that choice. Importing from a card alone never adds it to the watch list.

- **Review new photos** opens the import grid in Add mode. Choose frames, set photographer credit and confirm the import. Unchecked photos remain available for later review.
- **Possible moves** opens Find Originals for files whose contents match missing or replaced originals. Review the paths and reconnect verified matches. **Check Again** searches the tracked folders for the same originals. Unchanged matches keep your checkmarks. New or changed matches start unchecked. If a tracked folder is unavailable, reconnect it and retry, or use **File → Find Originals…** to search one folder. Cancelling leaves the catalogue untouched.
- **Locate Folder…** appears below an offline watch and in the right-click menu of any tracked folder. Choose the new location and click **Search Folder**. Check the matches you want, then choose **Update Folder**. Silvergrain verifies those files again and saves their new paths and the watch together. If verification fails, neither changes. Files on disk stay in place.
- Click the refresh arrow to rescan or right-click a folder and choose **Stop Tracking**. This removes the watch and keeps imported photos and their edits.

Locate Folder searches subfolders, even if the files were renamed. Only the chosen watch changes. Separately tracked subfolders keep their own locations. Unchecked and unresolved photos keep their old links. If the folder has catalogued photos, select at least one verified match to continue. An empty watch can switch locations on its own.

Silvergrain checks again when you reopen the project. A new file must stay unchanged across two scans before review. Finish copying files before importing, since a paused transfer can also look stable. Hidden files, symbolic links and cloud-only placeholders are skipped.

### Locate a moved original

Silvergrain checks linked originals when you open a project, return to the app, reconnect a drive or change files in a watched folder. The **Unavailable** filter counts affected frames, including virtual copies. **Offline** means a file is missing or stored only in the cloud. **Changed** means its contents differ from the imported file. **Unreadable** means Silvergrain could not verify it. A cached preview may still be visible in all three cases. If there is no current preview and Silvergrain cannot read the original, it shows an older preview with compatible lens corrections, marked **Preview out of date**. This includes offline RAWs after a macOS update, since macOS can change how it reads RAW files. Develop also marks an edited RAW when it can only apply the edits to a saved preview. Reconnect the original to update the preview. Silvergrain deletes the older one only after it has saved the new one. A photo edited in a newer Silvergrain shows no preview and keeps its edits until you update the app. You can still rate, flag and organise it.

The first check reads each locally available original in the background. Later checks reuse file identity, size and timestamps to avoid rereading unchanged files. Choose **File → Check Originals** for a fresh content check or **Stop Checking Originals** to cancel the current pass. Checks leave files and catalogue links untouched.

Right-click a thumbnail and choose **Locate Original…** or use the File menu for the active frame. Pick the moved file and choose **Reconnect**. Silvergrain verifies the file in the background. The original and its virtual copies keep their edits and Develop history. Undo and Redo still apply to the same photos after a move, even if another file takes the old path. Switching projects clears that session’s Undo history.

For a moved folder, select the affected photos in Grid and choose **File → Find Originals…**. Browse to the new location and click **Search Folder** to include its subfolders. Silvergrain reads the selected originals and compares file contents, so names can change. Each original appears once, even when several virtual copies are selected.

Review the old and new paths. Uncheck any matches to leave alone and choose **Reconnect**. Silvergrain verifies the checked files again and updates their catalogue links together. If a check fails, the batch leaves all links unchanged. Ambiguous matches, files already linked to other records and unreadable originals stay unresolved. Use **Locate Original…** to choose a specific file when several matches exist. This search runs on request.

For a command-line search, close the project first. The first command lists byte-identical candidates with the same file extension. The second updates the project in place for the file you choose. Use the absolute old path stored in the project.

```sh
Scripts/zig.sh render -- --find-original Shoot.silvergrain /old/IMG_01.dng /new
Scripts/zig.sh render -- --relink Shoot.silvergrain /old/IMG_01.dng /new/Selects/IMG_01.dng
```

Silvergrain rechecks the SHA-256 digest before changing the original and its virtual copies together. It refuses an occupied destination or an original that is still available. The files on disk stay in place.

## Review a shoot

Use Library filters to combine rating, flag, photographer, camera, body serial, lens, focal length, aperture, ISO, shutter and corrected capture time. Click a numeric or time value, then Shift-click another to select an inclusive range. Missing metadata has a separate entry. Older catalogues use the rounded values originally saved where available.

Click + beside **Smart collections** to save the active search and filters. Applying a smart collection searches All Photos in that project, including new imports. **Shooting statistics** groups the visible photos by equipment or exposure settings. Keeper rate is the number of picks divided by all photos in the group, including rejects and unflagged frames.

### Match two camera clocks

Select the frames you want to adjust and include reference shots from the other camera. Right-click a selected frame, choose **Adjust capture time… → Shared events**, then choose which camera to adjust. Both cameras need distinct body serials and recorded times.

Pair at least two moments photographed by both cameras. Add a third event to check for drift. Review the suggested shift, number of supporting events, largest timing error and affected count. Save shifts only selected, timed frames on the chosen camera, relative to their displayed times. The reference camera and original EXIF stay untouched. A constant shift preserves intervals and can leave some drift. Use **Reset** on a selection to restore its recorded times.

## Lightroom presets

Develop scans `~/Library/Application Support/Adobe/CameraRaw/Settings` for XMP presets and `~/Library/Application Support/Adobe/Lightroom/Develop Presets` for legacy `.lrtemplate` files. Use + under Presets for files or catalogue-specific folders. The legacy reader accepts literal Develop tables and never runs Lua. Older process controls can remain unmapped. Refresh rescans all locations. Pick a preset, review its unmapped controls and apply it to the selection. ⌘Z undoes the change.

The importer maps supported Basic controls, parametric and RGB point curves, HSL, grading, calibration, sharpening, manual noise reduction, lens and transform adjustments, vignette and grain. Silvergrain approximates these controls using Core Image. If Colour Grading and Split Toning disagree on a slider, Silvergrain uses the valid Colour Grading value and reports the conflicting legacy field. An imported As Shot white balance uses each frame’s camera neutral, even when the recipe includes temperature and tint readouts. Custom temperature still uses a 6500 K reference. Adobe profiles, local masks and exact Lightroom crop geometry are unsupported. See [preset compatibility](https://github.com/paulbalaji/silvergrain/issues/25) and the [Develop roadmap](https://github.com/paulbalaji/silvergrain/issues/28).

Presets can set individual B&W Mix bands with `GrayMixer` fields such as `GrayMixerBlue`. Zero resets a band. Omitted bands keep their values. `ConvertToGrayscale=True` selects Silvergrain’s Monochrome. Silvergrain also reads this hint from a profile’s parameters in either expanded or compact XMP. An explicit global treatment takes priority. Preset import reports `AutoGrayscaleMix=True` as unsupported. Adobe Monochrome is available separately for [profile TIFF exports](docs/lightroom-coverage.md#develop-and-batch-edit).

On a supported RAW, XMP presets can independently switch off decoder sharpening (`Sharpness=0`), luminance noise reduction (`LuminanceSmoothing=0`) and colour noise reduction (`ColorNoiseReduction=0`) in Develop, Navigator, the histogram and export. Omitting a setting preserves its previous value. Moving or double-clicking the corresponding Detail slider restores the decoder default for that control. With the original available, Develop, Before, Navigator and the histogram use the same RAW decoder as exposure crosses zero. Grid, filmstrip and offline previews use the cached JPEG. Reconnecting the original refreshes the RAW preview. Cropped previews [scale grain to match the export](docs/reference-rendering.md#check-grain-in-cropped-previews) using the original and decoded dimensions. [3:2 RAW previews](docs/reference-rendering.md#check-the-preview-border) extend the last complete row over fractional decoder padding to avoid a dark border. If a zero-only preset changes just the RAW in a selected RAW and JPEG pair, export renders the edited RAW.

## Data and processing

- Originals remain ordinary files. The app stores paths, metadata, tags, credits, ratings, collection membership and edit settings as JSON records in SQLite. Each photo also records its process version. When an update changes how Silvergrain renders photos, all of them move to the new version and their earlier edit values stay in the catalogue. Back up `~/Library/Application Support/Silvergrain/Catalogue.sqlite` with the app closed. The adjacent `Previews` folder is disposable when originals are available. It currently has no automatic size limit.
- Set `SILVERGRAIN_HOME` to use a separate catalogue directory. Paths are absolute. Moving a source can leave a cached image visible while export fails. Export checks the source hash before rendering.
- Zig owns the executable entry point, workspace decisions, layout, SQLite transactions, image kernels and render planning. SwiftUI and AppKit host the workspace. Metal draws Develop sliders and accelerates Core Image when available. Browsing uses cached JPEG previews up to 2048 px. A small in-memory cache keeps recent frames available and the previous edit stays visible while the next one renders. Export renders the original again, so RAW highlights and colour can differ from the preview.
- Vision supplies local subject labels when available. Sharpness is estimated from edge contrast on a reduced image. Compare similar compositions. Texture and noise can score highly. The app never rejects a photo automatically.
- RAW decoding depends on the installed macOS version. See the [camera checks](#required-raw-cameras) for model and compression limits. No video workflow is included.

## Required RAW cameras

These seven models are required for [RAW support](https://github.com/paulbalaji/silvergrain/issues/3). Work on additional bodies is paused. Existing file types remain available.

On macOS 27.3, at least one original from each model passed full-size JPEG export at both 0 and +1 EV. Results apply only to the samples tested. No model has cleared the full Lightroom comparison yet.

On 18 public scenes from six bodies, the [offline camera pipelines](docs/raw-profiles.md#protect-shadows-on-lossless-zr-imports) passed 51 of 52 comparisons with Lightroom Classic. That covers 18/18 controlled neutral, 18/18 controlled Adobe Color and 15/16 untouched imports. Separate [calibrated Adobe Monochrome replays](docs/reference-rendering.md#controlled-monochrome-measurements) passed 18/18. Highlight clipping and Clarity still differ.

The app uses macOS RAW decoding. On [six public frames](docs/reference-rendering.md#test-both-sdr-looks-from-app-neutral), the app passed 0/11 eligible import and neutral comparisons. Offline profile replays from that neutral output passed 0/12. The app’s own Monochrome treatment passed [0/18](docs/reference-rendering.md#can-a-brightness-curve-fix-monochrome) on an expanded set. These tests lack an iPhone 18 Pro reference.

| Camera | Required original | Sample results |
|---|---|---|
| Leica Q3 | DNG | Passed. [Profile TIFF export](#export-a-leica-q3-profile-tiff) supports Adobe Color and Adobe Monochrome at ISO 100–500. The [offline sensor path](docs/raw-profiles.md#test-relative-interpolation-on-the-q3) passed 7/7 neutral and 7/7 Adobe Color. [Untouched Adobe Color imports](docs/raw-profiles.md#compare-native-q3-import-detail) passed 12/14 development frames and 3/3 new exposures in RenderPairs. |
| Canon EOS R6 Mark III | CR3 | Passed. Desktop [profile TIFFs](#export-an-r6-mark-iii-profile-tiff) accept supported upright ISO 100 CR3s and lossless DNG conversions. All [15 original and converted pairs](docs/raw-profiles.md#compare-an-original-r6-mark-iii-cr3) matched at every sensor site. Offline, [eight RF45mm and RF50mm frames](docs/raw-profiles.md#check-r6-bayer-detail-on-controlled-renders) and [four RF20mm frames](docs/raw-profiles.md#check-r6-detail-on-the-rf20mm-lens) at ISO 100 passed neutral and Adobe Color with optional Bayer detail, and Adobe Monochrome without it. At [+1 EV](docs/raw-profiles.md#limit-r6-monochrome-clipping-at-1-ev), eleven of twelve frames passed both Adobe profiles. One failed alignment. [RenderPairs lens correction](docs/raw-profiles.md#correct-r6-lens-distortion-and-shading-from-the-cr3) passed neutral and Adobe Color on six original CR3s across all three lenses with automatic lateral CA off. A separate [offline MLX test](docs/raw-profiles.md#calibrate-r6-detail-after-lens-correction) combined those two renders to improve Adobe Color detail at 0 EV on eleven development scenes. None of the twelve files repeated exactly on untouched import. |
| Nikon ZR | NEF | Six upright lossless NEFs passed [lens alignment](docs/reference-rendering.md#nikon-zr-lens-alignment) with one zoom lens. The Apple RAW path missed the colour targets. The [profile TIFF export](#export-a-nikon-zr-profile-tiff) uses the same controlled 0 EV renderer as RenderPairs. The [combined offline decoder](docs/raw-profiles.md#compare-relative-reconstruction-on-lossless-nikon-zr-files) passed 6/6 neutral and 6/6 Adobe Color comparisons. At [+1 EV](docs/raw-profiles.md#compare-nikon-zr-at-1-ev), all six passed Adobe Color and Adobe Monochrome. Five matched across Lightroom runs. With [experimental `--zr-detail`](docs/raw-profiles.md#protect-shadows-on-lossless-zr-imports), it passed 6/6 untouched imports. High Efficiency★ failed in the app. The [LibRaw diagnostic](docs/raw-profiles.md#nikon-zr-decode-check) is separate. |
| Canon EOS 5D Mark IV | CR2 | Standard RAW, Dual Pixel RAW, mRAW and sRAW passed. A multiple-exposure CR2 failed. [Profile TIFF export](#export-a-5d-mark-iv-profile-tiff) supports upright standard and Dual Pixel RAW at ISO 100. The [offline Dual Pixel primary image](docs/raw-profiles.md#check-the-5d-mark-iv-dual-pixel-primary-image) passed all four comparisons using the standard RAW exposure estimate from the same shoot. The [Zig CR2 probe](docs/raw-profiles.md#decode-a-5d-mark-iv-cr2-in-zig) passed all eight comparisons on two full-size controls from one shoot. On [six more files](docs/raw-profiles.md#compare-the-5d-mark-iv-recipes-on-six-new-files), the native `RenderPairs` comparison passed 2/6 neutral, [3/6 Adobe Color](docs/raw-profiles.md#recover-5d-mark-iv-adobe-color-highlights-at-iso-100), [6/6 Adobe Monochrome](docs/raw-profiles.md#preserve-5d-mark-iv-monochrome-endpoints-at-high-iso) and 1/6 untouched import comparisons. [Seven additional ISO 100 files](docs/raw-profiles.md#check-seven-more-5d-mark-iv-files-at-iso-100) passed both controlled Adobe profiles. |
| Sony α7 IV (ILCE-7M4) | ARW | Passed. [Profile TIFF export](#export-a-sony-α7-iv-profile-tiff) supports upright compressed ISO 250 and lossless ISO 100 originals. The [offline Zig ARW2 probe](docs/raw-profiles.md#decode-the-compressed-sony-mosaic-in-zig) passed neutral, Adobe Color, Adobe Monochrome and [untouched import](docs/raw-profiles.md#combine-scene-colour-and-dng-sharpening) on one upright compressed frame. On [six lossless frames](docs/raw-profiles.md#decode-lossless-sony-tiles-and-check-both-adobe-profiles), the directional probe passed neutral, both Adobe profiles and [untouched zoom import](docs/raw-profiles.md#correct-sony-zoom-geometry-on-import) at ISO 100 (5/5 each) and missed at ISO 12,800 (0/1 each). [Experimental Monochrome](docs/raw-profiles.md#test-lossless-sony-monochrome-at-iso-12800) passed the single ISO 12,800 frame. [Filtered neutral and Adobe Color](docs/raw-profiles.md#compare-sony-neutral-and-adobe-color-at-iso-12800) improved on that frame but still missed both colour targets. |
| Ricoh GR III | DNG | Passed. Native RenderPairs passed [34/34 untouched imports](docs/raw-profiles.md#check-clockwise-gr-iii-portraits). Neutral, Adobe Color and Adobe Monochrome each passed 34/34 at both 0 and +1 EV. Both [desktop TIFF profiles](#export-a-gr-iii-profile-tiff) matched the corresponding 0 EV RenderPairs pixels on all 34 files. Only two scenes were at ISO 500. |
| iPhone 18 Pro | DNG | Mosaic and linear RGB DNG passed. The default Apple RAW path missed the [Lightroom targets](docs/reference-rendering.md#compare-iphone-18-pro-linear-dngs) on three linear DNGs, one per rear camera. The [offline linear DNG comparison](docs/raw-profiles.md#render-an-iphone-18-pro-sdr-comparison) passed neutral, Adobe Color, Adobe Monochrome and [neutral at +1 EV](docs/raw-profiles.md#check-iphone-neutral-at-1-ev) on all three. [Unedited ProRAW TIFF export](#export-an-unedited-proraw-tiff) passed the untouched import targets on the same three files. [Profile TIFF export](#export-an-iphone-profile-tiff) supports Adobe Color and Adobe Monochrome on these three rear cameras. |

The [offline DNG rescue tool](docs/raw-profiles.md#recover-an-unsupported-mosaic) can make editable copies of two tested variants that macOS failed to open directly. Keep the originals. The [camera test procedure](docs/reference-rendering.md#verify-the-required-raw-cameras) tracks decoding and delivery separately from colour, lens correction and detail.

## Check

```sh
Scripts/zig.sh test
.build/Silvergrain.app/Contents/MacOS/Silvergrain --check-workspace
```

The test suite creates temporary fixtures, checks the catalogue, image processing, copy and export paths, and exits nonzero on failure. Pass local image paths after `Scripts/zig.sh test --` for additional decode and classification smoke tests. Keep camera files and personal catalogues out of git.

## Try a Classic catalogue locally

The experimental importer builds a new Silvergrain project from a temporary copy of a Lightroom Classic catalogue. Start with a backed-up project and an originals folder where every source filename is unique. Close Classic for a stable snapshot. The tool reads the current settings table, skips smart collections and stops on missing or ambiguous files. It never runs catalogue code.

```sh
python3 Scripts/mirror.py Shoot.lrcat RAW Projects/Shoot.silvergrain --inspect
python3 Scripts/mirror.py Shoot.lrcat RAW Projects/Shoot.silvergrain
```

Open the new project in Silvergrain and check the companion `Shoot.report.json` for failures and unsupported fields. Existing projects are never replaced. Keep both files private. They can include local paths, album names, metadata and edit values. The project references your originals and uses the normal local preview cache.

Ordinary collections, ratings, flags, independent virtual versions and supported global edits transfer. A folded corner marks a virtual copy. Imported crop and straightening can be reset or replaced with R. Crop replay supports [EXIF orientations 1, 3, 6 and 8](docs/reference-rendering.md#check-imported-crop-geometry). For unstraightened crops it rounds the crop origin and size in sensor pixels before rotating the image. Existing projects keep their saved framing. The converter recognises a Monochrome hint in a profile or its parameters. An explicit global treatment takes priority. The converter reads numeric B&W Mix values saved in the current Develop settings. It approximates clipped curve endpoints and monochrome treatment. It skips automatic mixing, proprietary profiles, local masks and edit history. Catalogue schema compatibility is limited. Keep the original catalogue.

## Compare with Lightroom locally

[RAW profiles and lens corrections](docs/raw-profiles.md) documents the optional camera-space DCP renderer, generated Bayer test chart and measured tone differences. The [offline Q3 workflow](docs/raw-profiles.md#render-without-a-lightroom-capture) can produce a tagged sRGB TIFF from an original DNG and a matching local profile without Lightroom exports. The [baseline experiment](docs/raw-profiles.md#compare-baseline-exposure) compares clean Lightroom exports with Adobe’s DNG SDK and tests missing profile curves, exposure placement and camera-space chroma smoothing offline. The [green detail experiment](docs/raw-profiles.md#check-green-edge-contrast) measures how filtering the green channel affects edges and colour after demosaicing. An optional [DHT and AAHD comparison](docs/raw-profiles.md#compare-two-demosaicing-methods) tests missing green detail against the same Lightroom exports. The [lens shading tests](docs/raw-profiles.md#check-lens-shading) use a local Sony lens profile or Nikon ZR metadata. These experiments run outside the app. RAW exposure now runs inside the decoder in Develop, Navigator, the histogram and JPEG export. Saved exposure values stay unchanged, but photographs with nonzero RAW exposure may render differently. Grid, filmstrip and offline previews approximate exposure from the neutral cached JPEG. Rendered inputs such as JPEG retain their existing exposure adjustment.

When an imported preset disables lens correction, Silvergrain keeps correction on where supported for mandatory DNG warps and Nikon ZR NEFs that explicitly require distortion correction. You can still override this manually. The saved switch stays unchanged. On [tested 60 MP Leica Q3 DNG and lossless Nikon ZR NEF layouts](docs/reference-rendering.md#embedded-lens-correction-in-the-app), the app now reads the file’s distortion and colour-channel corrections and applies them once to the uncorrected Apple decode. Other layouts keep the system correction. An older preview stays available offline and refreshes from the original on reconnection. Manual lens distortion and falloff use the original image centre before an imported crop.

Use the [Lightroom reference harness](docs/reference-rendering.md) to compare untouched imports and controlled reset renders separately. It checks native 16-bit ProPhoto RGB TIFFs, exact repeatability and alignment before scoring. The [app scoreboard](docs/reference-rendering.md#score-what-the-app-exports) counts passes per camera for what the app exports. The [surround experiment](docs/raw-profiles.md#measure-the-effect-of-distant-raw-samples) tests how the scene outside a fixed region changes its shadows. Add `--rerun` with a second batch to check whether the effect repeats on the same pixels. This developer tool requires a local copy of Lightroom Classic. The optional [GR III](#export-a-gr-iii-profile-tiff) and [Nikon ZR](#export-a-nikon-zr-profile-tiff) TIFF exports read Lightroom Classic’s installed profiles. The [Sony lens experiment](docs/raw-profiles.md#compare-the-additional-cameras) separates lateral colour correction from optional radial correction. The [import detail experiment](docs/raw-profiles.md#compare-untouched-import-detail) tests colour noise reduction and sharpening against untouched Lightroom exports. The [offline profile experiment](docs/raw-profiles.md#isolate-an-enhanced-look) compares a local Adobe Color XMP against matched Leica and Canon exports. Separate [neutral RAW tests](docs/raw-profiles.md#test-sensor-levels-and-highlight-compression) check Canon sensor levels, colour detail and highlight recovery. The [highlight and shadow charts](docs/raw-profiles.md#check-green-recovery-and-dark-surrounds) test these changes independently of real photographs. [Matched Bayer and LinearRaw charts](docs/raw-profiles.md#measure-warp-phase) isolate how the offline renderer resamples fine detail. The [offline shadow and edge tests](docs/raw-profiles.md#check-clipped-edges-and-automatic-black) passed both R6 Mark III neutral frames and one Adobe Color frame. The four Q3 frames missed the targets in that earlier test. The app still reports unsupported profiles. See the [reference projects and checks for each loop](docs/reference-rendering.md#references-for-every-rendering-loop) and the [DNG geometry experiment](docs/reference-rendering.md#test-dng-geometry).

To check a renderer change, [compare the exposure step](docs/reference-rendering.md#compare-the-change-from-0-to-1-ev) from 0 to +1 EV against Lightroom Classic. The test measures lightness for Adobe Color or Adobe Monochrome and flags missed or reversed changes. If both versions use the same neutral renders, add `--neutral` with those two TIFFs to check what the profile changes at each exposure and how that effect varies between exposures.

Use [the profile comparison](docs/reference-rendering.md#measure-the-change-from-neutral) to check how much Adobe Color or Adobe Monochrome changes each renderer’s neutral output. A close match on the finished frame can hide a missing profile effect. The [Clarity comparison](docs/reference-rendering.md#measure-clarity-separately-from-the-profile) checks how the profile’s +8 Clarity affects Monochrome errors at 0 and +1 EV. The offline [hue chart](docs/reference-rendering.md#measure-monochrome-by-hue-before-tone) tests greyscale conversion before both tone curves. On three iPhone scenes it reduced reversed edges, but normal Monochrome mean error increased on Main and Ultra Wide. An optional [detail comparison](docs/reference-rendering.md#compare-hue-and-detail-against-normal-monochrome) combines the hue result with the original replay’s broader brightness changes. With a local hue chart and tone ramp, you can [render a Monochrome TIFF](docs/reference-rendering.md#render-a-monochrome-tiff-from-one-raw-file) at 0 or +1 EV from a Q3, GR III or iPhone 18 Pro DNG, a [supported EOS R6 Mark III CR3 or converted DNG at ISO 100](docs/reference-rendering.md#compare-monochrome-on-r6-mark-iii-files), an [upright full-size EOS 5D Mark IV CR2 at ISO 100](docs/reference-rendering.md#compare-monochrome-on-eos-5d-mark-iv-files), a Sony α7 IV ARW (lossless ISO 100 or compressed ISO 250) or an [upright lossless Nikon ZR NEF at ISO 100](docs/reference-rendering.md#compare-fine-detail-on-the-nikon-zr).

For an unedited 60 MP Leica Q3 original, [RenderPairs can export a TIFF or JPEG directly](docs/raw-profiles.md#export-a-q3-original-with-renderpairs) using a matching local DCP. The offline Q3 renderer repairs zero-valued defects marked by the DNG before demosaicing. The [SDR comparison command](docs/raw-profiles.md#render-a-q3-sdr-comparison) writes a full-size ProPhoto RGB16 TIFF. Supply a local Adobe Color or Adobe Monochrome XMP to test that profile. Append [`--perturbed`](docs/raw-profiles.md#compare-the-q3-at-1-ev) to compare +1 EV. Seven low-ISO frames passed both profiles in two runs. Lightroom repeated five exactly across runs. At +1 EV, Monochrome approximates the profile’s local contrast by lifting the brighter side of midtone edges. The separate [untouched import command](docs/raw-profiles.md#compare-a-q3-untouched-import) uses Adobe Color, ISO-dependent colour noise reduction and lightness sharpening. These commands use the native Zig renderer and leave the catalogue and desktop decoder unchanged. With Adobe Standard v2 at ISO 100 to 500, `--q3-import` includes [local detail correction](docs/raw-profiles.md#compare-native-q3-import-detail). Use `--q3-import-pair` for the original replay inputs. Add `--with-detail` to save the corrected import in the same pass for the [offline residual experiment](docs/raw-profiles.md#replay-q3-detail-residuals). Once trained, `q3_residual raw` can replay the DNG directly. Its optional `--symmetric` mode averages eight views and reduces colour corrections where they disagree. At [ISO 3200 to 12500](docs/raw-profiles.md#compare-high-iso-q3-import-detail), detail still requires `--q3-import-detail`. The optional [low-ISO](docs/raw-profiles.md#calibrate-an-offline-q3-import-replay) and [high-ISO](docs/raw-profiles.md#calibrate-high-iso-q3-imports-offline) Q3 replays take a DNG directly. They require MLX and separate locally fitted weights.

[Compare a 2048 px GR III preview](docs/raw-profiles.md#compare-a-reduced-gr-iii-preview) at 0 EV with repeated Lightroom exports. The offline preview passed 34/34 controlled Adobe Monochrome comparisons and 22/34 untouched Adobe Color imports. Adding a full-size render with `--refine` brought Adobe Color to 34/34 on the same files. Develop still uses Apple RAW.

For a 24 MP Ricoh GR III DNG with orientation 1, 6 or 8, [compare the same SDR treatments](docs/raw-profiles.md#render-a-gr-iii-sdr-comparison) with `--gr3-sdr` and `--gr3-import`. For +1 EV, append `--perturbed` to `--gr3-sdr` after any profile XMP. At ISO 320 to 500, Adobe Monochrome approximates +8 Clarity at both exposures. To reproduce the calibrated replay input, add `--replay-source` after the Monochrome XMP and before `--perturbed` if present. The GR III import sharpens all three colour channels and recovers fine detail on the measured layouts at ISO 100 to 500. On the two measured ISO 500 layouts, the default import also [refines fine texture](docs/raw-profiles.md#refine-gr-iii-imports-at-iso-500). Append `--replay-source` after the Adobe Color XMP on `--gr3-import` to reproduce the earlier input for calibrated replay. Use [`--gr3-import-detail`](docs/raw-profiles.md#compare-native-gr-iii-detail-at-iso-500) to compare an alternative colour correction. Both modes run without local weights. A separate [offline replay](docs/raw-profiles.md#replay-gr-iii-imports-at-iso-400-and-500) with local Q3 weights passed all three GR III import tests at ISO 400 and 500.

For an upright ISO 100 Canon EOS R6 Mark III CR3, [calibrate Adobe Color detail offline](docs/raw-profiles.md#calibrate-r6-adobe-color-detail-from-the-original-mosaic) using the original sensor samples and a matching controlled TIFF. Replay uses local weights and needs no Lightroom export. The File menu export stays unchanged.

For a full-size Canon EOS 5D Mark IV CR2, [render the standard or Dual Pixel primary image](docs/raw-profiles.md#render-a-5d-mark-iv-sdr-comparison) with `--5d4-sdr` or `--5d4-import`. The native comparison starts with directional reconstruction and an estimated +0.35 EV baseline. On [untouched Adobe Color imports](docs/raw-profiles.md#check-textured-5d-mark-iv-imports-at-iso-100), all nine repeatable upright ISO 100 frames passed. Three used a second reconstruction for textured shadows and two used highlight recovery. All five came from one shoot. At 0 and +1 EV, upright ISO 100 frames with [fine shadow texture](docs/raw-profiles.md#check-textured-5d-mark-iv-shadows-at-1-ev) use a second interpolation pass. At both exposures [Adobe Monochrome](docs/raw-profiles.md#check-5d-mark-iv-monochrome-contrast) adjusts blue tones and approximates +8 Clarity on upright ISO 100 files. On frames without shadow or highlight recovery, it also [lifts broad areas of saturated colour](docs/raw-profiles.md#check-saturated-colours-in-5d-mark-iv-monochrome). For the calibrated neutral and Monochrome replay, add `--replay-source` before any `--perturbed` flag. Append `--perturbed` to `--5d4-sdr` for a [+1 EV comparison with neutral or either Adobe profile](docs/raw-profiles.md#compare-5d-mark-iv-profiles-at-1-ev). For ISO 2500 to 8000, [compare Adobe Color detail](docs/raw-profiles.md#render-high-iso-5d-mark-iv-color-from-the-original) at 0 or +1 EV with `--5d4-color-detail`. A local [Adobe Color calibration](docs/raw-profiles.md#calibrate-an-offline-5d-mark-iv-adobe-color-replay) with `--refine` passed all eight fitted comparisons at ISO 4000 to 8000. The optional `--midtones` fit also passed those eight. With one photo excluded from training, `--midtones` passed at 0 EV and missed at +1 EV. It runs two local models and some colour transitions worsened. A separate [ISO 100 Adobe Color experiment](docs/raw-profiles.md#check-the-iso-100-bayer-phase-correction) passed seven controlled comparisons from two shoots. At [+1 EV](docs/raw-profiles.md#compare-iso-100-5d-mark-iv-color-and-neutral-at-1-ev), the same offline tool passed all six repeatable ISO 100 comparisons with Adobe Color and all six with neutral. The [optional Monochrome replay](docs/reference-rendering.md#share-the-5d-mark-iv-neutral-correction-at-1-ev) shared part of that neutral correction and reduced mean ΔE00 on all eight repeatable +1 EV files.

For an upright lossless Nikon ZR NEF, [compare neutral, Adobe Color and Adobe Monochrome](docs/raw-profiles.md#render-a-nikon-zr-sdr-comparison) with `--zr-sdr`. Append `--perturbed` for [+1 EV](docs/raw-profiles.md#compare-nikon-zr-at-1-ev). The native comparison uses the embedded lens correction and paired reconstruction. For an [untouched import comparison](docs/raw-profiles.md#compare-an-untouched-zr-import-from-the-original), `--zr-import` requires Adobe Color. At ISO 100 it protects shadows and refines fine detail after sharpening.

For an upright Sony α7 IV ARW, [compare neutral, Adobe Color and Adobe Monochrome](docs/raw-profiles.md#render-a-sony-sdr-comparison) directly from the original with `--a7iv-sdr`. Append [`--perturbed`](docs/raw-profiles.md#compare-sony-at-1-ev) for controlled +1 EV renders, including the two filtered modes. Five frames passed both profiles, one failed registration and one at ISO 12800 missed both. For an [untouched import comparison](docs/raw-profiles.md#compare-a-sony-import-directly-from-the-original), `--a7iv-import` also needs a matching local lens profile and Adobe Color. Its [final detail pass](docs/raw-profiles.md#refine-sony-import-detail) improved full-size colour and texture on one compressed ISO 250 frame and five lossless ISO 100 frames. For lossless ISO 12800, use [`--a7iv-sdr-noise`](docs/raw-profiles.md#compare-sony-neutral-and-adobe-color-at-iso-12800) for controlled neutral or Adobe Color, [`--a7iv-mono-noise`](docs/raw-profiles.md#recover-sony-monochrome-detail-at-iso-12800) for Adobe Monochrome (passed at 0 EV, missed Y SSIM at +1 EV) or [`--a7iv-import-noise`](docs/raw-profiles.md#compare-a-noisy-sony-import) for an Adobe Color import with the measured zoom. All three experiments are optional.

For a measured 48 MP iPhone 18 Pro rear-camera DNG, use `--color` to [capture Adobe Color](docs/reference-rendering.md#check-adobe-color-and-adobe-monochrome-together) separately from the Apple ProRaw import. [`--iphone-import`](docs/raw-profiles.md#compare-an-untouched-iphone-18-pro-import) uses only the embedded profile for the untouched comparison. Use [`--iphone-sdr`](docs/raw-profiles.md#render-an-iphone-18-pro-sdr-comparison) with the matching local Adobe Standard DCP for a native offline comparison. Append `--perturbed` to [compare neutral or either profile at +1 EV](docs/raw-profiles.md#compare-both-iphone-profiles-at-1-ev). At both exposures the neutral and Adobe Color comparisons use a gain-dependent highlight curve. The Adobe Color comparison also adjusts hue and saturation near black, with a weaker correction at +1 EV. The [paired Monochrome replay](docs/reference-rendering.md#check-the-native-iphone-monochrome-baseline) automatically requests its own fixed-curve neutral. The Python `--iphone-dng` route also needs `imagecodecs`.

For a [lossless tone comparison](docs/lightroom-rendering.md#lossless-tone-controls), use `--tone-sweep` with three generated DNGs and full-size 16-bit sRGB TIFF references. For [real-camera exposure controls](docs/lightroom-rendering.md#real-camera-exposure), use `Scripts/exposure_sweep.py`. These tone sweeps are diagnostic. The File menu also exports [ProRAW](#export-an-unedited-proraw-tiff), [iPhone profile](#export-an-iphone-profile-tiff), [5D Mark IV](#export-a-5d-mark-iv-profile-tiff), [Leica Q3](#export-a-leica-q3-profile-tiff), [GR III](#export-a-gr-iii-profile-tiff) and [Nikon ZR](#export-a-nikon-zr-profile-tiff) TIFFs from supported originals. Check local alignment with `Scripts/registration.py` before scoring colour. The [offline profile renderer](docs/raw-profiles.md#render-camera-profile-stages) writes individual camera-colour stages for testing and does not affect app exports. For a [direct SDR Monochrome comparison](docs/raw-profiles.md#render-monochrome-from-camera-samples), pass a local Adobe Monochrome XMP to `--monochrome-profile`. The experiment keeps B&W Mix at zero and omits Clarity +8.

See the [rendering research and proposed tests](docs/lightroom-rendering.md) for the experimental design. For a controlled run, use a single preset on reset RAWs and export uncropped full-size sRGB JPEGs with matching filename stems and an sRGB profile. Turn off output sharpening and watermarks. Keep the preset separate so JPEGs can omit Camera Raw metadata. Use unique stems across the RAW directory. The script cannot detect per-photo overrides in stripped JPEGs.

```sh
python3 -m venv .build/metrics-env
.build/metrics-env/bin/python -m pip install 'numpy>=2,<3' 'Pillow>=11.1,<13' 'tifffile>=2024.1'
.build/metrics-env/bin/python Scripts/compare.py RAW Lightroom --preset Preset.xmp
.build/metrics-env/bin/python Scripts/compare.py RAW Lightroom --sidecars Settings
.build/metrics-env/bin/python Scripts/compare.py RAW StagedJPEGs --sidecars StagedXMP --stages
```

For individual edits, mirror the JPEG folder tree in a separate XMP folder. Pair `Frame.jpg` with `Frame.xmp` and a unique RAW stem or an explicit `RawFileName`. For [six matched stages](docs/lightroom-rendering.md#matched-stage-exports), supply both trees with `--stages`. The report distinguishes requested and applied profile fields from the built-in Silvergrain profile. Adobe camera and creative profiles remain unsupported.

Omit both `--preset` and `--sidecars` for existing Lightroom JPEGs containing the original RAW filename and Develop XMP. The script applies mapped settings to each RAW through the app’s export path at JPEG quality 92. A temporary catalogue, extracted packets and renders are deleted on normal exit. Keep the report local. It includes camera models and unmapped field names.

For the same embedded references, add `--neutral` to measure the default RAW rendering or `--project Projects/Shoot.silvergrain` to render saved edits directly. The project run uses the reference metadata for pairing. It checks the stored RAW digest at delivery, disambiguates colour and monochrome versions when possible, and skips ambiguous versions. One version per original enters the colour score. The report counts cropped dimensions separately, including one-pixel discrepancies. This tests output size only.

Full-size RGB agreement and mean absolute error use decoded pixels. At a 512 px long edge the script also measures D65 CIEDE2000 and block luminance SSIM. Each frame has equal weight. Check exclusions and alignment before interpreting results. Matching dimensions alone cannot rule out different lens corrections, and JPEG encoding can affect every score.

By default the last quarter of distinct uncropped sources per camera by capture time (path order for ties) is reported separately. To reserve an independent session and lighting condition, pass `--validation holdout.txt` with one unique RAW filename including extension per line. Keep this file private. When model metadata is absent, the report groups by RAW extension. No global colour correction is fitted or applied. Run synthetic checks with `.build/metrics-env/bin/python -m unittest discover -s Scripts`.

## Website

[Silvergrain.cc](https://silvergrain.cc/) serves only the static files in `website/`. Preview with `python3 -m http.server 8080 --directory website --bind 127.0.0.1`. The Cloudflare Worker configuration lives in `wrangler.jsonc`. Check the upload with `npx --yes wrangler@4.177.0 deploy --dry-run`. An authorised maintainer can publish the same directory by omitting `--dry-run`.

[Project tracker](https://github.com/paulbalaji/silvergrain/issues) · [Shoot workflow](https://github.com/paulbalaji/silvergrain/issues/9) · [MIT licence](LICENSE)
