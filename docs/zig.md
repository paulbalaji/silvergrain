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

## Input to displayed frame

```sh
Scripts/zig.sh timing -- edit PHOTO PHOTO PHOTO PHOTO [...]     # Exposure and Contrast drags, histogram
Scripts/zig.sh timing -- browse PHOTO PHOTO PHOTO PHOTO [...]   # grid, filmstrip, opening in Develop
Scripts/zig.sh timing -- panels PHOTO PHOTO PHOTO PHOTO [...]   # the same drag with panels hidden
```

[WindowBench](../Sources/WindowBench/WindowBench.swift) runs the real app window on a disposable project with its own home folder. Each part takes under a minute. The window floats on top and needs the keyboard focus, so leave the Mac alone meanwhile. Set `SILVERGRAIN_TIMING_RAW` to a path to keep every sample. The hooks need a compile flag that only this command sets, so the app contains none of them.

A one-pixel Metal layer goes into the same Core Animation commit as each change, and Metal reports when that commit reached the screen. This works for any renderer that shows its result through a SwiftUI or AppKit view. A canvas that presents its own Metal drawables must report their display time itself.

- **Total** runs from the event's timestamp to the first displayed frame that includes that input or a newer one. Drags send one input per refresh. A busy app gets the newest one, as with a real mouse.
- **Render** is time with a preview request open, including requests that are then discarded. **SwiftUI** is the rest up to the commit: queued input, view updates and saving the edit. **Screen** is from the commit to the display.
- Commit times come from a private Core Animation call that only this tool makes. A later macOS could remove it, and the tool then stops with an error.
- **Missing:** the mouse and window server before the app gets the event, the panel's own response, and the cost of each view. Scrolling calls the scroll view directly. Cold means a new process with the photo dropped from the file cache. macOS may still have the shaders cached.

### Baseline before the shared pipeline

26 December 2026 at `880aeb5` plus this tool. Apple M5 Pro with 15 cores and 48 GB, macOS 27.3 (26C62), 120 Hz display, window 1320 × 802 at 2x, other jobs paused. The JPEGs are the 12 [screenshot photos](../Scripts/samples.tsv). The RAWs are 8 public files from the R6 Mark III, A7 IV, ZR, GR III and 5D Mark IV. Drags use the first four of each. Times are in ms.

| Step | JPEG samples | JPEG p50 | JPEG p95 | JPEG worst | RAW samples | RAW p50 | RAW p95 | RAW worst |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| Exposure drag, first | 720 | 69.6 | 117.0 | 167.7 | 720 | 136.6 | 176.0 | 221.3 |
| Exposure drag, repeat | 720 | 68.2 | 115.1 | 183.6 | 720 | 133.7 | 168.0 | 186.3 |
| Contrast drag, first | 720 | 71.4 | 123.3 | 171.3 | 720 | 69.8 | 109.9 | 152.4 |
| Contrast drag, repeat | 720 | 67.2 | 110.2 | 168.3 | 720 | 73.2 | 106.8 | 131.6 |
| Histogram after the last input of a drag | 16 | 141 | 159 | 159 | 16 | 152 | 199 | 199 |
| Open in Develop, cold | 12 | 94.3 | 146.2 | 146.2 | 8 | 122.2 | 150.5 | 150.5 |
| Open in Develop, warm | 12 | 124.9 | 138.8 | 138.8 | 8 | 124.9 | 147.4 | 147.4 |
| Next photo in Develop, warm | 11 | 78.4 | 98.0 | 98.0 | 7 | 257.1 | 331.3 | 331.3 |
| Library grid scroll, cold | 180 | 30.2 | 31.1 | 38.5 | 180 | 30.2 | 31.7 | 33.0 |
| Library grid scroll, warm | 180 | 27.3 | 28.3 | 29.0 | 180 | 27.3 | 29.2 | 36.7 |
| Filmstrip scroll, cold | 180 | 31.2 | 32.3 | 39.4 | 180 | 24.8 | 32.7 | 33.0 |
| Filmstrip scroll, warm | 180 | 30.1 | 31.1 | 39.0 | 177 | 29.6 | 31.1 | 32.4 |

| First drag | Render p50 | Render p95 | SwiftUI p50 | SwiftUI p95 | Screen p50 | Screen p95 | Refreshes without a new frame |
|---|---:|---:|---:|---:|---:|---:|---:|
| JPEG Exposure | 30.2 | 53.5 | 24.6 | 43.6 | 21.5 | 24.2 | 81% |
| JPEG Contrast | 32.5 | 77.2 | 23.3 | 43.6 | 21.4 | 23.7 | 82% |
| RAW Exposure | 95.5 | 131.6 | 16.2 | 36.0 | 22.1 | 31.8 | 86% |
| RAW Contrast | 30.7 | 45.5 | 24.5 | 43.5 | 22.5 | 24.1 | 82% |

| Peak memory footprint | JPEG (MiB) | RAW (MiB) |
|---|---:|---:|
| Drags | 517 | 2091 |
| Browsing | 626 | 2852 |

Drags miss the 50 ms target, and no single SwiftUI view explains it.

- An unchanged window already takes about 21 ms from commit to display, the same as the canvas. A Metal canvas in this window would not remove that.
- Each edit cancels the preview in progress, except for RAW Exposure. Of 1228 JPEG previews 550 were discarded, though a shown one took 4.5 ms at p50. RAW Exposure discards none, but each preview takes about 49 ms at p50. The histogram restarts on every edit and almost never updates during a drag.
- The main thread is busy for almost the whole drag, mostly with SwiftUI updating views across the workspace. In four `panels` runs, two per format, hiding the filmstrip let it make 3 to 40% more turns per second, hiding the left panel 17 to 35%, and hiding both 48 to 61%. Neither panel alone explains the delay, and hiding both did not reliably lower p95.
- Grid and filmstrip scrolling stay within 33 ms at p95. When opening a photo from the Library, the SwiftUI part takes 51 to 88 ms at p50.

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

Memory fell after adding per-image autorelease pools around native import, preview and JPEG work. Before that change the Zig build also peaked around 1140 MiB of footprint. Ingest and delivery medians were essentially unchanged. Preview generation was 1.04× faster in this sample. These timings exclude window presentation, which has [its own measurement](#input-to-displayed-frame). Real RAW shoots and cold storage still need measurement.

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
