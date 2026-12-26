# Zig-first Silvergrain

Zig is the default for new application logic. Keep platform services behind a narrow interface where they provide a concrete benefit. Share a pbio package once a second project actually needs the same code and has tests for the same behaviour.

## Current boundary

- [build.zig](../build.zig) builds the engine and the [executable entry point](../Zig/main.zig) for Apple Silicon, targeting macOS 14 with M1 instructions and runtime safety checks. SwiftPM builds a static host and the developer tools. The app, tools and checks use the same Zig object.
- [Portable Zig](../Zig/portable.zig) handles workspace transitions, layout, selection, shortcuts, slider gestures, capture times, histogram bins, focus, colour tables, curves and render planning. It builds without Apple frameworks. [SQLite](../Zig/catalogue.zig) owns the schema, queries, transactions and writer checks. Swift still encodes the existing JSON records. Zig also copies each photo’s `rendering` value into its own column.
- [Develop sliders](../Sources/Silvergrain/DevelopSlider.swift) use Zig geometry and a [Metal shader](../Zig/slider.metal). Objective-C returns the rendered pixels asynchronously. SwiftUI shows the same geometry while waiting and on machines without Metal. This path still copies a small texture for each changed control.
- SwiftUI and AppKit own the event loop, views, text, accessibility and native dialogs. Swift still owns projects, photo records, history, jobs and parts of the processing pipeline. Apple frameworks provide RAW decoding, colour management, Vision, Core Image and GPU execution. See the [remaining migration](https://github.com/paulbalaji/silvergrain/issues/64). Keep imaging research and experiments separate in Neuro.

## Rendering versions

[Rendering.swift](../Sources/Grain/Rendering.swift) numbers each renderer. Version 1 is Apple RAW with Core Image. Photos without a saved version use version 1. Imports save the current version, and import, Develop and export all follow the version of the photo.

- **Add a renderer.** Give it the next number, add that number to `Rendering.drawable` and choose the path from `photo.renderingVersion`. Change `Rendering.current` to make it the default for imports. Never reuse a number.
- **Update a photo.** `Library.updateRendering` saves the finished preview, keeps the old edits and changes the version in one Undo step. It stops if the original is needed and offline. `Photo.restoreEarlierRendering` brings the old edits back after a relaunch. Neither has a menu command yet.
- **Delete a renderer.** Take its number out of `drawable`. Its photos then show the preview saved at the update. Photos that were never updated show their last preview without edits, and say so. They cannot be exported until they are updated. To keep edited previews of those photos, run `Imaging.keepPreview` on them in a release that still has the old renderer.
- **Name a preview.** `PreviewKey` is the only source of names for saved previews and frames in memory. It combines the original’s hash, version, decoder, profile and lens correction. The decoder is the macOS build for RAW files. The profile is a hash of the file contents. Files from before this scheme have no macOS build, so they count as out of date.

An older build ignores the version and drops it from the JSON when it saves a photo. It does not touch the `rendering` column, so the version and old edits return when a newer build opens the catalogue. The older build draws updated photos with its own renderer. A virtual copy made there starts at version 1.

## Verify

Install [Zig 0.17.1](https://ziglang.org/download/) as described in the [build instructions](../README.md#run). With a system install, `zig build` and `Scripts/package.sh` produce the same app. The wrapper uses `ZIG`, the local Python environment or the system binary, in that order.

```sh
Scripts/zig.sh test
Scripts/package.sh
codesign --verify --strict .build/Silvergrain.app
.build/Silvergrain.app/Contents/MacOS/Silvergrain --check-workspace
Scripts/zig.sh bench
```

The packaged check opens a temporary catalogue and checks the macOS command bridge. It also samples the Metal output if a device is available. Check the actual Develop window after changing the compositor. A successful shader readback alone cannot verify that controls are visible.

On Linux or macOS, run `zig test Zig/portable.zig -Osafe` to exercise the portable modules alone. The desktop app requires macOS.

## Matched workflow comparison

Apple M5 Pro, macOS 27.3, Swift 6.4.4 release, Zig 0.17.1 safe. The [same driver](../Sources/WorkflowBench/WorkflowBench.swift) ran against Swift commit `94502a0` and the Zig cutover. It used one synthetic 3072 × 2048 JPEG, local disk, a fresh project per process and 20 edits varying exposure, curves and the colour mixer. Both builds opened each other's project, preserving ratings, flags, album and edits. Source bytes, sharpness, all 20 preview raster hashes and all 20 decoded export hashes matched across six runs.

Three processes per build ran in A/B, B/A, A/B order. Each stage used three warmups followed by 20 samples per process. Times below pool 60 samples per stage per build. Each p95 is the 57th sorted sample. Hashing and verification run outside the timed interval.

| Stage | Swift median (ms/image) | Cutover median (ms/image) | Swift p95 (ms/image) | Cutover p95 (ms/image) |
|---|---:|---:|---:|---:|
| Ingest including local classification | 67.01 | 67.15 | 73.58 | 73.12 |
| Cached 2048 px preview | 4.97 | 4.78 | 5.89 | 5.36 |
| Full-size JPEG delivery | 53.14 | 53.20 | 58.28 | 56.88 |

| Median of three process peaks | Swift (MiB/process) | Cutover (MiB/process) | Reduction |
|---|---:|---:|---:|
| Peak memory footprint | 1141.36 | 397.24 | 65.2% |
| Maximum resident set | 2222.38 | 1623.56 | 26.9% |

Memory fell after adding per-image autorelease pools around native import, preview and JPEG work. Before that change the Zig build also peaked around 1140 MiB of footprint. Ingest and delivery medians were essentially unchanged. Preview generation was 1.04× faster in this sample. These timings exclude window presentation. Real RAW shoots, cold storage and [input-to-display latency](https://github.com/paulbalaji/silvergrain/issues/75) still need measurement.

### Reproduce on the same Mac

Use a new directory for each run. Keep the driver and Apple SDK identical. Compare projects in both directions before using timings. The following builds the historical engine from the local git history and runs one pair.

```sh
scratch=$(mktemp -d)
mkdir "$scratch/baseline"
git archive 94502a0 | tar -x -C "$scratch/baseline"
(cd "$scratch/baseline" && swift build -c release --product Checks)
old="$scratch/baseline/.build/release"
swiftc -O -swift-version 6 -package-name baseline -parse-as-library -I "$old" \
  "$old/Grain.o" Sources/WorkflowBench/WorkflowBench.swift -o "$scratch/previous"
Scripts/zig.sh workflow -- run "$scratch/warmup"
current="$(swift build -c release --show-bin-path)/WorkflowBench"
/usr/bin/time -l "$scratch/previous" run "$scratch/a" > "$scratch/a.json"
/usr/bin/time -l "$current" run "$scratch/b" > "$scratch/b.json"
"$scratch/previous" verify "$scratch/b"
"$current" verify "$scratch/a"
cmp "$scratch/a/evidence.json" "$scratch/b/evidence.json"
```

The historical Swift build used Swift Build's combined `Grain.o` on this machine. The timing JSON includes the individual samples. The generated projects contain local paths and should stay private.
