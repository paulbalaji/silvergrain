# Apple silicon for Silvergrain

**Try smaller Bayer jobs first. Keep the picture in shared memory when using Metal.** Both changes can speed up the existing stages without touching their maths. Delivery is the next candidate. Use one implementation for each stage and keep the same pixels on every Mac.

This study addresses [#119](https://github.com/paulbalaji/silvergrain/issues/119). The [chip table](apple-silicon-chips.md) lists every Mac chip from M1 to M6 with sources.

## Decisions for [#74](https://github.com/paulbalaji/silvergrain/issues/74)

| Rank | Change | M5 Pro evidence | Extra storage avoided | Upkeep and pixel risk |
|---|---|---|---|---|
| 1 | Give Bayer rows to the existing strip scheduler | 1.28× and 1.40× at 63 vs 8 dispatch jobs | No extra picture | Small. Preserve colour pass boundaries. Both hashes matched. |
| 2 | Let Zig and Metal share buffers | One warm full-size RGBA16 copy cost 3.01 to 3.14 ms | 192 MB per duplicate output | Small native bridge. Lifetime and stride errors can corrupt frames. |
| 3 | If already using Metal, finish ProPhoto delivery there | Saved 5.33 to 6.18 ms per full-size frame | No duplicate on readback with shared output | Small kernel. Exact on these inputs. Recheck dark tones on older GPUs. |
| 4 | If staying on CPU, batch the delivery lookup | 2.12× and 2.13× full size with Accelerate | No extra picture | Two 12 KiB scratch arrays per worker. Check the last table index. |

These gains overlap. Choose one way to do delivery. Faster JPEG encoding lost quality, and the simple GPU demosaic changed interpolated samples. Neither is a replacement. No product behaviour changed.

## What ran

Silvergrain `ee210ec`, Zig 0.17.1 safe, macOS 27.3, Apple M5 Pro, 48 GiB. Local `sysctl hw` reported 5 Super cores and 10 Performance cores. The Metal device reported unified memory. Only this Mac was timed, in exclusive benchmark slots with other queued builds paused. Times are wall-clock medians after warm-up unless marked GPU. MB and GB are decimal.

Two previously studied [Photography Blog GR III samples](https://www.photographyblog.com/reviews/ricoh_gr_iii_review), 29 and 43. The DNG tests used the original 14-bit lossless strip (6,112 × 4,064 sites) and active area (6,020 × 4,024). Later stages used fixed ProPhoto RGB16 TIFFs from those scenes, delivered at 6,000 × 4,000 or resized to 2,048 × 1,366. The timings isolate each stage. No Lightroom parity or model-wide camera check was run. No tuning, exclusions or unseen frames. The full core sweep and the Display P3 tag check used scene 29. Other bodies, modes, worst-case edits and an actual display were outside this test.

## Compiler target

**Keep the M1 target.** The CPU names below are compiler options on the same M5 Pro. Zig 0.17.1 lists `apple_m1` through `apple_m5` in `zig targets`. Its `std/Target/aarch64.zig` enables `.sme2` on M4 and `.sme2p1` on M5. The engine objects had identical `__TEXT,__text` sections for M1, M2 and M3. M4 and M5 emitted different code.

I built the same engine with measurement entry points, changing only the CPU model. Two batches reversed the target order. Each cell is the median of ten warm runs. Decode excludes parsing. Reconstruction includes clipping, interpolation and restoring measured sites. JPEG is the unchanged ImageIO control at 0.92. Both Develop and JPEG use independent fixed preview inputs.

| Scene | Target | Decode ms | Reconstruct ms | Develop ms | JPEG ms |
|---|---|---:|---:|---:|---:|
| 29 | apple_m1 | 117.50 | 88.40 | 38.29 | 8.91 |
| 29 | apple_m2 | 118.07 | 88.19 | 37.70 | 9.29 |
| 29 | apple_m3 | 115.81 | 88.98 | 38.04 | 8.85 |
| 29 | apple_m4 | 118.24 | 89.32 | 38.29 | 9.31 |
| 29 | apple_m5 | 117.54 | 89.47 | 37.38 | 9.00 |
| 43 | apple_m1 | 115.84 | 97.51 | 37.22 | 10.17 |
| 43 | apple_m2 | 117.14 | 98.95 | 37.50 | 10.16 |
| 43 | apple_m3 | 116.99 | 98.06 | 37.70 | 10.19 |
| 43 | apple_m4 | 116.72 | 98.07 | 37.66 | 10.17 |
| 43 | apple_m5 | 116.59 | 98.37 | 38.23 | 10.18 |

SHA-256 matched across all targets and both batches per scene for the unpacked sensor, active RGB16, linear input, edited f32 and JPEG bytes. M5 improved Develop by about 0.9 ms on 29 and lost 1.0 ms on 43. There is no consistent case for multiple builds. Use one build even on SME-capable Macs.

Every target missed the 35 ms Develop budget on both scenes. The mix used contrast +25, whites +15, blacks −12, shadows +35, highlights −45, darks +10, orange saturation +16, vibrance +17, saturation +6, highlight grading (45°, 8, +1), texture +20, clarity +40, dehaze +7, luminance 10, chroma 15, sharpening 35, vignette −12 and grain 10. It excludes delivery, geometry and screen updates.

## Cores and memory traffic

The current Bayer implementation divides each pass between the caller and seven threads. For a controlled test I replaced only the work division and kept the gap of one row between colour workers. Finish those rows after the join. Neighbouring workers can otherwise read a pixel while another worker writes it. The following comparison uses the same dispatch callback for every column, including eight jobs. Seven runs per cell. The eight-job column is a scheduling control. The original implementation is timed in the compiler table above.

| Scene | 8 jobs ms | 32 jobs ms | 63 jobs ms | 126 jobs ms |
|---|---:|---:|---:|---:|
| 29 | 93.61 | 75.31 | 73.23 | 73.48 |
| 43 | 106.89 | 80.09 | 76.24 | 78.33 |

All four splits matched the original active RGB16 on both frames. Use the existing `develop.strips` helper in `bayer.runPass` and aim for roughly 64 rows here. Retest the other Bayer variants, especially those sharing direction estimates.

A separate pool of persistent workers varied concurrency, taking row ranges dynamically. Workers and jobs are different quantities. Worker counts were requested, with core placement left to macOS. These are user-initiated runs on scene 29. Three repeats for reconstruction, seven at preview and five at full size. Copy, delivery and Clarity used about 32 rows per job, reconstruction 64.

| Stage | 1 worker ms | 5 workers ms | 8 workers ms | 15 workers ms | 20 workers ms |
|---|---:|---:|---:|---:|---:|
| Reconstruction | 365.87 | 109.80 | 85.22 | 64.03 | 62.27 |
| Preview delivery | 8.57 | 2.00 | 1.38 | 0.93 | 0.94 |
| Preview Clarity +40 | 16.92 | 4.17 | 3.27 | 2.29 | 2.42 |
| Full RGB copy | 4.88 | 2.64 | 2.18 | 2.32 | 2.34 |
| Full delivery | 70.52 | 17.74 | 11.25 | 7.07 | 6.99 |
| Full Clarity +40 | 218.82 | 56.36 | 37.42 | 24.36 | 25.10 |

- Let all cores take work. Extra workers beyond 15 gave little benefit. In the strip sweep, preview Clarity took 2.28 ms at 32 rows and 3.82 ms at four. Full Clarity took 21.61 ms at 64 rows and 78.52 ms at four. Each strip must initialise its vertical window. Point operations tolerate smaller strips.
- Use [user-initiated priority](https://developer.apple.com/documentation/dispatch/dispatchqos/userinitiated) while someone waits. Utility at 15 workers took 141.01 ms for reconstruction and 134.27 ms for full Clarity. Short preview results were much closer. This is scheduling behaviour in a shared environment. No measurement identifies which core ran a thread. Leave background work at utility and avoid pinning or building a private pool.
- Follow [Apple's scheduling guidance](https://developer.apple.com/documentation/apple-silicon/tuning-your-code-s-performance-for-apple-silicon) on larger machines. Offer several jobs per active core. On Ultra, add jobs for point operations first. For neighbourhoods use independent images or wide tiles with adequate overlap before making the strips very short.

### Where bandwidth matters

Full RGB copy plateaued near eight workers at 265 GB/s (576 MB read plus written in 2.18 ms). Below are **minimum useful bytes**, counting each stage's required inputs and outputs. They exclude cache re-reads, write allocation and scratch unless specified. I calculated effective rates from payload and elapsed time. No hardware counters were used.

| Stage | Minimum B/pixel | Effective GB/s on 29 | Interpretation |
|---|---:|---:|---|
| Lossless strip | 3.08 | 0.65 | 26.85 MB compressed plus 2 B/site. Serial entropy and predictor work. |
| Bayer reconstruction | 8 | 3.0 | Sensor in, RGB16 out. Multiple passes and neighbours cost more. Substantial scaling beyond eight workers. |
| RGB f32 copy | 24 | 265 | Bandwidth limited. |
| f64 colour matrix | 48 | 203 | Preview only. Close to the copy rate, little arithmetic per byte. |
| Clarity | 52 | 51 | RGB read twice, written once, two f32 moments written and read. Strip overhead and maths matter. |
| ProPhoto delivery | 20 | 68 | RGB f32 to RGBA16. Index maths and interpolation still matter. |
| ImageIO JPEG | 4.21 | 1.2 | BGRA plus compressed output. Codec work dominates. |

Only copy clearly hit a bandwidth ceiling. More threads still helped delivery and Clarity. The minimum alone cannot establish a bottleneck.

## Accelerate and SME

The local `sysctl hw` output reports `FEAT_SME`, `FEAT_SME2` and `FEAT_SME2p1`, with a maximum streaming vector length of 64 bytes. [Accelerate](https://developer.apple.com/documentation/accelerate) selects implementations at runtime. Its public API does not identify the instructions used. [M4 measurements](https://scalable.uni-jena.de/opt/sme/micro.html) motivate testing contention. They do not establish the M5 Pro unit count.

Scene 29 at 2,048 px, same strip sizes, median of seven for matrix and lookup, five for Clarity. The second scene gave the same ordering.

| Operation | Zig 1 worker ms | Alternative 1 worker ms | Zig 15 workers ms | Alternative 15 workers ms |
|---|---:|---:|---:|---:|
| 3 × 3 ProPhoto to linear sRGB, vDSP_mmulD | 2.01 | 5.75 | 0.66 | 2.55 |
| Same matrix, BNNS dense f32 | 2.01 | 5.71 | 0.66 | 1.02 |
| Clarity +40, vImage separable convolution | 16.85 | 42.54 | 2.57 | 6.01 |
| ProPhoto delivery, blocked vDSP_vlint | 8.84 | 3.96 | 1.07 | 0.55 |

The matrix used the engine coefficients and f64 reference arithmetic. The f32 BNNS run excluded conversion to narrower inputs. Worst absolute differences across both scenes were 4.44 × 10⁻¹⁶ for vDSP and 2.45 × 10⁻⁷ for BNNS. The two-plane vImage blur kept the partial end taps, extended edges and Zig measurement and adjustment. Its maximum pixel difference was 3.88 × 10⁻⁶. Keep Zig for both operations. The SDK declarations are in `vDSP.h` (matrix multiply), `BNNS/bnns.h` (batched fully connected filter, deprecated) and vImage `Convolution.h` (separable PlanarF).

Only the lookup justified direct SME work. These full-size times use 32-row jobs, five repeats, scene 29. All four methods gave identical RGBA16 on both frames and both sizes.

| Workers | Current Zig ms | Blocked scalar interpolation ms | Blocked vDSP ms | SME2 indices + vDSP ms |
|---|---:|---:|---:|---:|
| 1 | 75.18 | 47.52 | 34.17 | 66.34 |
| 5 | 17.09 | 11.31 | 7.90 | 27.23 |
| 15 | 6.86 | 4.32 | 3.32 | 10.27 |

Most of the win came from separating the loops in blocks of 1,024 pixels. The blocked controls used Clang 21 and the same rounding. The direct test used Clang’s `arm_sme.h` and `arm_sve.h` with four-vector loads, min/max, square root and stores for indices, with vDSP still doing the irregular reads. Disassembly confirmed `smstart` and multi-vector instructions. Switching modes per block is included. Drop this variant. It says nothing about large matrix products.

For the normal 48 dispatch jobs, CPU delivery went from 8.32 to 3.93 ms and 8.42 to 3.96 ms full size. At preview it went from 0.98 to 0.55 ms and 1.02 to 0.52 ms. Try blocking in Zig first. If using vDSP, duplicate the final entry because the SDK's `vDSP.h` specifies `A[b+1]` even for an integer index. Test every code and out-of-range input before switching.

## Shared memory and Metal

A single allocation worked from DNG decode through Zig to an RGBA16 texture. It held separate spans for live sensor, camera RGB and linear RGB data. The decoder and demosaic cannot overwrite each other's inputs. Once the sensor span was dead, the output reused it. The layout check omitted the camera profile and exercised a saturation edit. Separate delivery checks used real profiled inputs. A GPU blit back for verification matched all bytes at both sizes on both scenes, including the alternative IOSurface route. No window presentation, compositor or display profile conversion was timed.

Scene 29, warm median of 11 copies or wraps and nine fresh allocations. A fresh copy includes Metal allocation. Wrapping includes a texture view for RGBA16. The columns are alternatives.

| Picture | Payload MB | Copy to existing storage ms | New Metal buffer with copy ms | Wrap existing pages ms |
|---|---:|---:|---:|---:|
| Preview RGB f32 | 33.57 | 0.509 | 1.946 | 0.003 |
| Preview RGBA16 | 22.38 | 0.333 | 1.218 | 0.005 |
| Full RGB f32 | 288 | 4.423 | 18.662 | 0.018 |
| Full RGBA16 | 192 | 3.008 | 13.857 | 0.017 |

Removing both warm copies would save 55.95 MB of duplicates and about 0.84 ms per preview, or 480 MB and 7.43 ms per full frame if both exist. Each copy reads and writes the entire payload. Reusing an allocation saves only the copies actually made. It cannot remove the conversion from RGB f32 to RGBA16.

1. Prefer a pooled shared Metal buffer with its contents lent to Zig. For decoder-owned memory use one contiguous VM allocation, align the start and round its length to whole pages (16,384 B here). [Apple's no-copy API](https://developer.apple.com/documentation/metal/mtldevice/makebuffer%28bytesnocopy%3Alength%3Aoptions%3Adeallocator%3A%29) wraps it. Keep an explicit owner or use the deallocator to release it once. Check for allocation failure.
2. Use shared storage and default CPU caching. `MTLResource.h` describes write-combined memory for data the CPU will “write into, but never read”. Finish CPU writes before submission. Wait for command completion or a [shared event](https://developer.apple.com/documentation/metal/mtlsharedevent) before reading or reusing GPU writes. Keep the owner alive until the last consumer finishes. Use completion callbacks in the app.
3. Keep RGB packed (`packed_float3`). For RGBA16, `MTLBuffer.h` says the texture “shares storage with this buffer”. Query `minimumLinearTextureAlignmentForPixelFormat` for offset and row bytes (16 B here, `MTLDevice.h`). If rows require padding, honour the stride throughout or use a final conversion. The current packed stage cannot skip padding.
4. For a consumer requiring IOSurface, create the surface first, check its actual stride, lock and unlock around CPU access and create a texture on plane zero. The test used `l64r` (`CVPixelBuffer.h`, 16-bit little-endian RGBA). `IOSurfaceRef.h` calls locking a “bound on CPU access”. Keep GPU synchronisation separate. There was no need to combine both ownership schemes.

On an 8 GB Mac, even one 60 MP frame needs 720 MB for RGB f32, 480 MB for RGBA16 and 480 MB for two moment planes before the camera data, caches or OS. Avoid duplicate buffers and limit concurrent full-size pictures first. If still under pressure, tile with the correct neighbourhood halo and compare seams against the whole frame.

### GPU estimate

Nine warm runs. Each kernel used 256 threads per group, a multiple of the device's [execution width](https://developer.apple.com/documentation/metal/mtlcomputepipelinestate/threadexecutionwidth) of 32. The stream control copied RGBA16. The delivery kernel used [safe maths](https://developer.apple.com/documentation/metal/mtlcompileoptions/mathmode), the Zig table, explicit interpolation and rounding. The macOS 27.3 SDK marks `mathMode` as available from macOS 15 in `MTLLibrary.h`. Check `fastMathEnabled = false` separately on macOS 14. Wall time includes encoding the command, submission and waiting. The GPU column uses command timestamps.

| Scene | Size | Stream GB/s | Zig delivery ms | Metal wall ms | Metal GPU ms | Different RGBA16 codes |
|---|---|---:|---:|---:|---:|---:|
| 29 | Preview | 259 | 0.98 | 0.40 | 0.23 | 0 |
| 43 | Preview | 242 | 1.01 | 0.42 | 0.24 | 0 |
| 29 | Full | 268 | 8.11 | 1.93 | 1.74 | 0 |
| 43 | Full | 264 | 8.25 | 2.92 | 2.19 | 0 |

The 480 MB delivery pass has a streaming estimate of about 1.8 ms at 266 GB/s. That leaves little headroom in the kernel. Keep it next to other GPU work. A full picture still needs camera processing, edits, output colour conversion and file compression.

A deliberately simple bilinear Bayer kernel took 1.26 and 1.19 ms wall time and reproduced every measured site. Missing channels disagreed with the directional Zig result. Mean absolute errors over **all** RGB16 channels were 26.40 and 35.36 codes. Reject those pixels. At 266 GB/s the 194 MB minimum takes 0.73 ms. A hypothetical two-pass implementation moving 20 B/site would need at least 1.82 ms at that rate, before directional maths, extra reads and synchronisation. A correct port would need its own timing.

## JPEG, ProRes and the Neural Engine

The app already uses ImageIO in `Imaging.jpeg`. I compared the same sRGB BGRA8 pixels against a hardware-required VideoToolbox session. Both produced in-memory JPEG bytes. Timings include collecting compressed data, exclude preparing the input and creating the reusable video session, and use seven preview or five full runs. Quality values are API settings. The resulting sizes differ. PSNR compares decoded 8-bit RGB against the input, using the same decoder.

| Scene | Size | Quality | ImageIO ms | Hardware ms | ImageIO MB | Hardware MB | ImageIO dB | Hardware dB |
|---|---|---:|---:|---:|---:|---:|---:|---:|
| 29 | Preview | 0.92 | 7.69 | 2.99 | 0.522 | 0.581 | 44.24 | 40.46 |
| 43 | Preview | 0.92 | 8.77 | 2.71 | 0.654 | 0.707 | 38.75 | 37.47 |
| 29 | Full | 0.92 | 83.88 | 17.14 | 5.00 | 5.17 | 45.61 | 40.58 |
| 43 | Full | 0.92 | 68.65 | 16.72 | 4.48 | 4.89 | 43.76 | 39.24 |
| 29 | Full | 1.00 | 220.77 | 20.23 | 18.07 | 11.68 | 48.12 | 41.48 |
| 43 | Full | 1.00 | 214.15 | 19.93 | 17.40 | 10.77 | 48.65 | 39.85 |

- **Keep ImageIO for delivery.** At 0.92 the hardware session was 4.11× to 4.89× faster full size, yet produced larger files with lower PSNR. Parsing SOF0 showed 4:2:0 from both at 0.92. ImageIO gave 4:4:4 at 1.00, hardware stayed at 4:2:0. A separate Display P3 tag probe found 536 ICC bytes in ImageIO APP2 and zero in VideoToolbox, even with the pixel buffer attachment and accepted ICC property. The sRGB outputs had no APP2 ICC payload on either route. Consider hardware only for disposable previews after checking quality at the actual cache setting.
- `VTCompressionProperties.h` says “only use hardware encode and return an error if this isn't possible”. Required creation succeeded and the encoder ID ended in `jpeg.ajpeg`, listed by VideoToolbox as hardware. The optional hardware status query returned −12900, unsupported. ImageIO's internal hardware use is unknown. [Apple's quality key](https://developer.apple.com/documentation/videotoolbox/kvtcompressionpropertykey_quality) does not guarantee losslessness at 1.
- **Keep DNG lossless JPEG in Zig.** Generic JPEG hardware decode was advertised. Hardware-required session creation succeeded for both 3,056 × 4,064 two-component streams, then both SOF3 callbacks returned −12910 with no pixels. The SDK names this `kVTVideoDecoderUnsupportedDataFormatErr` in `VTErrors.h`. No conclusion about untested RAW modes.
- **Skip ProRes and the Neural Engine.** [ProRes](https://www.apple.com/support/assets/docs/products/finalcutpro/Apple_ProRes_June_2014.pdf) encodes video frames. Introducing that intermediate does not solve either JPEG task. [Core ML](https://developer.apple.com/documentation/coreml) uses the Neural Engine for models. There is no trained model in these deterministic stages. Revisit for a separately validated mask or denoising model.

## Estimates for other Macs

**Every performance number below is an estimate.** The bandwidth inputs are based on Apple's [M1 comparison](https://www.apple.com/newsroom/2021/10/introducing-m1-pro-and-m1-max-the-most-powerful-chips-apple-has-ever-built/), [M3 Max](https://support.apple.com/en-us/117736), [M3 Ultra](https://support.apple.com/en-gb/122211), [M5 Ultra](https://support.apple.com/en-euro/128107) and [M5 Pro](https://support.apple.com/en-gb/128108) specifications. These are scenarios for choosing tests.

| Estimated scenario | Assumed GB/s | Bayer speedup vs 8 workers | Full warm copies saved ms | GPU delivery floor ms |
|---|---:|---:|---:|---:|
| Base M1 | 68 | 1.0× | 33.5 | 8.1 |
| M3 Max, 16 CPU cores | 400 | 1.36× | 5.7 | 1.4 |
| M3 Ultra, 32 CPU cores | 819 | 1.84× | 2.8 | 0.68 |
| M5 Ultra, 36 CPU cores | 1,200 | 1.94× | 1.9 | 0.46 |

The Bayer scenario extrapolates the measured 8-to-15-worker curve as (cores / 8) raised to 0.44. It ignores differences in core speeds and will overstate gains if scheduling, serial work or memory limits intervene. M1 may still gain from better load balance. The other columns scale 7.43 ms of copies and the 1.8 ms GPU floor by 307 divided by assumed bandwidth. Memory saved is identical across chips. Neither model includes submission overhead. Do not extrapolate codec, SME or Accelerate speedups from bandwidth. Run those locally before selecting a path. Prefer feature checks and one shared implementation over chip-name switches.
