# Optional Zig kernels on Apple Silicon

**Keep Swift as the default.** On one M5 Pro, Zig ran the focus calculation 3.82× to 3.83× faster than tuned Swift and built mixed colour cubes 1.66× to 1.97× faster. Before switching, measure full imports, slider-to-preview latency and batch exports on larger RAW and JPEG libraries. Include cold and warm caches and check rendered output.

## Reproduce

Run from the repository root on an Apple Silicon Mac with Swift and the macOS SDK. The script looks for Zig 0.15.2 via `ZIG`, then the local environment below, then `zig` on `PATH`.

```sh
python3 -m venv .build/zig-env
.build/zig-env/bin/python -m pip install ziglang==0.15.2
Scripts/zig.sh check
Scripts/zig.sh bench --check-only
Scripts/zig.sh bench | tee .build/zig/results.log
Scripts/package.sh --zig
codesign --verify --strict .build/zig/Silvergrain.app
```

`check` runs Zig unit tests in ReleaseSafe, cross-language parity and the Swift Checks suite. `bench --check-only` runs just parity. The linked library defaults to ReleaseFast. Use `ZIG_OPTIMIZE=ReleaseSafe Scripts/zig.sh check` to check the bridge with runtime safety checks enabled.

## Integration

[The build script](../Scripts/zig.sh) targets `aarch64-macos.14.0` with `-mcpu=apple_m1`. It keys the static archive by tool version, flags, sources and headers. SwiftPM uses a separate release build under `.build/zig/swift` with `SILVERGRAIN_ZIG` defined. Regular `Scripts/package.sh` still builds `.build/Silvergrain.app` without Zig.

[Swift](../Sources/Grain/ZigKernels.swift) owns the buffers and calls two synchronous [C functions](../Zig/include/grain.h). Zig retains no pointers. The app falls back to Swift on a rejected call. The benchmark fails on rejection.

- **Focus** computes the variance of a four-neighbour Laplacian on 8-bit grayscale previews. Tuned Swift and Zig sum edge differences and use 16-lane SIMD for the squared terms.
- **Colour** builds a 33³ RGBA Float lookup table for Core Image. Tuned Swift and Zig precompute 65 grading tints. The app skips neutral edits and reuses the most recent matching cube.

## Local measurements

Apple M5 Pro, macOS 27.3, Apple Swift 6.4.4 release, Zig 0.15.2 ReleaseFast. [KernelBench](../Sources/KernelBench/KernelBench.swift) rotated execution order for 10 warmups and 100 measured calls per implementation per case. All 26 comparisons against original Swift had zero absolute error across five focus inputs including padded rows and eight cubes of 143,748 floats each. All sampled checksums matched.

Times are **µs per call**. Speedups divide each Swift median by the Zig median before rounding. Focus used two synthetic 512 × 341 frames. Cube timings include uncached generation, Swift bridging and output allocation. Timing excludes fixture creation, checksums, image decoding, disk I/O and Core Image rendering.

| Case | Swift median | Tuned Swift median | Zig median | Swift p95 | Tuned Swift p95 | Zig p95 | Zig vs Swift | Zig vs tuned Swift |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| scene-512x341 | 189.15 | 35.46 | 9.29 | 202.08 | 38.58 | 10.12 | 20.36× | 3.82× |
| texture-512x341 | 184.98 | 35.42 | 9.25 | 196.50 | 38.21 | 9.42 | 20.00× | 3.83× |
| cube-neutral | 310.92 | 146.67 | 33.00 | 324.42 | 159.54 | 36.71 | 9.42× | 4.44× |
| cube-grade | 314.38 | 150.08 | 33.08 | 330.33 | 157.71 | 34.33 | 9.50× | 4.54× |
| cube-mixed | 737.17 | 629.23 | 379.19 | 780.83 | 673.83 | 412.21 | 1.94× | 1.66× |
| cube-extreme | 824.04 | 719.58 | 377.02 | 844.96 | 740.08 | 390.58 | 2.19× | 1.91× |
| cube-random-1 | 841.62 | 740.04 | 375.21 | 866.33 | 774.08 | 389.67 | 2.24× | 1.97× |
| cube-random-2 | 762.94 | 655.04 | 375.71 | 787.92 | 680.58 | 390.50 | 2.03× | 1.74× |
| cube-random-3 | 754.52 | 651.58 | 373.92 | 777.75 | 668.25 | 389.92 | 2.02× | 1.74× |
| cube-random-4 | 792.96 | 695.27 | 372.50 | 818.46 | 716.79 | 387.17 | 2.13× | 1.87× |
