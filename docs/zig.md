# Zig-first Silvergrain

Zig is the default for new application logic. Keep platform services behind a narrow interface where they provide a concrete benefit. Share a pbio package once a second project actually needs the same code and has tests for the same behaviour.

## Current boundary

- [build.zig](../build.zig) builds the engine and the [executable entry point](../Zig/main.zig) for Apple Silicon, targeting macOS 14 with M1 instructions and runtime safety checks. SwiftPM builds a static host and the developer tools. The app, tools and checks use the same Zig object.
- [Portable Zig](../Zig/portable.zig) handles workspace transitions, layout, selection, shortcuts, slider gestures, capture times, histogram bins, focus, colour tables, curves and render planning. It builds without Apple frameworks. [SQLite](../Zig/catalogue.zig) owns the schema, queries, transactions and writer checks. Swift still encodes the existing JSON records.
- [Develop sliders](../Sources/Silvergrain/DevelopSlider.swift) use Zig geometry and a [Metal shader](../Zig/slider.metal). Objective-C returns the rendered pixels asynchronously. SwiftUI shows the same geometry while waiting and on machines without Metal. This path still copies a small texture for each changed control.
- SwiftUI and AppKit own the event loop, views, text, accessibility and native dialogs. Swift still owns projects, photo records, history, jobs and parts of the processing pipeline. Apple frameworks provide RAW decoding, colour management, Vision, Core Image and GPU execution. See the [remaining migration](https://github.com/paulbalaji/silvergrain/issues/64). Keep imaging research and experiments separate in Neuro.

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

The test suite creates temporary fixtures, checks the catalogue, image processing, copy and export paths, and exits nonzero on failure. Pass local image paths after `Scripts/zig.sh test --` for additional decode and classification smoke tests. Keep camera files and personal catalogues out of git.

## Data and processing

- Originals remain ordinary files. The app stores paths, metadata, tags, credits, ratings, collection membership and edit settings as JSON records in SQLite. Back up `~/Library/Application Support/Silvergrain/Catalogue.sqlite` with the app closed. The adjacent `Previews` folder is disposable when originals are available. It currently has no automatic size limit.
- Set `SILVERGRAIN_HOME` to use a separate catalogue directory. Paths are absolute. Moving a source can leave a cached image visible while export fails. Export checks the source hash before rendering.
- Zig owns the executable entry point, workspace decisions, layout, SQLite transactions, image kernels and render planning. SwiftUI and AppKit host the workspace. Metal draws Develop sliders and accelerates Core Image when available. Browsing uses cached JPEG previews up to 2048 px. A small in-memory cache keeps recent frames available and the previous edit stays visible while the next one renders. Export renders the original again, so RAW highlights and colour can differ from the preview.
- Vision supplies local subject labels when available. Sharpness is estimated from edge contrast on a reduced image. Compare similar compositions. Texture and noise can score highly. The app never rejects a photo automatically.
- RAW decoding depends on the installed macOS version. See the [camera limits](../README.md#required-raw-cameras) for model and compression limits. No video workflow is included.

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
