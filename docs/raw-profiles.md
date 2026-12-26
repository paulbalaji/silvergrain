# RAW profiles and lens corrections

Silvergrain uses Core Image for RAW development. A preset can describe several distinct operations. Treating them as one switch loses information.

| Stage | What Silvergrain does |
| --- | --- |
| Camera colour | The app uses the system decoder. A separate Zig probe evaluates local DCP forward matrices, HueSat maps and the DCP LookTable on camera RGB. |
| White balance | As Shot resets relative temperature and tint to the decoder default. A preset that omits white balance preserves existing adjustments. Custom temperature and tint are still approximations. |
| Creative look | The importer reports unsupported CameraProfile and Look fields. Adobe Color and Adobe Monochrome can be separate looks over a base profile. A monochrome treatment alone does not reproduce the look. |
| Required lens geometry | Inspect full-resolution metadata for a mandatory, non-identity DNG WarpRectilinear operation or required Nikon ZR distortion correction. When an imported preset disables the optional profile, keep correction enabled where supported and report the conflict. The manual switch remains available. |
| Optional lens profile | Where available, map LensProfileEnable to the lens correction switch. A named LCP, its strength controls and independent automatic lateral CA are still unsupported. |
| Framing | Apply manual distortion and lens falloff around the original centre before an imported crop. Keep post-crop effects relative to the cropped image. |

On [verified Q3 and ZR layouts](reference-rendering.md#embedded-lens-correction-in-the-app), Silvergrain disables vendor correction and uses the embedded distortion and channel coefficients. The app falls back to Apple if the layout, decoder or kernel is unsupported.

The comparison report counts requests, available Apple switches, mapped switches, required warps, applied profiles and verified pixel effects separately. A decoder capability flag cannot establish which coefficients ran. The DNG reader inspects classic TIFF IFD0 and immediate SubIFDs. It recognises the original version 1.3 rectilinear opcode. It does not resample an already corrected image.

For Nikon ZR, check the full-resolution NEF subdirectory for [NEFInfo distortion metadata](https://github.com/exiftool/exiftool/blob/master/lib/Image/ExifTool/Nikon.pm#L12378-L12418). Only version 0100 with the required flag (3) qualifies. An optional correction remains optional. This check cannot add decoding support for High Efficiency★ files. On older catalogue entries, applying a lens-disable preset checks the source digest before saving previously unknown warp metadata. If the original is offline or replaced, the preset keeps the previous lens choice and applies its other controls. No existing edits are rewritten in bulk.

## Render a Q3 from the sensor mosaic

This offline experiment compares a complete Zig render with the app's Apple decoder. It needs Zig 0.17.1 and the [comparison environment](../README.md#compare-with-lightroom-locally). Use an original 60 MP Leica Q3 DNG and its two [neutral exports](reference-rendering.md). Use new output paths. Keep sensor dumps as private as the original.

```sh
.build/toolchain/bin/python-zig run Zig/q3_mosaic.zig -OReleaseSafe -- "$raw" .build/q3.u16
.build/metrics-env/bin/python Scripts/q3_render.py "$raw" "$neutral" .build/q3.tif
.build/metrics-env/bin/python Scripts/reference_score.py .build/q3.tif "$neutral" "$repeat"
```

The first command is an optional sensor check. It writes 9536 × 6344 unsigned little-endian 16-bit values in original RGGB order, before black subtraction, defect correction, crop or orientation. It supports one lossless JPEG strip, 14 bits, two components, horizontal prediction and the observed single DC table layout. See [T.81 Annex H](https://www.w3.org/Graphics/JPEG/itu-t81.pdf). On four originals, all 241,985,536 samples matched LibRaw immediately after unpacking.

The second command reads the DNG independently. It uses the reference only to check dimensions and copy its validated ProPhoto ICC profile. No LibRaw, Core Image, external DCP or measured Lightroom tone curve is needed to generate the pixels. The renderer checks the observed black level of 512, white of 16383, zero baseline exposure and dual illuminants. It declines unsupported calibrations and other layouts.

The offline Q3 paths repair zero samples only when the raw IFD specifies
`FixBadPixelsConstant` with value 0 and RGGB phase 0. Before black
subtraction and demosaicing, average the original unmarked samples of
the same colour. For green use the four diagonals one pixel away. For
red and blue use the four axial neighbours two pixels away. Ignore
positions outside the mosaic. Round to the nearest integer, with ties
up. If none are usable, reject the site unless it is in the final eight
columns of the 9,536-column mosaic, outside the default crop. There,
check the original row two, four, six and eight columns to the left,
in that order. Copy the first unmarked sample. These offsets preserve
the Bayer phase. Reject the site if all four are marked.

Seven of nine ISO 100 originals from
[Photolari’s Barcelona shoot](https://photolari.com/leica-q3-que-tiene-de-especial-esta-compacta-de-6000-euros/)
previously failed at this step. The two observed patterns left 24,333
and 5,738 sites without a usable neighbour. All were in zero-based
columns 9,529 through 9,535. This check concerns the sensor margin.
It does not establish a colour match inside the crop.

A public ISO 8000 original previously failed to render. Of 60,496,384
samples, 5,039 red or blue and 6,524 green sites were marked. All but
43 had four usable neighbours. The remaining 43 had three. An
independent reconstruction matched all measured sites after scaling
to RGB16. Changing either the opcode constant or its phase made the
decoder reject the file.

1. Start with the Malvar, He and Cutler green estimate and favour the smoother axis at resolved edges. Subtract black and scale to 16 bits. Estimate missing red or blue by averaging the measured neighbours of that colour, each corrected by `AsShotNeutral[channel] × (G_here − G_neighbour)`. Use two neighbours along the matching axis at green sites and four diagonal neighbours at opposite-colour sites, weighting the two pairs by their colour differences. Green has a neutral value of one. All measured channels retain their scaled values. Rotate orientation 8 and sample the embedded radial warp per camera channel at the default crop.
2. Interpolate the two embedded ColorMatrix values at the inferred illuminant. Invert and adapt the as-shot white to D50 with Bradford, then convert to linear ProPhoto. Apply white balance once.
3. Apply a fixed shoulder to the lowest and highest channels and interpolate the middle one. For input `0 < x < 2`, use `a = (√2 x)^1.5`, `b = 0.5 − 0.25 x` and `a / (a + b²)`. Keep 7/8 of the chroma around ProPhoto luminance. Encode RGB16 at the output.

### Q3 neutral results

Lightroom Classic 16.1, process 15.4, Adobe Standard v2, as shot. Compare the app at `05f10bc` with the DNG-only renderer. Each row uses all 60,318,720 pixels. All repeats matched. Each offline frame registered on all 9 coarse and 77 dense tiles. The initial analytic curve without the half-stop lift and chroma reduction averaged 5.942 mean ΔE00. We selected the revised response on A and B before checking it on C and D. All four scenes had appeared in earlier experiments.

| Q3 | App mean ΔE00 | Zig mean ΔE00 | App p95 ΔE00 | Zig p95 ΔE00 | App Y SSIM | Zig Y SSIM |
|---|---:|---:|---:|---:|---:|---:|
| A | 5.769 | 2.922 | 11.931 | 5.809 | 0.97000 | 0.99118 |
| B | 4.983 | 2.671 | 11.405 | 5.815 | 0.97886 | 0.98726 |
| C | 6.173 | 3.169 | 12.070 | 5.915 | 0.96245 | 0.98745 |
| D | 5.476 | 2.965 | 14.131 | 7.541 | 0.97547 | 0.98917 |

The DNG-only mean fell from 3.793 at `b81c564` to 3.013 at `1c25877` and 2.956 at `c34a11a`. Using the local colour slope along resolved edges reduced it to 2.932. All four still miss the colour targets. The app uses a separate decoder.

### Compare the Q3 sensor path with a local profile

The [Zig renderer](../Zig/q3_render.zig) can also stop after demosaicing. It writes a new private directory containing full sensor-order RGB16 in `camera.bin` and the matching crop, orientation, levels and camera neutral in `meta.json`. Keep both files local. Unlike the DNG-only test above, this comparison uses a matching local Adobe Standard v2 DCP, the [synthetic Lightroom ramp](#isolate-an-enhanced-look) from the same process version and the [camera-space renderer](#render-camera-profile-stages). No LibRaw build is required. The app still uses Apple RAW.

Set `raw` to the original supported Q3 DNG, `dcp` to the matching local profile and `neutral` and `repeat` to the two controlled exports. Use a new directory and TIFF for each frame.

```sh
py=.build/metrics-env/bin/python
frame=.build/q3-camera
out=.build/q3-neutral.tif
.build/toolchain/bin/python-zig run Zig/q3_render.zig -OReleaseSafe -- "$raw" "$frame"
"$py" Scripts/profile_render.py "$frame" "$dcp" "$out" --reference-dng "$raw" \
  --prophoto-reference "$neutral" --measured-tone .build/ramp --camera-warp --bicubic \
  --patch-shoulder --early-shoulder --recover-green --auto-black
"$py" Scripts/reference_score.py "$out" "$neutral" "$repeat"
```

For controlled Adobe Color, add `--enhanced-profile "$look"` and use the matching Look reference, repeat and a new output. Both comparisons omit the extra cross-chroma and green detail filters. Untouched import also requires the [detail experiment](#compare-untouched-import-detail). Keep those scores separate.

On the same four full-resolution Q3 frames, A, B and C met all three thresholds in both controlled treatments. D missed both colour targets. Every reference repeat matched exactly, and all 72 coarse and 616 dense tiles registered at zero offset across the eight comparisons. Each frame has 60,318,720 pixels. The targets are mean ΔE00 below 1, p95 below 3 and linear Y SSIM above 0.99. These four scenes informed the implementation.

| Q3 | Neutral mean ΔE00 | Adobe Color mean ΔE00 | Neutral p95 ΔE00 | Adobe Color p95 ΔE00 | Neutral Y SSIM | Adobe Color Y SSIM |
|---|---:|---:|---:|---:|---:|---:|
| A | 0.816 | 0.880 | 2.531 | 2.800 | 0.99933 | 0.99931 |
| B | 0.841 | 0.934 | 2.384 | 2.695 | 0.99941 | 0.99943 |
| C | 0.827 | 0.890 | 2.205 | 2.417 | 0.99929 | 0.99923 |
| D | 1.113 | 1.185 | 3.701 | 3.964 | 0.99905 | 0.99906 |

The [DHT/DCB experiment](#compare-dcb-against-aahd) averaged 1.202 mean ΔE00 on these neutral frames. Substituting the initial Zig reconstruction while retaining both filters gave 1.237. Removing the filters gave 1.037. Weighting diagonal colour differences gave 1.017. Estimating green along resolved edges gave 0.950. Interpolating missing colour from the local green slope brought this to 0.900. The automatic black estimate can change with reconstruction. Black endpoint disagreements fell from 209,541 to 200,286 across 241,274,880 pixels in the last step. White disagreements stayed at nine.

**Edge tradeoff.** At a red or blue site the smoother diagonal gets more weight only when the colour difference exceeds an estimated noise threshold. For green, favour the horizontal or vertical estimate only when the two gradient scores differ by more than three estimated standard deviations. The noise model is a proxy for shot noise. Keep the symmetric estimate at clipped centres and for green within two pixels of a boundary. All 241,985,536 measured sensor channels retained their scaled values.

For missing red and blue, use the neighbouring colour slope only when the colour and green gradients agree in sign, both clear the noise threshold, neither endpoint clips and the two greens bracket the target. On sampled strips covering 7,866,624 pixels, strong-edge a*b* jump error fell from 2.919 to 2.636. Flat-region a*b* error rose from 0.3842 to 0.3845. On A, neutral Y SSIM fell from 0.999336 to 0.999332. Untouched import mean ΔE00 fell from 1.226 to 1.213 across the four frames but only A passed. This offline reconstruction costs more CPU. In four warmed runs per version on each frame, median CPU time to decode and write camera RGB rose from 1.034 to 1.708 seconds on A and from 0.962 to 1.720 seconds on D.

The current probe checks both gradients in integer camera codes before converting eligible pairs to floating point. In a separate timing run, we alternated the preceding slope implementation, inlining alone and the combined change in all six orders after warmup. Each cell gives the median of six full decodes including writing camera RGB, using Zig 0.17.1 ReleaseSafe on the same Mac. Compilation and validation were excluded. The camera RGB and metadata matched byte for byte across A to D, and all 1,746 synthetic charts matched pixel for pixel.

| Q3 | CPU before (s) | CPU after (s) | CPU reduction | Wall before (s) | Wall after (s) | Speedup |
|---|---:|---:|---:|---:|---:|---:|
| A | 1.457 | 1.220 | 16.3% | 1.460 | 1.223 | 1.19× |
| D | 1.601 | 1.331 | 16.9% | 1.604 | 1.334 | 1.20× |

The diagonal change reduced alternating false colour on all 192 synthetic 45° green and magenta edges, but increased brightness variation there. The green change preserved that result and increased colour variation on all 96 full-contrast oblique edges with slopes 2 and 1/2. Recheck these cases, detailed foliage and new illuminants before app integration.


### Export a Q3 original with RenderPairs

Supply an original from the [supported 60 MP Q3 layout](#compare-the-q3-sensor-path-with-a-local-profile), a matching standalone DCP and a new destination. Use the same Apple Silicon build tools as the app. This command does not need Python image libraries, a Lightroom capture, a catalogue or LibRaw. No profile is bundled.

```sh
Scripts/zig.sh render -- --q3-profile "$raw" "$dcp" .build/neutral.tif
Scripts/zig.sh render -- --q3-profile "$raw" "$dcp" .build/neutral.jpg
```

This opt-in as-shot test reads the original once. It accepts only zero user exposure, built-in lens correction and the [fitted SDR response](#render-without-a-lightroom-capture). Use a profile with matching model and forward matrices, default black rendering and no explicit tone curve. Unsupported data, a mismatched profile or an occupied destination fails the command. It never substitutes an Apple render. There are no edits, presets, extra Adobe Color Look, export resizing or import detail filters.

Zig interpolates the mosaic before rotation and applies the bicubic lens correction over the active margins. Eight workers read the same corrected crop, including adjacent rows across strip boundaries. The resulting opaque sRGB16 pixels go directly to the shared ImageIO encoders and exclusive publication step. The TIFF retains 16-bit channels. JPEG uses the standard quality of 0.92. The desktop app and normal RenderPairs batches continue to use their existing decoder.

All seven tested TIFFs matched the decoded RGB16 values from the [offline fitted renderer](#render-without-a-lightroom-capture) exactly, including the portrait frame. That is 1,266,693,120 channel values. The files differ in container and ICC version. Each JPEG declared sRGB through EXIF and preserved the upright crop. The 95th percentile of absolute channel differences from the quantised reference ranged from 3 to 8 RGB8 codes per frame. The portrait and one landscape scene repeated exactly within each format. These checks establish export fidelity to Silvergrain’s renderer. Use registered wide-gamut comparisons for Lightroom colour scores.

Set `RENDER_PAIRS` to the built executable and run `python -m unittest Scripts.test_reference_render`. Set `Q3_DNG` and `Q3_DCP` for the full-size test.

### Export Adobe Color with import detail

The [File menu option](../README.md#export-adobe-color-with-import-detail) uses Lightroom Classic’s local Adobe Color Look and the matching Adobe Standard camera profile. It runs the same Zig renderer as the untouched import comparisons below. The regular Adobe Color and Adobe Monochrome commands still use the controlled 0 EV paths. None of these commands apply Develop edits or change catalogue defaults.

| Original | Import comparison | Desktop test input |
| --- | --- | --- |
| Leica Q3, 60 MP DNG, ISO 100–500, orientation 1 or 8 | `--q3-import` with Adobe Standard v2 | `Q3_DNG` |
| Ricoh GR III DNG with valid EXIF ISO | `--gr3-import` | `GR3_DNG` |
| Canon EOS 5D Mark IV, upright full-size CR2, ISO 100, including Dual Pixel | `--5d4-import` | `CANON_CR2` |
| Nikon ZR, upright lossless NEF, ISO 100 | `--zr-import` | `ZR_NEF` |
| Sony α7 IV, upright compressed ISO 250 ARW with FE 50mm F2.5 G | [`--a7iv-import`](#compare-a-sony-import-directly-from-the-original) | `A7IV_COMPRESSED_ARW` |
| Sony α7 IV, upright lossless ISO 100 ARW with FE 24–105mm F4 G OSS | `--a7iv-import` | `A7IV_ZOOM_ARW` |

Set the corresponding `Q3_PROFILE_RESOURCES`, `GR3_PROFILE_RESOURCES`, `CANON_PROFILE_RESOURCES`, `ZR_PROFILE_RESOURCES` or `A7IV_PROFILE_RESOURCES` to Lightroom Classic’s Resources folder and run `Scripts/zig.sh test`. The desktop check applies a square crop and +1 EV, then verifies that all three exports stay full size, have distinct tagged RGB16 pixels and refuse to overwrite a file.

The detail approximation varies by camera and scene. It does not include the optional offline replays. Sony α7 IV import detail requires an installed RAW lens profile matching the original lens, focal length and aperture. The R6 Mark III offers controlled profiles only. The iPhone’s separate unedited export uses the embedded ProRAW profile.

### Export a controlled Q3 TIFF

The [Leica Q3 profile export](../README.md#export-a-leica-q3-profile-tiff) uses the same 0 EV renderer as `--q3-sdr` below. It requires the full-size 60 MP DNG layout, EXIF orientation 1 or 8, ISO 100–500 and the local **LEICA Q3 Adobe Standard v2** DCP. Silvergrain checks the camera and ISO again in the original and verifies the profile name inside the DCP. A renamed first-generation profile is rejected. The command skips Develop adjustments and crops.

The supported ISO range covers the low-ISO controls. The [high-ISO comparisons](reference-rendering.md#reconstruct-high-iso-q3-adobe-color) missed the Adobe Color targets. Keep these controlled exports separate from untouched imports and from the optional Monochrome replay. For a real desktop test, set `Q3_DNG` and point `Q3_PROFILE_RESOURCES` at Lightroom Classic’s Resources folder before running `Scripts/zig.sh test`.

### Render a Q3 SDR comparison

For the supported 60 MP Leica Q3 DNG layout, use a matching local
standalone DCP with the same restrictions as `--q3-profile`. The
`--q3-sdr` command uses [relative interpolation](#test-relative-interpolation-on-the-q3)
and writes a new full-size ProPhoto RGB16 TIFF. Supply the local Adobe
Standard or Adobe Standard v2 DCP for the two optional Looks. Each
Look argument is the path to the corresponding fixed SDR XMP file.
The tool reads those files locally. No profiles are bundled.

```sh
Scripts/zig.sh render -- --q3-sdr "$raw" "$dcp" .build/q3-neutral.tif
Scripts/zig.sh render -- --q3-sdr "$raw" "$dcp" .build/q3-color.tif "$color_xmp"
Scripts/zig.sh render -- --q3-sdr "$raw" "$dcp" .build/q3-mono.tif "$mono_xmp"
```

By default all three commands use as-shot white balance, zero user exposure,
bicubic lens correction, automatic black estimation, green recovery
and the fitted SDR response. No Lightroom export is needed to render.
An unsupported profile or occupied destination fails the command.
Develop and regular comparison batches still use Apple RAW.

With Adobe Standard v2 at ISO 100 to 500, the neutral and Adobe Color
commands use the same green interpolation. The renderer shares direction
estimates between diagonal neighbours before it applies the profile.
The neutral command keeps noise reduction off. The camera's ISO tag
must be readable for this change to apply.

For calibrated Monochrome replay, `Scripts/mono_render.py` requests a
separate neutral with the original local direction estimates. To inspect
that input, use `--mono-neutral` in place of the Look file. Append
`--perturbed` for +1 EV. Use the normal neutral command above for
comparisons with Lightroom Adobe Standard.

The native path applies the Look table before the base tone response
and the Look curve after it. Neutral and Adobe Color then use the
[bounded colour detail pass](#check-colour-detail-on-controlled-q3-renders)
with a row of context on each side of a strip. Monochrome projects the
Look result to D50 luminance before encoding. This direct projection
avoids inverting a previously quantised neutral image. Above ISO 800,
the Q3 uses separate
[Adobe Color](reference-rendering.md#reconstruct-high-iso-q3-adobe-color)
and [Monochrome](reference-rendering.md#reconstruct-green-for-high-iso-q3-monochrome)
interpolation adjustments. Output uses a single gamma of 461/256,
including in the shadows.

At 0 EV and ISO 100 to 500, the Q3 TIFF export and RenderPairs
approximate the local contrast of Adobe Monochrome’s +8 Clarity.
The adjustment preserves the black and white masks. RenderPairs
uses a separate [response at +1 EV](#compare-the-q3-at-1-ev). Neither
adjustment runs above ISO 500.

We compared 14 public 60 MP DNGs against repeat Lightroom Classic
16.1 exports at 0 EV with As Shot white balance and Adobe Standard v2.
Two frames were portraits. All 14 passed before and after the change.
These scenes helped select the adjustment. The first four rows average
the individual frame scores.

| Q3 Adobe Monochrome at 0 EV | Before | After |
| --- | ---: | ---: |
| Mean ΔE00 | 0.516377 | 0.469180 |
| Frame p95 ΔE00 | 1.669770 | 1.536911 |
| Linear Y SSIM | 0.996762 | 0.997176 |
| Linear Y RMSE | 0.009384 | 0.007602 |
| Pixels with ΔE00 ≥ 3 of 844,462,080 | 6,297,873 | 5,685,172 |
| Missed Y edges | 8,614,107 | 7,009,025 |
| Reversed Y edges | 7,317,531 | 7,107,480 |
| Spurious Y edges | 7,411,978 | 6,836,942 |

Each edge count covers 1,688,702,176 horizontal and vertical adjacent
pairs. All 126 required tiles aligned. One of 1,078 dense tiles was
ambiguous in both versions. The native render still missed 1,887,208
pixels that Lightroom clipped to white.

Frames E and F also had matching Lightroom renders with Clarity
disabled. We compared the change in linear Y from the new pass with
Lightroom’s change from Clarity off to the profile default. The RMS
error in that change fell from 0.01284 to 0.01024 on E and from
0.00597 to 0.00499 on F.

To reproduce the earlier Monochrome result below, append
`--replay-source` after `"$mono_xmp"` in the last command.
On the Q3 this option requires Adobe Monochrome and skips the
local contrast adjustment. At +1 EV, use it before `--perturbed`.

Each row covers the same seven public exposures, 422,231,040 pixels,
including one portrait frame. All seven used the Adobe Standard v2
camera profile. The Lightroom Classic 16.1 references used process
15.4. Each reference repeated exactly. The table averages
the per-frame scores.

| Treatment | Mean ΔE00 | Mean frame p95 ΔE00 | Mean linear Y SSIM | Passes |
|---|---:|---:|---:|---:|
| Neutral | 0.66445 | 1.80707 | 0.999351 | 7/7 |
| Adobe Color | 0.74121 | 2.13147 | 0.999336 | 7/7 |
| Adobe Monochrome | 0.53478 | 1.80528 | 0.996309 | 7/7 |

All 189 required tiles aligned. Of 1,617 dense tiles, 1,615 aligned
and two on frame E were ambiguous. The closest p95 to the limit
was 2.95784 on frame D with Adobe Color. White clipping still differs.
On frame E, Lightroom produced 1,782,609 fully white Monochrome pixels
and RenderPairs produced none. These controlled comparisons reuse known
scenes. They add no exposures or passes to the separate offline ledger
and do not cover untouched imports or Develop edits.

A final grayscale curve cannot reproduce the white mask. In frame E,
code 65,468 alone corresponds to 1,626,063 Lightroom whites and
111,566 other pixels. Even a threshold chosen on all seven test frames
leaves 294,768 disagreements. In a separate Lightroom comparison on E,
1,710,204 pixels were already white with Clarity off. Enabling the
profile’s +8 Clarity added 72,405 white pixels and removed none.

We also tried setting a Monochrome pixel to white if all three camera
channels reached 65,535 throughout a 7 × 7 square centred on it after
bicubic lens correction. Only E and G had qualifying pixels. Every one
was white in Lightroom, but the change introduced edges inside flat
highlights and reduced Y SSIM on both frames. We rejected it.

| Frame | Whites recovered | New spurious adjacent pairs | Change in Y SSIM |
|---|---:|---:|---:|
| E | 1,039,453 | 132,384 | −0.0000074444 |
| G | 418 | 168 | −0.0000000113 |

We counted horizontal and vertical neighbours whose absolute linear Y
difference exceeded 0.001 in the render and was below 0.00025 in
Lightroom. These are net increases over the unmodified render.

For a cross-check, we ran the separate fitted Python workflow on the
portrait frame C and landscape frame E. Both neutral and Adobe Color
matched the native output on all 723,824,640 RGB16 channel values.
For the native integration tests, supply `RENDER_PAIRS`, `Q3_DNG`,
`Q3_DCP`, `Q3_COLOR_XMP` and `Q3_MONO_XMP` as local absolute paths
and run `python -m unittest -v Scripts.test_reference_render`.
For the import tests, set `Q3_V2_DCP` to Adobe Standard v2 and
supply `Q3_LOW_ISO_DNG` (ISO 100 to 500) and `Q3_HIGH_ISO_DNG`
(ISO 3200 to 12500) alongside the executable and Adobe Color XMP.
The synthetic Look tests only require the executable.

### Compare the Q3 at +1 EV

Append `--perturbed` after the optional Look. The offline renderer doubles
scene gain. It limits the highlight curve lookup to the calibrated peak of
4× while preserving the full exposure for rendering and black estimation.
Untouched imports and replay inputs stay at their original exposure.

```sh
Scripts/zig.sh render -- --q3-sdr "$raw" "$dcp" "$color_plus" "$color_xmp" --perturbed
Scripts/zig.sh render -- --q3-sdr "$raw" "$dcp" "$mono_plus" "$mono_xmp" --perturbed
```

At ISO 100 to 500, the +1 EV Monochrome comparison lifts the brighter
side of midtone edges. In a trial on sampled patches at +1 EV,
using the 0 EV gain on the dark side increased the count of pixels
with ΔE00 ≥ 3 on one frame. The +1 EV pass
keeps the same fine detail filter and leaves both endpoint masks intact.

Two Lightroom Classic 16.1 runs used the same seven 60 MP DNGs at ISO 100
to 250, including one portrait frame. Both used Adobe Standard v2 and
process 15.4. Each Adobe Look repeated exactly within each run. Five
frames repeated across runs. Two changed at all nine stages despite
identical readbacks. We scored the same native pixels against both
versions. Each row averages frame scores over the same 422,231,040 pixels.

| Treatment at +1 EV | Run | Passed / eligible | Mean ΔE00 | Mean frame p95 ΔE00 | Mean Y SSIM |
|---|---|---:|---:|---:|---:|
| Adobe Color | First | 7/7 | 0.604184 | 1.805698 | 0.999286 |
| Adobe Color | Second | 7/7 | 0.604123 | 1.805551 | 0.999286 |
| Monochrome before local contrast | First | 7/7 | 0.506601 | 1.590217 | 0.996863 |
| Adobe Monochrome | First | 7/7 | 0.463421 | 1.513715 | 0.997315 |
| Monochrome before local contrast | Second | 7/7 | 0.506474 | 1.590224 | 0.996864 |
| Adobe Monochrome | Second | 7/7 | 0.463294 | 1.513712 | 0.997316 |

To reproduce the earlier output, insert `--replay-source` before
`--perturbed` in the Monochrome command. Across both reference runs,
each scene had lower mean and p95 ΔE00, fewer pixels at ΔE00 ≥ 3,
higher Y SSIM and lower Y RMSE. Missed, reversed and spurious
gradients and mean absolute gradient error improved or tied in each
of the six brightness bands. These seven scenes informed the change.

All nine required tiles aligned on each frame. The denser check found
536 of 539 tiles at zero displacement per Look in each run. Neutral has
one +1 EV export per run. The five repeatable pairs passed, averaging
0.519702 mean ΔE00, 1.463010 frame p95 and 0.999354 Y SSIM. For each
excluded frame, an older export with matching controls reproduced one
of the two versions exactly. Both separate neutral checks passed.

On those five stable frames we also measured the change from neutral
over 301,593,600 pixels. The RMS error in the Adobe Color Lab change
fell from 2.45408 with no Look to 0.38272 with the Look. For Monochrome
the lightness error fell from 2.54247 to 0.94645. Of 189,149,227 Lightroom
lightness changes larger than one L* unit, 4,157,346 reversed direction.
The change-from-neutral measurements used the original Monochrome
output without the profile’s local contrast.

In the first run we also doubled scene gain while holding the highlight
curve at 0 EV. Advancing the curve reduced white disagreements from
4,010,310 to 748,305 for Adobe Color and from 3,893,376 to 665,941 for
Monochrome. It missed 618,821 fewer luminance changes in Adobe Color and
1,054,123 fewer in Monochrome over 844,351,088 adjacent pairs per Look.
Adobe Color missed 326 more colour changes. Monochrome mean ΔE00 fell
from 0.521960 to 0.506601, but its average p95 rose from 1.588118 to
1.590217 and Y SSIM fell from 0.996869 to 0.996863. The last frame had
higher mean error with both Looks. The seven files differ from those
in the earlier 0 EV table.

### Compare a Q3 untouched import

Use the same supported full-size DNG, local Adobe Standard or Adobe
Standard v2 camera profile and fixed Adobe Color XMP as the
[controlled SDR comparison](#render-a-q3-sdr-comparison). Choose a new
TIFF destination. The camera profile and Look stay on this Mac.

```sh
Scripts/zig.sh render -- --q3-import "$raw" "$dcp" .build/q3-import.tif "$color_xmp"
.build/metrics-env/bin/python Scripts/reference_score.py .build/q3-import.tif "$imported" "$imported_repeat" --gradients
```

Only the scoring command needs the two Lightroom exports. Compare against
untouched import, with sharpening 40 and colour noise reduction 25.
Keep the zero-detail Adobe Color control separate. This command does
not apply Develop edits or change how the desktop app opens a DNG.

The renderer reads EXIF ISO from the original. Above ISO 800 it
[filters camera colour](#filter-high-iso-q3-imports-in-camera-space)
after correcting the lens and estimating black. This step is separate
from the scene colour filter before the Look. The scene filter
caps its response at ISO 500 and uses the ISO 100 response below 100.
Missing ISO, zero, the 65535 sentinel and non-unit DNG BaselineSharpness are unsupported. As in the
[offline Q3 experiment](#preserve-colour-when-sharpening-a-q3-import),
the colour pass preserves rendered lightness. Sharpening then changes
lightness while retaining D50 a* and b* from the filtered image. The
workers read seven extra rows on either side for colour filtering and two
for sharpening where available. With Adobe Standard v2 at ISO 100 to
500, the [detail pass](#compare-native-q3-import-detail) reads two
more rows. With the original Adobe Standard profile the command still
uses the earlier sharpening path.

Before enabling detail, we used the same seven public Q3 exposures as the SDR controls, at
ISO 100 to 500. Each row covers 422,231,040 pixels. The table averages
frame scores against the untouched Lightroom Classic 16.1 exports at
process version 15.4.

| Response | Mean ΔE00 | Mean frame p95 ΔE00 | Mean linear Y SSIM | Passes |
|---|---:|---:|---:|---:|
| Measured ramp, offline | 0.85287 | 2.34472 | 0.997209 | 6/7 |
| Fitted curve, native | 0.85303 | 2.34478 | 0.997208 | 6/7 |

All seven native imports repeated exactly, as did the Lightroom
references. All 63 required tiles aligned and 538 of 539 dense tiles
aligned. One dense tile on E was ambiguous. The portrait C and
landscapes D and E matched the separate fitted workflow on all
542,868,480 RGB16 channel values. Both response curves miss D. Its native mean was 1.05074 and
p95 was 3.42094. These repeated comparisons add no new camera passes.

To isolate the final step, run `Scripts/import_detail.py` with
`--stage sharpen-lightness` on Lightroom’s [Q3 colour-only control](#separate-the-two-detail-controls-on-the-q3)
with sharpening 0 and colour noise reduction 25. Score against the
paired untouched imports. Mean ΔE00 fell to
0.30956 on D and 0.23935 on E. Both passed. These two checks use
Lightroom pixels as input. They show how the last step performs when
the preceding colour and noise reduction stages already match.

As a separate diagnostic, we subtracted the Lightroom colour-only Lab
values from the corresponding untouched ones and added that difference
to the fitted renderer’s colour-only Lab output. We calculated ΔE00
directly in Lab without re-encoding. Even with this exact reference
change, p95 on D was 3.14222, above the target of 3. On E it was
2.66430. This isolates the residual before sharpening without assuming
that Lightroom processes the controls in this order.

We also tested scaling both chroma components by
`(L_after + 16) / (L_before + 16)` using the fitted renderer’s own
lightness before and after sharpening. Even choosing the lowest ΔE00
at each pixel from 0%, 25%, 50%, 75% and 100% of that adjustment after
RGB16 conversion left D at 1.02154 mean and 3.32312 p95. That choice
uses the reference image. None of these adjustments runs on export.

#### Separate the three Q3 import errors

Use the same D and E [detail controls](#separate-the-two-detail-controls-on-the-q3).
For each exposure make three full-size fitted renders with the same
[relative sensor input](#test-relative-interpolation-on-the-q3), camera
profile, warp and Adobe Color Look. In the offline workflow use
`--fitted-tone` in place of the measured ramp.

1. Render without `--import-iso` or `--import-detail`. Pair this with
   Lightroom sharpening 0 and colour noise reduction 0.
2. Add only `--import-iso` with the recorded ISO. Pair with 0 and 25.
3. Apply `sharpen-lightness` to the second render. Pair with 40 and 25.

In D50 Lab, subtract the matching Lightroom image from each render to
get three signed residuals. The first is the base error. Subtract
consecutive residuals to get the errors in the colour noise reduction
and sharpening changes. Together the three terms reconstruct the final
residual. To test a term alone, add it to Lightroom’s 40/25 Lab image
and measure ΔE00 against that same image without converting back to RGB.

| Terms retained | D mean | D p95 | E mean | E p95 |
|---|---:|---:|---:|---:|
| Base only | 0.95987 | 3.14065 | 0.88536 | 2.76513 |
| Colour noise reduction only | 1.00763 | 3.22955 | 0.88455 | 2.76720 |
| Sharpening only | 0.33289 | 1.39578 | 0.25618 | 1.11883 |
| Base and colour noise reduction | 0.98706 | 3.14222 | 0.89129 | 2.66430 |
| All three | 1.05074 | 3.42094 | 0.94540 | 2.86977 |

Each row covers 60,318,720 pixels per frame. The base and noise
reduction errors partly cancel. Their mean dot product in the
(`a*`, `b*`) plane was −1.614 on D and −1.245 on E. Check the combined
result whenever either stage changes. The sharpening-only row
transfers the existing Lab change. The earlier sharpening test
instead reruns the filter on Lightroom’s colour-only image.

### Render without a Lightroom capture

The offline renderer can use a fitted SDR curve for a profile without an explicit tone curve. For a supported 60 MP Q3, point `raw` at the original DNG and `dcp` at a matching local camera profile. Use fresh destinations. This produces a tagged 16-bit sRGB TIFF without a reference TIFF, catalogue, chart capture or LibRaw. The app still uses Apple RAW. Silvergrain does not bundle third-party camera profiles.

```sh
py=.build/metrics-env/bin/python
frame=.build/q3-local
.build/toolchain/bin/python-zig run Zig/q3_render.zig -OReleaseSafe -- "$raw" "$frame"
"$py" Scripts/profile_render.py "$frame" "$dcp" .build/q3-local.tif --reference-dng "$raw" \
  --fitted-tone --camera-warp --bicubic --auto-black --patch-shoulder --early-shoulder --recover-green
```

Choose either `--fitted-tone` or `--measured-tone` at the tone stage. Both require default black rendering and a missing profile curve. Omit both to retain the existing rendering of a profile with its own curve. The optional `--prophoto-reference` still supplies dimensions and a validated ICC for scoring in ProPhoto. The fitted curve replaces only the synthetic ramp. Other inputs such as a ZR calibration conversion or an Adobe Color Look remain separate.

The fit uses paired synthetic identity and default neutral ramps at process 15.4. Fit cubic Hermite values and shared slopes by least squares at even sample indices, with the endpoints pinned to black and white. The 12 knots concentrate on the toe. No camera scenes enter the fit. Across all 4,097 linear samples the maximum absolute luminance difference from the measured response was 0.000088. The curve is strictly increasing.

At [b2b9310](https://github.com/paulbalaji/silvergrain/commit/b2b9310182ae31c6156a8a6a1aa40f04aeaa9795), replacing the measured response preserved all 48 individual pass or fail decisions. Each row counts full-resolution comparisons. The last three columns give the largest absolute change on any one frame. Mean error rose slightly in aggregate. Keep using the measured curve for controlled experiments.

| Treatment | Passed with measured curve | Passed with fit | Largest change in mean ΔE00 | Largest change in p95 ΔE00 | Largest change in Y SSIM |
|---|---:|---:|---:|---:|---:|
| Neutral | 13/18 | 13/18 | 0.00131 | 0.00152 | 0.000010 |
| Adobe Color | 9/14 | 9/14 | 0.00103 | 0.00075 | 0.000005 |
| Untouched import | 7/16 | 7/16 | 0.00043 | 0.00045 | 0.000005 |

Neutral includes seven Q3, six lossless ZR, two R6 Mark III and one each from the 5D Mark IV, GR III and α7 IV. The controlled Look covers Q3, five ZR and both R6 Mark III scenes. Untouched import excludes both R6 Mark III references because Lightroom repeats differed. This public set excludes the iPhone 18 Pro. These are offline results with local profiles and the directional decoder for Q3 and ZR. They do not measure Develop edits.

### Separate automatic black from the default tone curve

The combined grey ramp measures output brightness along the neutral axis.
It cannot tell us how to place the middle channel of a coloured pixel.
[Generate four synthetic controls](../Scripts/tone_order.py) with identical
mosaics. Use a fresh output directory and set `base` to the original
[SilvergrainReference run](reference-rendering.md#reuse-the-silvergrain-catalogue).

```sh
py=.build/metrics-env/bin/python
run=.build/tone-order
"$py" Scripts/tone_order.py prepare "$run" --reuse-catalogue "$base" --lightroom 16.1 --process 15.4
# Run SilvergrainReference once in the dedicated catalogue.
"$py" Scripts/tone_order.py measure "$run"
```

The four embedded profiles switch automatic black and the default tone
curve on and off independently. The off settings use no automatic black
and a linear tone curve respectively. All four controlled zero-EV exports
repeated exactly on Lightroom Classic 16.1 build 202612111216, process
15.4. Take the median RGB16 value in the central 12×12 pixels of each
32×32 patch. Of 1,152 patches, 712 had all three input channels within
the 1,530 measured grey ramp samples. Exclude the other 440 to avoid
extrapolation.

With only automatic black enabled, applying its measured ramp to each
linear ProPhoto channel gave mean ΔE00 0.00796. Mapping just the minimum
and maximum while preserving the middle channel’s relative position
gave 0.02959. For the fit below, let `x` be an input channel and solve
`x = (1 − b)z + b(1 − max(1 − √(2z), 0)²)` for the output `z`. We estimated
`b = 0.005` from the bright half of the grey ramp.

With both settings enabled, first supply the measured output minimum
and maximum for each patch. This isolates the middle channel. On the
661 patches where both orders stay within the measured ramp, mapping
each input channel through the black ramp before computing its relative
position gave mean ΔE00 0.00584. Applying the same ramp to the tone-only
output before computing that position gave 0.01098.

| Output extremes for 712 patches | Fraction from | Mean ΔE00 | p95 ΔE00 | Maximum RGB16 error (codes) |
|---|---|---:|---:|---:|
| Measured patch | Input | 0.03044 | 0.13853 | 159 |
| Measured patch | Fitted black | 0.00560 | 0.02379 | 8 |
| Combined grey ramp | Input | 0.25848 | 1.25317 | 7,727 |
| Combined grey ramp | Fitted black | 0.25628 | 1.24439 | 7,727 |

The fitted black response improves the middle channel. The largest
error remains in the predicted extremes. These synthetic comparisons
isolate the default profile response. They do not establish camera,
Adobe Color or Adobe Monochrome parity.

We tried the fitted fraction between the Adobe Color table and the
final Look curve on four high ISO Q3 exposures (Q6, H1, H4 and H5).
For each exposure, 512 sampled 32×32 interiors matched the existing
full render exactly before the change. The candidate reduced mean
ΔE00 on all four samples, but p95 rose on three. H4 also lost 71
more individual colour transitions. We kept the renderer unchanged.

#### Measure the darkest export levels

The `shadows` report uses the four repeated neutral exports. All
8,680,748 channel samples at or below RGB16 code 2,075 lay on the
same 132 levels, starting at 0, 32, 64, 95 and 126. Even the identity
profile showed these steps. They can change the apparent black response
when reading back an export.

To reproduce the levels, take linear inputs `i/65535` for integers
0 through 131. Join a slope of 32 at zero to `x^(1/1.8)` at
`x = 2^(-10.25)` with a cubic Hermite segment. Round the result to
RGB16. This is an empirical model of the exported codes. Keep using
the embedded ICC gamma of 461/256 to score render differences.

For the 1,154 patch channels in that range on the identity export,
predict the black-only export with the same fitted black function as
above. The first row decodes and encodes with the ICC gamma. The second
recovers the linear index and rounds the black response to a linear
index before looking up the output code.

| Method | Mean absolute error (codes) | p95 (codes) | Maximum (codes) | Zero disagreements (channels) |
|---|---:|---:|---:|---:|
| ICC gamma | 46.48 | 114 | 121 | 49 |
| Measured levels | 8.15 | 30 | 32 | 0 |

We checked 24 additional controlled exports from public RAWs with
exact Lightroom repeats. We used Adobe Color and Adobe Monochrome
on one Q3 frame at zero EV, one frame each from the R6 Mark III,
ZR, 5D Mark IV, α7 IV and GR III at +1 EV, and three iPhone 18 Pro
linear DNGs at both exposures. All 18,891,782 channel samples through
code 2,075 matched the same levels. Three of the iPhone +1 EV exports
contained no samples in that range. This checks the exported codes
only. Requantising a Q3 Adobe Color render increased false colour
transitions on a high ISO sample, so we kept the RGB16 writer unchanged.

We extended this check across the full RGB16 range in Lightroom
Classic 16.1, process 15.4. For each curve, evaluate all 65,536 linear
inputs `i/65535`, multiply by 65,535 and round to the nearest integer.
Count individual channel samples outside that set of codes. We used
full-size ProPhoto RGB16 exports of 23 public GR III frames with
controlled Adobe Standard and Adobe Color at 0 and +1 EV. Each of the
four groups of 23 exports contained the same 51,566 distinct codes.

| Encoding curve | Samples outside the set (of 6,624,000,000) |
|---|---:|
| Inverse ICC transfer curve `x^(256/461)` | 2,751,403,384 |
| `x^(1/1.8)` | 90,939,735 |
| `x^(1/1.8)` with the cubic shadow segment | 3,585,873 |

The cubic model missed 24 distinct codes and predicted 24 others,
each one level away. We repeated the four settings on one public
frame from each of the other six required cameras. All 2,743,400,448
channel samples fell in the observed GR III set, including 1,434,641
outside the cubic model. Every code above 31,212 occurred in the GR III
exports. A histogram alone cannot identify the linear input for each
output or establish pixel accuracy.

The tone-only profile gives a separate estimate of the slope at black.
Use the 233 patches with all three identity indices below 64. Fit the
tone-only indices against the identity indices through the origin with
equal weight per channel. The slope was 0.79928. At +1 EV the same
test gave 0.80149 on 131 patches. The +1 EV controls lack repeats.

#### Test an alternative default tone response

For a controlled neutral or Adobe Color comparison, try `--stage colour-tone`
with `--fitted-tone` or `--measured-tone`. Keep the input and all other
settings fixed. This optional [Zig stage](../Zig/colour_tone.zig) runs
in the offline camera-space probe. It leaves the default `tone` stage,
import, Monochrome, RenderPairs and desktop rendering unchanged.

For controlled neutral with `--fitted-tone` and no `--auto-black`,
use the rounded slope 0.8 times the fitted black response on each
channel while the brightest input is at or below 1/256. Blend the
whole pixel back to the inset estimate below with a cubic smoothstep
from peak 1/256 to 1/128. Evaluating the dark response directly avoids
a reversal in the weakest channel when interpolating sparse ramp
samples. A measured curve, a scene black estimate or a separate
enhanced Look keeps the previous response.

With equal white-balance gains and no separate highlight treatment,
the same fitted neutral probe also adjusts camera samples before the
matrix. For a channel `x`, use weight `max(0, (4x − 1)/3)²`. Lift the
weaker red or blue toward the stronger by that fraction of the gap.
Then lift green toward the adjusted red-blue mean using green’s own
weight, only if green lies below the mean. This leaves greys and the
strongest channel unchanged. Unequal gains need separate calibration.

The grey ramp already includes automatic black. Apply the fitted black
response above to the input channels, then sort them as `l ≤ m ≤ h`.
For grey in the inset estimate, use the original combined response directly. Otherwise let
`t = (m − l)/(h − l)` and `w = t(1 − t)/2`. Sample at
`l + w(h − m)` and `h − w(m − l)`. Undo the fitted black response at
each sample before looking it up on the combined ramp. Extend the line
between the two results back to `l` and `h`. Clip those outputs to the
unit interval, then restore the middle channel at fraction `t`.
This construction estimates the output range from the input colour.
It uses no Lightroom output channels at render time.

Run `"$py" Scripts/tone_order.py measure "$run" --render` on the same
capture. The `camera_patches` comparison uses all 1,152 patches, including
the 440 outside the measured range above. It takes an RGGB cell at each
patch centre, removes the pedestal and sends the scaled camera RGB16
samples through the embedded profile and the built-in fitted ramp. Each
patch counts once per endpoint if the renders disagree on whether any
channel reaches that endpoint.

| Metric across all 1,152 synthetic patches | `tone` | `colour-tone` |
|---|---:|---:|
| Mean ΔE00 | 0.29810 | 0.07779 |
| p95 ΔE00 | 1.11784 | 0.23914 |
| Maximum RGB16 error (codes) | 7,717 | 329 |
| Black disagreements (patches) | 67 | 59 |
| White disagreements (patches) | 9 | 0 |

Refining the shadows alone reduced mean ΔE00 from 0.14981 to
0.12373 and p95 from 0.45954 to 0.35409. The highlight adjustment
then reduced the maximum from 2,392 codes to 329. Both steps preserved
the endpoint counts.

On 11 separate Q3 synthetic charts of 384 patches each, the shadow
fit improved mean ΔE00 on seven white balances and two dark clipping
charts. Two brighter clipping charts were unchanged. No chart had a
higher p95, maximum code error or endpoint disagreement count.
The highlight change left all 11 outputs identical.

Use the remaining Q3 chart with equal gains without the patch shoulder,
which requires a peak gain of at least 1.5. Adding the highlight step
reduced mean ΔE00 from 0.33693 to 0.09845, p95 from 1.83187 to 0.21344
and maximum error from 2,278 to 214 codes over 384 patches. White
disagreements fell from 5 to 4. Using the same threshold at unequal
gains increased error at several white balances.

These patches informed the model. An earlier experimental application
of the original colour fit in the Q3 Adobe Color path improved sampled mean ΔE00 and
linear Y SSIM on Q6, H1, H4 and H5. Each sample covered 768 interiors
of 32×32 pixels. Three p95 values rose and all four samples missed
more individual colour transitions.

Two low ISO Q3 Adobe Color comparisons passed with either response.
At full resolution, mean ΔE00 rose from 0.66982 to 0.69841 on Q1
and from 0.96580 to 0.96581 on Q4. Black disagreements increased
from 38,710 to 49,310 and from 3,643 to 4,129 respectively.
Both comparisons used the experimental Q3 sensor path, with 9 primary
and 77 additional tiles aligned per frame. Keep the alternative separate
from the default renderer.

#### Check the early shoulder at unequal white balances

With fitted neutral `colour-tone`, combine `--patch-shoulder`,
`--early-shoulder` and `--recover-green`. For unit green gain and
a larger red or blue gain, measure the channel gaps after white
balance. Measure proximity to sensor white before white balance.
Use the same sequence of lifts as above with a sensor threshold of
0.35. Blend the result back to spatial green recovery with a cubic
smoothstep as the brightest balanced channel rises from 1 to 1.5.
Multiply the contribution of the new estimate by `max(0, 2/gain − 1)`,
where gain includes the profile exposure offset. Only the spatial
estimate can supply values above sensor white. This limit prevents
the fade from darkening a clipped channel as the others rise.

The comparison uses synthetic Q3 Bayer patches, Adobe Standard v2
and the fitted neutral response. Remove the 512 pedestal, scale by
65535/15871 and repeat each camera sample over a 3×3 square. Compare
its centre with the per-channel median in the central 24×24 Lightroom
pixels of each 64×64 tile. All eight validation charts repeated exactly
at 0 EV. Each chart contains 192 random sensor colours and 192 colours
with balanced peaks running from 0.3 to 1.6 before sensor clipping.

| Metric across 3,072 validation patches | Spatial recovery | Blended recovery |
|---|---:|---:|
| Mean ΔE00 | 1.24228 | 1.11724 |
| p95 ΔE00 | 3.96626 | 3.95639 |
| Maximum RGB16 error (codes) | 10,105 | 10,105 |
| Mean absolute RGB16 error (codes) | 544.38 | 521.13 |
| ΔE00 ≥ 3 (patches) | 299 | 263 |
| Black disagreements (patches) | 1 | 1 |
| White disagreements (patches) | 224 | 223 |

Mean ΔE00 fell on all eight charts. No chart regressed on any
listed measure. Earlier tests without the fade added clipped whites.
The final clipping limit came from a separate rising-input test.
Of the eight validation charts, four stay within the calibrated gain
range when doubling exposure. The probe produced identical pixels
before and after the change on all four. This checks the bypass at
+1 EV. The Lightroom slider exports lack repeats for those four charts.

### Separate Q3 camera calibration from the profile look

We froze the Q3 sensor method after four development scenes and added three [public DNGs](https://www.photographyblog.com/reviews/leica_q3_review). Two of the three passed neutral, Adobe Color and untouched import. The other missed neutral p95 at 3.200. Of its pixels at or above ΔE00 3, 93.36% touched a luminance step of at least 5 L* in one of four axial directions. One extra registration tile was ambiguous. All nine required tiles aligned on each frame.

The following neutral comparison keeps the measured curve, black estimate, warp, shoulder and green recovery fixed across all seven scenes. The dual-illuminant correction and the camera profile’s LookTable interact. The separately selected Adobe Color Look is absent throughout. The embedded row uses the DNG matrices adapted to D50 in the same pipeline. The remaining rows use the local Adobe Standard v2 matrices.

| Colour stages | Mean ΔE00 | Mean p95 ΔE00 | Mean Y SSIM | Passed |
|---|---:|---:|---:|---:|
| Embedded matrices | 2.663 | 5.784 | 0.99485 | 0/7 |
| Profile matrices | 1.375 | 3.212 | 0.99802 | 2/7 |
| Profile matrices and HueSatMap | 1.344 | 3.243 | 0.99853 | 1/7 |
| Profile matrices and LookTable | 1.712 | 3.542 | 0.99825 | 0/7 |
| Profile matrices and both tables | 0.821 | 2.427 | 0.99912 | 5/7 |

## Run the camera-space probe

Use a local RAW and a matching, lawfully available standalone DCP. Nothing is installed in the app. The optional C++ adapter reads the [LibRaw](https://www.libraw.org/docs/API-datastruct-eng.html) buffer before colour conversion. Build the [tested revision](https://github.com/LibRaw/LibRaw/blob/2dba47617082c23ac149d4840457c468f0f5e632/Changelog.txt) on Apple Silicon with the repository’s Zig toolchain and Xcode command-line tools.

```sh
git clone https://github.com/LibRaw/LibRaw.git .build/LibRaw
git -C .build/LibRaw checkout --detach 2dba47617082c23ac149d4840457c468f0f5e632
make -C .build/LibRaw -f Makefile.dist library CXX=clang++
LIBRAW_ROOT="$PWD/.build/LibRaw" Scripts/profile-probe.sh Frame.dng Camera.dcp 5000
```

Use `auto` to estimate the illuminant from camera neutral and the profile colour matrices, or supply the temperature in kelvin. It only weights the two calibrations in reciprocal temperature. The as-shot camera multipliers still determine neutral. The probe samples up to 65,536 positions and emits counts for each table changing a channel by more than 1e-7, plus the mean absolute channel change from matrix-only RGB on a 0–1 scale. This measures table activity. It gives no accuracy score against another renderer.

Exit codes distinguish unreadable or unrecognised profiles (1), wrong camera (2), unsupported pipeline (3) and input or decode errors (4). The supported path assumes a three-colour SDR mosaic, unity analog balance, identity camera calibration and matching forward matrices. It omits baseline exposure, custom tone curves, separate XMP looks and lens processing. Never apply a camera-space matrix to Core Image’s developed RGB. The [reference renderer task](https://github.com/paulbalaji/silvergrain/issues/107) tracks the missing stages.

The Zig reader accepts SDR profiles that reach white before the final input, consistent with the DNG SDK curve validator. Of 4,451 local DCP files, 4,413 parsed after this change (4,312 previously). The same 30 dynamic range and 8 matrix cases remain unsupported. Parsing a profile establishes neither camera compatibility nor a match to a rendered look.

## Render camera profile stages

For a full-frame experiment, use the LibRaw build above and the [comparison environment](../README.md#compare-with-lightroom-locally). Use a fresh output directory and new filenames. Keep the original, DCP, settings and references local.

```sh
LIBRAW_ROOT="$PWD/.build/LibRaw" Scripts/profile-probe.sh Frame.ARW Camera.dcp auto --output .build/camera-frame
.build/metrics-env/bin/python Scripts/profile_render.py .build/camera-frame Camera.dcp .build/matrix.npy --stage matrix
.build/metrics-env/bin/python Scripts/profile_render.py .build/camera-frame Camera.dcp .build/profile.tif --stage tone --reference-dng Frame.dng
.build/metrics-env/bin/python Scripts/registration.py .build/profile.tif Reference.tif
```

The adapter writes demosaiced, unbalanced RGB16 little-endian triples to `camera.bin` and frame metadata to `meta.json`. It requires a rectangular Bayer mosaic and a common post-black scale. For the tested EOS 5D Mark IV standard and Dual Pixel lossless CR2 layouts it subtracts each RGBG site’s own black level. Other paths require a common level. It checks the measured channel of each sample against the unpacked mosaic. Allow six bytes per active pixel plus space for outputs.

For a mosaic DNG with a single full-area RGB GainMap in OpcodeList3, add `--dng-gain-map --reference-dng Frame.dng` using the original DNG passed to the probe. The offline renderer interpolates the shading correction at sensor pixel centres before crop, rotation and colour processing. It leaves `camera.bin` unchanged. Use the same command without `--dng-gain-map` as a control. This experiment requires unit pixel strides and matching active bounds, crop and white level. It excludes other opcodes, lens corrections and linear RGB DNGs. It does not change the app renderer.

Check endpoint disagreement as well as colour error. Shading can lift a channel above white after white balance. Compare a second run with `--preserve-highlights` when the profile supports it. The SDR shoulder can keep these steps distinct, but it cannot recover values already clipped in the sensor or the RGB16 gain pass.

The stages are cumulative. The [DNG SDK rendering sequence](https://android.googlesource.com/platform/external/dng_sdk/+/de700ad461e35af50b28b861943a0b0753b10929/source/dng_render.cpp) provides a reference for ordering. Use the same crop and calibration options for all stages in a comparison.

| Stage | Operation |
| --- | --- |
| `matrix` | Clip to camera white, balance the channels and transform through the forward matrix into linear ProPhoto RGB. |
| `map` | Interpolate and apply the illuminant-dependent profile HueSat maps. |
| `look` | Apply positive combined baseline and profile exposure gain, then the profile LookTable. |
| `tone` | Apply negative exposure compensation and the profile tone curve while preserving hue. Missing curves use identity. |
| `colour-tone` | [Compare a colour-dependent response](#test-an-alternative-default-tone-response) in place of the standard tone stage. Requires a fitted or measured ramp, no profile curve and default black rendering. |

The renderer crops and orients the image. A `.npy` file stores linear ProPhoto float32 values. A `.tif` file defaults to 16-bit sRGB with an embedded ICC profile. Use `--prophoto-reference` for the same-size, upright ProPhoto RGB16 target. The renderer checks its dimensions and ICC profile and uses the profile for encoding. The JSON summary records the selected calibration and profile features. The app does not load this renderer or bundle camera profiles.

Use `--reference-dng` only with a lossless mosaic conversion of **the same exposure**. The reader checks model, orientation, dimensions, neutral and levels but cannot establish identity. It takes the default crop and baseline EV from the DNG, adjusts the white scale after demosaicing and supports unity analog balance with constant positive diagonal camera calibration. Matching calibration signatures permit correction of the neutral for illuminant estimation. With no DNG the renderer uses the adapter crop, identity calibration and zero baseline unless given `--baseline` in EV. Use `--kelvin` to override illuminant estimation.

The default diagnostic omits a fallback curve, enhanced XMP Look, lens warp, sharpening and noise reduction. Compare only accepted profile requests. Confirm the baseline by repeating it. Check geometry first on full-size sRGB16 TIFFs. The nine tiles in `registration.py` measure local displacement in pixels, positive right and down for the candidate. A null offset means the match could not be trusted. The script never shifts the image. Exclude misregistered pairs from colour fitting.

## Isolate an enhanced Look

Use a matching DCP and a local, fixed-amount SDR colour Look XMP. The tools use local profile files only. The reader supports v1 linear 36 × 16 × 16 HSV tables, a composite point curve, and identity channel curves. Inspection can report extra slider edits or monochrome conversion. The rendering experiment rejects them. The app continues to report unsupported profiles.

Set `base` to the original [SilvergrainReference run](reference-rendering.md#reuse-the-silvergrain-catalogue), `raw` to a Q3 DNG, `dcp` to its Adobe Standard v2 profile and `look` to the Adobe Color XMP. Use new output directories. Run each generated Lightroom script once and wait for its `complete` marker before installing the next.

```sh
py=.build/metrics-env/bin/python
"$py" Scripts/enhanced_profile.py "$look"
"$py" Scripts/baseline_controls.py .build/charts
"$py" Scripts/reference_capture.py .build/ramp --lightroom 16.1 --process 15.4 --reuse-catalogue "$base" \
  --frame .build/charts/chart/Identity0.dng 'SG Identity0' --frame .build/charts/chart/Default0.dng 'SG Default0'
"$py" Scripts/reference_capture.py .build/paired --lightroom 16.1 --process 15.4 --reuse-catalogue "$base" \
  --look-pair 'Adobe Color' --frame "$raw" 'Adobe Standard v2'
"$py" Scripts/look_replay.py .build/paired "$look" .build/ramp
```

**Look alone.** By default the capture keeps the named Look already on import and zeroes the listed [neutral controls](reference-rendering.md#capture-two-baselines). It then clears the Look for the neutral export. Verify the local file separately. Lightroom readback matches by display name and the report records the local XMP digest. The same build and process must supply the calibration. The replay starts with Lightroom neutral pixels, approximately inverts the measured default response, applies the HSV table, restores that response and evaluates the XMP spline on the RGB extremes using the sRGB transfer function. Primaries remain ProPhoto. Clipping cannot be inverted. This is a tested hypothesis about the difference between two exports.

To isolate the Look with the fitted SDR response used by RenderPairs,
replace the ramp directory with `--fitted-tone`. This skips the calibration
capture. Keep the same neutral and Look exports for both replays.

```sh
"$py" Scripts/look_replay.py .build/paired "$look" --fitted-tone
```

Repeat with `--neutral` and one Silvergrain neutral TIFF per frame, in capture
order. A smaller error with the Lightroom neutral points to differences
before the Look or in spatial processing. The replay cannot separate those
causes. Use `--look-plus-one` only with a matching +1 EV Look capture.
Neither replay measures untouched import or Develop.

When the import uses Apple ProRaw, add `--color "$look"` to the capture
command to apply the local Adobe Color profile to the controlled pair.
The [iPhone comparison](reference-rendering.md#compare-iphone-18-pro-linear-dngs)
uses Adobe Standard. The replay checks the supplied profile digest
against the one recorded at capture.

**From the RAW.** Use the local [LibRaw build](#run-the-camera-space-probe). Remove `--dht` for the default demosaic control. The adapter verifies the measured mosaic channel at every pixel. `--camera-warp` applies one supported three-plane radial warp in upright camera RGB before white balance and colour mixing. Use the exact DNG supplied to the probe.

```sh
raw=.build/paired/inputs/Frame001.dng
ref=.build/paired/look/Frame001.tif
LIBRAW_ROOT="$PWD/.build/LibRaw" Scripts/profile-probe.sh "$raw" "$dcp" auto --output .build/dht --dht
"$py" Scripts/profile_render.py .build/dht "$dcp" .build/colour.tif --reference-dng "$raw" \
  --camera-warp --measured-tone .build/ramp --enhanced-profile "$look" --prophoto-reference "$ref"
"$py" Scripts/reference_score.py .build/colour.tif "$ref" .build/paired/look_repeat/Frame001.tif
```

Compare without `--enhanced-profile` against both the same Look target and the neutral control. The Look experiment requires nonnegative total EV or explicit `--linear-gain` for a negative offset, a matching profile name (Adobe Standard also accepts Adobe Standard v2) and the measured response. Separately test `--preserve-highlights` with unit reference scale and nonnegative total EV. This carries signed and above-white values through the DCP tables, then compresses peaks above 0.5 before the enhanced table and measured tone. It cannot reconstruct missing sensor samples. Compare fine detail on the original clipped mask, since a shoulder alone can turn a clipped plateau into a darker plateau.

**Synthetic controls.** Run `Scripts/profile_ramps.py prepare .build/scales --lightroom 16.1 --process 15.4 --reuse-catalogue "$base"` with the same Python environment. After capture, run `Scripts/profile_ramps.py compare .build/scales`. Compare four constant-hue bands at three map strengths and two baseline exposures. The Zig control starts from the analytic signal, bypassing demosaic and mosaic quantisation. Check ceiling columns, distinct late codes and late slope alongside linear peak error. Keep negative baseline results separate from Develop exposure.

### Render Monochrome from camera samples

The offline renderer accepts a local Adobe Monochrome XMP with a
matching Adobe Standard or Adobe Standard v2 DCP. The Zig renderer
applies the Look table before the tone response and the Look point
curve afterwards. Project the result onto linear ProPhoto Y, then
encode one value for all three channels. This avoids rounding a
neutral TIFF and inverting its tone response in the replay test.

For the public GR III control, supply the original DNG, a matching
DCP, the local XMP and fresh output paths. With the fitted curve this
writes an upright sRGB16 TIFF without a Lightroom capture.

```sh
py=.build/metrics-env/bin/python
LIBRAW_ROOT="$libraw" Scripts/profile-probe.sh "$raw" "$dcp" auto --output "$frame" --gr3-directional
"$py" Scripts/profile_render.py "$frame" "$dcp" "$output" --reference-dng "$raw" \
  --linear-gain --auto-black --fitted-tone --monochrome-profile "$mono_xmp"
```

For wide-gamut scoring add `--prophoto-reference "$reference"` with
the matching dimensions. Use `--measured-tone "$ramp"` in place of
`--fitted-tone` to compare with the chart response. For other cameras
retain the tested neutral settings, replacing any `--enhanced-profile`
argument with `--monochrome-profile`. The two options are exclusive.
A Monochrome request rejects import detail and ISO filtering. The
report records the local Look digest and the omitted Clarity +8.
B&W Mix stays at zero. This experiment leaves the app unchanged.

**Direct fitted response.** We scored the full-size ProPhoto RGB16
outputs against Lightroom Classic 16.1, process 15.4. These are seven
exposures from six bodies. Six are from the [Monochrome replay
study](reference-rendering.md#controlled-monochrome-measurements).
The additional Dual Pixel exposure uses the +0.35 EV estimate from
the standard CR2 on the same shoot. These results test direct export
on existing controls. They do not expand the 18-scene benchmark.

| Original | Pixels | Mean ΔE00 | p95 ΔE00 | Linear Y SSIM |
| --- | ---: | ---: | ---: | ---: |
| GR III | 24,000,000 | 0.40607 | 1.11036 | 0.996357 |
| ZR 5 | 24,385,536 | 0.68586 | 2.02212 | 0.993188 |
| Q3 B | 60,318,720 | 0.59692 | 2.11322 | 0.995026 |
| 5D Mark IV | 30,105,600 | 0.64828 | 1.78938 | 0.994965 |
| 5D Mark IV Dual Pixel | 30,105,600 | 0.47130 | 1.13254 | 0.996054 |
| α7 IV | 32,741,376 | 0.55549 | 1.34454 | 0.996047 |
| R6 Mark III A | 32,294,400 | 0.40546 | 1.45503 | 0.997371 |

We used the GR III command above and the [5D IV settings](#check-the-5d-mark-iv-dual-pixel-primary-image)
with the fitted curve for both CR2s. For the other four, enable
`--patch-shoulder --early-shoulder --recover-green` and supply the
matching DNG to `--reference-dng`. Use the original DNG on Q3 and
the converted DNG for calibration on the other three.

| Camera | Probe | Additional renderer options |
| --- | --- | --- |
| ZR | `--zr-directional` | `--lens-source "$raw" --nikon-vignette` |
| Q3 | [Q3 sensor export](#render-without-a-lightroom-capture) | `--camera-warp --bicubic --auto-black` |
| α7 IV | `--a7iv-directional` | `--lens-source "$raw" --auto-black` |
| R6 Mark III | `--dht-dcb --canon-levels` | `--camera-warp --bicubic --auto-black --cross-chroma --green-detail` |

Each Lightroom reference repeated exactly. All nine required and 77
supplementary tiles per exposure aligned. We also exported all seven
as sRGB16 with the fitted response and no reference TIFF. All channels
were equal at every pixel in both formats. On the GR III and both CR2s
the sRGB pixels repeated exactly. The ICC creation timestamps changed.
The sRGB checks verify delivery only. This comparison has no iPhone
18 Pro Lightroom pair.

## Test sensor levels and highlight compression

These switches affect only the offline probe. Keep the isolated Adobe Color replay unchanged and score controlled neutral first. Use the same Lightroom build, process and ramp. Compare the combined Look separately. Neither test measures untouched import.

**Canon R6 Mark III paired probe.** For the earlier LibRaw comparison, convert a copy of the same CR3 to a lossless mosaic DNG in the dedicated catalogue. Verify identical sensor samples and physical crop before pairing. Keep the native CR3 as the pixel source. The DNG provides the exposure offset and camera calibration. A matching model, crop and white balance alone cannot prove source identity.

```sh
LIBRAW_ROOT="$PWD/.build/LibRaw" Scripts/profile-probe.sh "$cr3" "$canon_dcp" auto \
  --output .build/canon-levels --dht --canon-levels
"$py" Scripts/profile_render.py .build/canon-levels "$canon_dcp" .build/canon-neutral.tif \
  --reference-dng "$converted" --measured-tone .build/ramp --prophoto-reference "$neutral" --patch-shoulder
"$py" Scripts/reference_score.py .build/canon-neutral.tif "$neutral" "$repeat"
```

Compare native DHT, then the recorded levels alone, then add the reference DNG, then the shoulder. The probe requires equal channel black levels matching the Canon average and a specular white level matching all four linear maxima. It sets the post-black span before interpolation. Check the decoder against the paired DNG every time. The two [initial comparisons](https://github.com/paulbalaji/silvergrain/issues/118) used ISO 100 and +0.26 EV. Other exposures, bodies and lenses need independent checks.

**Leica Q3 synthetic controls.** Use a Q3 DNG for camera identity and calibration tags only. Run the [capture script](reference-rendering.md#reuse-the-silvergrain-catalogue) between these commands.

```sh
"$py" Scripts/profile_patches.py prepare .build/patches --source "$raw" --lightroom 16.1 \
  --process 15.4 --reuse-catalogue "$base"
"$py" Scripts/profile_patches.py measure .build/patches --source "$raw" --measured-tone .build/ramp
```

Each of eight Bayer charts varies As Shot gains and includes 16 bands at 24 input levels. The report checks the neutral repeat and inverts the measured tone on each grey patch. Fit only the first 22 neutral levels through unity. Reserve the two over-range steps, colour bands and +1 EV for diagnostics. The fit minimises mean absolute peak error over four successively finer grids.

`--patch-shoulder` replaces the fixed `--preserve-highlights` curve. The [Zig experiment](../Zig/profile_headroom.zig) interpolates six rounded knee and width pairs using the largest white balance multiplier times the linear baseline gain. The warm chart checks interpolation. Gains outside 1.5 to 4 are unsupported. Above the knee, compress the peak towards the knee plus one width with an exponential curve, retaining the relative middle channel. This is a hypothesis about neutral highlights. Develop exposure remains a separate experiment.

### Export a controlled R6 Mark III TIFF

Use the [File menu](../README.md#export-an-r6-mark-iii-profile-tiff) for Adobe Color or Adobe Monochrome at 0 EV. Select a full-size Canon EOS R6 Mark III RAW CR3 or its lossless Lightroom Classic DNG conversion at ISO 100–6400, upright or rotated 90° counterclockwise. Supported lenses are the RF20mm F1.4 L VCM, RF45mm F1.2 STM, RF50mm F1.4 L VCM, RF85mm F1.4 L VCM, RF85mm F2 MACRO IS STM and RF24–70mm F2.8 L IS USM at 70mm. C-RAW is unsupported.

Above ISO 100 or for rotated files, use only the two commands with a profile. Neutral, +1 EV, lens correction and calibration replay require upright ISO 100. Set `raw` to the CR3 or DNG path and supply the matching local Adobe Standard DCP. Use a new output path for each render.

```sh
Scripts/zig.sh render -- --r6-sdr "$raw" "$canon_dcp" neutral.tif
Scripts/zig.sh render -- --r6-sdr "$raw" "$canon_dcp" color.tif "$color_xmp"
Scripts/zig.sh render -- --r6-sdr "$raw" "$canon_dcp" mono.tif "$mono_xmp"
```

The app and RenderPairs decode both formats in Zig without LibRaw. They retain four columns and two rows outside the active area for relative Bayer interpolation, apply the per-channel warp and write the 6960 × 4640 crop in 16-bit ProPhoto RGB. Orientation 8 rotates the finished image to 4640 × 6960. The DNG supplies AsShotNeutral, calibration and the exposure offset. The [original CR3 path](#compare-an-original-r6-mark-iii-cr3) uses Canon metadata. These commands skip optional distortion and shading corrections and Develop edits. Use [the separate lens comparison](#correct-r6-lens-distortion-and-shading-from-the-cr3) on an original CR3 to test distortion and shading. When a conversion retains the recognised Canon MakerNote layout, conflicting body, quality or RF lens identifiers rule it out. Missing private data does not rule out a conversion. C-RAW remains unsupported.

At ISO 640, [Photography Blog samples](https://www.photographyblog.com/reviews/canon_eos_r6_mark_iii_review) 08 (RF45mm) and 38 (RF20mm) supplied the sensor levels of 2048 black and 14351 white. Both Lightroom conversions recorded a +0.28 EV baseline. Both profiles passed on both CR3s against repeatable full-size Lightroom Classic 16.1 exports at 0 EV, process 15.4. The two DNGs produced byte-identical TIFFs to their CR3s. These are two development scenes from one shoot. The controlled renderer checks the four black levels and specular white in each original. The recorded black and white pairs of 512/13995, 512/14351 and 2048/14351 correspond to +0.26, +0.30 and +0.28 EV in the lossless conversions.

Native Monochrome [approximates +8 Clarity at 0 and +1 EV](#check-r6-mark-iii-monochrome-contrast) on upright ISO 100 inputs and at 0 EV on the other supported files. On upright ISO 100 inputs, append `--replay-source` to the Monochrome command for the earlier comparison below. Put it before `--perturbed` for the +1 EV replay. Both replay commands skip the hue blend and native local contrast.

On twelve public ISO 100 conversions from the three tested lenses, all 36 controlled renders passed against matching, repeatable Lightroom Classic 16.1 exports at process 15.4. The prior column uses the offline DHT/DCB reconstruction below on the same frames. Each value averages twelve full-frame measurements. Lower ΔE00 is better.

| Treatment at 0 EV | Prior mean ΔE00 | Native mean ΔE00 | Prior p95 ΔE00 | Native p95 ΔE00 |
|---|---:|---:|---:|---:|
| Neutral | 0.565 | 0.429 | 1.317 | 1.033 |
| Adobe Color | 0.639 | 0.511 | 1.591 | 1.306 |
| Adobe Monochrome | 0.429 | 0.416 | 1.173 | 1.133 |

Every frame improved on both colour measures, linear luminance RMSE and luminance SSIM. All 324 required tiles aligned at zero displacement. Of 2,772 additional tiles, 2,770 aligned and two remained inconclusive. These are the same development frames as the offline comparison. The untouched imports had inconsistent repeats and are excluded.

Append `--perturbed` to a RenderPairs command above to compare +1 EV. It doubles the scene gain before the existing R6 highlight correction. The desktop TIFF command stays at 0 EV.

At +1 EV, eleven eligible frames passed in each Adobe profile. With relative interpolation, average frame mean ΔE00 fell from 0.696 to 0.523 for Adobe Color and from 0.509 to 0.497 for Adobe Monochrome compared with the offline DHT/DCB controls. The five neutral controls with matching baseline scores also passed. All 243 required tiles aligned. Six of 2,079 additional tiles were inconclusive. One scene was excluded because the reference changed across batches and one required tile was ambiguous.

### Compare an original R6 Mark III CR3

Use the [same RenderPairs command](#export-a-controlled-r6-mark-iii-tiff) directly on the original ISO 100 CR3. For example, compare Adobe Color at 0 EV and Adobe Monochrome at +1 EV.

```sh
Scripts/zig.sh render -- --r6-sdr "$cr3" "$canon_dcp" cr3-color.tif "$color_xmp"
Scripts/zig.sh render -- --r6-sdr "$cr3" "$canon_dcp" cr3-mono-plus.tif "$mono_xmp" --perturbed
```

Silvergrain checks the camera, lens, crop, levels and lossless CRX layout before rendering. The native decoder recovered the same 7144 × 4760 RGGB mosaic as the paired lossless DNG on all 15 public files. Every one of the 34,005,440 sensor samples per frame matched, including the margins.

Zig derives the As Shot gains and daylight calibration from Canon ColorData v66. It fits red and blue radial displacement separately against the recorded radii and leaves green fixed. The ISO 100 recipe assumes a +0.26 EV baseline and the matching Adobe calibration signature. The daylight reference, radial normalization and correction limit are empirical. The sensor crop, relative Bayer interpolation and subsequent processing are shared with the DNG path.

In the earlier comparison using LibRaw to unpack the twelve public development frames above, the original CR3 and converted DNG produced identical RGB16 pixels in all 36 comparisons at 0 EV and all 27 eligible comparisons at +1 EV. This checks the input path against the existing Lightroom controls. It does not establish parity on other scenes, C-RAW, untouched imports, optional distortion and shading, or Develop edits.

Three further exposures from the [Photography Blog review](https://www.photographyblog.com/reviews/canon_eos_r6_mark_iii_review) tested the frozen calibration. Samples 04 (RF45mm) and 39 (RF20mm) each passed neutral at 0 EV and both Adobe profiles at 0 and +1 EV against Lightroom. On sample 35 (RF20mm), the upper-left registration tile was ambiguous in all five comparisons. We excluded those comparisons from colour scoring. All three exposures remain in the sensor check.

### Check R6 Mark III Monochrome contrast

We compared native CR3 renders with and without local contrast against
the same Lightroom Classic 16.1 Monochrome exports at process 15.4.
We used the twelve ISO 100 development frames above plus samples 04
and 39 to tune the adjustment. Sample 35 remained excluded. All 14
references repeated exactly within their runs. All 126 required tiles
aligned at zero displacement, as did 1,077 of 1,078 extra tiles.
One extra tile was ambiguous.

A uniform gain more than doubled the count of large errors on sample
04. The R6 now keeps weak negative differences out of the broad
contrast adjustment and tapers both gains near black and white.
A lighter correction handles differences between adjacent pixels.
On 04 the count fell from 3,353 to 3,334.

| Adobe Monochrome at 0 EV | Before | After |
|---|---:|---:|
| Average frame mean ΔE00 | 0.40831 | 0.37942 |
| Average frame p95 ΔE00 | 1.15722 | 1.05071 |
| Average Y SSIM | 0.997511 | 0.997770 |
| Average linear Y RMSE | 0.007117 | 0.006349 |
| Pixels with ΔE00 ≥ 3 of 452,121,600 | 758,768 | 315,124 |
| Mean absolute Y gradient error across 904,080,800 adjacent pairs | 0.001034 | 0.001002 |
| Missed gradients | 8,628,560 | 7,267,052 |
| Reversed gradients | 3,974,379 | 3,784,559 |
| Spurious gradients | 7,124,371 | 6,701,989 |

All 14 passed before and after. Black and white masks stayed identical.
The change removed 449,296 large errors and introduced 5,652. Whole-frame
gradient error fell on every frame, though it rose 0.10% across pairs
with brighter Y from 1/64 to below 1/32. On sample 05 it rose 1.58%
in the next band, from 1/32 to below 1/16. Test on an independent
shoot before generalizing. This comparison excludes untouched import,
Develop edits and the separate offline replay.

The change in L* from neutral to Monochrome also tracked Lightroom
more closely on all 14 frames. Its pooled RMS error fell from 0.69161
to 0.62907. Of 343,447,921 reference changes larger than one L* unit,
3,868,471 went in the opposite direction before and 2,308,466 after.
Changes below 0.25 L* in magnitude fell from 3,740,237 to 2,640,781
on those same pixels.

#### R6 Monochrome at +1 EV

Applying contrast at 0 EV alone increased the pooled error in the
one-stop change. At +1 EV, RenderPairs now waits for a stronger
negative signal and tapers the adjustment closer to white. The desktop
command remains at 0 EV. We used the eleven eligible +1 EV comparisons
above plus 04 and 39. We checked exact repeats within each exposure
batch. All 117 required tiles and 998 of 1,001 additional tiles aligned
at zero displacement. Three additional tiles were ambiguous.

| Adobe Monochrome at +1 EV | Before | After |
|---|---:|---:|
| Average frame mean ΔE00 | 0.50018 | 0.46870 |
| Average frame p95 ΔE00 | 1.41741 | 1.34087 |
| Average Y SSIM | 0.996603 | 0.996893 |
| Average linear Y RMSE | 0.009944 | 0.008883 |
| Pixels with ΔE00 ≥ 3 of 419,827,200 | 1,442,138 | 985,517 |
| Mean absolute Y gradient error across 839,503,600 adjacent pairs | 0.001555 | 0.001512 |
| Missed gradients | 11,420,036 | 9,493,554 |
| Reversed gradients | 8,160,493 | 7,756,128 |
| Spurious gradients | 9,447,845 | 8,991,015 |

All 13 passed before and after. Each improved on the first four
measures. Endpoint masks stayed identical. Sample 04 gained 678 large
errors, from 261,422 to 262,100. Gradient error rose 0.61% on sample
02 and 0.18% across the set in the 1/64 to 1/32 shadow band.

For the same 13 scenes, pooled RMS error in the L* change from 0 to
+1 EV went from 0.54064 to 0.55670 with the 0 EV change alone and to
0.53876 with both. Six scenes still had higher RMS error than before.
The number of pixels with at least three L* units of response error
fell from 212,323 to 203,604. Neither version reversed or missed any
of the 410,991,675 strong exposure changes. Treat this as a comparison
across batches on development frames.

#### Mix the two R6 Monochrome projections

The renderer projects hue to grey before applying the tone curve
and mixes the resulting ProPhoto code with the existing D50 code
before local contrast. The hue contribution reaches one quarter
when red and blue white balance gains are equal. It falls linearly
to zero when the larger gain exceeds the smaller by 5%. It also
fades at black and ends before the separate highlight correction.

We chose this range on the development set. A wider blend increased
mean ΔE00 on A at 0 EV. Tapering only by red gain still increased
error in the change from neutral to Monochrome on 05 at 0 EV.

We checked 14 public ISO 100 CR3 files at 0 EV and 13 at +1 EV
against repeatable Lightroom Classic 16.1 exports at process 15.4.
The eight renders of 04, 16, 32 and 33 changed. The other 19 stayed
identical. All 72 required registration tiles on the changed renders
aligned at zero displacement. The table covers the eight changed
renders, with 32,294,400 pixels each.

| Controlled Monochrome | Before | After |
|---|---:|---:|
| Average frame mean ΔE00 | 0.43356 | 0.39253 |
| Average frame p95 ΔE00 | 1.35379 | 1.21164 |
| Average Y SSIM | 0.997427 | 0.997727 |
| Average linear Y RMSE | 0.007122 | 0.006630 |
| Pixels with ΔE00 ≥ 3 of 258,355,200 | 827,485 | 519,517 |
| Mean absolute Y gradient error across 516,617,600 pairs | 0.001204 | 0.001183 |
| Missed gradients | 4,978,230 | 4,778,388 |
| Reversed gradients | 3,451,721 | 3,180,723 |
| Spurious gradients | 5,164,485 | 4,928,917 |

Every changed render improved on all nine measures. Black and white
masks stayed identical. The blend removed 312,256 large errors and
introduced 4,288. Sample 33 at +1 EV accounted for 249,222 of the
307,968 net reduction. Gradient error fell in all 48 brightness bands
across those renders. The signed L* change from neutral to Monochrome
improved in RMS on all eight.

Only 16, 32 and 33 had both a changed result and matching neutral
anchors across batches. On their 96,883,200 paired pixels the RMS
error in the one-stop change fell from 0.66713 to 0.58641 L*.
Errors of at least three L* units fell from 135,284 to 16,966.
Neither version missed or reversed a strong exposure change. Across
all eleven eligible pairs, including eight unchanged pairs, RMS fell
from 0.55531 to 0.52988 L*. We excluded 04 and A from paired scoring
because their neutral anchors changed. Sample 37 had only a 0 EV
comparison and 35 remained unregistered. Check the gain range on
another shoot before widening it. This test excludes untouched
import and Develop.

#### Recover saturated R6 Monochrome tones

The early hue projection can be much brighter than the mix above,
especially in blues. Using that brighter value to build the local
contrast pyramid also changed nearby pixels where the projection
needed no correction. The renderer now builds the pyramid from
the original mix and applies its contrast signal to the recovered
grey before fine detail refinement.

Recovery starts when the early projection exceeds the mix by
1,536 ProPhoto codes. It preserves at least 1,024 codes of darkening
relative to the tone-mapped neutral wherever it lifts the mix.
It fades out on steep edges and at the existing white balance
boundary. These limits come from the same development shoot.

We compared public ISO 100 samples 04, 16, 32 and 33 at 0 and +1 EV
with repeated Lightroom Classic 16.1 Monochrome exports at process
15.4. Two fresh batches disagreed on the neutral anchors for 04
and 16. For those two samples we paired the new 0 EV exports with
archived +1 EV exports of the same originals. Both neutral exposures
then matched exactly across batches. All four pairs registered.

| Eight full-size renders | Before | After |
|---|---:|---:|
| Average frame mean ΔE00 | 0.39255 | 0.38975 |
| Average frame p95 ΔE00 | 1.21164 | 1.20701 |
| Pixels with ΔE00 ≥ 3 of 258,355,200 | 519,517 | 265,634 |
| RMS error in the signed change from neutral, L* | 0.68847 | 0.67758 |
| RMS error in the one-stop change over 129,177,600 pairs, L* | 0.57368 | 0.56181 |

Both exposures of 04 and the +1 EV renders of 32 and 33 improved
on all nine whole-frame measures above. The other four renders
stayed identical. Of the 253,883 severe errors removed, 250,472
were on 04 at +1 EV. No new pixel crossed that threshold. Black
and white masks stayed identical. No brightness band lost ground
on Y gradient error or missed, reversed or spurious edge counts.
After linear 4×4 pooling, mean absolute Y gradient error on the
four changed renders fell from 0.000883 to 0.000872 across
16,135,600 adjacent pairs. This is controlled SDR evidence from
one shoot. Untouched import and Develop remain separate.

#### Limit the loss of blue detail in the R6 grey mix

When the proposed lift and the available room are equal, the smooth
minimum retains only about 71% of either value. On sample 04 at +1 EV,
1,492 of the 1,493 severely underexposed pixels had blue as the largest
neutral channel. Comparing with a repeated Lightroom Monochrome export
with Clarity cancelled placed most of the error in the grey mix.

We now limit the shortfall from the smaller value to 192 ProPhoto
RGB16 codes before the existing white balance and edge fades. The
correction stays within both bounds. We chose the limit on the same
public shoot. Only sample 04 at +1 EV changed in the eight renders above.

| Sample 04 at +1 EV, 32,294,400 pixels | Before | After |
|---|---:|---:|
| Mean ΔE00 | 0.435592 | 0.435023 |
| Pixels at ΔE00 ≥ 3 | 1,510 | 271 |
| Linear Y SSIM | 0.997214 | 0.997219 |
| Missed adjacent Y changes, reduction in count | 0 | 49 |

No new pixel crossed ΔE00 3. Black and white masks held. No brightness
band regressed in Y gradient error or edge counts at native or 4×4
scale. The signed profile and exposure comparisons also held or improved.
A second pair of matched Lightroom captures of the same original
confirmed the severe counts. Transfer to another shoot remains unverified.

### Render a converted R6 Mark III DNG

The offline renderer can take both sensor samples and calibration from one
lossless Lightroom conversion. Use an upright, full-size ISO 100 mosaic
with the tested tile layout and the [local LibRaw build](#run-the-camera-space-probe).
The ProPhoto TIFF supplies the output colour profile. Keep the DCP, XMP
and conversion local.

```sh
LIBRAW_ROOT="$PWD/.build/LibRaw" "$py" Scripts/profile_render.py "$converted" "$canon_dcp" .build/r6-color.tif \
  --r6-dng --camera-warp --bicubic --fitted-tone --auto-black --patch-shoulder \
  --early-shoulder --recover-green --cross-chroma --green-detail \
  --enhanced-profile "$look" --prophoto-reference "$controlled"
"$py" Scripts/reference_score.py .build/r6-color.tif "$controlled" "$repeat"
```

For Adobe Monochrome replace `--enhanced-profile "$look"` with
`--monochrome-profile "$mono_xmp"`. Omit both options for neutral.
Use a fresh output and the matching reference and repeat each time.
For the paired control, probe the original CR3 with `--dht-dcb --canon-levels`,
pass its directory as the first argument and replace `--r6-dng` with
`--reference-dng "$converted"`.

Both public conversions preserved all 34,005,440 sensor samples per frame.
The DNG active area starts at (162, 98) and the CR3 at (158, 96).
Both crops start at (172, 108). Interpolating only the DNG active area
changed 1,255 and 1,422 RGB channel values in the respective crops.
Including the four real columns to the left and two rows above, and
recovering the Canon gains from AsShotNeutral, reproduced the entire
CR3 camera RGB buffer in each case.

All six fitted renders reproduced the paired workflow pixel for pixel.
All six Lightroom Classic 16.1 controlled comparisons passed on exact
repeats at 6960 × 4640. All nine registration tiles and 77 dense tiles
per comparison aligned at zero displacement. Monochrome used a separate
reference batch with zero B&W Mix. Its +8 Clarity remains omitted.

| Scene | Treatment | Mean ΔE00 | p95 ΔE00 | Linear Y SSIM |
|---|---|---:|---:|---:|
| A | Neutral | 0.53753 | 1.20421 | 0.999545 |
| A | Adobe Color | 0.63666 | 1.51523 | 0.999488 |
| A | Adobe Monochrome | 0.40546 | 1.45503 | 0.997371 |
| B | Neutral | 0.82983 | 2.12199 | 0.998778 |
| B | Adobe Color | 0.91913 | 2.57239 | 0.998693 |
| B | Adobe Monochrome | 0.70952 | 1.39022 | 0.994871 |

On B, the renders missed every reference pixel with at least one channel
at 65,535. There were 1,134 in neutral, 1,195 in Adobe Color and 1,110
in Monochrome. Simple Monochrome endpoint curves raised gradient error
on at least one scene. Applying the existing Monochrome replay filter to
these direct renders lowered mean ΔE00 to 0.33500 on A and 0.57443 on B,
but missed 1,304 more strong transitions out of 8,852,555 below 1/16
linear Y on B. Keep both adjustments off.

Both untouched imports remain excluded because Lightroom repeats changed.
Two separate lens-corrected Adobe Color detail renders also matched the
CR3 workflow exactly. These checks cover two development scenes and
leave the desktop renderer unchanged.

### Test the R6 conversion on four more exposures

Freeze the [single-DNG settings](#render-a-converted-r6-mark-iii-dng)
at `901716e`. Use [Photography Blog’s R6 Mark III samples](https://www.photographyblog.com/reviews/canon_eos_r6_mark_iii_review)
02, 05, 16 and 24. These are different exposures from the same review
and RF45mm F1.2 STM lens as B. All are upright at ISO 100. The apertures
are f/8, f/1.2, f/1.2 and f/1.8 respectively. Keep the settings fixed
across apertures.

Capture the [two SDR profiles](reference-rendering.md#check-adobe-color-and-adobe-monochrome-together)
with neutral, untouched and +1 EV controls. Export a lossless mosaic DNG
from each copy after its two untouched exports and before editing it.
Lightroom Classic 16.1 build 202612111216, process 15.4 produced exact
repeats on all 12 controlled pairs. Each comparison covers 32,294,400
pixels. All 108 required tiles and 924 dense tiles aligned at zero.
All four +1 EV controls brightened.

| Sample | Treatment | Mean ΔE00 | p95 ΔE00 | Linear Y SSIM | Result |
|---|---|---:|---:|---:|---|
| 02 | Neutral | 1.13553 | 2.93117 | 0.997163 | Miss |
| 02 | Adobe Color | 1.23312 | 3.15941 | 0.996860 | Miss |
| 02 | Adobe Monochrome | 0.54088 | 0.96540 | 0.995804 | Pass |
| 05 | Neutral | 0.87872 | 1.61276 | 0.996382 | Pass |
| 05 | Adobe Color | 0.93639 | 1.73899 | 0.996150 | Pass |
| 05 | Adobe Monochrome | 0.49094 | 1.01046 | 0.995708 | Pass |
| 16 | Neutral | 0.65566 | 1.38932 | 0.998502 | Pass |
| 16 | Adobe Color | 0.73818 | 1.59395 | 0.998372 | Pass |
| 16 | Adobe Monochrome | 0.28665 | 0.65338 | 0.997153 | Pass |
| 24 | Neutral | 0.58799 | 1.13584 | 0.997883 | Pass |
| 24 | Adobe Color | 0.61490 | 1.19071 | 0.997666 | Pass |
| 24 | Adobe Monochrome | 0.40228 | 1.06511 | 0.995582 | Pass |

The four DNGs preserved all 136,021,760 sensor samples including the
margins. The physical crops, Canon gains and recorded levels matched.
No sensor sample reached 13,995, so this set leaves highlight recovery
untested. In Monochrome, 05 missed all 428 reference black pixels.
The other three had 123 false black pixels combined.

On 24 the original CR3 probe refused LibRaw’s black estimate of 511
with an extra code on blue. Canon recorded 512 on every channel and
the DNG agreed. With `--canon-levels`, the probe now overrides both
the common level and the channel offsets for this ISO 100 case. It
still requires equal recorded levels, matching linear maxima and an
exact check of each measured photosite. The uncorrected mode still
rejects unequal estimates. All six CR3 and converted DNG pairs now
agree on all 97,748,112 camera RGB values per frame.

Three follow-up checks isolate the 02 miss.

* Reducing the final black subtraction by one eighth on 02 lowered
  Adobe Color mean ΔE00 to 1.16399 but increased black disagreements
  from 448 to 526. On 05 the mean rose to 0.97618 and p95 rose from
  1.73899 to 1.79388. Keep the original subtraction.
* Setting each output L* to the Lightroom value while holding a* and b*
  fixed leaves Adobe Color at 1.08779 mean and 3.11538 p95 on 02.
  Even this ideal lightness correction misses both targets. This bound
  applies only to changes that preserve the final Lab colour coordinates.
  With disjoint 4 × 4 blocks, variation within blocks accounts for
  60.5% of squared a* and b* error on 02 versus 31.0% on 05. Compute
  this fraction as one minus the mean squared block residual divided
  by the mean squared pixel residual.
* Replaying Adobe Color on Lightroom’s neutral TIFFs with the measured
  ramp gave mean ΔE00 of 0.20079, 0.13741, 0.14542 and 0.07957 in
  sample order. All four passed. This isolates the Look and leaves
  the RAW-to-neutral error out of the comparison.

Untouched Lightroom exports changed at 73, 437, 283 and 351 pixels
respectively. Exclude all four imports. The table covers the offline
renderer. Independent shoots and other sensitivities remain open.

### Check R6 Bayer detail on controlled renders

Add `--r6-detail` to the [single-DNG command](#render-a-converted-r6-mark-iii-dng)
for **neutral and Adobe Color only**. Score the new TIFF with
`Scripts/reference_score.py` and `--gradients`. Leave the Monochrome
command unchanged. This opt-in offline experiment requires upright
ISO 100 mosaics with the tested crop, As Shot, fitted tone and only
the bicubic camera warp. The results here cover the RF45mm F1.2 STM
and RF50mm F1.4 L VCM. See the [RF20mm measurements](#check-r6-detail-on-the-rf20mm-lens)
for the additional contrast limit. The desktop renderer is unchanged.

The colour errors on 02 depend on the pixel's position in the Bayer
pattern. After the profile, compute differences between each Lab pixel
and symmetric neighbours in a 5 × 5 window. Swap the directional terms
between green sites. The camera warp leaves green in place but moves red
and blue. Halve the correction where the larger predicted displacement
reaches 3/8 pixel. Without attenuation, colour gradient error rose in
the darkest populated band on 24. Bound the changes to lightness and
chroma separately and retain any pixel that has or would gain a channel
endpoint.

Fit lightness on 64 patches per treatment on 02 and 05. Remove low
frequencies from the lightness residual before fitting. Fit chroma
on 02 Adobe Color alone, including the difference between adjacent
residuals to penalise false edges. For a coefficient check, save the
four uncorrected ProPhoto RGB16 renders as `1-neutral.tif`, `1-look.tif`,
`2-neutral.tif` and `2-look.tif` in sample order. Use the Lightroom
run with 02 and 05 as its first two frames.

```sh
"$py" Scripts/fit_r6_detail.py "$renders" "$run"
```

Freeze the settings before capturing Photography Blog samples 03 and
06. These are new exposures with the same RF45mm lens at f/1.2 from
the same review. Both camera RGB buffers matched the paired CR3
probes. Both +1 EV controls brightened. All six controlled Lightroom
Classic 16.1 repeats matched at process 15.4. The two untouched pairs
differed at 350 and 269 pixels respectively. All eight untouched
imports remain excluded.

| Sample | Treatment | Mean ΔE00 before | Mean ΔE00 after | p95 ΔE00 before | p95 ΔE00 after | Y SSIM before | Y SSIM after |
|---|---|---:|---:|---:|---:|---:|---:|
| 02 | Neutral | 1.13553 | 0.88009 | 2.93117 | 1.93357 | 0.997163 | 0.997433 |
| 02 | Adobe Color | 1.23312 | 0.98583 | 3.15941 | 2.21845 | 0.996860 | 0.997184 |
| 05 | Neutral | 0.87872 | 0.78802 | 1.61276 | 1.41792 | 0.996382 | 0.996776 |
| 05 | Adobe Color | 0.93639 | 0.84714 | 1.73899 | 1.55222 | 0.996150 | 0.996574 |
| 16 | Neutral | 0.65566 | 0.49638 | 1.38932 | 1.02870 | 0.998502 | 0.999180 |
| 16 | Adobe Color | 0.73818 | 0.58397 | 1.59395 | 1.25730 | 0.998372 | 0.999100 |
| 24 | Neutral | 0.58799 | 0.52899 | 1.13584 | 0.96399 | 0.997883 | 0.998761 |
| 24 | Adobe Color | 0.61490 | 0.55345 | 1.19071 | 1.02542 | 0.997666 | 0.998631 |
| A | Neutral | 0.53753 | 0.40980 | 1.20421 | 0.89835 | 0.999545 | 0.999715 |
| A | Adobe Color | 0.63666 | 0.52704 | 1.51523 | 1.25019 | 0.999488 | 0.999670 |
| B | Neutral | 0.82983 | 0.61845 | 2.12199 | 1.49036 | 0.998778 | 0.999240 |
| B | Adobe Color | 0.91913 | 0.72217 | 2.57239 | 2.01709 | 0.998693 | 0.999192 |
| 03 | Neutral | 0.64672 | 0.50700 | 1.39124 | 1.09176 | 0.998995 | 0.999439 |
| 03 | Adobe Color | 0.72418 | 0.59158 | 1.60031 | 1.33475 | 0.998898 | 0.999356 |
| 06 | Neutral | 0.67025 | 0.50102 | 1.43306 | 1.03953 | 0.998820 | 0.999388 |
| 06 | Adobe Color | 0.71705 | 0.55009 | 1.56894 | 1.16697 | 0.998741 | 0.999335 |

Each row compares 32,294,400 pixels. All 144 required and 1,232 dense
tiles aligned at zero. Linear Y RMSE fell on every row. Across the 16
comparisons, pixels at ΔE00 ≥ 3 fell from 5,647,224 to 2,418,178 of
516,710,400. Channel endpoint matrices stayed identical. Across 92
populated brightness bands, 716 gradient measures improved and 20
tied. The first two bands of 24 were empty for both treatments.

On 03 and 06 mean ΔE00 also fell in all 38,400 disjoint 58 × 58
patches over the four comparisons. The smallest reduction was 0.00275.

Some large errors changed category. Lightness-only failures rose from
471 to 732 while all lightness failures including joint colour failures
fell from 46,388 to 36,589. All 732 already failed before correction.
On 02 neutral, combined-only failures
rose from 28,197 to 29,724. The detail pass does not recover clipped
texture.

The unchanged Monochrome path scored 0.30851 mean ΔE00, 0.78954 p95
and 0.997929 Y SSIM on 03. On 06 it scored 0.23187, 0.67470 and
0.997602. In total 24 of 24 controlled comparisons passed, including
the six on 03 and 06. Monochrome still omits +8 Clarity. Other shoots,
sensitivities and Develop edits remain open.

### Check R6 detail on the RF20mm lens

Use the same controlled recipe with `--r6-detail` on Photography Blog
RF20mm F1.4 L VCM samples 32 and 40 at ISO 100, f/8 and f/5. These
sit outside the eight frames above. Applying the RF45mm correction
directly added 283 false colour edges out of 2,802,731 flat pairs at
linear Y ≥ 1/8 on 32 neutral. On 40 it raised Y RMSE from 0.0037245
to 0.0037282 in Adobe Color and from 0.0028588 to 0.0028653 in neutral.
Halving the correction still added 1,503 false luminance edges in the
brightest band on 40 Adobe Color.

Reduce the gain near high contrast instead. For the RF20mm only,
multiply the predicted Lab change by 0.75 / √(1 + d²/4), where d is
the RMS lightness difference from the four axial neighbours. Keep the
displacement weighting and endpoint protection. Freeze the coefficients
and test two further exposures at f/11 (33) and f/1.4 (37). These
share the same review and lens. No Monochrome adjustment is applied.

| Sample | Treatment | Mean ΔE00 before | Mean ΔE00 after | p95 ΔE00 before | p95 ΔE00 after | Y SSIM before | Y SSIM after |
|---|---|---:|---:|---:|---:|---:|---:|
| 32 | Neutral | 0.60412 | 0.50060 | 1.70104 | 1.44374 | 0.999344 | 0.999460 |
| 32 | Adobe Color | 0.62484 | 0.54023 | 1.95527 | 1.75714 | 0.999332 | 0.999452 |
| 40 | Neutral | 0.71387 | 0.60230 | 2.06444 | 1.87670 | 0.998991 | 0.999164 |
| 40 | Adobe Color | 0.72219 | 0.62751 | 2.18240 | 2.00643 | 0.998851 | 0.999044 |
| 33 | Neutral | 0.56710 | 0.48066 | 1.63026 | 1.41837 | 0.999131 | 0.999273 |
| 33 | Adobe Color | 0.58044 | 0.50591 | 1.78324 | 1.58845 | 0.999117 | 0.999262 |
| 37 | Neutral | 0.60212 | 0.46582 | 1.54586 | 1.20140 | 0.999551 | 0.999670 |
| 37 | Adobe Color | 0.73659 | 0.63013 | 2.12048 | 1.91415 | 0.999441 | 0.999563 |

All eight comparisons improved Y RMSE and reduced the number of
pixels at ΔE00 ≥ 3. Across 258,355,200 pixels the count fell from
4,395,921 to 3,548,224. Of 384 brightness-band gradient checks, 382
improved and two tied. Endpoint matrices stayed identical.

| Sample | Unchanged treatment | Mean ΔE00 | p95 ΔE00 | Y SSIM |
|---|---|---:|---:|---:|
| 32 | Adobe Monochrome | 0.36300 | 1.17874 | 0.997611 |
| 40 | Adobe Monochrome | 0.53819 | 1.87144 | 0.995708 |
| 33 | Adobe Monochrome | 0.41011 | 1.20693 | 0.997505 |
| 37 | Adobe Monochrome | 0.45758 | 1.81126 | 0.997051 |

All 12 controlled Lightroom Classic 16.1 pairs repeated exactly.
All 108 required tiles aligned at zero. Of 924 dense tiles, 922 aligned
at zero. One tile each on 40 Adobe Color and Monochrome was ambiguous.
All four +1 EV controls brightened. Untouched repeats changed at 177,
248, 165 and 128 pixels in table order. Exclude all four imports.

### Verify the R6 camera RGB conversion in Zig

Use the [single-DNG command](#render-a-converted-r6-mark-iii-dng)
with `--r6-detail` on the tested neutral and Adobe Color recipes. For
Adobe Monochrome, use the same settings with only `--monochrome-profile`
in place of the colour Look and detail options. Check that the JSON
report contains `"r6Native": true` on each run. The native detail pass
is off for Monochrome. Monochrome conversions with an off-centre warp
or a shifted green plane continue through the general renderer.

LibRaw still supplies the demosaiced camera RGB. Python reads the
conversion metadata, local profiles and reference ICC and writes the
TIFF. Zig handles the full camera buffer from the active-area warp
through ProPhoto RGB16. Measure black on the warped crop before the
cross filter. Release the mapped input once the warp completes.
Process 256 rows at a time and keep the last two original
rows until the next strip has read them. Cross filtering and green
recovery each need one row on either side. For Bayer detail, retain
five rows of unmodified Lab values and reflect at the four frame edges.

Compare the decoded RGB16 arrays against the same commands at
`253c271`. Each of the 36 pixel hashes matched, covering 1,162,598,400
pixels over twelve exposures and three treatments. This reproduces
the controlled scores above, including both ambiguous dense tiles.
No new Lightroom reference, untouched import or desktop result enters
this comparison.

### Check R6 neutral at +1 EV

Repeat the [converted DNG comparison](#render-a-converted-r6-mark-iii-dng)
with the tested lenses, no Look and a fresh destination. Use two
independent `perturbed` exports of the same original. Verify identical
neutral pixels at zero EV as well. The ordinary `repeat` export resets
exposure to zero.

```sh
LIBRAW_ROOT="$PWD/.build/LibRaw" "$py" Scripts/profile_render.py "$converted" "$canon_dcp" .build/r6-plus.tif \
  --r6-dng --camera-warp --bicubic --fitted-tone --auto-black --patch-shoulder \
  --early-shoulder --recover-green --cross-chroma --green-detail --r6-detail \
  --perturbed --prophoto-reference "$plus"
"$py" Scripts/reference_score.py .build/r6-plus.tif "$plus" "$plus_repeat" --gradients
```

The report separates the DNG baseline of +0.26 EV from the +1 EV
edit. Double the exposure gain before highlight compression and scale
the estimated black level before its 1/256 cap. All six exposures
exceed peak gain four after white balance. Stop the shoulder lookup
at the last measured knot and keep the full gain for the image.

Lightroom Classic 16.1 build 202612111216, process 15.4, Adobe Standard,
As Shot, 32,294,400 pixels per exposure. Five of the six comparisons
passed. On 37 one required tile was ambiguous, so exclude it from all
scores even though all 77 supplementary tiles aligned. The other five
matched all 45 required tiles. Of 385 supplementary tiles, 383 aligned
at zero and two on 40 were ambiguous.

| Frame | Mean ΔE00 | p95 ΔE00 | Linear Y SSIM | White endpoint disagreements (pixels) |
| --- | ---: | ---: | ---: | ---: |
| A | 0.53678 | 1.15612 | 0.999276 | 12,831 |
| B | 0.66800 | 1.73928 | 0.998754 | 64,864 |
| 02 | 0.79154 | 2.22719 | 0.999301 | 0 |
| 03 | 0.63776 | 1.51079 | 0.997963 | 0 |
| 40 | 0.70230 | 1.95358 | 0.998690 | 1,210,619 |

Compare against choosing the shoulder at zero user EV with the same
boosted black estimate. The last knot reduced white disagreements from
1,646,545 to 1,288,314 of 161,472,000 pixels. It raised average frame
mean ΔE00 from 0.66566 to 0.66728 and average p95 from 1.71350 to
1.71739. Frame 40 still has extensive false clipping. Leaving both
black and the shoulder at zero EV settings gave a mean of 0.68415.
These scores cover only the neutral edit.

### Check both R6 Adobe profiles at +1 EV

Capture the [paired Looks](reference-rendering.md#check-adobe-color-and-adobe-monochrome-together)
with `--look-plus-one` and both local XMPs. Validate the capture with
`reference_run.py --look-plus-one`. Use the neutral +1 EV command above
with a fresh output and the matching Look TIFF as the ProPhoto reference.

| Profile | Options in place of `--r6-detail` | Reference and repeat directories |
| --- | --- | --- |
| Adobe Color | `--r6-detail --enhanced-profile "$look"` | `look`, `look_repeat` |
| Adobe Monochrome | `--monochrome-profile "$mono_xmp"` | `mono`, `mono_repeat` |

Keep `--perturbed` in both commands. Both require the same centred warp,
unshifted green plane and tested lenses as neutral. Monochrome omits
+8 Clarity and the Bayer detail pass. Validate the JSON exposure of
+1 EV separately from the +0.26 EV baseline.

Two Lightroom Classic 16.1 runs (build 202612111216, process 15.4)
used the same six public originals in opposite order. Both Looks
repeated exactly within each run. On five frames the two runs also
matched each other exactly. Both treatments passed on those five,
with all 90 required tiles and 766 of 770 supplementary tiles aligned
at zero. Two supplementary tiles on 40 were ambiguous in each Look.
On 37 the runs differed and the required tile at (3480, 696) was
ambiguous in both Looks in both runs. Exclude 37 and all untouched
imports. Each scored row covers 32,294,400 pixels.

| Frame | Profile | Mean ΔE00 | p95 ΔE00 | Linear Y SSIM | False whites (pixels) |
| --- | --- | ---: | ---: | ---: | ---: |
| A | Adobe Color | 0.61544 | 1.40308 | 0.999203 | 6,243 |
| B | Adobe Color | 0.75380 | 2.06528 | 0.998596 | 9,197 |
| 02 | Adobe Color | 0.91674 | 2.50857 | 0.999284 | 0 |
| 03 | Adobe Color | 0.66971 | 1.54772 | 0.997777 | 0 |
| 40 | Adobe Color | 0.76772 | 2.33479 | 0.998424 | 408,420 |
| A | Adobe Monochrome | 0.55652 | 1.62225 | 0.995254 | 9,741 |
| B | Adobe Monochrome | 0.77182 | 1.67987 | 0.994139 | 3,286 |
| 02 | Adobe Monochrome | 0.35324 | 0.88908 | 0.998170 | 0 |
| 03 | Adobe Monochrome | 0.45469 | 1.11188 | 0.992869 | 0 |
| 40 | Adobe Monochrome | 0.58517 | 1.88079 | 0.994944 | 392,444 |

False whites have at least one channel at 65535 where Lightroom has
none. Neither Look missed a Lightroom white endpoint on these frames.
Most excess clipping remains on 40. A's neutral exports match a
[different reference state](reference-rendering.md#check-both-r6-mark-iii-reference-states)
from the preceding neutral table. Use the two matching +1 EV neutral
exports from these runs for any comparison of the Look effect.

The 36 existing zero-EV renders and six neutral +1 EV renders retained
their RGB16 hashes. These are offline checks on the existing ISO 100
conversions. They add no independent shoot or desktop result.

#### Limit R6 Monochrome clipping at +1 EV

Repeat the paired capture on Photography Blog samples 05, 16, 24,
06, 32 and 33. Both Looks repeated exactly on all six. The zero and
+1 EV neutral controls also matched the earlier exports. All 12 new
comparisons passed with 108 required and 924 supplementary tiles at
zero displacement. Each row covers 32,294,400 pixels per profile.

| Frame | Color mean ΔE00 | Color p95 ΔE00 | Color Y SSIM | Monochrome mean ΔE00 | Monochrome p95 ΔE00 | Monochrome Y SSIM |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 05 | 0.69697 | 1.61658 | 0.998170 | 0.39691 | 1.02221 | 0.994530 |
| 16 | 0.66154 | 1.37316 | 0.997856 | 0.50282 | 1.49087 | 0.993254 |
| 24 | 0.55125 | 1.02648 | 0.997967 | 0.30304 | 0.57083 | 0.996008 |
| 06 | 0.71612 | 1.58976 | 0.998164 | 0.32305 | 0.88447 | 0.995179 |
| 32 | 0.71196 | 2.01058 | 0.998900 | 0.65188 | 2.30562 | 0.995295 |
| 33 | 0.59323 | 1.77978 | 0.998826 | 0.70201 | 2.48011 | 0.994910 |

An unconditional second shoulder darkened true whites on 32 and 33.
Use the existing 5D IV scene check on the warped camera samples
before the cross filter. Enable the second pass for the whole frame
only when at least 1% of all sampled sites exceed camera white on some
channel. Sites with all three codes at or above 65530 do not count
towards that threshold. Require the +1 EV Monochrome recipe and peak
gain above four. These six extra frames informed this decision.
All six kept their original RGB16 hashes.

The alternate shoulder follows the original through 1.25, between
the synthetic levels 1.2 and 1.4 where the residual changes sign.
Let `a` and `s` be the value and slope at the join. Above it use
`min(1, a + r / (1 + r / 0.256))` with `r = s * (x - 1.25)`.
The width fit used the +1 EV Adobe Standard v2 grey charts. Average
the inverse peaks at gains 5.078125, 6 and 8 for each exposed level
1.4, 1.6, 1.8 and 2.0. Least squares on those four means gave 0.25641.

Only repeat the profile lookup above Monochrome code 61439. Fade in
up to a quarter of the first 64 codes of darkening. Taper back to
the original over the alternate's final 64 codes. This bounds the
change at 16 codes. A wider correction added false edges at the
boundary of the original clipped areas on 40.

Use `7aa6be7` as the control for both sets of six frames. Only two
scored frames changed. Compare all 11 registered frames per Look
against that renderer, including the additional six. Each Look covers
355,238,400 pixels. Frame 37 remains excluded.

| Monochrome measure | Before | After |
| --- | ---: | ---: |
| B false whites (pixels) | 3,286 | 793 |
| 40 false whites (pixels) | 392,444 | 103,644 |
| All false whites (pixels) | 405,522 | 114,229 |
| All missed whites (pixels) | 15 | 15 |
| Average frame mean ΔE00 | 0.509194 | 0.509115 |
| Average frame p95 ΔE00 | 1.448907 | 1.448907 |
| Average frame linear Y SSIM | 0.99495917 | 0.99495971 |

On B and 40, 129,154,400 adjacent pairs had 13,010 fewer missed
luminance transitions, 22 fewer reversals and 355 fewer spurious
edges. No luminance band worsened on those counts or mean absolute
error. The equal-channel colour gradient errors differed by less than
1e-14. The new transitions inside old white regions were weak. Across
the two frames 1,297 fewer transitions reached the strong threshold
in the correct direction. The clipping reduction does not establish
visible texture recovery. Adobe Color, neutral and all zero-EV hashes
were unchanged.

#### Limit R6 Adobe Color clipping at +1 EV

Use the same paired Lightroom Classic exports and the same gain and
scene checks as Monochrome. On the original filtered camera strip,
repeat the profile lookup with the longer shoulder only if all three
ProPhoto codes exceed 61439. Use the lowest original code for the
fade in and the difference between the two RGB peaks for the drop.
Keep the Monochrome limit of 16 codes and the fade out at white.

Save one byte per pixel on qualifying Color frames. Apply the drop
after Bayer detail so the original endpoint protections and five-row
neighbourhoods still see the same pixels. Ramp each channel from zero
to one over its last 256 codes. Weight the drop by one third of the
largest ramp and two thirds of the channel's own ramp. A shared drop
alone added luminance reversals. B and 40 informed the choice of
weights and width.

Compare against `81b66cd` on the 11 registered ISO 100 frames, with
355,238,400 pixels in total. Only B and 40 changed. All 191,070
Lightroom white pixels on those two frames retained their RGB16
values. Frame 37 still fails required registration at +1 EV.

| Adobe Color measure | Before | After |
| --- | ---: | ---: |
| B false whites (pixels) | 9,197 | 810 |
| 40 false whites (pixels) | 408,420 | 157,966 |
| All false whites (pixels) | 423,934 | 165,093 |
| All missed whites (pixels) | 11 | 11 |
| Average frame mean ΔE00 | 0.695861 | 0.695830 |
| Average frame p95 ΔE00 | 1.750526 | 1.750525 |
| Average frame linear Y SSIM | 0.99846976 | 0.99846980 |

Of the 250,454 false whites cleared on 40, 220,456 moved by just
one to four peak codes. Counting the top 16 codes as white on 40
reduced false positives from 496,561 to 290,414 and increased misses
from 21 to 160. Keep this sensitivity check separate from the exact
65535 endpoint score.

Across 129,154,400 adjacent pairs on B and 40, luminance misses fell
by 5,725, reversals by 194 and spurious edges by 1,655. No measured
band worsened on these counts or mean absolute error for luminance
or colour. On the original false-white boundaries, spurious edges
rose by one on B and fell by 20 on 40. Inside those regions, 2,191
strong reference transitions gained weak changes in the correct
direction. None reached strong contrast. Across both frames, 1,597
fewer transitions reached strong contrast in the correct direction.
These results measure offline clipping agreement. They do not
establish visible texture recovery or performance on another shoot.

#### Test an R6 colour correction learned from synthetic patches

Keep this correction offline. It reduced large Adobe Color errors on
two RF20mm frames, but missed more colour edges. All six full-size
exports already passed the absolute thresholds.

Use the controlled ISO 100 SDR recipe above. The measurements used
Lightroom Classic 16.1 build 202612111216, process 15.4, Adobe Standard,
As Shot and the Adobe Color Look. The public reference set has 14 registered
frames at 0 EV and 13 at +1 EV. Exclude 35 at both settings and 37 at
+1 EV. Report each exposure separately. These historical 0 EV captures
inherited Adobe Color and lack an explicit XMP digest for paired scoring.

**Separate colour from spatial effects.** Make a synthetic RGGB DNG
using only the camera identity, calibration, white balance and exposure
tags from each of the public 40 and 16 conversions. Use a black level of
512, white 14507, baseline +0.26 EV and a black border. Use 40-pixel
square patches. Measure the median of the central 12 × 12 pixels.
Shuffling the same 6,080 patches on the first chart changed mean
Adobe Color ΔE00 by less than 0.00003 at 0 EV. Both Looks repeated
exactly within each capture. Only the second white balance retained
identical neutral anchors between the two exposure batches.

For each white balance and exposure, form a 17 × 17 × 17 grid from
all combinations of these fractions of the black-subtracted range.

```
0 .002 .005 .01 .02 .04 .065 .1 .15 .21 .28 .36 .45 .55 .68 .84 1
```

At each node subtract the renderer's constant-patch D50 Lab from
Lightroom's. Use zero scene black adjustment for the chart. Interpolate
this difference linearly along each sensor axis. On 1,039 other colours
drawn by squaring uniform samples from 0.03 to 0.96, both grids
reduced mean ΔE00 at 0 EV. With the white balance from 40,
it fell from 2.289 to 0.305. With 16, it fell from 2.152 to 0.293.
However, applying the first grid directly raised mean ΔE00 on 10 of
12 sampled development photos. The grid also introduced colour on
nearly grey patches.

**Restrict the correction to strong predictions.** Use the filtered
camera RGB before green recovery. Divide by the camera white and
multiply by each chart's camera white before looking up its grid.
Average the two predicted Lab changes for that exposure. Apply the
change to the native Adobe Color pixel after detail, weighted by three
linear ramps clamped to the unit interval.

- Predicted ΔE00 from the original pixel, from 1 to 2.
- Largest white-balanced camera channel including exposure, from 0.20 to 0.45.
- Native C* in Lab, from 0 to 10.

Multiply the three weights. Retain the original pixel if any channel
starts or ends at a coding endpoint. We froze the rule before scoring
04 and 39. On the 13-pixel sampling grid, mean ΔE00 still rose slightly
on B at both exposures. Linear Y RMSE rose on 03 and 33 at +1 EV.

The full-resolution checks below cover 32,294,400 pixels per row.
40 informed development. 39 and 04 were reserved for transfer.
04 stayed identical at both exposures.

| Frame | EV | Mean ΔE00 before | Mean ΔE00 after | Pixels ≥ 3 before | Pixels ≥ 3 after |
|---|---:|---:|---:|---:|---:|
| 40 | 0 | 0.506670 | 0.483380 | 449,215 | 246,568 |
| 40 | +1 | 0.604328 | 0.569312 | 715,519 | 333,114 |
| 39 | 0 | 0.560668 | 0.558524 | 359,665 | 358,651 |
| 39 | +1 | 0.677269 | 0.660148 | 473,426 | 415,569 |

Across the six exports the channel endpoint masks stayed identical.
Of 387,463,200 adjacent pairs, missed colour edges rose from 353,145
to 358,616 and spurious colour edges from 190,889 to 192,922.
Three passes of a separable nine-pixel box filter on the Lab correction
still increased spurious luminance edges on 40 at +1 EV, from 468,389
to 473,866. Reject both variants. Test the correction before Bayer
detail next. These measurements do not cover untouched import or
Develop edits.

#### Calibrate R6 Adobe Color detail from the original mosaic

This optional offline experiment uses the original CR3 and its matching
[controlled Adobe Color TIFF](#export-a-controlled-r6-mark-iii-tiff).
The desktop export and RenderPairs stay unchanged. Use upright ISO 100
originals and the three lenses supported above. Keep the photographs,
profiles, reference exports and fitted weights local. Use public samples
for the comparison below.

Use the [MLX comparison environment](#calibrate-an-offline-q3-import-replay)
and Zig 0.17.1. Each example takes a stable numeric scene index, the
original CR3, exposure (0 or 1), the native ProPhoto RGB16 TIFF and
two Lightroom exports at that exposure. Generate the native TIFF with
`--r6-sdr` and Adobe Color, adding `--perturbed` at +1 EV. The tool
checks the CR3 layout, TIFF dimensions, repeat pixels and nine registration
tiles. Keep the source, exposure and TIFF together. A TIFF alone cannot
confirm which original, profile or exposure produced it.

For example, to try two exposures of the same scene and replay another
frame, choose new paths for the weights and output.

```sh
"$py" Scripts/r6_residual.py train detail.safetensors \
  --example 1 "$raw" 0 "$native0" "$look0" "$repeat0" \
  --example 1 "$raw" 1 "$native1" "$look1" "$repeat1"
"$py" Scripts/r6_residual.py apply detail.safetensors "$other_cr3" 0 "$other_native" result.tif
"$py" Scripts/reference_score.py result.tif "$other_look" "$other_repeat" --gradients
```

To reproduce the fit, supply public Photography Blog frames in this
order, each first at 0 then +1 EV. Use index 1 for 02, 2 for 05, 3 for
16, 4 for 24, 8 for 06, 9 for 32 and 10 for 40. The index seeds 1,024
windows per export. The same positions are used at both exposures.
Training used Lightroom Classic 16.1 build 202612111216, process 15.4,
As Shot, Adobe Standard and the Adobe Color Look.

The [Zig reader](../Zig/r6_samples.zig) extracts the 6960 × 4640 mosaic
at sensor column 172 and row 108. Compare each site with pairs two
pixels away on the same colour plane. Divide the local difference and
the vertical versus horizontal difference by an estimate of sensor
noise. In black-subtracted sensor codes, approximate the variance by
0.2 times the nonnegative local signal plus one. The model also receives
Lab, local Lab differences, Bayer phase, exposure and the RF20mm flag.

Four valid 3 × 3 convolutions predict a Lab change. Remove its local
mean in lightness and half its local mean in colour with a 5 × 5
binomial filter. Apply the [Q3 contrast constraint](#replay-q3-detail-residuals)
to lightness after RGB16 gamut protection. Keep original pixels within
4 L* of black or white, fading in the correction over the next 4 L*.
This last step protects small exposure changes near the ends of the scale.

We tested seven other public originals on 13 eligible full-frame
comparisons. These were Photography Blog 01, 03, 04, 33, 37, 39 and
raw.pixls.us 8961 at 0 and +1 EV, excluding 37 at +1 EV. Sample 35
at both exposures and 37 at +1 EV failed the original registration
check. The other scenes informed development and some share a shoot.
Treat the older 0 EV comparisons as historical controls. Their records
lack an explicit profile digest.

| Across 13 comparisons | Native | Offline |
|---|---:|---:|
| Average frame mean ΔE00 | 0.501415 | 0.414892 |
| Average frame p95 ΔE00 | 1.396558 | 1.159555 |
| Pixels with ΔE00 ≥ 3 of 419,827,200 | 2,230,417 | 1,139,218 |
| Missed luminance edges of 562,979,045 | 5,851,274 | 4,305,893 |
| Reversed colour edges of 377,475,104 | 504,722 | 237,448 |

All 13 improved in these measures, linear luminance RMSE and SSIM.
The RGB16 endpoint masks stayed identical. All 117 required tiles
aligned at zero displacement. Of 1,001 extra tiles, one was inconclusive.
8 of 624 gradient comparisons by brightness band got worse.

We separately measured the change from 0 to +1 EV on two public
originals with matching neutral anchors. Without protecting shadows and highlights,
the model missed 15 additional exposure changes. With protection,
response RMS error fell from 0.19354 to 0.18591 L* on 39 and from
0.25323 to 0.24861 L* on training frame 40. Misses stayed at one
and zero respectively. Both kept zero reversals. These tests cover
controlled Adobe Color only. Independent shoots and more exposure
pairs are needed before considering a change to desktop rendering.

### Verify R6 sensor samples before demosaicing

Use the same twelve upright ISO 100 conversions as the controlled
tests above. This standalone probe accepts the measured little-endian
DNG 1.7 layout. It requires a new output file.

```sh
"$ZIG" build-exe Zig/r6_mosaic.zig -OReleaseSafe -femit-bin="$work/r6-mosaic"
"$work/r6-mosaic" "$converted" "$work/sensor.bin"
```

Read the result as 4,760 rows of 7,144 little-endian unsigned 16-bit
RGGB samples, without subtracting black or clipping to white. Each
of 532 tiles has two interleaved components and separate Huffman
tables. Discard only the tile padding beyond the full sensor. Keep
the masked margins for comparison.

Unpack both the original CR3 and its converted DNG independently with
LibRaw 0.23.0-Snapshot202611. Compare all rows of `raw_image` using
`raw_pitch`, before processing. All three rasters agreed at every
one of 408,065,280 sites across the twelve exposures.

For the second check, take the 6,986 × 4,664 window starting at
(158, 96). Subtract 512, clamp negatives to zero, multiply in binary32
by 65,535 / (13,995 − 512), truncate and saturate at 65,535. Compare
only the measured channel at each RGGB position with the DNG probe's
camera RGB before warping. All 390,992,448 samples agreed. This check
leaves the two interpolated channels per site untested. The decoder
does not read CR3 files or change desktop import.

### Correct R6 lens distortion and shading from the CR3

Use RenderPairs on the same upright, full-size ISO 100 RAW CR3s as
[`--r6-sdr`](#export-a-controlled-r6-mark-iii-tiff). Supply the local
Adobe Standard DCP for this camera. Adding the local Adobe Color XMP
also selects default detail. Both commands write a new 6960 × 4640
ProPhoto RGB16 TIFF at 0 EV.

```sh
Scripts/zig.sh render -- --r6-lens "$cr3" "$canon_dcp" neutral-lens.tif
Scripts/zig.sh render -- --r6-lens "$cr3" "$canon_dcp" color-lens.tif "$color_xmp"
```

These are edited controls with lens profile correction on and automatic
lateral CA off. Compare against `N10` (neutral) and `I10` (Adobe Color,
sharpening 40, luminance noise reduction 0, colour noise reduction 25)
in the [lens sweep](reference-rendering.md#diagnose-lens-repeatability).
Check that each triplicate repeats exactly before scoring. Use a separate
comparison for each sweep order. Monochrome, exposure changes and DNG
input remain available through `--r6-sdr` with optional lens correction off.

The [lens reader](../Zig/r6_lens.zig) fits radial displacement at the
original Canon sample radii. It applies the corner scale before converting
the four rounded coefficients to units of the crop half-diagonal. For
shading it uses the running minimum illumination and keeps the full
segment enclosing the mapped corner. Retained illumination must be at
least 1/8. The four coefficients and all retained knots agreed with the
six-decimal embedded models on 15 paired conversions across the RF20mm,
RF45mm and RF50mm. The command needs only the CR3 and local profiles.

The first warp corrects the colour planes and retains two real pixels
beyond each crop edge. The second warp applies distortion and shading
before black estimation. A first Adobe Color trial lost luminance detail
on three of the four RF20mm scenes. On samples from A, B and 40, the
largest contrast deficit was at intermediate spatial frequencies. After
sharpening, add half the difference between one and two passes of the
separable [1, 2, 1] / 4 blur on D50 L*. Limit the adjustment smoothly
to two L* units, retain a* and b* and protect RGB16 endpoints.

We checked six public scenes in Lightroom Classic 16.1, process 15.4.
A and B are the RF50mm and RF45mm examples below. Photography Blog
40, 37, 32 and 33 use the RF20mm. All 24 triplicates repeated exactly.
Five forward and reverse pairs also matched across runs, leaving 19
distinct targets. These are historical controls. The Look files were
not hashed at capture.

The earlier DHT/DCB path used paired DNG metadata, measured tone for
A and B neutral, and fitted tone for the other ten outputs. The CR3
path uses relative Bayer reconstruction and fitted tone throughout.
This comparison covers the complete recipes. Both passed all 24
comparisons. Each treatment includes six scenes in two switch orders
with 32,294,400 pixels per comparison.

| Full-frame measure | Earlier neutral | CR3 neutral | Earlier Adobe Color | CR3 Adobe Color |
|---|---:|---:|---:|---:|
| Average mean ΔE00 | 0.696106 | 0.473683 | 0.670652 | 0.609778 |
| Highest p95 ΔE00 | 2.061335 | 1.693341 | 2.362911 | 1.987880 |
| Pixels at ΔE00 ≥ 3 across 12 comparisons | 5,591,415 | 2,540,893 | 5,928,587 | 3,706,635 |
| Lowest linear Y SSIM | 0.998378 | 0.998706 | 0.995148 | 0.996398 |
| Highest linear Y RMSE | 0.008605 | 0.008529 | 0.010192 | 0.008993 |

All five measures improved on each full-frame comparison. All 216
required tiles and 1,846 of 1,848 extra tiles aligned at zero. One
extra tile on 40 remained ambiguous in both Adobe Color runs. Local
errors remain. In the reverse run, the top-right 512 × 512 box on
40 improved from p95 3.4841 to 3.3896. Its bottom-left box had
205 pixels at ΔE00 ≥ 3, up from 179. The centre box on B had mean
ΔE00 1.2093 in the forward run. This remains an offline comparison.
[Untouched repeats still differ](reference-rendering.md#check-both-r6-mark-iii-reference-states).

#### Calibrate R6 detail after lens correction

Use the two full-size TIFFs from the preceding `--r6-lens` commands.
This [offline MLX experiment](../Scripts/r6_lens_residual.py) adjusts
the edited Adobe Color TIFF at 0 EV. It uses detail from the matching
neutral TIFF. Both must come from the same upright ISO 100 original.
Keep automatic lateral CA off. Untouched import, Monochrome, exposure
changes and the desktop export are outside this experiment.

Use the [local MLX environment](#calibrate-an-offline-q3-import-replay).
For each training scene, supply the native **Adobe Color first**, then
native neutral, then two independent Lightroom I10 exports at the
same settings. Check the third repeat separately. Keep all images and
weights local. Replay takes the two native TIFFs of another scene.
Choose new output paths.

```sh
"$py" Scripts/r6_lens_residual.py train lens.safetensors \
  --example "$color_a" "$neutral_a" "$a_I10a" "$a_I10b" \
  --example "$color_b" "$neutral_b" "$b_I10a" "$b_I10b"
"$py" Scripts/r6_lens_residual.py apply lens.safetensors \
  "$other_color" "$other_neutral" corrected.tif
"$py" Scripts/reference_score.py corrected.tif "$other_I10a" "$other_I10b" --gradients
```

The script checks full dimensions, distinct inputs and nine aligned
tiles. Training requires identical reference pixels. The TIFFs cannot
verify profile identity, control settings or input order. Keep the
originals and readback together and use separate weights from the
[lens-off fit](#calibrate-r6-adobe-color-detail-from-the-original-mosaic).

Distortion moves the samples away from their original Bayer sites.
On the corrected image grid, use local Lab contrast from both renders,
directional differences in Adobe Color and the change from neutral.
The network uses the same four convolution layers as the lens-off
experiment. Keep the predicted lightness adjustment and protect local
contrast. Subtract half the 5 × 5 binomial average of the chroma
adjustment. Halve the remainder and limit the vector smoothly to
0.5 Lab units. Fade this learned correction near black and white.

Finally, suppress isolated chroma spikes on the corrected TIFF at
fixed L*. Use a 3 × 3 binomial average of a* and b*. For squared
chroma distance E from that average, move a fraction 0.25 E / (E + 0.04)
towards it. This separate step can also affect dark and bright pixels
and has no 0.5-unit limit. Both steps preserve RGB16 endpoints.

For the measured fit, supply six examples in order A, B, 40, 37, 32,
33 from the preceding comparison, using the forward sweep. Each
contributes 1,536 windows of 16 × 16 pixels. We checked both switch
orders on those scenes. Two scenes had identical targets across orders,
leaving ten distinct training-scene comparisons. We froze the model
before testing Photography Blog 12, 20, 04, 39 and 16. These five
previously measured scenes share a review with training images.
Each comparison covers 32,294,400 pixels and 64,577,200 adjacent pairs.

The first trial reduced the count at ΔE00 ≥ 3 on sample 20 from
288,996 to 188,068 but increased reversed and spurious colour edges.
We rejected it and used those results to revise the final chroma
filter. All eleven scenes are development data. No weights ship.

Both versions below passed the reference gates on all 15 targets.
Each column gives equal weight to each distinct target in its group.
Counts are totals. The baseline is the unchanged Adobe Color output
from `--r6-lens`.

| Measure | Six training scenes, native (10) | Paired (10) | Five other scenes, native (5) | Paired (5) |
|---|---:|---:|---:|---:|
| Average mean ΔE00 | 0.628124 | 0.552925 | 0.593828 | 0.545644 |
| Average p95 ΔE00 | 1.656825 | 1.479742 | 1.387600 | 1.278088 |
| Pixels at ΔE00 ≥ 3 | 3,109,743 | 2,102,360 | 740,624 | 543,536 |
| Average linear Y SSIM | 0.997428 | 0.998849 | 0.994114 | 0.997927 |
| Average linear Y RMSE | 0.004574 | 0.003395 | 0.003950 | 0.003104 |
| Reversed Y edges | 6,405,137 | 4,717,201 | 5,573,876 | 3,458,221 |
| Spurious colour edges | 393,436 | 278,230 | 272,585 | 230,866 |

All five image measures improved on each full frame. The same held
for gradient MAE and counts of missed, reversed and spurious changes,
each measured on linear Y and Lab a*b*. All 135 required tiles and
1,150 of 1,155 extra tiles aligned at zero. The same five remained
ambiguous. Black and white channel masks matched the native output.

Local errors still matter. Of 720 gradient measures across six
brightness bands, 44 worsened. The 75 centre and corner boxes
(512 × 512) all improved in mean and p95, but four gained pixels at
ΔE00 ≥ 3, two lost SSIM and six increased RMSE. The top-right p95 on
40 fell from 3.390 to 3.159 in the reverse sweep. Six of 60 full-frame
error subgroup counts increased. On 20 the colour-only count rose
from 154,309 to 171,599 while the count failing both lightness and
colour fell from 21,030 to 3,575. The final total was 204,022.
Check independent shoots before considering this for desktop output.

#### Isolate warm highlights before Adobe Color

On Photography Blog samples 39 and 40, changing just the neutral input
to a fixed Adobe Color replay removed every ΔE00 ≥ 3 error in the
smooth warm highlights below. This localizes part of the error to the
input to the Look. It does not identify a particular camera curve.

Use the original RF20mm CR3s at ISO 100, the two native `--r6-lens`
commands above and the forward `N10` and `I10` references. Both controls
have lens correction on and automatic lateral CA off at 0 EV. Each
Lightroom Classic 16.1 process 15.4 triplicate repeated exactly. All
nine registration tiles aligned between the two reference stages and
between each native render and its reference. Keep the original grid.

For each neutral TIFF, decode ProPhoto RGB16 to linear RGB. Run
[`sg_look_replay`](../Zig/profile_render.zig) with the same local Adobe
Color XMP and the 4,097 samples from `sg_fitted_response`. This inverts
the fitted tone on the RGB extremes, applies the Look table, restores
the tone and applies the XMP point curve. Round the result through
float32 before ProPhoto RGB16 encoding. Compare both replays to
Lightroom I10. The replays omit spatial detail. Native Color includes
it. The earlier captures lack a Look file digest.

Select pixels on Lightroom N10 in D50 Lab with L* ≥ 90 and b* > 5.
Exclude a pixel if any channel is 0 or 65,535 on either native output,
either reference or either replay. The smooth subset requires four
direct neighbours on N10, each differing by less than 0.5 in every
Lab component from the centre. Count pixels at ΔE00 ≥ 3 in each
column. Only the last replay takes Lightroom pixels as input.

| RF20mm sample | Warm group | Before exclusions | Scored pixels | Native Color | Replay from native N10 | Replay from Lightroom N10 |
|---|---|---:|---:|---:|---:|---:|
| 40 | All | 928,351 | 925,852 | 225,158 | 230,900 | 6,621 |
| 40 | Smooth | 174,328 | 174,142 | 37,711 | 37,688 | 0 |
| 39 | All | 2,420,083 | 2,420,004 | 5,158 | 6,411 | 5,987 |
| 39 | Smooth | 820,440 | 820,440 | 239 | 225 | 0 |

On smooth pixels the replay p95 fell from 4.866 to 1.458 on 40 and
from 0.736 to 0.513 on 39. The result changes outside smooth areas.
Of the 6,411 warm errors on 39, 1,214 persisted and 4,773 new ones
appeared. The Lightroom input is a diagnostic only. It cannot serve
as an independent render or establish parity.

The same substitution raised p95 from 0.603 to 0.650 on the cooler
highlights of sample 12. Use the same lightness test with b* < −5.
Of 402,512 pixels, 402,110 survived the endpoint exclusions. Counts
at ΔE00 ≥ 3 fell from 16 to two despite the p95 increase.

We also tested preserving more of the channel separation before the
camera HueSatMap. Let M be exposed matrix RGB, F its current
[shoulder](../Zig/profile_headroom.zig) output and R the normalized
red camera neutral. Above the knee, for positive channels only, blend
F towards M × max(F) / max(M). Use weight
`clamp((F.red − F.blue) × (1/R − 1)², 0, 1)`. This preserves the peak
and middle channel fraction. Keep the same camera tables, black
estimate, tone and optional Look. Omit final spatial detail and retain
the original pixel if either output has a channel endpoint.

Reject this blend. In the upper-right 512 × 512 pixels of 40,
the count at ΔE00 ≥ 3 fell from 6,276 to 2,847 on neutral and from
23,381 to 7,049 on Color. Across a grid starting at (0, 0) with a
12-pixel stride in both axes, the neutral count **rose** from
2,170 to 2,352 of 224,460 while Color fell from 13,683 to 12,058.
On 39 the upper-right neutral count also rose from 1,501 to 1,508.
The grid samples one pixel phase. These development checks leave
the renderer unchanged.

#### Locate R6 highlight compression with synthetic colours

On a linear ProPhoto (0.4, 0.4, 1) patch, the two orders in this test differed by
9.55 ΔE00 on sample 40. Compressing linear ProPhoto RGB **after** the
camera matrix gave 0.37 ΔE00 against Lightroom neutral. Applying the
same curve to white-balanced camera RGB first gave 9.74. A grey ramp
alone cannot distinguish these orders.

Use the public 40, A, B and 33 conversions above. Copy only the camera
make, model, unique camera model, both illuminants, colour matrices,
camera calibrations, AnalogBalance, AsShotNeutral, BaselineExposure
and both calibration signatures. Use the local Adobe Standard DCP.
Match CameraCalibrationSignature (50931) to ProfileCalibrationSignature
(50932) in the DCP. On 40, omitting 50931 alone changed Lightroom's
As Shot reading from 6000 K and tint +5 to 5950 K and +7. On A it
changed tint from +8 to +7 at 7350 K. The earlier
[chart study](#test-an-r6-colour-correction-learned-from-synthetic-patches)
used a white level of 14507 and omitted 50931. Keep those results separate.

Make a 48-column, 32-row RGGB chart with 48-pixel square patches,
a 64-pixel black border and two more pixels cropped on each side.
In linear ProPhoto HSV take every combination of hue 0° to 350° by
10°, saturation 0.15, 0.35 and 0.60, and value 0.125, 0.20, 0.25,
0.325, 0.40, 0.50, 0.60, 0.70, 0.80, 0.90, 1 and 1.15, with
value varying fastest. Append 240 greys equally spaced from 0 to
1.18 inclusive. Undo the [forward matrix](../Zig/dcp_matrix.zig)
and +0.26 EV gain, then multiply by camera neutral. For synthesis and
prediction derive the DCP transform from the matching CR3 and use
its full-precision neutral (1024 divided by each recorded gain).
Retain the conversion's rounded AsShotNeutral in the chart metadata.
Clamp to the unit interval and round to the nearest sensor code from 512 to 13995.
Use the quantised values for both predictions.

Capture the [paired SDR profiles](reference-rendering.md#check-adobe-color-and-adobe-monochrome-together)
at 0 EV. Alongside the four calibrated frames use the two signature
controls above and permute the two calibrated patch layouts separately
with NumPy `default_rng(172).shuffle` on a fresh array of indices.
Take the rounded RGB16 median of the central 12 × 12 pixels per patch
and undo the permutation. The eight charts each produced exact repeats
for neutral, Adobe Color and Adobe Monochrome in Lightroom Classic
16.1 build 202612111216, process 15.4. Six of eight untouched
imports repeated exactly. None enters this comparison.

For each calibration require the three requested camera signals strictly
between 0.01 and 0.98. Exclude the one remaining patch that triggers
green recovery. Require positive channels below one immediately after
both matrix-order predictions in ProPhoto, and exclude channel endpoints
in neutral and Color targets and predictions. After shuffling, mean
ΔE00 between Lightroom Adobe Color patch medians stayed below 0.00003
on both charts. For Monochrome both means rounded to 0.299, with
seven patches at ΔE00 ≥ 3 on each chart. Keep Monochrome out of the
pointwise comparison.

Compare the current plain lens-on colour transform with a patch
experiment. Use zero scene black and omit spatial detail in both.
The experiment makes three changes.

1. Run [patchHighlights](../Zig/colour_tone.zig) on the sensor values.
2. After conversion to linear ProPhoto, apply the DCP HueSatMap before
   the [patch shoulder](../Zig/profile_headroom.zig). This map has
   one value slice. Evaluate it at one quarter of the exposed signal
   and restore the factor of four to avoid clipping its value gain.
   Keep the DCP LookTable after compression.
3. For neutral, replace the final tone interpolation with
   [colour_tone.apply](../Zig/colour_tone.zig). For Adobe Color use
   the same interpolation after the creative map and before its
   point curve.

The table shows mean ΔE00 on chromatic patches, weighted equally.
The grey patches are separate controls.

| Source | Patches | Neutral current | Neutral trial | Color current | Color trial |
|---|---:|---:|---:|---:|---:|
| 40 | 1,156 | 0.78121 | 0.19011 | 0.82952 | 0.23763 |
| A | 1,152 | 0.80221 | 0.21788 | 0.86306 | 0.24783 |
| B | 1,156 | 0.77490 | 0.18254 | 0.82441 | 0.23404 |
| 33 | 1,166 | 0.74248 | 0.18842 | 0.77549 | 0.24402 |

Across 4,630 chromatic patches the count at ΔE00 ≥ 3 fell from 164 to
zero on neutral and from 194 to zero on Color. Moving the HueSatMap
alone on 40 reduced that chart's Color count from 55 to six. The
first two charts informed the experiment. B and 33 checked transfer
to other calibrations.

A follow-up on these same patches kept the hue and tone changes but
used a different sensor lift. Apply the existing `balance` calculation
in [colour_tone.zig](../Zig/colour_tone.zig) with the camera neutral
and a 0.25 knee. Omit the exposure attenuation and peak fade.
No lifted channel reached sensor white on these patches. Across the
4,630 chromatic patches the resulting mean and maximum ΔE00 were
0.06043 and 0.22812 on neutral and 0.14809 and 0.87252 on Color.
This is a development result on unclipped signals.

**Keep the renderer unchanged.** On the preceding 12-pixel grid,
compare the current transform and the three-step trial from the table
against the real N10 and I10 references without final spatial detail.
Limit the trial to positive matrix RGB where the peak
before or after the HueSatMap exceeds the knee. Require all camera
channels strictly between 0.01 and 0.98. Require green ≤ 0.5 or the
mean of white-balanced red and blue ≤ 1. Compare sensor RGB before
and after [green recovery](../Zig/profile_headroom.zig) and keep the
original prediction on any change. On 40 this last check excluded
727 of 30,679 candidates that inherited a lift from neighbours.
Retain original pixels at either RGB16 endpoint. The Color count
at ΔE00 ≥ 3 fell from 13,683 to 12,057 of 224,460. On 04 mean Color error
rose from 1.29909 to 1.30026 and neutral p95 rose from 0.85617 to
0.86579. The 0.25-knee follow-up also raised neutral p95 on 04,
to 0.86583. Flat patches do not test spatial detail or the transition
into sensor clipping.

#### Trace R6 shadow colour through the Adobe Color profile

**Keep the current renderer.** Changing how Adobe Color interpolates
near grey reduced the number of pixels at ΔE00 ≥ 3 from 470,141 to
427,725 across three CR3s. On sample 04 it also erased more strong
colour edges than it recovered.

Use the historical ISO 100, As Shot, 0 EV controls in Lightroom
Classic 16.1, process 15.4. Turn off optional lens corrections,
chromatic aberration removal, sharpening and noise reduction. Keep
mandatory geometry. Compare the controlled Adobe Color export with
a repeat and check registration against its neutral counterpart.
These measurements exclude untouched imports, Monochrome and +1 EV.

**Isolate the profile.** Use Photography Blog 02, 03, 04, 05, 06, 16,
24, 32, 33, 37, 39, 40 and the A and B examples above. Start at (6, 6)
and step by 13 in both axes. Exclude 2,271 samples with a channel at
either RGB16 endpoint in either export. All 126 registration tiles
aligned at zero shift. Starting with Lightroom neutral, the existing
Look replay missed by at least 3 ΔE00 on 2,034 of 2,671,659 samples.

Invert the [inset tone interpolation](../Zig/colour_tone.zig) on
neutral, apply the Look, then restore the tone and apply the point
curve with inset interpolation in sRGB-encoded coordinates, retaining
ProPhoto primaries. This left 1,995 such errors. Changing the first
Look table weight as well brought the count to zero, with maximum
ΔE00 of 1.021 rounded up. Mean and p95 improved on all 14 scenes
relative to the original replay. This test starts with Lightroom
pixels, so it cannot measure independent RAW rendering.

**Test the weight alone on original CR3s.** Keep the native tone,
point curve and spatial processing. In the [Look table](../Zig/dcp_map.zig)
use linear saturation S and value V from the input HSV. For V < 1/15
and S < 2/15 set u = 1 − (1 − S)^(1/1.8). Transfer the following
weight from saturation index 1 to index 0 at value index 0, after
hue interpolation. Apply it only to the hue shift and saturation
scale. Leave all other weights unchanged.

```text
(1 − 15 V) × (max(0, 1 − 15 u) − max(0, 1 − 15 S))
```

All 27 registration tiles aligned and the RGB16 endpoint masks
were unchanged. Each row covers 32,294,400 pixels.

| Sample | Mean ΔE00 before | Mean ΔE00 after | p95 ΔE00 before | p95 ΔE00 after | Pixels ≥ 3 before | Pixels ≥ 3 after |
|---|---:|---:|---:|---:|---:|---:|
| 04 | 0.407954 | 0.374639 | 0.984634 | 0.797659 | 20,926 | 1,384 |
| 24 | 0.460871 | 0.460870 | 0.768260 | 0.768259 | 0 | 0 |
| 40 | 0.506670 | 0.475318 | 1.770546 | 1.619010 | 449,215 | 426,341 |

Check all 64,577,200 horizontal and vertical neighbour pairs per
frame. Count a missed colour edge when the D50 Lab a*b* distance
exceeds 1 in Lightroom and falls below 0.25 in the render. On 04
the trial lost 4,932 and recovered 4,651. On 40 it lost 5,245 and
recovered 5,362. Sample 24 gained one false brightness edge.

Group those 20,190 changed pairs by the mean of the two original
rendered C* values. Below 1, net misses rose by 612 on 04 and 780
on 40. Above 3, they fell by 1,206 and 872 respectively. These are
changes on pairs selected by the outcome. They cannot estimate an
overall miss rate. Replaying the weight change from Lightroom
neutral missed none of these edges. Test the response near grey
before and after spatial filtering before changing the profile.

#### Separate R6 colour detail from lightness

**Keep this experiment offline.** On all 14 historical controls above,
an alternative to smoothing all three channels together reduced mean
and p95 ΔE00, linear Y RMSE and the six full-frame counts of missed,
reversed and spurious edges. Linear Y SSIM rose on every frame.
However, the [coherent edge check](#check-coherent-colour-edges)
on 32 found 210 spurious 4×4 colour transitions, up from 205.
The experiment also requires a second colour render.

Use the lens-off ISO 100 controls at 0 EV above. Keep the current
native RGB16 result B. Produce a second RGB16 image U from the same
reconstruction and geometry, bypassing the camera chroma cross and
final detail. Retain green recovery, the floor and the shoulder.
Apply the first-node weight change from the preceding section to U
only. Work in D50 Lab on the 6960 × 4640 output grid.

Fit on 04, 40 and 24, in that order. For each image reset NumPy
`default_rng(175)`. Draw 12,000 rows in [0, 4639), then 12,000 columns
in [0, 6959), then 12,000 integers in [0, 2). For each site include
the site and its right neighbour for 0 or lower neighbour for 1.
Keep repeated samples. Use only these 72,000 observations.
Five random pairs on 40 also occur in the edge failure set. The other
11 frames informed model selection. These are development measurements
on related shoots.

Use separate coefficients for red, green and blue positions in the
upright RGGB crop. Reflect without repeating boundary pixels.
In U form five Lab contrasts on a 5×5 neighbourhood. For the first
three take the mean of the four axial neighbours, the four diagonal
neighbours and the four axial neighbours two pixels away respectively,
each minus the centre. On green sites also take half the difference
between vertical and horizontal pair means at distances one and two,
using vertical minus horizontal on red rows and the opposite on blue
rows. Use zeros for these two contrasts on other sites. Divide all
15 components by the square root of one plus their mean square.

Predict Lightroom a*b* minus U a*b* from those features. Predict
Lightroom L* minus B L* separately, appending z / sqrt(1 + z²)
where z is U L* minus B L*. For each fit use four weighted least
squares solves with identity added to the unnormalised Gram matrix
and no intercept. Start at unit weights. After each solve use
1 / sqrt(1 + (e / s)²), with residual norm e and scale s of 1 for
colour and 0.5 for lightness.

Add the predicted colour to U a*b* and take its difference from B
a*b*. Use that difference and the predicted lightness change as two
updates to B. Limit each update d to d / sqrt(1 + (‖d‖ / s)²) with
the same scales. Then divide both by sqrt(1 + E / 4), where E is the
mean squared a*b* distance in U to the four direct neighbours. Encode
RGB16 and retain B at either channel limit in either result.

All 126 required tiles aligned at zero displacement. Endpoint masks
were identical. The two averages below weight scenes equally. Counts
cover 452,121,600 pixels and 904,080,800 adjacent pairs.

| Measure | Native | Trial |
|---|---:|---:|
| Mean ΔE00 | 0.506943 | 0.441409 |
| Mean frame p95 ΔE00 | 1.313507 | 1.086947 |
| Pixels with ΔE00 ≥ 3 | 2,423,257 | 1,892,663 |
| Missed colour edges | 546,680 | 274,631 |
| Reversed colour edges | 446,742 | 347,525 |
| Spurious colour edges | 324,303 | 202,905 |
| Missed luminance edges | 5,108,019 | 3,352,020 |
| Reversed luminance edges | 2,128,523 | 1,671,063 |
| Spurious luminance edges | 5,006,774 | 3,190,246 |

Omitting the E term reduced the overall severe count further to
1,588,258 but introduced one severe error on 24 and 518 extra
luminance reversals on 37. Both regressions disappeared with E.

**Check the exposure response separately.** Use the two matched
Adobe Color pairs on 39 and 40 with explicit profile digests. The
exports on 39 differ from the historical controls. Leaving +1 EV
unchanged while correcting only 0 EV can worsen the response even
when the absolute errors fall.

Estimate the slope of +1 EV L* against 0 EV L* from the two native
renders, sampling from the origin every eighth pixel in each axis.
Use the median +1 EV lightness in each nearest integer 0 EV bin with
more than 16 samples. Interpolate missing medians linearly with flat
ends. Smooth with [1, 4, 6, 4, 1] / 16 using repeated endpoints.
Take centred differences, one-sided at the ends, and clamp to [0, 2].
Interpolate the slope at B L* and multiply the complete 0 EV Lab
update after quantisation by that slope. Add to the native +1 EV
Lab and protect endpoints. Finally apply the
[range protection](../Scripts/r6_residual.py) within 8 L* of black
and white independently to both results.

| Sample | Response RMS L* before | Response RMS L* after | Pixels with error ≥ 3 L* before | Pixels with error ≥ 3 L* after |
|---|---:|---:|---:|---:|
| 39 | 0.193543 | 0.187731 | 214 | 206 |
| 40 | 0.253225 | 0.250480 | 209 | 205 |

Among 59,508,433 strong reference responses, one miss on 39 and
zero on 40 remained. Neither pair had a reversal. Omitting range
protection gave two misses on 40. All four absolute renders also
improved mean and p95 ΔE00. Only two pairs test this exposure step,
and 40 contributed to the fit.

### Read embedded R6 Mark III lens corrections

The Python renderer in `Scripts/profile_render.py` can apply distortion and shading from the matching
converted DNG with `--r6-lens`. The original tests used CR3 camera samples.
This was checked on two upright, full-size EOS R6 Mark III frames.
A used the RF50mm F1.4 L VCM at f/7.1 and B the RF45mm F1.2 STM at
f/5.6. The [reader](../Scripts/r6_lens.py) checks the lens, aperture,
focal length, crop, optical centre and model before using the embedded
profile. Verify the conversion against the original sensor samples
first. The optical metadata alone cannot establish that pairing.

The mandatory per-channel DNG warp leaves green unchanged. Run that
warp with a two-pixel border from the real sensor margins. The
[second pass](../Zig/sony_ca.zig) samples the three channels together
at pixel centres, before the shadow estimate and camera profile.

* Convert focal length to pixels with `F = focal_mm × 6982 / 36`.
  Use the active width here. The displayed crop is 6960 pixels wide.
* For distance `r` from the crop centre (3480, 2320), let `t = (r/F)²`.
  Multiply both offsets by `g = ScaleFactor × (1 + t (k1 + t (k2 + t k3)))`.
  The three radial terms and scale come from the embedded perspective model.
* Linearly interpolate the embedded illumination table at the **source**
  radius `r g / F` and divide each resampled channel by that illumination.
  Reject uncovered radii instead of extending the table.

The [R6 sweeps](reference-rendering.md#check-both-r6-mark-iii-reference-states)
separate lens correction from automatic lateral CA. In the reverse neutral
sweep, the metadata model predicted lens-on to lens-off displacement with
p95 residuals of 0.107 px on A and 0.048 px on B over 816 patches per frame.
On B, using the source radius reduced mean absolute error in the green
channel from 130.46 to 54.70 RGB16 codes over 77,090 smooth midtone
windows. Neither the distortion coefficients nor the illumination table
were fitted to those exports.

Set `probe` to the matching `--dht-dcb --canon-levels` output, `converted`
to the verified lossless conversion, `canon_dcp` to Adobe Standard for this
camera, `ramp` to the measured tone directory and `look` to Adobe Color.
Use the reverse sweep's `I10a` as the ProPhoto reference. Compare that
same output with both orders of the lens-on, automatic CA-off pair.

```sh
"$py" Scripts/profile_render.py "$probe" "$canon_dcp" "$out" \
  --reference-dng "$converted" --camera-warp --bicubic --r6-lens \
  --auto-black --patch-shoulder --early-shoulder --recover-green \
  --cross-chroma --green-detail --measured-tone "$ramp" \
  --enhanced-profile "$look" --import-iso 100 --import-detail \
  --prophoto-reference "$I10a"
"$py" Scripts/reference_score.py "$out" "$I10a" "$I10b" --gradients
```

For neutral, omit the enhanced profile, ISO and detail options and use
`N10a` and `N10b`. Repeat the [77-tile check](#recover-weak-detail-on-lossless-zr-imports)
with the candidate and each first export. Each comparison below covers
32,294,400 pixels.

| Frame | Treatment | Order | Mean ΔE00 | p95 ΔE00 | Linear Y SSIM | Linear Y RMSE |
|---|---|---|---:|---:|---:|---:|
| A | Neutral | Forward | 0.52538 | 1.16890 | 0.999622 | 0.001165 |
| A | Neutral | Reverse | 0.52662 | 1.17541 | 0.999632 | 0.001163 |
| B | Neutral | Forward | 0.79527 | 2.05880 | 0.999178 | 0.002444 |
| B | Neutral | Reverse | 0.79608 | 2.06133 | 0.999171 | 0.002445 |
| A | Adobe Color | Forward | 0.60157 | 1.39683 | 0.997975 | 0.002482 |
| A | Adobe Color | Reverse | 0.60385 | 1.40234 | 0.997982 | 0.002481 |
| B | Adobe Color | Forward | 0.80255 | 2.36285 | 0.995152 | 0.005847 |
| B | Adobe Color | Reverse | 0.80287 | 2.36327 | 0.995148 | 0.005847 |

All eight comparisons passed with nine primary and 77 dense tiles at
zero displacement. These are **two exposures**. The same candidate
pixels were scored against each order separately. The lens-off R6
renders and both Sony α7 IV tone variants retained their previous
RGB16 values.

A separate control used radial and illumination polynomials fitted
to the forward neutral pairs. The embedded model lowered mean Adobe
Color error on both frames. On A, reverse p95 rose from 1.40211 to
1.40234 and the count of pixels at ΔE00 ≥ 3 rose from 136,356 to
136,504. Both frames also had more missed colour transitions in
reverse. Keep this an opt-in diagnostic. Automatic lateral CA remains
off, so neither exposure qualifies for an untouched import score.

#### Test RF20mm correction on converted R6 Mark III files

The optional `--r6-lens` path now reads the RF20mm F1.4 L VCM
profile. We checked [Photography Blog](https://www.photographyblog.com/reviews/canon_eos_r6_mark_iii_review)
samples 40 at f/5 and 37 at f/1.4. Both are upright ISO 100 frames.
We verified the sensor samples in each lossless conversion against
the original CR3 before rendering.

At f/1.4 the final two shading knots lie outside the image and below
the minimum supported illumination of 1/8. Validate the whole curve
for finite, increasing radii and positive, nonincreasing illumination.
Keep the first knot at or beyond the mapped corner and every earlier
knot. All retained points must meet the 1/8 limit. The sampler checks
that source radius increases throughout the crop.

The converted DNG reader now uses the native CR3 reader’s crop
rule for all three lenses. It accepted all 15 paired conversions
above, up from 10. On Photography Blog RF45mm F1.2 STM frames 03,
04, 05, 06 and 16 at f/1.2, the final illumination sample was
0.099988. The first sample covering the mapped corner ranged from
0.214382 to 0.264803. Applying the 1/8 limit to the unused tail had
rejected all five profiles.

Repeat the [lens sweep](reference-rendering.md#diagnose-lens-repeatability)
on both originals in the same file order, reversing the switch order
in the second batch. We used Lightroom Classic 16.1, process 15.4.
With automatic lateral CA off, all 48 pairwise comparisons within
triplicates matched exactly. With it on, all 48 differed. Each set
of three comparisons shares exports. Even with it off, the two runs
differed on both Adobe Color frames with lens correction enabled.
Keep these edited controls separate from untouched import.

Use the [converted DNG command](#render-a-converted-r6-mark-iii-dng)
with `--r6-lens`. For Adobe Color add `--import-iso 100 --import-detail`
to the enhanced profile command and compare to I10a and I10b.
For neutral omit the enhanced profile and import filters and compare
to N10a and N10b. Score the same output against both runs.

| RF20mm treatment | Files passed in both runs | Highest mean ΔE00 | Highest p95 ΔE00 | Lowest Y SSIM |
|---|---:|---:|---:|---:|
| Adobe Color | 2/2 | 0.823367 | 1.978967 | 0.996295 |
| Neutral | 2/2 | 0.887163 | 2.044725 | 0.998378 |

All 72 required tiles and 614 of 616 additional tiles aligned at
zero. One additional tile on 40 was ambiguous in both Adobe Color
runs. With `--r6-lens` omitted, both files also passed the corresponding
I00 and N00 controls in both runs. Each full frame has 32,294,400
pixels. These results cover two exposures and one lens.

## Check green recovery and dark surrounds

The following options are for the offline camera renderer. The baseline is the DHT render with `--patch-shoulder`. Keep the same RAW input, matching reference DNG, local profile, measured tone and ProPhoto ICC.

1. `--camera-warp` samples each channel before colour mixing. It uses the active margins around the crop, including the offset between the native and converted origins for the two Canon controls. Use `--canon-levels` during CR3 extraction. The DNG must describe the same sensor capture. A metadata match alone is insufficient.
2. Add `--bicubic` to compare the [measured cubic kernel](#measure-warp-phase) with bilinear interpolation. Planes with exact identity coefficients pass through unchanged. Other planes require the full 4 × 4 footprint in the active area. Cubic overshoot is bounded when writing camera RGB16, after both axes.
3. Add `--cross-chroma` after the warp. Four axial neighbours supply up to half the chroma. Differences in white-balanced brightness are removed before weighting colour differences. The filter fades out in the final 5% of camera range. Test the older 5 × 5 filter separately.
4. Add `--early-shoulder` to compress the exposed peak and minimum immediately after the matrix. Undo the exposure multiplier for HueSatMap, then reapply it before LookTable. The measured tone and optional enhanced profile keep their existing order.
5. Add `--recover-green` to estimate green before the matrix when its white balance gain is one. Add the positive excess of mean white-balanced red and blue above unity. Fade the estimate in from green 0.5 to 0.9. Fade it out as the weaker red or blue falls from two thirds to half of the stronger. The four adjacent pixels can contribute up to three eighths of the estimated lift. This damps abrupt changes without filtering the measured green channel. Dark pixels and strong red or blue retain their own estimate. Fully clipped detail remains lost.

For the combined neutral experiment, set `frame` to the probe output directory and `source` to the original Q3 DNG or the same-frame lossless Canon conversion. Add `--enhanced-profile "$look"` only for the separate Adobe Color comparison, with the corresponding Look pair and a new output.

```sh
"$py" Scripts/profile_render.py "$frame" "$dcp" "$out" --reference-dng "$source" \
  --prophoto-reference "$neutral" --measured-tone "$ramp" --camera-warp --bicubic \
  --cross-chroma --patch-shoulder --early-shoulder --recover-green
"$py" Scripts/reference_score.py "$out" "$neutral" "$repeat"
```

### Independent channel sweep

Generate four synthetic Q3 DNGs. Run the [capture script](reference-rendering.md#reuse-the-silvergrain-catalogue) once after preparation. Set `raw` and `dcp` to the Q3 sample and matching profile. The comparisons below use the existing LibRaw build and zero slider exposure.

```sh
"$py" Scripts/profile_patches.py prepare "$lab" --stress --source "$raw" \
  --lightroom 16.1 --process 15.4 --reuse-catalogue "$base"
# Run SilvergrainReference in Lightroom and wait for complete.
mkdir "$lab/candidates"
for f in Frame001 Frame002 Frame003 Frame004; do
  LIBRAW_ROOT="$PWD/.build/LibRaw" Scripts/profile-probe.sh "$lab/inputs/$f.dng" \
    "$dcp" auto --output "$lab/$f" --dht
  "$py" Scripts/profile_render.py "$lab/$f" "$dcp" "$lab/candidates/$f.tif" \
    --reference-dng "$lab/inputs/$f.dng" --prophoto-reference "$lab/neutral/$f.tif" \
    --measured-tone "$ramp" --patch-shoulder --early-shoulder --recover-green
done
"$py" Scripts/profile_patches.py score-stress "$lab" --source "$raw" --candidates "$lab/candidates"
```

Use a new candidate directory for each variant. The first two charts hold red and blue fixed along each row while green approaches sensor white, including steps one, two and four sensor codes below clipping. The other two repeat the same grey steps on different surrounds. Score the central 24 × 24 median of each patch in ProPhoto RGB16. Require identical neutral repeats and exact regenerated inputs. These are patch measurements, separate from full-image parity.

### Lightroom Classic 16.1 results

Build 202612111216, process 15.4. The first two columns of results isolate shoulder placement. Green recovery was then enabled. The wider recovery transition was selected after inspecting the channel sweeps. These charts are development controls.

| Control | Patches | Late shoulder mean ΔE00 | Early shoulder mean ΔE00 | Early with recovery mean ΔE00 |
|---|---:|---:|---:|---:|
| Green sweep, As Shot | 384 | 3.432 | 3.028 | 1.134 |
| Green sweep, warm | 384 | 3.233 | 2.924 | 1.114 |
| Original charts, above unity with sensor clipping | 119 | 1.468 | 0.903 | 0.268 |
| Original charts, above unity without sensor clipping | 105 | 2.716 | 1.138 | 1.138 |

The two Lightroom surrounds differed by 0.012 mean ΔE00 across 96 paired grey patches. A second automatic black correction worsened dark grey accuracy on all seven supported original charts. Keep the original measured tone.

Compared with `7e39e07`, the combined camera experiment reduced mean and p95 ΔE00 on all six frames for each treatment. Each frame has equal weight. The Q3 baseline already used bilinear camera warp. The Canon baseline used corrected sensor levels without warp. The last two renders differ only in the warp sampler. Keys uses the earlier cubic kernel from `521f0c9` with a = −0.75.

| Controlled treatment | Frames | 7e39e07 mean ΔE00 | Keys mean ΔE00 | Measured mean ΔE00 | Frames passing after |
|---|---:|---:|---:|---:|---:|
| Q3 neutral | 4 | 2.184 | 1.840 | 1.708 | 0 |
| Q3 with Adobe Color | 4 | 2.290 | 1.925 | 1.785 | 0 |
| R6 Mark III neutral | 2 | 1.187 | 1.096 | 1.067 | 1 |
| R6 Mark III with Adobe Color | 2 | 1.271 | 1.180 | 1.148 | 1 |

All 12 controlled references repeated exactly. All 77 dense tiles per pair registered at zero. The two isolated Look replay reports matched the earlier reports byte for byte. The second Canon frame now clears the neutral p95 threshold at 2.837. It still misses neutral mean at 1.311 and both Adobe Color thresholds. Check for local colour jumps at clipped edges.

**Untouched import.** The same offline Adobe Color candidate scored 2.409 mean ΔE00 against the four Q3 imports. None passed. Lightroom kept its default sharpening and colour noise reduction on import. Reject both Canon import comparisons because 308 and 196 pixels changed between repeats. Develop and JPEG delivery remain separate.

### Separate lightness from colour error

Can a change to Lab lightness alone pass the two ΔE00 limits? On each registered pair, convert both renders to D50 Lab with `prophoto.lab`. Replace only the candidate L* with the reference L* and recompute ΔE00 for every pixel. The colour terms, including the chroma and hue interaction, stay fixed. The squared lightness term falls to zero. This gives a lower bound on both the full-frame mean and p95, even if the ideal Lab value is outside the output gamut. Keep these bounds separate from actual scores.

On the measured-tone diagnostic at `21a0b73`, 38 of 52 Lightroom Classic 16.1 comparisons passed. Twelve of the 14 misses still exceeded a colour limit with perfect lightness. The table gives the closest neutral miss after substitution and the only two cases where both bounds were below the limits.

| Comparison | Mean ΔE00 before | Mean ΔE00 with reference L* | p95 ΔE00 before | p95 ΔE00 with reference L* |
|---|---:|---:|---:|---:|
| Leica Q3 E neutral | 0.98138 | 0.87829 | 3.10098 | 3.01027 |
| Nikon ZR 5 Adobe Color | 1.07282 | 0.91434 | 2.78954 | 2.65837 |
| Nikon ZR 5 untouched | 1.08710 | 0.84133 | 2.77337 | 2.43632 |

These bounds apply only when a* and b* stay fixed. A change earlier in the RGB pipeline can affect all three coordinates. An actual candidate still needs a separate SSIM and detail check.

### Check shadow detail

Add `--gradients` to the [reference score](../Scripts/reference_score.py) command for both the unchanged render and the experiment. The option adds a diagnostic after repeat and registration checks. It leaves the pass criteria unchanged.

Compare `gradients` at native resolution and `gradients_4x4` at quarter
width and height. For the second report, average linear ProPhoto RGB
over non-overlapping 4×4 blocks from the top left, then compute Y and
D50 Lab without rounding back to 16 bits. Drop incomplete blocks on
the right and bottom. The same thresholds apply at both scales.

Each horizontal and vertical neighbour pair counts once. The brighter reference pixel sets the band in linear ProPhoto Y. Each `min_y` is inclusive and the next band's lower limit is exclusive. Check the bands above the shadows too. A curve can preserve the darkest edges while reducing contrast where the correction starts.

- Divide `missed` and `reversed` by `strong`. A strong change exceeds 0.001 in magnitude. A miss is flat in the render. A reversal is strong in both images with opposite signs.
- Divide `spurious` by `flat`. A flat change is below 0.00025 in magnitude. A spurious edge is flat in the reference and strong in the render.
- Compare `mae`, the mean absolute error between signed changes across all `pairs` in the band. Empty bands report `null`. Skip rates with a zero denominator.

Each band also reports `colour` for the same pairs. Compare the signed
D50 Lab (a*, b*) change between neighbours, excluding lightness. A strong
colour change has length above 1 and a flat one has length below 0.25.
A miss is strong in Lightroom and flat in the render. A spurious change
is flat in Lightroom and strong in the render. A reversal requires two
strong vectors with a negative dot product. Use the colour counts for
the denominators. Colour `mae` averages the length of the difference
between the two vectors over the band's `pairs`. These distances use
Lab units. The ΔE00 pass criteria are unchanged.

### Check display gradients near clipping

The `--gradients` report also includes `srgb8_gradients`. It simulates
an SDR display by converting linear ProPhoto RGB to linear sRGB with
D50 ICC colourants, clipping to the unit cube and applying the sRGB
transfer curve. Round once to 8 bits. These values describe the
simulation only. They do not measure an actual monitor.

For each `spacing` of 1 or 4 pixels, compare signed code changes from
each pixel to the pixel that far right or down. Use the original grid
at both spacings. Count each pair once. Divide `ge8` by `pairs` to get
the fraction where the signed change differs from Lightroom by at
least eight codes in any channel.

The `zero` and `max` lists repeat both counts for red, green and blue
in that order. A pair belongs to a subset if either reference pixel
has code 0 or 255 respectively in that channel. The error may be in
another channel. Subsets overlap. Use each subset's own denominator
and skip empty subsets.

### Check coherent colour edges

Use this diagnostic alongside `--gradients` when denoising changes
the number of isolated colour jumps. Supply three separate ProPhoto
RGB16 files for the same treatment.

```sh
.build/metrics-env/bin/python Scripts/colour_edges.py "$candidate" "$reference" "$repeat"
```

The Lightroom exports must agree pixel for pixel and all nine required
tiles must align at zero displacement. The command returns JSON and
exits with status 2 for ineligible inputs. It has no pass threshold.

Both scales pool horizontal and vertical differences in D50 Lab (a*, b*).

- At pixel scale, count pairs with room for two parallel pairs on each
  side. A coherent reference change has length above 1 and at least
  three of those four neighbours project more than 0.7 Lab units onto
  its unit direction.
- At block scale, average a* and b* over complete non-overlapping 4×4
  blocks from the top left. A change between adjacent means above 3
  counts without a neighbour vote.

For each scale, divide `missed` and `reversed` by `coherent`. A miss
has candidate length below one quarter of the threshold. A reversal
exceeds the threshold in the opposite half-plane. Divide `spurious`
by `flat` for changes above threshold where the reference length is
below one quarter of the threshold. Flat pairs need no vote.
On coherent pairs, `gain` divides the sum of candidate and reference
dot products by the sum of squared reference lengths. A value near
one can hide large errors. Check `mae`, the mean length of the vector
difference in Lab units, as well. Both are null without coherent pairs.

Use `pixel_by_y` to check whether an improvement holds in shadows and
highlights. The six rows repeat the pixel counts, including their
denominators, for the same brightness bands as `--gradients`. Use the
brighter **reference** pixel in each pair. The inclusive `min_y` values
are 0, 0.01, 1/64, 1/32, 1/16 and 1/8 in linear ProPhoto Y. Empty bands
have zero counts. Sum each count across rows to recover its `pixel` total.

On four [high ISO Q3 Adobe Color](reference-rendering.md#reconstruct-high-iso-q3-adobe-color)
controls (Q6, H1, H4 and H5), a rejected filter reduced missed individual
colour changes from 524,833 to 496,792 out of 465,675,383. Misses on
214,957,102 coherent changes rose from 96,890 to 107,636. H4 added 3,743
coherent misses, including 2,686 below Y = 0.01. All six H4 bands got
worse.

To reproduce the trial from `8651360`, work on the encoded ProPhoto
RGB16 output. For each channel, add one fifth of the difference between
the mean of the four immediate diagonal neighbours and the mean of
the eight axial neighbours at distances one and two. Multiply the
correction by the smaller of one and the brightest channel's remaining
headroom divided by 8,192 codes. Read the original pixels throughout,
round half up, clamp to RGB16 and keep a two-pixel border unchanged.

#### Separate fine detail from broad colour error

The same command returns `residual_rms` on eligible pairs. Each row
reports the square block `side` in pixels and the `count` of complete
blocks at that scale. Start at the top left and omit incomplete blocks
on the right and bottom. Average signed D50 Lab differences within
each block **before** squaring. The `lightness` result is the RMS of
the mean L* differences. The `colour` result is the square root of
the mean squared length of the a*, b* differences. Opposite errors
can cancel at a larger scale. Compare all five sides (1, 2, 4, 8 and 16)
alongside the edge counts. These diagnostics do not change the pass
thresholds.

On two [ISO 8000 Q3 imports](#isolate-the-q3-high-iso-colour-noise-estimate),
we compared two experimental camera filters. Both fitted a line per
camera channel against white-balanced brightness inside each window,
then averaged predictions from all windows containing the pixel.
Only the window size changed. Each image supplied 235,620 complete
16×16 blocks. Edge misses use the separate 4×4 test above.

| Frame | 16×16 colour RMS, 9×9 filter | 16×16 colour RMS, 25×25 filter | Coherent 4×4 changes | Missed, 9×9 | Missed, 25×25 |
|---|---:|---:|---:|---:|---:|
| Q6 | 2.6672 | 2.2675 | 240,725 | 3,606 | 5,943 |
| H1 | 2.4414 | 1.7468 | 77,401 | 1,714 | 4,555 |

The larger filter reduced broad colour error on both frames but
missed more edges. Neither version passed either import.

#### Test the Q3 brightness estimate

We kept the 9×9 filter fixed for this test. It used signed samples
after lens correction, before the camera profile. For each window
let Y be the 1:2:1 weighted mean of camera channels divided by their
as-shot neutral values. For channel C, use the slope

`(cov(C,Y) + k × prior) / (var(Y) + k)`

with population moments and
`k = (128 + 0.25 × max(0, mean(Y)))²` in 16-bit camera units. Form a
prior RGB vector by clamping the channel means to zero from below,
adding 32 times the neutral vector and dividing by the resulting
vector’s brightness. Use the corresponding channel for each slope.
Pass each line through the local means. Average predictions before
rounding. Both runs used the recorded ISO and retained the scene
colour fade near white and hard endpoint guards at both ends.

We estimated brightness weights on Q6 and H1. With NumPy’s
`default_rng(4771)`, sample 90,000 non-overlapping 8×8 blocks without
replacement per frame, in that order. Subtract each block’s channel
means and divide by its mean 1:2:1 brightness. Do the same for
Lightroom linear Y using its own mean. Require camera mean above 128,
Y mean between 0.002 and 0.8, peak Y below 0.99 and standard deviation
of normalized camera brightness below 0.15. This retained 8,283 and
12,139 blocks respectively. A least-squares fit
weighted equally by frame gave RGB fractions 0.241, 0.627 and 0.132.
The simpler 2:5:1 weights gave a correlation of 0.9163 against 0.8843
for 1:2:1. This fit includes Lightroom sharpening and tone processing.

To isolate the change, let e be the difference between the source and
filtered RGB, both white-balanced. Add `(eG − eB) / 8` equally to the
three white-balanced channels of the filtered output. Convert the
shift back to camera units before rounding. This changes brightness
without altering the channel differences before rounding and clipping.

We fixed this formula before testing H2 through H5. All six frames
were already used for noise tests. Each column below covers 361,912,320
pixels. Means, p95 and SSIM average six frame scores. We checked
27,236,366 coherent reference changes at pixel scale across both axes.

| Measure | 1:2:1 | 2:5:1 correction |
|---|---:|---:|
| Mean ΔE00 | 2.64349 | 2.60185 |
| Mean frame p95 ΔE00 | 6.09321 | 5.99145 |
| Linear Y SSIM | 0.977829 | 0.980550 |
| Pixels disagreeing at black (%) | 2.7280 | 2.3421 |
| Missed colour changes | 927,612 | 865,421 |
| Passing imports out of six | 0 | 0 |

Mean and p95 ΔE00 fell on each frame. SSIM improved on five. On H5
it fell from 0.969563 to 0.967935 and the number of pixels at ΔE00 ≥ 3
rose from 19,754,184 to 19,887,434. The two ISO 8000 frames also had
slightly higher 16×16 colour RMS after correction. Keep the correction
experimental. No desktop or offline rendering default changed.

### Check clipped edges and automatic black

Repeat the combined neutral and Adobe Color commands above with `--auto-black` and new outputs. Compare each treatment with its own Lightroom pair. This option requires `--measured-tone` and reports the applied linear offset in `shadowBlack`. It samples every 17th pixel in each direction from (8, 8) after warp and before chroma filtering. Use the lowest white-balanced channel at each site. Limit the offset to the smaller of the 0.05th percentile and the gap to the first percentile. Apply exposure, cap at 1/256 and fade the correction to zero by a linear peak of 0.25 before the enhanced Look and measured curve. This is a scene estimate separate from sensor black subtraction.

Lightroom Classic 16.1, process 15.4. The control at `989a71e` uses the same DHT decode, DCP, warp, cross filter, early shoulder and per-pixel green recovery. The next column changes only the green estimate. The last adds automatic black. Each full frame has equal weight. All 12 references repeated exactly and all 77 registration tiles per pair stayed at zero.

| Treatment | Frames | Control mean ΔE00 | Neighbour recovery mean ΔE00 | With auto black mean ΔE00 | Passes with auto black |
|---|---:|---:|---:|---:|---:|
| Q3 neutral | 4 | 1.7082 | 1.7080 | 1.5602 | 0 |
| Q3 Adobe Color | 4 | 1.7852 | 1.7850 | 1.6369 | 0 |
| R6 Mark III neutral | 2 | 1.0669 | 1.0669 | 0.8267 | 2 |
| R6 Mark III Adobe Color | 2 | 1.1484 | 1.1484 | 0.9212 | 1 |

Canon B neutral reached mean 0.9943, p95 2.6174 and Y SSIM 0.99741. Its Adobe Color render still missed at mean 1.0896 and p95 3.0429. Auto black improved mean error but lost some faint gradients. On Canon B, 2,191 of 2,498,806 dark neighbour pairs lost a reference difference before the change and 2,562 afterwards. Here Y is below 0.01, the reference difference exceeds 0.001 and the candidate difference is below 0.00025. Check independent low-light scenes before considering a default.

To isolate green recovery, leave automatic black off. On the upright warped RGB16 buffer before the cross filter, find horizontal and vertical neighbours where exactly one green value is 65535. Count each pair once. Measure the two-pixel ΔE00 jump separately in candidate and neutral reference. Compare their absolute difference and count errors greater than 3 in each direction.

| Frame | Pairs | Mean absolute jump error before | After | Extra jumps before | After | Lost jumps before | After |
|---|---:|---:|---:|---:|---:|---:|---:|
| Q3 A | 110,980 | 0.07275 | 0.05943 | 19 | 2 | 2 | 2 |
| Q3 B | 1,111,461 | 0.08259 | 0.07121 | 316 | 64 | 49 | 63 |
| Q3 C | 18,802 | 0.11235 | 0.10187 | 3 | 3 | 0 | 0 |
| Q3 D | 1,089,008 | 0.26701 | 0.24517 | 3,984 | 2,513 | 2,137 | 2,277 |
| R6 Mark III A | 13,233 | 0.05233 | 0.03144 | 0 | 0 | 0 | 0 |
| R6 Mark III B | 243,152 | 0.07336 | 0.04515 | 104 | 32 | 7 | 4 |

The two 384-patch green sweeps changed by less than 0.00001 mean ΔE00 each. The two grey surrounds were unchanged. Q3 B and D lost more local contrast at some crossings. No change to the installed decoder follows from these experiments.

### Check green edge contrast

Repeat the [combined experiment](#check-green-recovery-and-dark-surrounds) with automatic black and the [four additional neutral controls](#compare-the-additional-cameras) using their own shadow and exposure settings. Write a second output with `--green-detail` added to `--cross-chroma`. These are offline options. Keep the same input, DCP, geometry, tone and treatment for each pair.

DHT produced excess green contrast on fine edges. Compute the difference between a 3 × 3 binomial average and the centre green sample before the cross filter. Apply up to one eighth of that difference after the filter. Reduce the adjustment at high contrast, near black or clipping and in strong colours. Limit it by the balanced channel spread and changes in RGB ratios across the four axial neighbours. Share half the relative change with red and blue. On two camera profiles, neutral and coloured ramps, impulses and steps kept their original pixel values. Adjusting green alone raised mean ΔE00 on the Sony frame from 1.305 to 1.316.

Lightroom Classic 16.1, process 15.4. All ten neutral and six Adobe Color comparisons improved in mean and p95 ΔE00 and luminance SSIM. Pass counts stayed unchanged. Each reference repeated exactly. All 9 registration tiles and 77 dense tiles per pair aligned at zero. The table averages per-frame means and per-frame percentiles with equal weight. The Sony and 5D IV exposure offsets were fitted on the frames used for scoring.

| Treatment | Frames | Mean ΔE00 before | Mean ΔE00 after | p95 ΔE00 before | p95 ΔE00 after | Passes after |
|---|---:|---:|---:|---:|---:|---:|
| Q3 neutral | 4 | 1.560 | 1.528 | 4.541 | 4.416 | 0 |
| Q3 Adobe Color | 4 | 1.637 | 1.604 | 4.902 | 4.771 | 0 |
| R6 Mark III neutral | 2 | 0.827 | 0.813 | 2.079 | 2.034 | 2 |
| R6 Mark III Adobe Color | 2 | 0.921 | 0.907 | 2.449 | 2.401 | 1 |
| ZR neutral | 1 | 2.056 | 2.031 | 5.602 | 5.490 | 0 |
| 5D Mark IV neutral | 1 | 0.870 | 0.853 | 2.071 | 2.013 | 1 |
| α7 IV neutral | 1 | 1.305 | 1.298 | 3.378 | 3.359 | 0 |
| GR III neutral | 1 | 1.534 | 1.482 | 4.654 | 4.458 | 0 |

R6 Mark III B with Adobe Color now meets the p95 target at 2.982. Its mean of 1.072 still misses. Across all 16 comparisons, the black and white endpoint disagreement counts stayed unchanged. The six Q3 and R6 Mark III neutral renders also retained the same jump scores at 2,586,636 clipped-green crossings. Both green sweeps and both grey surround charts returned identical patch scores with this option off and on.

**Untouched import.** Compare each offline Adobe Color render separately with the corresponding untouched export. On four Q3 frames, mean ΔE00 fell from 2.265 to 2.252 while luminance SSIM fell from 0.98621 to 0.98450. All four missed. Exclude the two Canon imports because their repeats differed. Keep the filter off by default and check independently captured fine textures before changing the app.

### Compare two demosaicing methods

The Q3 retained fine colour errors after [green detail correction](#check-green-edge-contrast). To test the missing colour estimates, repeat the same render with a second demosaic of the original Bayer samples. Use a new output directory and substitute `--dht-aahd` for `--dht`. Keep `--canon-levels` on the R6 Mark III. Leave all subsequent settings unchanged. For [untouched imports](#compare-untouched-import-detail), use both detail filters on both candidates. Keep those filters off for the controlled exports.

The probe unpacks once. It checks the measured channel of every site against the scaled mosaic after AAHD, after DHT and after blending. The blend rounds (7 × DHT + AAHD) / 8 to the nearest integer in linear camera RGB before warp or colour transforms. In `meta.json`, `requestedQuality` remains 11 and `aahdWeight` is 0.125. Budget a second demosaic and eight additional bytes per active pixel during the DHT pass. On the ten originals, all 419,182,736 active RGB pixels matched an independent blend of two separate decodes.

Lightroom Classic 16.1, process 15.4. The control is DHT at `055a7ec`. Each row averages per-frame metrics with equal weight. All 24 comparisons improved on all three metrics. All repeats matched, with zero displacement in all 9 registration tiles and all 77 dense tiles per frame. Pass counts stayed unchanged.

| Target | Frames scored | Mean ΔE00 before | Mean ΔE00 after | p95 ΔE00 before | p95 ΔE00 after | Y SSIM before | Y SSIM after | Passes |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| Neutral | 10 | 1.341 | 1.241 | 3.705 | 3.358 | 0.99659 | 0.99695 | 3 |
| Controlled Adobe Color | 6 | 1.372 | 1.246 | 3.981 | 3.536 | 0.99827 | 0.99852 | 1 |
| Untouched import | 8 | 1.505 | 1.436 | 3.973 | 3.723 | 0.98892 | 0.98959 | 1 |

Across the four Q3 imports, mean ΔE00 fell from 1.414 to 1.324. R6 Mark III B with Adobe Color reached 1.020 mean and 2.815 p95. Both Canon R6 Mark III import repeats drifted and remain excluded. The 5D Mark IV and α7 IV exposures were fitted on the same frames. The iPhone has no Lightroom pair here.

**Tradeoffs.** Black endpoint disagreements increased by 79 of 417,096,192 neutral pixels, 172 of 305,863,680 Adobe Color pixels and 124 of 352,507,392 import pixels. White disagreements fell by 15, stayed unchanged and rose by two respectively. The four [clipping and surround charts](#check-green-recovery-and-dark-surrounds) retained identical patch scores. A quarter AAHD improved the Q3 but raised Sony neutral mean ΔE00 from 1.298 to 1.344. AAHD alone raised Q3 B from 1.545 to 2.059 and R6 Mark III B from 0.979 to 1.557. These frames informed the blend. Keep the experiment offline and check new shoots before changing any default.

### Measure green response on Q3 stripe charts

In Lightroom Classic 16.1 (build 202612111216, process 15.4), red or blue
stripes produced a green response even with every green sample held
constant. Compare a synthetic RGGB DNG with the same scene encoded as
LinearRaw. Use Q3 calibration, no lens opcodes, As Shot 5450/+14, Adobe
Standard v2 and a separate explicit Adobe Color export at 0 EV. Zero sharpening
and noise reduction. Repeat each 16-bit ProPhoto RGB export at native
resolution. Keep untouched import and Adobe Monochrome separate.

Use a 2048² crop at (8, 8) in a 2064² image. Set the outer 16 pixels on
each edge to black (512), with white at 16383. Divide the crop into 128²
tiles. Start at 512 plus 3072 times the as-shot neutral
(1024/2241, 1, 1024/1711). Add a cosine in red alone, blue alone or all
three channels. Multiply its amplitude (64 or 192) by the same neutral.
Round base and modulation separately. Use four phases spaced π/4 apart
starting at zero. Sample this RGB array at the RGGB sites for the mosaic.

Estimate the local mapping from white-balanced camera RGB to linear
ProPhoto RGB with six uniform tiles per amplitude, varying each channel
up and down around the base. Average four repeats of this central
difference matrix before inverting it for each export and amplitude.
Fit cosine, sine and a constant jointly over all four phases in the
centre 72² of each tile (5184 samples per site). Use the cosine term at
red sites for red stripes and blue sites for blue stripes. Divide
by the input amplitude. This measures an effective response through the
whole pipeline. It cannot identify Lightroom's interpolation code.

Vary the signal along x, then along x+y, with periods of 4, 6, 8 and 12
pixels along x. At amplitude 64 and period 6 the red-only pattern gave
the following gains. The Silvergrain column uses the ISO 100 Q3 Bayer
stage at `9c57e00` before downstream processing. The charts have no ISO tag.

| Stripe coordinate | Silvergrain mosaic | Lightroom Standard mosaic | Lightroom Color mosaic | Lightroom Color LinearRaw |
| --- | ---: | ---: | ---: | ---: |
| x | 0.1595 | 0.3486 | 0.3489 | −0.0002 |
| x+y | 0.3197 | 0.3486 | 0.3489 | −0.0002 |

To distinguish a horizontal preference from following the stronger
variation, hold out a second chart. Use cosines with (x, y) frequencies
of (0,4), (0,2), (4,2), (2,4), (4,−2), (−2,4), (3,2) and (2,3) cycles
per 24 pixels. Both charts gave pixel-identical repeats on all four
files for each controlled profile.

Predict green as the mean of adjacent greens along one axis plus
`(2C − C₋₂ − C₊₂) / 8`, where C is the measured red or blue in
white-balanced units and the neighbours lie two pixels away on that
axis. This predicts a gain of 0.375 for a pure red wave at (4,2) and
0.125 at (2,4) before input rounding if the axis is x. The stronger
axis predicts 0.375 for both. Here are the mean absolute gain errors
over 32 groups per row (eight frequencies, two amplitudes and two
sites), using the known rounded chart samples.

| Profile | Modulation | Silvergrain | Horizontal | Stronger variation | Weaker variation |
| --- | --- | ---: | ---: | ---: | ---: |
| Standard | Red or blue alone | 0.10714 | 0.00984 | 0.14323 | 0.08299 |
| Color | Red or blue alone | 0.10673 | 0.00943 | 0.14366 | 0.08174 |
| Standard | Neutral | 0.03577 | 0.03937 | 0.06737 | 0.02166 |
| Color | Neutral | 0.03238 | 0.03971 | 0.06303 | 0.02490 |

The horizontal prediction works best when green is constant. Neutral
stripes favour the axis with less variation. This diagnostic uses the
known stripe directions. It leaves open how to select an axis from
noisy sensor samples.

On a public Q3 ISO 100 photograph (As Shot 6250/+15), we tried choosing
the axis with the smaller sum of the absolute difference between the
greens and the absolute second difference of C. Pick x on ties or if
all four greens match. Replacing the relative green estimate with this
rule raised mean ΔE00 against controlled Adobe Color from 0.66982 to
0.96600 at reset and from 0.69164 to 1.02002 at +1 EV. Compare each renderer’s signed
change in a and b from its own reset. The number of pixels where those
vectors differed by at least 3 in Euclidean distance rose from 84,484
to 326,996 out of 60,318,720.
This changes both the direction choice and the green estimate. Reject
the combination.

### Shift the stripes while holding the green samples fixed

On the same synthetic Q3 crop, compare two ways to raise green by one
RAW code per affected sample. Raise just the dots at tile coordinates
(40, 41) and (89, 88), or raise every green sample in columns 40 and 89.
Measure at the 24 red and blue sites in each 7×7 square around a dot.
Use the red-only stripe tile for red sites and the blue-only one for blue
sites. These are comparisons within the mosaic exports.

For channel C, add the following to the rounded base code at C sites,
using zero-based tile coordinates and the as-shot neutral above.

```text
round(A × neutral[C] × cos((4x + y + s) × π/12 + k × π/2))
```

For k = 0 and 1, subtract the exported RGB16 pixel at phase k + 2 from
the one at k. Compare these signed contrasts between dots and columns.
Take the largest absolute difference across the three channels.
Exclude cosine zeros, where t = (4x + y + s + 6k) mod 12 equals 6.

At A = 192 and shifts s = 1, 2 and 3, the difference ranged from 20 to
452 codes at t = 2 or 10 and from 0 to 17 elsewhere. Before exporting
shifts 4 and 5, predict at least 18 codes at those two residues and
less elsewhere. Across Adobe Standard v2 and Adobe Color, all 64
predicted high and 288 predicted low contrasts agreed. Ignoring the
shift when predicting the residues missed 80 of 352. Both scored profiles
repeated exactly in both batches, as did the separate import and
Monochrome controls.

The response depends on stripe phase. The threshold does not scale
with amplitude. At shift 4, halving A and the threshold missed 11 of
176 contrasts. Doubling both missed 56 of 176. At this single shift,
even residues occur only on red sites and odd ones only on blue.
These counts describe a chart, not independent photographs or a
validated interpolation rule.

### Weight the missing green samples separately

Run `--dht-aahd-green` instead of `--dht-aahd` in the preceding test. Keep the same camera levels, geometry, profiles, exposure and detail settings. This changes AAHD’s share of missing green to 3/8 while leaving red and blue at 1/8. The probe records `aahdWeightsRGB` as [0.125, 0.375, 0.125]. Both methods check the measured channel at each site. The comparison below excludes the separate lens shading change.

| Target | Frames scored | Mean ΔE00 before | Mean ΔE00 after | p95 ΔE00 before | p95 ΔE00 after | Y SSIM before | Y SSIM after | Passes before | Passes after |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| Neutral | 10 | 1.241 | 1.185 | 3.358 | 3.170 | 0.99695 | 0.99735 | 3 | 3 |
| Controlled Adobe Color | 6 | 1.246 | 1.185 | 3.536 | 3.327 | 0.99852 | 0.99882 | 1 | 2 |
| Untouched import | 8 | 1.436 | 1.404 | 3.723 | 3.612 | 0.98959 | 0.98979 | 1 | 1 |

Mean and p95 improved on all 24 comparisons. Y SSIM improved on 23. The α7 IV import fell from 0.97386 to 0.97368. The two R6 Mark III frames passed both controlled treatments. Frame B reached 0.968 mean ΔE00, 2.672 p95 and 0.99837 Y SSIM with Adobe Color. Neither untouched Canon repeat was stable. The four Q3 imports averaged 1.284 mean ΔE00 and all missed. The same-frame exposure fits on 5D IV and Sony still apply. These are development frames.

On the same 2,586,636 pairs spanning green clipping, mean absolute ΔE00 jump error fell from 0.13473 to 0.13042. Excessive jumps over 3 fell from 2,144 to 1,253. Lost jumps over 3 rose from 1,578 to 1,652. The four clipping and surround chart scores stayed identical. Black endpoint disagreements changed by −39 neutral, +252 controlled Adobe Color and −164 import pixels. White disagreements changed by +2, 0 and −1 respectively. Keep the blend optional. In synthetic gratings below the green sampling limit, missing-green RMS error fell on grey bars but rose on opposing green and magenta bars.

### Compare DCB against AAHD

Run the same offline two-pass test with `--dht-dcb` in place of `--dht-aahd-green`. DHT remains the main estimate. DCB contributes 1/8 of red and blue and 3/8 of green. Both passes must preserve every measured photosite. Keep [lens shading](#check-lens-shading) enabled on both sides for the α7 IV import and both ZR comparisons. Keep the earlier scene-specific exposure settings for the α7 IV and 5D IV.

All 24 full-size pairs passed the repeat and registration checks including 77 dense tiles each. Each frame has equal weight. The two R6 Mark III imports still have unstable Lightroom repeats.

| Target | Frames | Mean ΔE00 AAHD | Mean ΔE00 DCB | p95 ΔE00 AAHD | p95 ΔE00 DCB | Y SSIM AAHD | Y SSIM DCB | Passes AAHD | Passes DCB |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| Neutral | 10 | 1.142 | 1.077 | 3.137 | 2.940 | 0.99773 | 0.99801 | 3 | 3 |
| Controlled Adobe Color | 6 | 1.185 | 1.104 | 3.327 | 3.061 | 0.99882 | 0.99897 | 2 | 2 |
| Untouched import | 8 | 1.221 | 1.206 | 3.359 | 3.293 | 0.99181 | 0.99139 | 1 | 1 |

Mean and p95 improved for nine neutral frames and every controlled Adobe Color frame. The α7 IV neutral worsened on both. Across 2,586,636 fixed pairs spanning green clipping, mean absolute ΔE00 jump error fell from 0.13042 to 0.12510. Excessive jumps fell from 1,253 to 931 and lost jumps from 1,652 to 1,459. Neutral black endpoint disagreements rose by 1,118 pixels. All four clipping chart scores stayed unchanged.

Keep this as an experiment. Import Y SSIM fell on all eight frames. The α7 IV and 5D IV imports also lost colour accuracy. On a development Q3 frame, raising the DCB weights to 1/4 red and blue and 1/2 green produced a narrow pass at mean ΔE00 0.99745. The other three Q3 frames missed and heavier weighting hurt other cameras in strip tests. These results do not change the application decoder.

### Compare untouched import detail

#### Filter colour before Adobe Color

For lossless Nikon ZR imports with the paired decoder, follow the [ZR detail comparison](#recover-weak-detail-on-lossless-zr-imports).

For an untouched import comparison, add `--import-iso "$iso"` to the existing `Scripts/profile_render.py` command that renders the Adobe Color candidate. Use the sensitivity from that original exposure. Keep the same profile, tone response, lens settings and ProPhoto RGB16 export. Then apply only the sharpening stage. With a matched DNG, you can instead include `--import-detail` in the same command to sharpen using its BaselineSharpness. This skips the second colour filter. Omit the separate sharpening command in that case.

```sh
"$py" Scripts/import_detail.py "$candidate" "$out" --stage sharpen
"$py" Scripts/reference_score.py "$out" "$imported" "$imported_repeat"
```

This offline treatment filters the camera profile's linear ProPhoto output before the enhanced colour table, base tone response and point curve. It uses seven rows of context on either side of a strip in addition to the rows needed by green recovery and camera filtering. The nonlinear profile can turn a colour change into a lightness change. Restore the unfiltered render's L* after the point curve. Keep the original pixel for out-of-gamut changes or if any channel in either render reaches an RGB16 endpoint. When the largest channel adjustment exceeds the smallest distance to black or white, fade the correction with one smoothstep weight shared by all channels.

The filter approximates the shot-noise contribution to chroma variance as `(ISO / 100) × 48 / max(24, L* + 16)`. The cube-root part of Lab makes shot-noise variance approximately proportional to the inverse cube root of luminance. The denominator stops changing at the linear toe. The strength is held at the nearest tested limit outside ISO 100 to 500. The scale is an estimate from development scenes. It does not model individual sensors or read noise.

On 16 public development scenes, compare with [21a0b73](https://github.com/paulbalaji/silvergrain/commit/21a0b73a09253883c835620cfdc76fa441071b72). Use the same Lightroom Classic 16.1 process 15.4 untouched imports, camera settings, sharpening, repeat and registration checks. The measured response and fitted response each covered 655,391,232 RGB16 pixels. Two additional Leica Q3 frames passed with both responses. With the measured response their mean ΔE00 fell from 1.18792 to 0.99931 and from 1.28928 to 0.98813. The first is close to the 1.0 limit.

| Measured tone, equal frame weights | After the Look | Before the Look with ISO scaling |
|---|---:|---:|
| Mean ΔE00 | 1.01519 | 0.93663 |
| Mean frame p95 ΔE00 | 2.78021 | 2.63141 |
| Y SSIM | 0.994756 | 0.994767 |
| Linear Y RMSE | 0.007898 | 0.007853 |
| Passed imports | 9/16 | 11/16 |

Every frame improved on mean ΔE00, Y SSIM and linear Y RMSE. One passing Nikon ZR frame's p95 rose from 2.54759 to 2.55312. The other 15 improved. Each frame matched all nine registration tiles. Of 1,232 dense tiles, 1,231 aligned at zero displacement and the same Q3 tile remained ambiguous. Black and white disagreement counts held. The R6 Mark III pairs still have unstable import repeats and the iPhone 18 Pro lacks a matched import.

Run independent scenes before changing any app defaults. In a synthetic test with clean four-pixel colour bands of equal lightness, the previous filter retained 48% of the chroma contrast. This treatment retained 48% at ISO 100 and 22% at ISO 500. Check fine coloured texture at higher sensitivities.

#### Compare post-tone filters

Omit `--import-iso` for the controlled Adobe Color and Adobe Standard comparisons and for the earlier post-tone experiment below. Applying `--stage both` after scene filtering would apply colour noise reduction twice.

Use the offline Adobe Color candidate from [the green edge test](#check-green-edge-contrast). For each additional camera, retain the [same neutral settings](#compare-the-additional-cameras) and add `--green-detail --enhanced-profile "$look"`. Use the corresponding import ICC. The GR III's negative baseline requires `--linear-gain`. For the α7 IV import, also add `--sony-distortion` because Lightroom enabled the lens profile. Do not use a Lightroom export as the candidate. Run each treatment on the same full-size ProPhoto RGB16 TIFF and use a new output path.

```sh
for stage in chroma sharpen both; do
  "$py" Scripts/import_detail.py "$candidate" "$stage.tif" --stage "$stage"
  "$py" Scripts/reference_score.py "$stage.tif" "$imported" "$imported_repeat"
done
```

#### Protecting colour at edges

The offline import filter keeps D50 lightness fixed. It estimates colour at radii 1, 3 and 7 using triangular weights. The first estimate scales the blurred a\* and b\* by the ratio of local to smoothed L\* + 16. The second also uses the local relationship between lightness and colour at radii 3 and 7. A large difference between those two scales can indicate a colour boundary outside the smaller window. Reduce the contribution from the widest blur there.

Fitting colour to lightness alone can tint a thin neutral highlight crossing a colour edge. The filter blends the two estimates using their distance from each other and the difference between the first estimate and the input. If the first estimate matches the input, the filter keeps it. The RGB16 conversion retains the original pixels at or outside the gamut boundary. Sharpening follows colour filtering.

Compared with [e3d8371](https://github.com/paulbalaji/silvergrain/commit/e3d8371faa95f3df907a54ceaf2217d06d5fd5ce), the new filter lowered mean ΔE00 on all 16 eligible untouched imports from Lightroom Classic 16.1, process 15.4. One more lossless ZR scene passed. Its mean fell from 1.01885 to 0.99739, close to the strict 1.0 cutoff. All previous passes held. The camera settings, [sharpening](#sharpening-fine-detail) and gates stayed fixed.

| Measured tone, equal frame weights | Before | After |
|---|---:|---:|
| Mean ΔE00 | 1.03356 | 1.01519 |
| Mean frame p95 ΔE00 | 2.79539 | 2.78021 |
| Y SSIM | 0.994753 | 0.994756 |
| Linear Y RMSE | 0.007907 | 0.007898 |
| Passed imports | 8/16 | 9/16 |

Frame p95 improved on 15 imports. One Q3 scene rose from 3.06527 to 3.06771. The 5D IV and α7 IV each lost less than 0.000001 in Y SSIM and linear Y RMSE rose by less than 0.000001. Black and white endpoint disagreements were unchanged. All nine registration tiles per frame and 1,231 of 1,232 dense tiles aligned at zero displacement. One Q3 tile remained unreliable.

The fitted tone curve reproduced the same nine passes. These are development scenes. Repeat on new subjects, especially thin highlights and coloured edges, before using this in the app. The R6 Mark III still lacks a repeatable untouched pair and there is no matched iPhone 18 Pro import.

#### Sharpening fine detail

The combined treatment filters colour first. Two binomial blurs estimate detail in square-root luminance. The gain fades near black and white and reserves half the available channel headroom. For a local standard deviation σ, multiply the sharpening adjustment by σ⁴ / (σ⁴ + 0.004⁴). This suppresses noise in flat areas.

On a monotone edge, cap overshoot at 0.008 beyond the local range. Allow extra contrast only where both neighbours along a horizontal, vertical or diagonal line are darker than a peak or lighter than a trough. Add half the smaller difference, up to 0.024 extra. Noisy or curved edges can still qualify. This offline simulation does not implement Lightroom slider values.

On the same 16 eligible full-size untouched imports as [87e07ed](https://github.com/paulbalaji/silvergrain/commit/87e07eda5d9f7914735c13f0c2f4163900fe9c59), changing only sharpening improved all four measures on every frame. The GR III moved from failing two thresholds to passing all three. Its mean ΔE00 fell from 1.027 to 0.991 and Y SSIM rose from 0.98958 to 0.99325. This is one scene. The 5D IV and α7 IV each have one scene too. The other 13 are seven Q3 and six ZR frames.

| Measured tone, equal frame weights | Before | After |
|---|---:|---:|
| Mean ΔE00 | 1.05684 | 1.03356 |
| Mean frame p95 ΔE00 | 2.88229 | 2.79539 |
| Y SSIM | 0.99310 | 0.99475 |
| Linear Y RMSE | 0.00904 | 0.00791 |
| Passed imports | 7/16 | 8/16 |

Each Lightroom repeat matched exactly. All nine registration tiles per frame and 1,231 of 1,232 dense tiles aligned at zero displacement. One Q3 tile was unreliable. Black and white endpoint disagreements stayed unchanged. The R6 Mark III repeats differed and there was no iPhone 18 Pro pair. Neutral and controlled Adobe Color omit both import filters.

#### Original eight-frame comparison

The original sharpener used a fixed 0.008 overshoot limit. Its settings were developed on four Q3 frames.

**Lightroom Classic 16.1, process 15.4.** The untouched exports reported Adobe Color, sharpening 40, luminance noise reduction 0 and colour noise reduction 25. The before column uses the same offline render with both filters off. All eight scored pairs repeated exactly and registered at zero in 9/9 and 77/77 tiles for every treatment. Endpoint disagreement counts stayed unchanged. Give every frame equal weight, including when averaging per-frame p95 values.

| Camera | Frames | Mean ΔE00 before | Mean ΔE00 after | p95 ΔE00 before | p95 ΔE00 after | Y SSIM before | Y SSIM after | Passes after |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| Q3 | 4 | 2.252 | 1.414 | 6.356 | 4.066 | 0.98450 | 0.99481 | 0 |
| 5D Mark IV | 1 | 1.208 | 0.718 | 3.091 | 1.774 | 0.98847 | 0.99125 | 1 |
| ZR lossless | 1 | 2.471 | 1.937 | 6.722 | 5.023 | 0.96504 | 0.97992 | 0 |
| GR III | 1 | 2.039 | 1.226 | 5.509 | 3.494 | 0.97456 | 0.98782 | 0 |
| α7 IV | 1 | 2.928 | 2.505 | 6.199 | 5.229 | 0.94894 | 0.97312 | 0 |

On Q3, colour filtering alone reduced mean ΔE00 to 1.629. Sharpening alone reached 2.055 and raised Y SSIM to 0.99485. Together they reduced mean ΔE00 by 37.2%. All four Q3 frames still missed the colour targets. Only the 5D Mark IV cleared all three gates, using +0.35 EV fitted on this frame. Repeat on independent scenes before using these settings in the app.

Keep the two R6 Mark III imports in the ten-frame denominator as exclusions because their repeats differed. The α7 IV used +0.35 EV fitted on the same capture. Only 19/77 dense tiles aligned on its import with lateral aberration correction alone. Adding radial correction brought all 77 into alignment. Leave radial correction off for the controlled neutral comparison. There is no matched iPhone import. These results apply to the offline experiment alone.

### Measure warp phase

Generate four controls from the same Q3 camera tags. The script reads no photograph pixels. Each pair contains the same signal with and without a mandatory three-plane WarpRectilinear at scale 0.999. The eight-pixel border places the optical centre at the centre of the 2048 × 1536 crop. Use a fresh run directory and the [existing catalogue](reference-rendering.md#reuse-the-silvergrain-catalogue).

```sh
.build/metrics-env/bin/python Scripts/warp_controls.py prepare "$edges" --source "$raw" \
  --lightroom 16.1 --process 15.4 --reuse-catalogue "$base"
# Run the generated script in Lightroom, then check the exports.
.build/metrics-env/bin/python Scripts/warp_controls.py measure "$edges" --source "$raw"
```

The scorer checks the generated inputs, profiles and exact neutral repeats. For horizontal and vertical sinusoids at periods 3, 4, 6 and 8 pixels, predict the warped linear ProPhoto Y from the unwarped export. Subtract each trace mean and divide RMS error by the standard deviation of the unwarped trace. Average all eight ratios equally. The coloured edge band stays outside this measurement.

| Input | Traces | Bilinear relative RMS | Keys relative RMS | Measured relative RMS |
|---|---:|---:|---:|---:|
| Bayer | 8 | 16.483% | 9.819% | 0.251% |
| LinearRaw | 8 | 16.606% | 9.813% | 0.319% |

The measured model uses a separable Mitchell-Netravali cubic with B = 0.4 and C = 0.9. Round the fractional position down to a multiple of 1/32 in sensor coordinates. Orientation 8 reverses the upright vertical axis. On a corrected plane even integer positions include neighbouring samples. These rounded parameters approximate observed luminance on the same charts used for fitting. The six photographs separately test the change through the full colour pipeline. Mean and p95 ΔE00 fell and luminance SSIM rose for all 12 controlled pairs compared with Keys.

### Isolate an unchanged green plane

Repeat the warp procedure in a fresh directory with `--green-plane` on both commands. This generates four LinearRaw DNGs. Red and blue are constant and only green carries the sinusoid. The scorer compares each neutral export with the no-opcode reference and measures the all-channel warp on the eight traces.

| Red and blue scale | Green scale | Changed pixels | Total pixels |
|---:|---:|---:|---:|
| 0.999 | 1 | 0 | 3,145,728 |
| 0.999 | 0.999999 | 2,410,494 | 3,145,728 |
| 0.999 | 0.999 | 2,609,696 | 3,145,728 |

The first pair also matched pixel for pixel on import and at +1 EV. Bypass the filter only when the plane coefficients are exactly (1, 0, 0, 0). Testing the displacement at each pixel would incorrectly bypass the centre of a corrected plane. The earlier `df71fe9` sampler filtered every plane. Both Canon frames have identity green. Compared with that intermediate sampler, bypass raised Canon A neutral mean ΔE00 from 0.805 to 0.823 and lowered Canon B from 1.346 to 1.311. All Leica planes have nonidentity coefficients.

**Next test.** Inspect false colour around fine branches and clipped highlights. The default LibRaw demosaic slightly improved the synthetic colour edges but raised neutral mean ΔE00 on every real photograph. A second chroma pass regressed saturated edges on both Canon frames. Keep DHT and reserve a new shoot before changing the installed decoder.

## Compare baseline exposure

Use a fresh directory and the same Python environment as above. Generate 11 matched Bayer charts and standalone test profiles. Keep these profiles separate from installed profiles. Import just the DNGs in a temporary catalogue with automatic XMP writes disabled.

```sh
lab=.build/baselines
.build/metrics-env/bin/python Scripts/baseline_controls.py "$lab"
```

Use each embedded SG profile, As Shot WB, no creative Look, zero Basic adjustments, lens profile and CA correction off, no sharpening or noise reduction. Record process version and read back the profile, WB and controls. Export upright, uncompressed, full-size sRGB RGB16 TIFFs without Camera Raw metadata, resizing or output sharpening. Store recipes separately. Keep the input stem and use the extension `.tif`.

| Folder under `refs/` | Charts | Develop exposure (EV) |
| --- | --- | ---: |
| `base` | All 11 | 0 |
| `minus` | Default0, Identity0, Tables0 | −1 |
| `plus` | Default0, Identity0, Tables0 | +1 |
| `opp` | All M1 charts | +1 |
| `opp` | All P1 charts | −1 |
| `base2` | All 11 after resetting | 0 |

Default omits the curve and uses automatic black rendering. Identity uses a linear curve and disables automatic black. Tables adds asymmetric HueSat and Look tables to Identity. Offset moves the exposure from BaselineExposure to BaselineExposureOffset. Compare the six colour patch deltas and inspect readback separately. Repeatability alone cannot establish that the renderer used a profile.

```sh
.build/metrics-env/bin/python Scripts/baseline_metrics.py "$lab/refs"
```

Optionally build `dng_validate` from [Adobe’s SDK](https://helpx.adobe.com/camera-raw/desktop/dng-and-file-formats/digital-negative.html) and put it on PATH. Run the same zero-edit DNGs through its SDR renderer. The validator appends the TIFF extension.

```sh
mkdir "$lab/sdk"
for input in "$lab"/chart/*.dng; do
  name=$(basename "$input" .dng)
  dng_validate -16 -cs1 -tif "$lab/sdk/$name" "$input" || exit 1
done
.build/metrics-env/bin/python Scripts/baseline_metrics.py "$lab/refs" --sdk "$lab/sdk"
```

At process 15.4, all 11 Lightroom repeats, eight tag versus slider pairs, eight cancellations and two profile offset versus baseline pairs matched exactly over 1,916,928 pixels each. With Identity, the 50% patch and 1,504 ramp columns gave these results in linear sRGB luminance. The SDK column uses build 2835.

| Baseline (EV) | SDK patch Y | Lightroom patch Y | Ramp mean absolute Y error |
| ---: | ---: | ---: | ---: |
| −1 | 0.305595 | 0.275479 | 0.044756 |
| 0 | 0.500032 | 0.500566 | 0.000346 |
| +1 | 1.000000 | 0.754037 | 0.082786 |

This run preceded the addition of a two-pixel reflected sensor border outside the default crop. All 11 revised DNGs passed SDK validation without edge warnings. Their SDK pixels matched the earlier SDK renders inside a 16-pixel inset. Repeat the Lightroom captures when changing the generator.

### Test an experimental response

Use the frame and matching DCP from the stage test above. Each option can be tried independently.

```sh
.build/metrics-env/bin/python Scripts/profile_render.py .build/camera-frame Camera.dcp .build/experiment.tif \
  --stage tone --reference-dng Frame.dng --measured-tone "$lab/refs" --linear-gain --smooth-chroma
```

- `--measured-tone` estimates the combined default tone and black treatment from the repeated Identity0 and Default0 neutral ramps. It requires the tone stage, a missing profile curve and automatic black rendering. The local response has 4,097 samples.
- `--linear-gain` applies both signs of exposure before the LookTable. This replaces the negative exposure shoulder for this test.
- `--smooth-chroma` uses a 5 × 5 camera-space mean scaled to local brightness before the matrix transform. Verify fine coloured edges separately.

On one Adobe Standard frame per Sony α7 III–V and α7R III–V, the three options together reduced mean ΔE00 from 3.491 in the app at `65a3fa7` to 2.296 offline. We sampled 15,755,928 pixels across four stride-eight grids starting at each combination of x and y in {4, 5}. Each of the 24 frame and grid combinations carries equal weight. No registration shift was applied. Differences include geometry, demosaicing and the missing colour-plane warp. These six scenes are exploratory. The fraction reaching 65,535 in any channel rose from 0.604% to 0.668%, and α7 V p95 error increased on three grids. Keep the app decoder until independent scenes pass tail, clipping, detail and export checks.

## Repeat the control experiment

1. After the [comparison tools setup](../README.md), run `.build/metrics-env/bin/python Scripts/synthetic_dng.py .build/Target.dng`. This writes a new 1664 × 1152 Bayer DNG with a ramp, six colour patches, six neutral steps and a grid. A second run refuses to overwrite it.
2. Import it in a disposable catalogue. Check the embedded profile, as-shot WB and zeroed tone controls. Disable sharpening, noise reduction, resizing, output sharpening and post-processing. Record the actual process version and read back each setting. Discard requests the renderer did not honour. Save clean full-size sRGB references and separate recipes, with XMP auto-write off.
3. Return to the same baseline before each change. Compare the decoded pixels and subtract each renderer’s baseline to isolate control response. Keep JPEG quality fixed. Recheck the result on lossless intermediates before fitting anything.

On the generated target at process version 15.4, these are median 8-bit values in the central 96 × 90 pixels of the 18% step. Full-size sRGB JPEG quality was set to maximum on both sides. This run used the delivery engine with quality 1.0, while the standard comparison command defaults to 0.92.

| Single change | Lightroom Classic | Silvergrain |
| --- | ---: | ---: |
| Reset | 166 | 165 |
| Exposure +1 EV | 212 | 225 |
| Exposure −1 EV | 113 | 120 |
| Highlights −50 | 124 | 154 |
| Shadows +50 | 201 | 165 |
| Contrast +50 | 174 | 159 |

The synthetic target isolates differences without a vendor profile. It cannot establish how these settings behave on natural scenes. Vary the surroundings of identical patches, repeat with a different distribution of tones and reserve an independent physical chart shoot. Keep global corrections disabled.

For a lens control, generate two more targets with `--warp optional` and `--warp required`. Both add the same radial displacement. Render each of the three DNGs with LensProfileEnable off and on. Check that the required pair keeps the correction, the optional pair changes where supported, and the plain pair stays identical. Compare the corrected image with the uncorrected grid as a positive control.

Replaying the complete As Shot recipes should reproduce the same Silvergrain output as replaying the isolated controls above. Check the destination JPEG for embedded camera settings even when an export requests minimal metadata. Separate any recipe from the test copy without recompression and verify the decoded pixel hash before comparing.

## Evidence and next checks

- [Adobe’s DNG and Profiles SDKs](https://www.adobe.com/support/downloads/dng/dng_sdk.html) and the [DNG specification](https://helpx.adobe.com/content/dam/help/en/camera-raw/digital-negative/jcr_content/root/content/flex/items/position/position-par/download_section_733958301/download-1/DNG_Spec_1_7_1_0.pdf) describe calibration, map dimensions, encoding and opcode flags. The reference implementation [normalises forward matrices](https://android.googlesource.com/platform/external/dng_sdk/+/refs/heads/main/source/dng_camera_profile.cpp#220) and [clips sensor channels before mixing](https://android.googlesource.com/platform/external/dng_sdk/+/refs/heads/main/source/dng_reference.cpp#1315). Compare with [RawTherapee’s DCP implementation](https://github.com/RawTherapee/RawTherapee/blob/dev/rtengine/dcp.cc).
- [Adobe’s enhanced profiles](https://blog.adobe.com/en/publish/2018/04/03/april-lightroom-adobe-camera-raw-releases-new-profiles) can change colour and tone. Compare base camera profile alone, then add only the creative look. Verify the profile identity and look independently, including when a requested profile falls back.
- [Adobe’s built-in corrections](https://helpx.adobe.com/x-productkb/multi/lens-profile-support.html) and [Apple’s adjustable lens correction](https://developer.apple.com/documentation/coreimage/cirawfilter/islenscorrectionsupported) have different controls. For a Q3, compare a three-plane warp against grid displacement per channel. For a Canon CR3, isolate distortion, corner gain and red/blue displacement relative to green. Verify active area and crop before scoring colour.
- Evaluate [Lensfun’s correction order](https://lensfun.github.io/manual/latest/corrections.html), [RawTherapee’s LCP reader](https://github.com/RawTherapee/RawTherapee/blob/dev/rtengine/lcp.cc) and [darktable’s lens module](https://github.com/darktable-org/darktable/blob/master/src/iop/lens.cc) as external calibration references. Use one source per correction. Require camera, lens and capture metadata matches before applying an external model.
- [Nikon ZR](https://onlinemanual.nikonimglib.com/zr/en/15-08.html) needs real NEF controls for each compression mode. A matching DCP alone cannot validate decoding.

## Nikon ZR decode check

For a direct lossless NEF comparison use [the native SDR command](#render-a-nikon-zr-sdr-comparison). The separate decode probe uses the pinned LibRaw build above. Supply a ZR lossless or High Efficiency★ NEF and a new file for the full-size RGB16 sRGB TIFF. The JSON on stdout includes the decoder, crop, levels and camera white balance. The probe rejects unknown combinations. It does not install a decoder or apply lens profiles.

```sh
LIBRAW_ROOT="$PWD/.build/LibRaw" Scripts/zr-probe.sh Sample.NEF .build/Probe.tif
```

Two public NEFs produced 6048 × 4032 frames from 6064 × 4040 mosaics. The HE★ crop aligned with the lens-disabled Lightroom reference in all 25 checked tiles. The lossless file still showed position-dependent shifts. Colour differed on both files. The app continues to use Core Image. See [#108](https://github.com/paulbalaji/silvergrain/issues/108) for sample links and outstanding checks.

## Render Nikon ZR High Efficiency★ comparisons

[The offline HE★ renderer](../Scripts/zr_he.py) reads an upright
NEF and writes a new 6048 × 4032 ProPhoto RGB16 TIFF. It uses the
[pinned LibRaw build](#run-the-camera-space-probe) for the unprocessed
6064 × 4040 mosaic. Keep the original, local profiles and output on the
development machine. The desktop export still requires a lossless NEF.

These are experimental comparison modes. The ranges describe inputs
the command accepts. Measurements cover specific photos within each range.

| Lens | Untouched import ISO | Controlled Color and Monochrome ISO |
| --- | --- | --- |
| NIKKOR Z 28-135mm f/4 PZ | 100–160 or 400–2800 | 100–2800 |
| NIKKOR Z 24-70mm f/2.8 S | 100 or 5600 | 100 or 5600 |

Use the ZR Adobe Standard DCP and Adobe Color or Adobe Monochrome XMP
from the same installation as the reference. Supply a matching upright
uncompressed ProPhoto RGB16 TIFF for its ICC profile. No reference
pixels enter the renderer. The destination must support hard links.

```sh
export LIBRAW_ROOT="$PWD/.build/LibRaw"
py=.build/metrics-env/bin/python
"$py" Scripts/zr_he.py "$nef" "$dcp" "$color" "$ref" import.tif --mode import
"$py" Scripts/zr_he.py "$nef" "$dcp" "$color" "$ref" color.tif --mode color
"$py" Scripts/zr_he.py "$nef" "$dcp" "$mono" "$ref" mono.tif --mode monochrome
```

All three treatments apply the NIKKOR Z 28-135mm f/4 PZ lens's mandatory
distortion, lateral chromatic aberration and shading corrections.
Shading uses the projected green source position and the distance from
the optical centre to the farthest sensor corner. One measured lens
polynomial dips to 0.999943 near the centre. The lossless path keeps
its existing gain bounds and sampling coordinates.

On the NIKKOR Z 24-70mm f/2.8 S, `import` models the observed Lightroom
default with lens corrections enabled. Optional distortion and shading
use the centred sensor diagonal. The radial scale keeps each sensor edge
midpoint within the recorded crop. In the controlled `color` and
`monochrome` comparisons, optional corrections are off. Both retain
the optical shift and lateral colour correction. The
[recovery command](#recover-an-unsupported-mosaic) still rejects originals
that require a warp.

We measured 13 ISO 100 [public originals](https://www.photographyblog.com/reviews/nikon_zr_review)
against matching Lightroom Classic 16.1 process 15.4 repeat exports.
Six used the 28-135mm and seven used the 24-70mm. Each comparison
includes every pixel of every frame. The same shoot informed the lens
model. Only one 24-70mm frame used the wide end of the zoom.

| As Shot, 0 EV | Passes | Average mean ΔE00 | Highest p95 ΔE00 | Lowest linear Y SSIM |
| --- | ---: | ---: | ---: | ---: |
| Untouched Adobe Color import | 13/13 | 0.511445 | 1.815216 | 0.997337 |
| Controlled Adobe Color | 13/13 | 0.519066 | 1.972977 | 0.994108 |
| Controlled Adobe Monochrome | 13/13 | 0.398475 | 1.526647 | 0.997625 |

All 351 standard and 3,003 additional dense tiles aligned. On the eight
initial conversions, the projected DNG lens maps matched all 96 RGB
radial coefficients at float32 precision. The DNG map on the 24-70mm
contains only the lateral colour correction. Six separate lossless
import renders retained identical RGB16 pixels.

### Higher ISO ZR comparisons

The same shoot provided 13 further frames inside the comparison ranges.
The 28-135mm frames cover ISO 110, 140, 160, 400, 450, 560, 640, 2500 and
2800. The single ISO 5600 frame used the 24-70mm at 70mm. Do not infer
results for intermediate sensitivities, other focal lengths or other shoots.
A separate experiment applied the same corrections beyond the range.
On the 28-135mm ISO 4500 frame, one standard alignment tile remained
ambiguous and controlled Color missed at mean ΔE00 1.0153. At ISO 8000
both import and controlled Color missed, with mean ΔE00 1.1828 and
1.6571 respectively. The ISO 28800 mosaic failed reconstruction.
Those three inputs remain outside the range.

For imports from ISO 400, a separate chroma pass compares nearby colours
and lightness after sharpening. Its 5 × 5 samples span 29 pixels. It limits
smoothing across colour detail and skips clipped pixels. At ISO 2500
and above it also corrects the part of the lightness error correlated
with blue-yellow noise. Below ISO 2500 it preserves L*.

An earlier experiment with this pass at low ISO softened fine colour
texture. Above ISO 100 through ISO 160, imports skip the chroma pass
and apply only the change in L* from the import shadow adjustment.
They retain a* and b* before RGB16 rounding and leave a pixel unchanged
if the correction would clip a channel. Imports above ISO 160 and below
ISO 400 remain disabled.

For imports from ISO 400 and controlled Color above ISO 100, the shadow pass
subtracts a common offset in linear RGB. This keeps the differences
between channels intact until the correction would push a weak channel
too close to black or increase relative chroma by more than 15%.
At L* 20 the maximum adjustment is 0.08 EV on import and 0.24 EV on
controlled Color. It decreases when the image already has deep blacks.
Imports from ISO 400 also suppress weak colour noise near black. Only
the ISO 5600 frame had extensive coverage in that region.

Monochrome retains the ISO 100 processing model. Seventeen Lightroom DNG conversions
across ISO 100–28800 shared black 1008, white 15892 and baseline exposure
+0.25 EV. Those levels alone do not establish a match. Measure all three
treatments separately and check registration before scoring. Develop
settings beyond the fixed comparison remain unverified.

The baseline applies the ISO 100 processing model to these same
higher ISO files in a separate experiment. Both comparisons use every pixel
and the same Lightroom Classic 16.1 process 15.4 references. The measurements
include the frames used to design and check the corrections.

| Higher ISO treatment | Baseline passes | Current passes | Baseline mean ΔE00 | Current mean ΔE00 |
| --- | ---: | ---: | ---: | ---: |
| Untouched Adobe Color import at ISO 110, 140 and 160 | 3/4 | 4/4 | 0.8551 | 0.7593 |
| Untouched Adobe Color import from ISO 400 | 4/9 | 9/9 | 1.3373 | 0.6843 |
| Controlled Adobe Color | 9/13 | 13/13 | 0.8936 | 0.5478 |
| Controlled Adobe Monochrome | 13/13 | 13/13 | 0.6118 | 0.6118 |

The four low ISO imports include two ISO 140 frames. All 36 standard
and 308 supplementary tiles aligned. Mean and p95 ΔE00 fell and linear
Y SSIM rose on every frame. Across 97,542,144 pixels, the number at
ΔE00 ≥3 fell from 735,632 to 726,906. The weakest SSIM rose from
0.993902 to 0.997615.

Across 12,182,688 adjacent pairs of 4×4 blocks, mean absolute error
fell for both luminance and colour gradients. Reversed luminance
gradients rose from 11,235 to 11,289 and spurious colour gradients
from 39,776 to 39,800. Check both on independent shoots.

For the remaining 35 comparisons, all 315 standard tiles aligned.
Of 2,695 supplementary tiles, 2,689
aligned, three were ambiguous, two were weak and one shifted one pixel
on an ISO 400 Monochrome comparison. The nine imports had 1,440,479
pixels at ΔE00 ≥3, down from 18,054,123 across 219,469,824 pixels.

The ISO 560 import was closest to the mean ΔE00 limit at 0.9856.
The shadow adjustment reduced mean error on the ISO 110 controlled
Color frame, but its p95 rose from 1.8693 to 1.9133 compared with
the earlier multiplicative correction. Check other shoots, especially
dark colours and nearly black scenes, before extending these results
to desktop export.

#### Check colour detail after noise reduction

HE★ imports from ISO 400 also compare 4×4 linear RGB averages before
noise reduction and after shadow correction. In a 3×3 neighbourhood
of these blocks, the renderer restores part of the removed colour
that follows lightness. It limits smoothing across colour boundaries
and interpolates the corrections between block centres. The correction
changes a* and b* while retaining L* and protecting clipped pixels.

On the nine imports above, mean and p95 ΔE00 improved on every frame
compared with the same renderer without this pass. Pixels at ΔE00 ≥3
fell from 1,556,598 to 1,440,479 overall, but rose from 1,424 to 1,555
on one ISO 400 frame. Run the reference scorer with `--gradients`
to check horizontal and vertical pairs at the 4×4 scale.

| Colour edge error | Reference pairs | Before | After |
| --- | ---: | ---: | ---: |
| Missed | 4,402,220 strong | 60,742 | 56,635 |
| Reversed | 4,402,220 strong | 25,706 | 19,787 |
| Spurious | 14,978,547 flat | 184,581 | 132,980 |

The 4×4 scoring grid coincides with the processing grid. In a separate
check starting two pixels down and right, the average colour gradient
error still fell on all nine frames. Across 27,365,724 adjacent pairs it
fell from 0.3705 to 0.3642 Lab units. The improvement was smaller than
on the original grid, where it fell from 0.3707 to 0.3552 across
27,411,048 pairs. Fine colour contours remain a source of error.

## Recover an unsupported mosaic

Two original files failed in the macOS 27.3 decoder. For those specific modes, the offline converter writes an uncompressed mosaic DNG that Silvergrain can open. Use the [pinned LibRaw build](#run-the-camera-space-probe) and the [comparison environment](../README.md#compare-with-lightroom-locally). Use a new destination on a local volume that supports hard links.

```sh
export LIBRAW_ROOT="$PWD/.build/LibRaw"
.build/metrics-env/bin/python Scripts/raw_rescue.py Input.NEF New.dng
```

Substitute the original CR2 and a different destination for Canon. Import the DNG as a new photograph. Keep the original for archive and delivery. The DNG contains the entire decoded sensor array including margins, RGGB black levels, crop, white level, camera matrix and white balance. It omits the preview, capture history, general EXIF and lens corrections. No exposure compensation is inferred. The script verifies the tags and all samples before publishing the file and refuses to replace an existing destination.

| Upright source tested | Decoded samples preserved | Output width (px) | Output height (px) | JPEG mean luma at 0 EV (8-bit) | JPEG mean luma at +1 EV (8-bit) |
|---|---:|---:|---:|---:|---:|
| Nikon ZR High Efficiency★ | 24,498,560 | 6048 | 4032 | 63.52 | 79.75 |
| Canon EOS 5D Mark IV multiple exposure | 31,262,720 | 6720 | 4480 | 126.37 | 171.59 |

Each row represents one source. Repeated conversions matched byte for byte. The Nikon path requires the tested optional distortion flag. High Efficiency★ compression may have already discarded detail in camera. The Canon path requires a two-exposure composite with version 13 ColorData. The camera already applied white balance. Record the original gains as AnalogBalance and leave the neutral at unity. The original component exposures cannot be recovered. Both DNGs passed full-size delivery at two exposure settings. Neither has a verified Lightroom colour match.

On the ZR rescue DNG, adding an approximate WarpRectilinear opcode did not restore lens correction in Core Image on macOS 27.3. Compare no opcode with one or three planes, each optional or required. For each file, the decoder reported lens correction unavailable and left it off for both requested settings. All ten 6048 × 4032 RGBA16 results matched byte for byte. Applying the warp independently shifted all 77 reliable tiles by up to 27 pixels. The converter omits this opcode.

## Compare the additional cameras

Use standard RAW for the 5D IV, lossless NEF for the ZR, compressed ARW2 for the α7 IV and the original GR III DNG. Run the probe against the matching local Adobe Standard profile. Supply a fresh directory and TIFF for each run. Set `neutral` and `repeat` to the two controlled exports from the same exposure and `ramp` to the repeated neutral response capture.

```sh
LIBRAW_ROOT="$PWD/.build/LibRaw" Scripts/profile-probe.sh "$raw" "$dcp" auto --output "$frame" --dht
"$py" Scripts/profile_render.py "$frame" "$dcp" "$out" --measured-tone "$ramp" \
  --prophoto-reference "$neutral" --cross-chroma --lens-source "$raw" --baseline 0.25 \
  --patch-shoulder --early-shoulder --recover-green
"$py" Scripts/reference_score.py "$out" "$neutral" "$repeat"
```

The example uses the ZR. `--lens-source` reads the upright original for the same exposure as the probe. It checks the geometry, levels and white balance. Metadata agreement alone cannot prove capture identity. Use it separately from `--camera-warp` and `--bicubic`. Both lens paths work before colour mixing.

- ZR uses the mandatory radial correction, sensor shift and red and blue lateral aberration terms from [NEFInfo](https://github.com/exiftool/exiftool/blob/master/lib/Image/ExifTool/Nikon.pm). Use the +0.25 EV baseline recorded for the matching conversion. The probe keeps its own white level of 16383. In the earlier direct polynomial test, the lens warp and measured tone gave a neutral mean of 2.272. Adding cross chroma gave 2.163. Adding the early shoulder and green estimate gave 2.056.
- Sony uses the two 16-knot lateral aberration tables from ARW tag 0x7035. See [RawTherapee’s knot convention](https://github.com/RawTherapee/RawTherapee/blob/19241791/rtengine/lensmetadata.cc#L235-L264). Green is unchanged. Change the example baseline to 0.35 and add `--auto-black`. At this fitted exposure, adding the lens correction reduced mean ΔE00 from 1.336 to 1.305.
- For the ARW-only experiment, combine `--sony-distortion` with `--lens-source` and a matching upright α7 IV probe. The [converted profile experiment](#separate-optional-sony-optics-from-lateral-ca) uses the DNG instead. Test only the observed monotone inward correction with ARW flag 0x7036 equal to 17. Read the 16 signed distortion knots from tag 0x7037. For radius `r` in half-diagonal units, interpolate at `max(0, 15r − 0.5)`. Divide 16384 plus this value by 16384 plus the last knot. Evaluate the lateral corrections at the resulting source radius and resample once in camera space. The test used the FE 50mm F2.5 G. It leaves shading unchanged.
- 5D IV uses `--baseline 0.35 --cross-chroma` and measured tone only. The probe preserved all 30,361,488 active sites with black levels 512, 511, 511, 512 in RGBG order. This test uses native white 16383. For Dual Pixel RAW, use the [primary mosaic check](#check-the-5d-mark-iv-dual-pixel-primary-image). The probe still rejects mRAW, sRAW and multiple exposure. The common-black DNG reference path does not accept this frame.
- GR III uses `--reference-dng "$raw" --linear-gain --cross-chroma --auto-black` and measured tone. The DNG records −0.50624 EV. With cross chroma, changing to linear gain reduced mean ΔE00 from 1.909 to 1.706. Adding auto black gave 1.534.

At fixed exposure, adding auto black to the ZR raised mean error from 2.056 to 2.104. On the 5D IV it rose from 0.870 to 0.876. Keep this option off for those two comparisons.

The Sony and Canon exposures were selected on each test image. Treat them as diagnostics and obtain matched conversions and independent shoots before using any camera default. Each row below uses one full-size neutral pair with identical Lightroom repeats, 9/9 registration tiles and 77/77 dense tiles at zero. The app and offline columns use different decoding and rendering paths. The historical app column predates [ZR lens alignment](reference-rendering.md#nikon-zr-lens-alignment). The offline ZR column uses the earlier direct polynomial.

| Source | Pixels | App mean ΔE00 | Offline mean ΔE00 | Offline p95 ΔE00 | Offline Y SSIM |
|---|---:|---:|---:|---:|---:|
| ZR | 24,385,536 | Excluded | 2.056 | 5.602 | 0.98833 |
| α7 IV | 32,741,376 | 3.920 | 1.305 | 3.378 | 0.99453 |
| 5D IV | 30,105,600 | 3.013 | 0.870 | 2.071 | 0.99633 |
| GR III | 24,000,000 | 3.993 | 1.534 | 4.654 | 0.99409 |

### Check the 5D Mark IV Dual Pixel primary image

Sample 980 from the [public archive](https://raw.pixls.us/) contains two
RAW images. The offline probe takes the first image only. It requires
the lossless EOS 5D Mark IV decoder, normal single-exposure metadata,
a 6880 × 4544 RGGB sensor with the tested margins, white 16383 and the
6720 × 4480 inset. Look for `rawCount: 2` and `shotSelect: 0` in
`meta.json`. LibRaw counts tied RAW candidates. The count alone
does not identify the format. The probe makes no use of the second
image for focus or parallax.

Supply the original, matching Adobe Standard DCP, Adobe Color XMP,
measured response and ProPhoto reference as in the preceding tests.
Use fresh paths for the probe directory and each output.

```sh
LIBRAW_ROOT="$libraw" Scripts/profile-probe.sh "$raw" "$dcp" auto --output "$probe" --dht-dcb
render_5d() {
  "$py" Scripts/profile_render.py "$probe" "$dcp" "$@" --prophoto-reference "$reference" \
    --baseline 0.35 --cross-chroma --green-detail --measured-tone "$ramp"
}
render_5d "$neutral"
render_5d "$controlled" --enhanced-profile "$color"
render_5d "$filtered" --enhanced-profile "$color" --import-iso 100
"$py" Scripts/import_detail.py "$filtered" "$imported" --stage sharpen
```

For Adobe Monochrome use the [SDR replay](reference-rendering.md#check-adobe-color-and-adobe-monochrome-together)
on the neutral TIFF with the local Monochrome profile. It omits Clarity
+8. We kept the +0.35 EV estimate from standard RAW sample 983. This
is a different exposure from the same shoot, with no new exposure fit.
The standard RAW control reproduced its earlier neutral and Adobe
Color pixel hashes. On Dual Pixel the probe verified every one of
30,361,488 measured sites on both demosaicing passes and after blending.

| Lightroom target | Pixels | Mean ΔE00 | p95 ΔE00 | Linear Y SSIM |
| --- | ---: | ---: | ---: | ---: |
| Untouched | 30,105,600 | 0.67271 | 1.77343 | 0.993354 |
| Neutral | 30,105,600 | 0.70949 | 1.57496 | 0.997726 |
| Adobe Color | 30,105,600 | 0.79940 | 2.09348 | 0.997801 |
| Adobe Monochrome | 30,105,600 | 0.47148 | 1.13251 | 0.996050 |

The four measured renders and Lightroom Classic 16.1 reference pairs
repeated exactly. Replacing the measured response with the built-in
fit for both the profile and Look stages also passed all four tests.
All nine required and 77 dense tiles aligned per comparison. These
are offline results on one additional exposure. Keep them separate
from the [native app measurements](reference-rendering.md#compare-5d-mark-iv-capture-modes)
and the original 18-scene benchmark.

### Decode a 5D Mark IV CR2 in Zig

This offline probe reads the primary 14-bit mosaic from full-size EOS 5D
Mark IV CR2s with the tested two-slice layout and EXIF orientation 1 or 8.
It checks the preview and RAW strip boundaries, crop, aspect, exposure
mode and As Shot gains.
It accepts standard RAW and the Dual Pixel primary. The auxiliary Dual
Pixel image supplies no pixels. Reduced RAW, multiple exposures and other
layouts are outside this test. Desktop decoding is unchanged.

Set `raw` to the original and `frame` to a new directory. Use the matching
local Adobe Standard DCP and Adobe Color and Adobe Monochrome XMPs.
The ProPhoto references supply output dimensions and ICC profiles.
Use a new TIFF path for each render. These two public controls were
both at ISO 100. Read `iso` from the new `meta.json` for the import step.

```sh
.build/toolchain/bin/python-zig run Zig/cr2_render.zig -OReleaseSafe -- "$raw" "$frame"
canon_sdr() {
  "$py" Scripts/profile_render.py "$frame" "$dcp" "$@" --baseline 0.35 --fitted-tone
}
canon_sdr .build/5d-neutral.tif --prophoto-reference "$neutral"
canon_sdr .build/5d-color.tif --prophoto-reference "$controlled" --enhanced-profile "$color_xmp"
canon_sdr .build/5d-mono.tif --prophoto-reference "$monochrome" --monochrome-profile "$mono_xmp"
iso=$("$py" -c 'import json, sys; print(json.load(open(sys.argv[1]))["iso"])' "$frame/meta.json")
canon_sdr .build/5d-filtered.tif --prophoto-reference "$imported" --enhanced-profile "$color_xmp" \
  --cross-chroma --green-detail --import-iso "$iso"
"$py" Scripts/import_detail.py .build/5d-filtered.tif .build/5d-import.tif --stage sharpen
"$py" Scripts/reference_score.py .build/5d-import.tif "$imported" "$imported_repeat" --gradients
```

The decoder predicts four interleaved components in JPEG scan order,
then joins the two 3440-column slices. It averages masked columns 2
through 133 over rows 42 through 4543 separately for each Bayer plane.
Both ISO 100 controls gave RGBG black levels of 512, 511, 511 and 512.
The probe accepts a measured minimum of 511 with at most one code of
spread, both 510 and 511 together, or four levels each in the range
2047 to 2048. It keeps native
white at 16383 for interpolation, then restores the measured sites using
each plane’s own black level and the common scale. Against LibRaw,
all 31,262,720 sensor values and 30,361,488 scaled active sites matched
on each file. The final 6720 × 4480 crop starts at sensor (148, 54).

Two further [public Dual Pixel files](https://www.photographyblog.com/reviews/canon_eos_5d_mark_iv_review/sample_images)
at ISO 100 previously failed the optical black check. Samples 19 and 20
measured 510, 511, 511, 510 and 510, 510, 511, 510 respectively.
LibRaw independently reported a common black of 510 on both. Use
a span of 15,873 and subtract each plane's own black. All 30,361,488
measured sites per file matched the scaled LibRaw mosaic in both
directional and relative interpolation. Uniform 510 and a range of
510 to 512 remain outside the measured cases. The separate manual
Adobe Color experiment still requires its original black levels.

Compare [the earlier DHT/DCB probe](#check-the-5d-mark-iv-dual-pixel-primary-image)
with directional interpolation on public standard RAW 983 and Dual
Pixel 980 from the same shoot. Both use the fitted SDR response and
the existing +0.35 EV estimate. The control retains cross chroma and
green detail. The directional probe keeps both filters for untouched import only. Monochrome keeps B&W Mix
at zero and omits +8 Clarity. Each row covers 30,105,600 pixels against
Lightroom Classic 16.1, process 15.4.

| RAW | Treatment | Mean ΔE00 before | Mean ΔE00 after | p95 ΔE00 before | p95 ΔE00 after | Y SSIM before | Y SSIM after |
|---|---|---:|---:|---:|---:|---:|---:|
| Standard | Adobe Color | 0.78349 | 0.54109 | 1.98226 | 1.38587 | 0.997702 | 0.998331 |
| Standard | Adobe Monochrome | 0.64828 | 0.64010 | 1.78938 | 1.77297 | 0.994965 | 0.995948 |
| Standard | Neutral | 0.71566 | 0.45681 | 1.59647 | 0.84624 | 0.997707 | 0.998268 |
| Standard | Untouched import | 0.66383 | 0.62323 | 1.60583 | 1.47909 | 0.992411 | 0.993557 |
| Dual Pixel | Adobe Color | 0.79919 | 0.53311 | 2.09348 | 1.54827 | 0.997804 | 0.998378 |
| Dual Pixel | Adobe Monochrome | 0.47130 | 0.46277 | 1.13254 | 1.10417 | 0.996054 | 0.996973 |
| Dual Pixel | Neutral | 0.70929 | 0.40733 | 1.57449 | 0.80575 | 0.997733 | 0.998242 |
| Dual Pixel | Untouched import | 0.67248 | 0.62959 | 1.77339 | 1.64909 | 0.993358 | 0.994160 |

Both probes passed all eight comparisons. Native outputs repeated
exactly and all nine required and 77 additional tiles aligned for each
pair. Across 240,844,800 pixel comparisons, the count at ΔE00 ≥ 3 fell
from 2,004,610 to 753,326. Both files improved in mean and p95 ΔE00,
linear Y RMSE and Y SSIM for every treatment.

Each frame has 60,200,000 adjacent pixel pairs. With both filters off,
untouched import produced 63,445 spurious colour changes on standard
RAW and 79,802 on Dual Pixel. The control had 53,439 and 78,896.
Restoring the filters for import reduced the counts to 35,589 and
47,852. In the selected comparisons no brightness range regressed on
missed, reversed or spurious changes in luminance or colour. The only
increases in mean absolute gradient error were in eight Monochrome
colour checks. Both outputs had identical RGB channels within each
pixel and the colour errors were below 3 × 10⁻¹⁴.

Black endpoint disagreements stayed unchanged. On standard RAW, high
endpoint disagreements rose from 96 to 97 for Adobe Color, 116 to 120
for Monochrome and 111 to 112 for import. Neutral improved from 158
to 152. High endpoint disagreements fell on all four Dual Pixel
comparisons. Keep the probe experimental until other shoots confirm
the exposure estimate and highlight behaviour.

For the alternative relative interpolation, append `--relative` after
`"$frame"` in the decode command. With both camera filters enabled,
the preliminary relative trial improved Adobe Color mean ΔE00 on both
files over directional interpolation, but raised p95 and the count
at ΔE00 ≥ 3. We kept directional interpolation for the comparison above.
We also tried `--auto-black` with the new Adobe Color settings. It
increased p95 from 1.386 to 1.501 and from 1.548 to 1.596, so it
remains off.

### Export a controlled 5D Mark IV TIFF

The [File menu command](../README.md#export-a-5d-mark-iv-profile-tiff) uses the same renderer as `--5d4-sdr` with Adobe Color or Adobe Monochrome at 0 EV. It reads the original again to check the camera, full-size layout, EXIF orientation 1 or 8 and ISO before loading the local Canon EOS 5D Mark IV Adobe Standard DCP and selected profile. Both standard and Dual Pixel RAW produce a 6720 × 4480 TIFF or a 4480 × 6720 TIFF when rotated left. The second Dual Pixel image does not contribute to the output.

Both layouts support controlled profiles at ISO 100–6400. The decoder measures optical black in the masked columns. Import Detail, adaptive shadows, highlight recovery and Monochrome Clarity require upright ISO 100.

On [public Dual Pixel files](https://www.photographyblog.com/reviews/canon_eos_5d_mark_iv_review/sample_images) from one shoot, we compared both profiles at 0 EV to repeatable Lightroom Classic 16.1 exports, process 15.4. Each passing frame had nine aligned tiles, mean ΔE00 below 1, p95 below 3 and linear Y SSIM above 0.99. These are development frames.

| ISO | Frames | Adobe Color passes | Adobe Monochrome passes | Both pass |
|---:|---:|---:|---:|---:|
| 125 | 5 | 4 | 5 | 4 |
| 160 | 3 | 3 | 3 | 3 |
| 200 | 2 | 1 | 1 | 1 |
| 400 | 3 | 3 | 3 | 3 |
| 640 | 2 | 2 | 2 | 2 |

At ISO 125, sample 65 missed Color mean ΔE00 at 1.01782. At ISO 200, sample 80 had three ambiguous tiles in both profiles. Only sample 11 qualified for that absolute comparison. The continuous range reflects improvement over Apple RAW. It does not imply that every ISO meets the absolute targets.

For a desktop integration check, set `CANON_CR2` to a supported ISO 100 file and `CANON_PROFILE_RESOURCES` to the Lightroom Classic Resources folder before running `Scripts/zig.sh test`. Keep these comparisons separate from untouched imports, high-ISO detail tests and the offline Monochrome replay.

### Recover shadow detail on the 5D Mark IV

On 14 public upright, full-size ISO 100 CR2s, two Adobe Color exports
missed the mean ΔE00 target. One also missed p95. The three frames
that triggered a second interpolation pass were standard CR2s from
one source. The other 11 standard and Dual Pixel files kept their
original RGB16 pixels. These files informed the thresholds. An independent
shoot and a frame in the transition range are still needed.

At 0 EV, measure green differences to the right and below every 17th
pixel starting at (8, 8). Count a pair when both balanced camera peaks
are below one eighth of white and the step exceeds three estimated
noise deviations. Between 1/16 and 3/32 of all pairs, increase the
weight of a second Bayer reconstruction from zero to full strength.
At full strength, mix 3/8 to 3/4 relative interpolation into the
directional estimate according to local saturation. Fade the change
out between one quarter and half of camera white for Color and neutral,
and one stop earlier for Monochrome. The earlier fade avoids extra
missed bright edges. Attenuate the estimated scene black quadratically
before the profile transform. Preserve every original channel endpoint
and reject new clips. A qualifying frame takes a second profile pass.

Lightroom Classic 16.1, process 15.4, As Shot, 6720 × 4480 ProPhoto
RGB16. Both reference exports matched per frame. Require mean ΔE00
below 1, p95 below 3 and linear Y SSIM above 0.99 on each frame.
The last two columns count pixels on the three changed frames only,
out of 90,316,800 per treatment.

| Treatment | Passes before / 14 | Passes after / 14 | ΔE00 ≥ 3 before | ΔE00 ≥ 3 after |
| --- | ---: | ---: | ---: | ---: |
| Adobe Color | 12 | 14 | 3,983,818 | 2,061,595 |
| Adobe Monochrome | 14 | 14 | 757,407 | 562,121 |
| Neutral | 11 | 12 | 3,342,176 | 1,749,337 |

The two Color misses improved from 1.147 to 0.940 and 1.224 to
0.933 mean ΔE00. All 81 required tiles aligned across the nine changed
comparisons. The dense grid retained 688 of 693 reliable zero shifts.
All 360 brightness-band gradient checks improved. Both profiles had fewer
missed and reversed changes from neutral on each changed frame. The
pooled Monochrome gain fell slightly from 0.7622 to 0.7611, so its
lightness changes remain weaker than Lightroom's. Two neutral frames
still miss, including one with 18.51% white endpoint disagreement.

The offline Monochrome replay uses `--replay-source` after the neutral
or Monochrome arguments below to keep its directional calibration at
both exposures. At +1 EV, put `--perturbed` last. Using the new 0 EV
inputs for that replay increased p95 on one frame. The controlled 0 EV change left
untouched import, higher ISO, Develop and JPEG unchanged.

### Render a 5D Mark IV SDR comparison

RenderPairs can run the [directional recipe](#decode-a-5d-mark-iv-cr2-in-zig)
directly from the original CR2. Supply the matching local Adobe Standard
DCP and fixed Looks. Each output must be a new file. This offline path
writes upright 16-bit ProPhoto RGB TIFFs without a Lightroom export,
a DNG conversion or an intermediate camera RGB file.

```sh
Scripts/zig.sh render -- --5d4-sdr "$raw" "$dcp" .build/5d4-neutral.tif
Scripts/zig.sh render -- --5d4-sdr "$raw" "$dcp" .build/5d4-color.tif "$color_xmp"
Scripts/zig.sh render -- --5d4-sdr "$raw" "$dcp" .build/5d4-mono.tif "$mono_xmp"
Scripts/zig.sh render -- --5d4-import "$raw" "$dcp" .build/5d4-import.tif "$color_xmp"
```

All four use As Shot balance, zero user exposure, an estimated +0.35 EV
baseline, measured optical black and the fitted SDR response. Orientation
8 rotates the crop to 4480 × 6720. On upright ISO 100 files,
[Adobe Monochrome](#check-5d-mark-iv-monochrome-contrast) approximates
+8 Clarity at 0 and +1 EV. Other inputs and replay sources omit it. Only the
untouched import comparison uses cross chroma, green detail, ISO-based
scene colour filtering and an initial pass of unit-strength RGB sharpening. The [high-ISO Monochrome comparison](#preserve-5d-mark-iv-monochrome-endpoints-at-high-iso)
uses two reconstructions.

The initial native comparison matched all 52 directional RGB16
outputs across 13 public originals. The table shows those initial
passes against repeated Lightroom references, before the
[ISO 100 Monochrome correction](#protect-5d-mark-iv-monochrome-highlights-at-iso-100). Sample 54 had an ambiguous required
tile in all four comparisons and is excluded.

| Public set | Eligible frames | Neutral passes | Adobe Color passes | Adobe Monochrome passes | Untouched import passes |
| --- | ---: | ---: | ---: | ---: | ---: |
| Standard and Dual Pixel from one shoot | 2 | 2 | 2 | 2 | 2 |
| [Six further originals](#compare-the-5d-mark-iv-recipes-on-six-new-files) | 6 | 2 | 2 | 4 | 1 |
| [High-ISO Dual Pixel](#check-the-recipes-on-high-iso-dual-pixel-frames) | 4 | 0 | 0 | 0 | 0 |

For the native smoke tests, set `RENDER_PAIRS`, `CANON_CR2`,
`CANON_CR2_DCP`, `CANON_CR2_COLOR_XMP`, `CANON_CR2_MONO_XMP` and
`Q3_DCP` (the wrong-camera control). Run
`"$py" -m unittest -v -k 5d4 Scripts.test_reference_render`.

#### Check 5D Mark IV Monochrome contrast

The controlled Adobe Monochrome export uses a different order of
operations for blue tones. D50 gives blue little weight after tone
mapping. Where blue is the largest channel, estimate gray from the
Look’s colour map before applying either tone curve. Blend that result
with the ordinary D50 gray in proportion to how far blue exceeds the
next channel relative to the channel range. The correction falls to
zero at cyan and magenta. It also fades out between 15/16 and
31/32 of linear D50 luminance to preserve nearly clipped highlights.

To approximate the profile’s +8 Clarity, adjust lightness once after
shadow reconstruction. Keep the half-resolution contrast signal and
two thirds of the broader signal. The finest band amplified weak
texture. The full broad adjustment also introduced extra edges.
The contrast pass preserves black and white codes.

Use `--5d4-sdr` with Adobe Monochrome on upright full-size ISO 100
CR2s. Add `--perturbed` for +1 EV. The File menu uses the same path
at 0 EV. The [calibrated replay](reference-rendering.md#compare-monochrome-on-eos-5d-mark-iv-files)
uses `--replay-source` to skip both changes.

We compared 14 public originals at 0 EV and eight of those at +1 EV
against repeatable Lightroom Classic exports. Each render covers
30,105,600 pixels. Both versions passed the absolute thresholds on
all 22 renders. Mean and p95 ΔE00 fell and linear Y SSIM rose on
every render. The table averages frame scores within each exposure.

| EV | Renders | Mean ΔE00 before | Mean ΔE00 after | p95 ΔE00 before | p95 ΔE00 after | Y SSIM before | Y SSIM after |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 0 | 14 | 0.555114 | 0.456831 | 1.601926 | 1.317702 | 0.995858 | 0.996958 |
| +1 | 8 | 0.709906 | 0.582354 | 2.003767 | 1.605707 | 0.994281 | 0.995558 |

Across 662,323,200 pixels, the count at ΔE00 ≥ 3 fell from
3,977,537 to 2,095,442. Four pairs also had matching exposure
anchors. Errors of at least 3 L* in the change from 0 to +1 EV fell
from 82,506 to 76,950 across 120,422,400 pixels.
Use the other frames for absolute comparisons only.

Missed, reversed and spurious edges fell on each whole frame.
Individual brightness ranges still show tradeoffs. On three renders
checked in six luminance ranges, seven of 18 ranges gained spurious
edges and one gained missed edges. The largest spurious increase
was 696 of 136,445 flat pairs in linear Y from 1/16 to below 1/8.

#### Check saturated colours in 5D Mark IV Monochrome

On upright ISO 100 originals with neither shadow reconstruction nor
sensor highlight recovery, some saturated colours still rendered too
dark. The largest errors came from a compact region that a grid of
sampled patches missed. Compare the whole frame at both exposures.

Use the same Adobe Monochrome commands as above. Keep the existing
blue projection and contrast inputs. A second gray estimate uses a
72-hue synthetic Lightroom sweep to place gray between the lowest
and highest mapped channels before both curves. Fade the difference
in above 50% saturation and out as the brightest channel approaches
white. Carry only positive differences through the detail passes.

Apply the lift where more than a quarter of a 257 × 257 window
needs over 256 RGB16 codes. Average the centre with the mean of its
four neighbours. Limit the lift smoothly to 1,024 codes. Allow up to
1,024 more when over half of a 129 × 129 window needs more than 1,536.
Keep black and white fixed. Applying the estimate without enough
spatial support reduced the error tail but reversed more edges.

Against Lightroom Classic 16.1, process 15.4, five of the 22 repeatable
renders above changed. Three originals changed at reset and two of
those changed at +1 EV. The two +1 originals came from one shoot.
Compare against the previous blue and contrast correction. Each
frame has 30,105,600 pixels.

| EV | Changed renders | Pixels compared | ΔE00 ≥ 3 before | ΔE00 ≥ 3 after |
| --- | ---: | ---: | ---: | ---: |
| 0 | 3 | 90,316,800 | 12,537 | 11,687 |
| +1 | 2 | 60,211,200 | 79,811 | 36,392 |

Mean and p95 ΔE00, linear Y RMS error and gradient error fell on
each changed render. Y SSIM rose. Missed, reversed and spurious
edges fell on each frame and black and white masks matched exactly.

Only one changed original had identical Lightroom neutral anchors
across the two exposure batches. On this standard CR2, errors of at
least 3 L* in the 0 to +1 EV response fell from 60,483 to 44,501.
After subtracting each renderer’s own neutral change, that count
fell from 59,905 to 37,813. Exclude the Dual Pixel primary image
from this paired comparison because its anchors differed. The third
original had only a repeatable reset comparison. These are calibration
results for profile TIFFs. Import, Adobe Color and the calibrated
replay keep their previous processing.

#### Preserve local contrast in the 5D Mark IV +1 EV lift

The two +1 EV frames still showed a strong lightness deficit in
saturated areas. Adding a uniform offset in linear Y reduced large
errors but introduced missed and reversed edges. Adjust the offset
using the four neighbouring gray values. Give less weight to a lone
extreme than to a change supported by its neighbours. Where the
smaller window already supplied its full correction, halve the extra
light. Without that reduction, the standard CR2 gained 8,700 missed
changes in the Monochrome response relative to neutral.

Compared with the preceding two-window correction, the number of
pixels at ΔE00 ≥ 3 fell from 36,392 to 20,105 across 60,211,200 pixels.
Mean and p95 ΔE00 and linear Y RMS error fell on both originals.
Y SSIM rose on each. Both had fewer missed, reversed and spurious
edges and identical black and white masks. The six other repeatable
+1 EV frames and all 14 reset frames remained unchanged.

On the single eligible changed pair, errors of at least 3 L* in the
exposure response fell from 44,501 to 23,031 across 30,105,600 pixels.
Relative to neutral they fell from 37,813 to 18,206. Both changed
files are from the same shoot. Check further saturated colours in
other lighting before extending the correction to more inputs.

#### Check textured 5D Mark IV imports at ISO 100

Run `--5d4-import` above against the untouched Lightroom Classic 16.1
exports with Adobe Color, As Shot, sharpening 40 and colour noise reduction
25. Require two matching RGB16 exports in each capture order and agreement
between orders. Nine of twelve public upright CR2s qualified. Three varied
between orders. Exclude two further files with only one order.

At 6720 × 4480, eight of nine passed, up from five. Require registration,
mean ΔE00 below 1, p95 below 3 and linear Y SSIM above 0.99 on each
frame. Only these three dkamera files changed. All came from one shoot.

| Frame | Mean ΔE00 before | Mean ΔE00 after | p95 ΔE00 before | p95 ΔE00 after | Y SSIM before | Y SSIM after |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 01 | 1.210 | 0.969 | 3.103 | 2.618 | 0.989997 | 0.994610 |
| 02 | 1.395 | 0.946 | 2.850 | 2.288 | 0.990056 | 0.996317 |
| 03 | 1.017 | 0.866 | 2.606 | 2.303 | 0.995648 | 0.997844 |

Use the controlled 0 EV shadow texture test to select a second
reconstruction. It retains green detail, filters chroma, subtracts
five eighths of the estimated scene black up to 128 camera codes and
compresses highlights before the Look. Use the converted DNG's 1.20
sharpening radius factor on lightness. Blend half the chroma correction,
falling to one quarter near white. Fade the second pass out as the
lowest camera channel, averaged with four nearby samples of similar
brightness, rises from half to five eighths of full scale.

Across the three frames, 1,971,887 falsely clipped pixels recovered.
Every white channel shared by the old render and Lightroom stayed white. Black masks
were unchanged. All 144 checks for missed, reversed and false steps
and mean gradient error improved across six brightness ranges in
luminance and colour.

There is a tradeoff in smooth areas. On adjacent pairs with linear Y
steps below 0.00025 in two import batches and controlled Color, errors
above 0.01 fell from 1,138 to 660 across 13,906,331 pairs. Mean absolute
step error on these pairs rose from 234 to 237 millionths on frame 02
and 92 to 101 millionths on frame 03. It fell from 213 to 195 on 01.

#### Check 5D Mark IV imports with bright highlights

With highlight recovery, all nine repeatable upright ISO 100 imports
now pass. Only two frames changed from the [textured shadow
comparison](#check-textured-5d-mark-iv-imports-at-iso-100). Both came
from the same dkamera shoot as frames 01 to 03.

| Frame | Mean ΔE00 before | Mean ΔE00 after | p95 ΔE00 before | p95 ΔE00 after | Y SSIM before | Y SSIM after |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 04 | 0.8452 | 0.6774 | 1.7029 | 1.6144 | 0.992416 | 0.993861 |
| 05 | 1.1167 | 0.9987 | 2.4684 | 2.3218 | 0.987853 | 0.992551 |

Both frames had too little shadow texture for a second interpolation.
They passed the controlled profile check for recoverable highlights.
Reuse the directional crop with the second pass's chroma filter,
black adjustment, highlight curve and lightness sharpening. Average
the weakest camera channel over a 7 × 7 window, reducing the weight of
steps across strong edges. Fade the correction near camera white, on
saturated colours and for small changes in dark areas. Blend into the
textured finish over the existing shadow transition.

Across both frames, 2,841,066 falsely clipped pixels recovered. No new
white channels appeared. All correct white channels and all black masks
stayed unchanged. All 96 luminance and colour gradient checks improved.
On smooth pairs selected as above, errors above 0.01 fell from 1,804
to 1,610 out of 9,191,914 pairs. Mean absolute step error fell on both
frames. At the edges of previously clipped areas it rose from 128 to
176 millionths on 04 and from 135 to 260 on 05. None of those edges
exceeded 0.01.

An earlier Lightroom batch on the same originals gave mean ΔE00
0.6792 and 0.9997 respectively. Both passed and all 96 gradient checks
improved again. In that batch, compare each import against controlled
Adobe Color at 0 EV. The RMS error in this Lab difference fell from
1.184 to 1.093 on 04 and from 1.445 to 1.310 on 05. Both had fewer
missed and reversed changes.

Frame 05 passes by a narrow margin. Test a different shoot and
intermediate shadow strengths before extending this recipe. Controlled
profile comparisons, Develop and ordinary JPEG output are separate.

#### Compare 5D Mark IV profiles at +1 EV

Append `--perturbed` after the output or the optional Look. This doubles
the scene gain before the fitted tone response. The As Shot balance and
the sensor gain used to select the highlight curve stay fixed. The extra
stop also reaches the high-ISO Monochrome pass. The untouched import
command rejects the flag.

```sh
Scripts/zig.sh render -- --5d4-sdr "$raw" "$dcp" .build/5d4-plus.tif --perturbed
Scripts/zig.sh render -- --5d4-sdr "$raw" "$dcp" .build/5d4-plus-color.tif "$color_xmp" --perturbed
Scripts/zig.sh render -- --5d4-sdr "$raw" "$dcp" .build/5d4-plus-mono.tif "$mono_xmp" --perturbed
```

Use [paired Adobe Color and Monochrome captures](reference-rendering.md#check-adobe-color-and-adobe-monochrome-together)
with `--look-plus-one`. Compare the neutral result against `perturbed`
from two independent runs. Each run exports that stage once. Use the
corresponding `look` and `mono` repeats for the two profiles.

We captured ten public CR2s twice in opposite orders with Lightroom
Classic 16.1, process 15.4. These were standard 983, Dual Pixel 980,
dkamera 01–06 and Photography Blog 96 and 99. Each batch produced 90
exports. The settings readbacks matched across batches. Within each
batch all ten Adobe Color pairs and all ten Adobe Monochrome pairs
repeated exactly in RGB16.

This initial comparison predates the [high-ISO Monochrome adjustment](#adjust-5d-mark-iv-monochrome-detail-at-1-ev).
The table uses only frames that also repeated exactly between batches
and aligned at all nine required tiles. The control renders each frame
at zero user exposure against the same +1 EV reference. The two error
columns average the per-frame mean ΔE00, with equal weight per frame.

| Treatment | Eligible frames | Passes at 0 EV | Passes at +1 EV | Mean ΔE00 at 0 EV | Mean ΔE00 at +1 EV |
|---|---:|---:|---:|---:|---:|
| Neutral | 5 | 0 | 2 | 12.325 | 1.899 |
| Adobe Color | 8 | 0 | 4 | 12.202 | 1.558 |
| Adobe Monochrome | 7 | 0 | 5 | 11.521 | 0.841 |

Dkamera 03 and Photography Blog 99 differed between batches on all
three treatments. Rescoring the two Adobe profiles with each batch’s
own repeats gave the same verdicts in both orders, 4/10 Adobe Color
and 7/9 Adobe Monochrome. The single +1 EV neutral export per run
gave no matching pair for those two frames. Registration also excluded
dkamera 02, 04 and 05 on neutral and Photography Blog 96 on Monochrome.
All ten Adobe Color comparisons aligned.

An alternative that moved the highlight curve to its highest calibrated
gain reduced excess white clipping on four bright ISO 100 frames.
It worsened seven Adobe Color gradient checks and added no passes.
We kept the baseline curve. These results cover one exposure edit
in the offline comparison. Untouched import, the desktop renderer and
other slider settings need separate checks.

#### Check textured 5D Mark IV shadows at +1 EV

Use the three `--perturbed` commands above on upright, full-size
ISO 100 originals. Keep the same shadow measurement, interpolation
and camera black adjustment as at [0 EV](#recover-shadow-detail-on-the-5d-mark-iv).
The extra stop changes scene gain. Keep the highlight curve calibrated
at sensor exposure and apply it before the Look on the second pass.
If the gain is outside the curve's calibration, keep the first pass.

At +1 EV the directional neutral can clip before the sensor runs out
of headroom. Allow the second pass to recover neutral highlights when
at least one camera channel is below half scale. Preserve zeros and
reject new clipped channels. Only a fully white neutral pixel can
become partially clipped. Both Adobe profiles retain the directional
endpoint masks. A final pass restores weak bright edges by comparing
four neighbours and shifting RGB together by at most eight codes.
The shoulder and detail adjustment fade in with the shadow correction.

Lightroom Classic 16.1 build 202612111216, process 15.4, As Shot,
6720 × 4480 ProPhoto RGB16. Eight of twelve public CR2s repeated in
opposite capture orders. Exclude dkamera 03 and Photography Blog 01,
09 and 70 from these results. Require mean ΔE00 below 1, p95 below 3
and linear Y SSIM above 0.99 on every frame. Both profiles cover
240,844,800 pixels each.

| Profile at +1 EV | Passes before | Passes after | Mean ΔE00 before | Mean ΔE00 after | Pixels at ΔE00 ≥ 3 before | Pixels at ΔE00 ≥ 3 after |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Adobe Color | 6/8 | 8/8 | 0.934 | 0.834 | 6,687,977 | 4,864,764 |
| Adobe Monochrome | 8/8 | 8/8 | 0.736 | 0.710 | 2,466,993 | 2,238,073 |

Only dkamera 01 and 02 changed in this set. Their Color means fell from
1.512 to 0.989 and 1.082 to 0.802. Neutral rose from four passes on
five registered frames to six on six. The second frame now aligns at
all nine required tiles, but 7.37% of pixels still disagree on white
clipping. Neutral on dkamera 04 and 05 remains unregistered.

All 192 brightness-band gradient measures improved across the five
changed comparisons that aligned both ways. Narrower contrast ranges
still exposed some missed weak edges in Monochrome. On the five frames
with registered neutral and profiles before and after, Color effect RMS
fell from 0.629 to 0.497 Lab units and Monochrome from 1.080 to 1.030 L*.
Only dkamera 01 changed on that denominator. Both active frames informed
the work and share a source. Check a different shoot and partial
reconstruction weights before drawing a wider conclusion.

Check dkamera 03 separately against the two repeats within each run.
Both profiles pass in each order, but the reference pixels differ between
runs. On this excluded frame the new Color render adds about 2,060
false bright edges per run. Keep that diagnostic separate from the
eight stable comparisons.

This tests a controlled RenderPairs exposure. It does not change desktop
0 EV TIFFs, untouched import, Develop or JPEG delivery. The calibrated
Monochrome replay keeps the previous directional sources. To reproduce
those inputs, insert `--replay-source` immediately before `--perturbed`
in the neutral and Monochrome commands above.

#### Adjust 5D Mark IV Monochrome detail at +1 EV

The offline `--5d4-sdr` Adobe Monochrome command with `--perturbed`
passed **six of the seven** repeatable, aligned frames in the
original comparison. Mean ΔE00 across those seven fell from 0.841 to
0.832. Only dkamera 06 changed. Its Y SSIM just clears the 0.99 limit.

We repeated the Lightroom procedure on Photography Blog 28, 54 and
97. Both export orders agreed on all 27 RGB16 outputs. Frame 54 was
ambiguous at (672, 3360) on Monochrome. Including 28 and 97 brought the
total to six passes in nine repeatable, aligned comparisons. Both
additional frames still miss Y SSIM. The table covers the three
changed frames, all at +1 EV. These scenes informed the adjustment.

| Frame | ISO | Mean ΔE00 before | Mean ΔE00 after | p95 ΔE00 before | p95 ΔE00 after | Y SSIM before | Y SSIM after |
|---|---:|---:|---:|---:|---:|---:|---:|
| dkamera 06 | 6400 | 0.74239 | 0.68193 | 1.93514 | 1.80459 | 0.989190 | 0.990035 |
| Photography Blog 28 | 6400 | 0.78869 | 0.70384 | 2.07539 | 1.98029 | 0.983650 | 0.984810 |
| Photography Blog 97 | 8000 | 0.76454 | 0.66462 | 2.00075 | 1.89295 | 0.986882 | 0.987929 |

All 27 required tiles and 229 of 231 dense tiles aligned at zero.
The same two dense tiles remained ambiguous. Of 90,316,800 pixels,
988,127 had ΔE00 ≥ 3 before and 862,042 after. Black and white masks
stayed identical. All 72 luminance gradient measures improved across
six brightness bands. On 170,560,191 strong changes, misses fell from
1,577,280 to 1,570,508 and reversals from 6,147,558 to 5,891,956.
On 3,920,707 flat pairs, spurious changes fell from 1,243,916 to
1,237,908.

A separate check on linear Y block means found smaller errors but
some extra missed changes. With 2 × 2 blocks, misses rose by 249 on
06 and 341 on 97. At 4 × 4, misses rose by 37 on 06 and 25 on 28.
False changes rose by 22 on 06 at 4 × 4. Reversals and mean absolute
gradient error fell on each frame at both sizes.

At ISO 6400 through 8000 on the [high-pedestal path](#preserve-5d-mark-iv-monochrome-endpoints-at-high-iso),
widen the [Bayer correction](#correct-the-remaining-bayer-pattern-in-monochrome)
scale from 1024 to 1536 gray codes in low contrast areas. This raises the
maximum correction from 512 to 768 codes. Compare
opposing samples four pixels from the centre on each axis. As the
larger absolute difference rises from 8192 to 16384 codes, reduce
the scale linearly to 1024. After blending with the directional
result, lift midtones by 384 codes from 32768 through 49152.
Fade the lift linearly to zero at 24576 and 57344. A 512-code lift
increased the absolute mean luminance bias on 28. Extending the
phase change to ISO 2500 worsened shadow gradients on 99.

The zero-exposure comparison, untouched import, Adobe Color and
desktop rendering keep their previous behaviour. The Monochrome
comparison still omits +8 Clarity.

#### Check 5D Mark IV Monochrome at ISO 100 and +1 EV

With the ISO 100 adjustment, the same offline comparison passed
**seven of nine** repeatable, aligned frames. Mean ΔE00 fell from
0.79908 to 0.74725. All seven in the original set passed. Photography
Blog 28 and 97 still missed the Y SSIM target. The table covers the
three affected frames. All three informed the adjustment.

| Frame | Mean ΔE00 before | Mean ΔE00 after | p95 ΔE00 before | p95 ΔE00 after | Y SSIM before | Y SSIM after |
|---|---:|---:|---:|---:|---:|---:|
| raw.pixls.us 983 | 1.02344 | 0.84800 | 2.12096 | 1.87975 | 0.992582 | 0.993943 |
| raw.pixls.us 980 | 0.86000 | 0.73165 | 2.11485 | 1.86796 | 0.993732 | 0.994673 |
| dkamera 01 | 0.98105 | 0.81840 | 2.00581 | 1.96165 | 0.991645 | 0.993082 |

For upright ISO 100 inputs below the [sensor white threshold](#protect-5d-mark-iv-monochrome-highlights-at-iso-100),
keep the directional reconstruction. At +1 EV use a 5 × 5 correction
for each Bayer phase on the encoded grey. The weights estimate the
centre error relative to the mean error in a 9 × 9 window, fitted
on 983 alone. Pool reflected offsets, transpose the two greens and
round the group weights to sixteenths. Apply the same shadow and
contrast limits as the sensor shoulder detail pass below. For a
weighted residual `d`, add `0.5 d / (1 + (d / 512)²)`, at most 128
codes in either direction. Round to nearest even and preserve both
endpoint masks.

Apply the 384-code midtone lift above. On the lifted grey, subtract
one eighth of the excess over 49,152 codes, up to 1,024 codes. Fade
the subtraction linearly to zero over the last 2,048 codes. The lift
alone increased gradient reversals on 983 and 980. Reusing the sensor
shoulder detail filter increased reversals on all three frames after
averaging linear Y in 2 × 2 and 4 × 4 blocks.

All 27 required tiles and 229 of 231 dense tiles aligned at zero,
unchanged. The 24 luminance gradient checks in the two brightest
bands improved. All 48 others tied. Linear Y MAE, RMSE and SSIM
improved on every frame at full size and after averaging in square
blocks of 2, 4, 8, 16 and 32 pixels per side. Pixels at ΔE00 ≥ 3
fell from 674,187 to 598,111 of 90,316,800. Endpoint masks stayed
identical, including 417,396 excess whites. This leaves the
zero-exposure comparison, import and Adobe Color unchanged.

With the phase correction, missed, reversed and false changes fell
on each frame at both block sizes. Across 9,074,411 strong pairs
at 4 × 4, reversals fell from 63,242 to 47,031. There are exceptions
within brightness bands. At 2 × 2 on dkamera 01, the band from 1/16
to 1/8 linear Y gained two misses and 24 reversals on 1,903,868
strong pairs. At 32 × 32, 983 had 30 reversals instead of 28 on
51,558 strong pairs.

#### Recover high ISO 5D Mark IV Monochrome detail from the mosaic

At +1 EV, the offline Adobe Monochrome comparison passed **eight
of nine** repeatable, aligned frames. Across the nine, mean ΔE00 fell
from 0.74725 to 0.73790. Photography Blog 97 cleared the 0.99 Y SSIM
threshold by just 0.000015. Frame 28 still fell short. The table
covers every changed frame. All three informed model selection.

| Frame | ISO | Mean ΔE00 before | Mean ΔE00 after | p95 ΔE00 before | p95 ΔE00 after | Y SSIM before | Y SSIM after |
|---|---:|---:|---:|---:|---:|---:|---:|
| dkamera 06 | 6400 | 0.68193 | 0.64328 | 1.80459 | 1.70158 | 0.990035 | 0.991686 |
| Photography Blog 28 | 6400 | 0.70384 | 0.68482 | 1.98029 | 1.89413 | 0.984810 | 0.986878 |
| Photography Blog 97 | 8000 | 0.66462 | 0.63815 | 1.89295 | 1.83579 | 0.987929 | 0.990015 |

At ISO 6400 through 8000 on the high-pedestal path, retain the primary
RGGB crop from the detail decode. Estimate the remaining fine detail
from a 9 × 9 window on the mosaic and the encoded grey after the
midtone lift. Reflect offsets across both axes, pool transposed
offsets at red and blue and transpose the second green. Subtract the
centre grey from each grey group mean. For sensor groups subtract the
first mean with matching Bayer parity in row-major offset order,
then divide by the As Shot neutral for that colour. This cancels
the black offset. Interpolate the four estimates linearly by mean
grey, clamping outside the outer knots.

Fit the coefficients in `Zig/canon_sensor_detail.zig` on 06 and 28.
For each Bayer phase add its row and column offsets to a grid at
32-pixel intervals starting at (10, 10), stopping before row 4468
and column 6708. Keep windows strictly inside grey codes 512 and
65023 with standard deviation below 3500. Predict the centre
Lightroom minus render difference less its local mean. Divide
inputs and target by 2048. At each knot `k` in 8192, 24576, 40960
and 57344, weight squared errors by
`max(0, 1 - abs(mean - k) / 16384) / (1 + (std / 1500)²)`.
Use ridge penalty 0.1 without an intercept and round coefficients
to five decimal places.

Add one sixteenth of the centre grey minus the local mean to the
estimate, fading this term in from 24576 to 32768 mean grey. Limit
the resulting change `d` to `d / (1 + (d / 2048)²)` and fade it out
over the last 3072 codes of mean grey. To limit brightness drift,
subtract the mean change over 33 × 33 pixels, weighted by
`clamp(max(40960 - m, m - 57344) / 8192, 0, 1)` for original mean
grey `m` over that window. Round to nearest even and keep the original
black and white masks at both steps.

All 27 required tiles and 229 of 231 dense tiles still aligned at
zero. Pixels with ΔE00 ≥ 3 fell from 862,042 to 745,266 of 90,316,800.
All 72 full-size gradient measures improved across six brightness
bands. Reversals fell from 5,891,956 to 5,098,206 on 170,560,191
strong pairs. On each frame, misses, reversals, false changes and
mean absolute gradient error also fell after averaging linear Y in
2 × 2 and 4 × 4 blocks. Absolute mean bias, MAE, RMSE and Y SSIM
improved at full size and with block sizes 2, 4, 8, 16 and 32.

Some bands had more misses after downsampling. On 97 at 2 × 2,
the brightest band (linear Y ≥ 1/8) gained 469 misses on 10,319,050
strong pairs. At 4 × 4 the band from 1/64 to 1/32 gained 126 misses
on 204,338 strong pairs. On 28 the band from 1/16 to 1/8 gained
nine misses on 302,676 strong pairs at 4 × 4. On 06 the darkest
band gained two reversals on 260,647 strong pairs at 4 × 4.

The +1 EV probe still omits +8 Clarity. The zero-exposure path,
untouched import, Adobe Color and desktop rendering are unchanged.

#### Check chroma-dependent 5D Mark IV detail at +1 EV

With the second sensor estimate below, the offline `--5d4-sdr` Adobe
Monochrome comparison with `--perturbed` passes **nine of nine** stable,
aligned frames. Mean ΔE00 across the nine fell from 0.73790 to 0.72974.
Photography Blog 28 clears the 0.99 Y SSIM threshold by only 0.000075.
The table covers the three changed frames. The other six stayed
pixel-identical. The same registration and repeatability exclusions
apply to 03, 54, 96 and 99. We fitted on 06 and 28 and used all three
for model selection. No independent high-ISO scene has been tested.

| Frame | ISO | Mean ΔE00 before | Mean ΔE00 after | p95 ΔE00 before | p95 ΔE00 after | Y SSIM before | Y SSIM after |
|---|---:|---:|---:|---:|---:|---:|---:|
| dkamera 06 | 6400 | 0.64328 | 0.62839 | 1.70158 | 1.62807 | 0.991686 | 0.992472 |
| Photography Blog 28 | 6400 | 0.68482 | 0.64774 | 1.89413 | 1.79667 | 0.986878 | 0.990075 |
| Photography Blog 97 | 8000 | 0.63815 | 0.61666 | 1.83579 | 1.74962 | 0.990015 | 0.991289 |

For the same ISO 6400 through 8000 high-pedestal inputs, retain the
first reconstruction above as the base. Compute a second estimate
from the same grey and mosaic differences. To measure local colour
in the 9 × 9 window, average each Bayer plane separately with a
Gaussian of σ 1.5 pixels. Subtract the four optical black levels,
divide by the As Shot neutral and average the two greens. Interpolate
by `(R - B) / max(64, R + G + B)` at five knots from −0.2 through
0.2, and by mean grey at the original four knots. Clamp both axes.

Use the same training grid and residual target as above. Keep mean
grey strictly between 1024 and 64000 with standard deviation below
3500. Fit all 20 knot responses jointly, scaling inputs and targets
by 1/1024 and weighting squared errors by `1 / (1 + (std / 1300)²)`
with ridge penalty 0.2. Round to five decimal places. Approximate
the resulting corrections on the same grid with six red, seven
green and six blue basis rows. Minimize squared error on the original
features. Weight by the squared 9 × 9 mean ramps (16384 to 20480
and the last 3072 codes) and divide by `1 + (std / 2000)²`. Use ten alternating least-squares
steps with penalty 0.02 on squared coefficient differences.
`Zig/canon_mono_weights.zig` expands 886 fixed-point values and three
row masks to 1,940 coefficients at compile time.

Limit the new correction `d` to `d / (1 + (d / 8192)²)` with the same
3072-code highlight fade. Add 5/32 of the average difference from the
four immediate neighbours, limiting each difference `x` to
`x / (1 + (x / 256)²)`. Blend from the base as the original window
mean rises from 16384 to 20480. Round both stages to even.

An earlier uncompressed trial with 1/8 sharpening passed on all nine
frames but missed 1,011 more strong changes on 28 at 2 × 2.
To retain local brightness, exchange
detail in linear ProPhoto Y. For each pixel use the difference between
the two estimates less the difference at each neighbour in a 25 × 25
window. Multiply each pair by both base weights and average over 625
sites. The weight rises from zero to one over base codes 16384 to
20480 and falls back to zero over the last 2048 codes. Repeat the
outermost sample when reflecting this window.

On that result, compare each overlapping 2 × 2 mean to four adjacent
means two pixels away. Limit each Y difference `x` to
`x / (1 + (x / 0.002)²)` and multiply by the minimum weight in each
of the two cells. Average over directions and over the four cells
containing a pixel. Add one quarter of the result before encoding.
Preserve black and white masks throughout.

Across the three frames, 27/27 required tiles and 229/231 dense tiles
still aligned at zero. Pixels at ΔE00 ≥ 3 fell from 745,266 to 583,649
of 90,316,800. Of 72 full-resolution gradient measures, 29 improved
and 43 tied. Reversals fell from 5,098,206 to 4,610,108 on 170,560,191
strong pairs. Linear Y MAE, RMSE and SSIM improved at full size and
after averaging blocks of 2, 4, 8, 16 and 32 pixels per side.

Each frame had fewer misses, reversals and false changes overall
at 2 × 2 and 4 × 4. On 28, misses fell by 156 at 2 × 2, although
the band from 1/16 to 1/8 gained 55 misses on 1,233,368 strong
pairs. At 16 × 16 that frame gained 36 misses overall. At 32 × 32,
97 gained three false changes.

We also divided each frame into 64 equal regions of 840 × 560 pixels.
Y MAE, RMSE and SSIM improved in all 128 regions on 28 and 97.
On 06, SSIM improved in 56, tied in six and fell less than 0.000001
in two. Four regions on 06 had higher RMSE, at most 0.000214 higher.
The probe still omits +8 Clarity. Zero exposure, untouched import,
Adobe Color and desktop rendering are unchanged.

#### Protect 5D Mark IV Monochrome highlights at ISO 100

The native `--5d4-sdr` Adobe Monochrome comparison checks for broad
highlight clipping on upright ISO 100 captures. Sample the directional
crop at `[8::17, 8::17]`. Count a site once if any channel exceeds
its white level after As Shot balance. [Skip fully clipped sites](#check-seven-more-5d-mark-iv-files-at-iso-100)
where all three camera codes reach 65,530. This is sensor white after
scaling a plane whose black level is one code above the minimum.
At least 1,043 of 104,280 sites (1%) must qualify. The four qualifying
frames had 1,552 to 8,109 such sites. The other three had one to three.

For qualifying frames, recover green and apply the existing
gain-dependent highlight curve before both DCP tables. Use the original
directional path if the gain lies outside the curve's measured range.
Keep the +0.35 EV baseline and the measured optical black levels.
The comparison still omits the profile's +8 Clarity.

On the resulting grey codes, subtract the centre from each of the
3 × 3 and 5 × 5 means. Add a quarter of the first difference and
subtract three sixteenths of the second. Fade the correction in as
the darkest code among the centre and four axial neighbours rises
from 18,432 to 22,528. Fade it out as the full window span rises from
24,576 to 32,768 or the proposed displacement rises from 256 to
1,024 codes. Keep channel endpoints fixed and reject new ones.

| Controlled Adobe Monochrome, seven ISO 100 frames | Directional | With highlight and detail correction |
| --- | ---: | ---: |
| Frames passing | 6/7 | 7/7 |
| Mean of frame means, ΔE00 | 0.76815 | 0.66807 |
| Mean of frame p95 values, ΔE00 | 1.71204 | 1.68963 |
| Mean Y SSIM | 0.993966 | 0.994764 |
| Mean linear Y RMSE | 0.016478 | 0.010044 |
| Pixels at ΔE00 ≥ 3 of 210,739,200 | 1,086,217 | 966,001 |
| White endpoint disagreements of 210,739,200 | 5,800,627 | 64,670 |
| Missed Y changes of 292,806,868 strong pairs | 6,431,201 | 3,897,935 |
| Reversed Y changes of 292,806,868 strong pairs | 4,780,242 | 4,471,698 |
| False Y changes of 47,040,198 flat pairs | 4,618,372 | 4,229,421 |
| Dense tiles aligned at zero | 524/539 | 539/539 |

On dkamera 02, the previous miss, mean ΔE00 fell from 1.05780 to
0.82821. All four changed frames improved on each full-frame metric.
All 63 required tiles aligned at zero. No frame worsened in any of
the six brightness bands on missed, reversed or false Y changes or
mean absolute Y gradient error. White clipping remains imperfect.
Extra white pixels fell from 5,800,608 to 2,985 while missed white
pixels rose from 19 to 61,685. Black endpoint counts stayed fixed.

All seven controls came from two known shoots. We used them to select
the treatment and check its limits. At this checkpoint the other six files
retained their previous Monochrome output, including the excluded
rotated frame. Neutral, Adobe Color and untouched import retained
their original pixels across all 13 files. Desktop rendering is unchanged.

#### Preserve 5D Mark IV Monochrome endpoints at high ISO

For Adobe Monochrome at ISO 2500 through 8000, the native 5D Mark IV
comparison keeps the directional render and checks the four optical
black levels. If each is at least 2047, render a second time using the
[signed reconstruction](#recover-high-iso-5d-mark-iv-monochrome-detail)
and [Bayer correction](#correct-the-remaining-bayer-pattern-in-monochrome).
This adds a second CR2 decode, profile pass and full-frame filtering
to the offline comparison.

The second render alone lost one dense alignment tile on sample 99
and added false blacks. Instead, blend the two encoded grey values.
Increase the second render's weight linearly from zero to one as
the lower code rises from 1024 to 2048. Multiply by a second ramp
that falls from one to zero as the higher code rises from 61440 to
63488. Clamp each ramp to the unit interval and round once to the
nearest even code on ties. This preserves the original endpoint mask.

| Controlled Adobe Monochrome, five high-ISO frames | Directional | With endpoint protection and detail |
| --- | ---: | ---: |
| Frames passing | 0/5 | 5/5 |
| Mean of frame means, ΔE00 | 1.02265 | 0.63753 |
| Mean of frame p95 values, ΔE00 | 2.57761 | 1.51429 |
| Mean Y SSIM | 0.967846 | 0.992496 |
| Mean linear Y RMSE | 0.013119 | 0.010570 |
| Pixels at ΔE00 ≥ 3 of 150,528,000 | 4,499,852 | 342,387 |
| Missed Y changes of 271,705,979 strong pairs | 4,045,776 | 2,260,259 |
| Reversed Y changes of 271,705,979 strong pairs | 25,646,928 | 5,602,382 |
| False Y changes of 9,430,618 flat pairs | 3,638,376 | 2,374,030 |
| Dense tiles aligned at zero | 382/385 | 382/385 |

All 45 required tiles aligned. No frame lost ground on any of the 24
Y gradient measures or on black or white endpoint disagreements.
Sample 28 came closest to the 0.99 Y SSIM threshold at 0.990106.
The rotated sample 54 remained excluded because its required tile
at (672, 3360) was ambiguous. Both versions aligned 75/77 dense tiles
on that frame.

Together with the ISO 100 correction, 12/12 eligible public frames
passed, up from 6/12. These are known scenes used during development.
Neutral, Adobe Color and untouched import retained the original RGB16
pixels on all 13 files. Desktop rendering is unchanged.

#### Check seven more 5D Mark IV files at ISO 100

Lightroom Classic 16.1, process 15.4, exported 63 TIFFs from seven
more [public originals](https://www.photographyblog.com/reviews/canon_eos_5d_mark_iv_review/sample_images).
We used samples 01, 09, 20, 33 and 70 to check the clipping rule and
reserved 42 and 91 for a second batch. Samples 20 and 91 needed the
[510 and 511 black levels](#decode-a-5d-mark-iv-cr2-in-zig).
Every controlled pair repeated exactly. Both native comparisons
passed on all seven frames, with 63/63 required tiles aligned per
profile. Sample 09 had one ambiguous dense tile per profile.

| Controlled SDR, seven frames | Adobe Color | Adobe Monochrome |
| --- | ---: | ---: |
| Mean of frame means, ΔE00 | 0.510526 | 0.477730 |
| Mean of frame p95 values, ΔE00 | 1.338520 | 1.550650 |
| Mean Y SSIM | 0.998699 | 0.996358 |
| Dense tiles aligned at zero | 538/539 | 538/539 |

Samples 01, 09 and 42 crossed the 1% threshold only when fully
clipped sites counted. Excluding those sites left 721, 626 and 926
respectively. None of the seven triggered the revised correction.
The first seven ISO 100 comparisons retained their previous pixels.

Counting fully clipped sites gave slightly better average ΔE00 on
the additional frames, but sample 01 gained 6,773 pixels at ΔE00 ≥ 3.
On sample 42 the brightest band gained 29,292 reversed and 84,171 false
Y changes. Applying the correction only in the top sixteenth of the
grey range still added 80,220 false changes in that band. We retained
the directional output for these scenes. This also gives up an
improvement on 09, where full correction lowered mean ΔE00 from
0.46001 to 0.41675 and aligned one more dense tile.

Across all 20 public originals the native controlled comparisons
passed 19/19 eligible frames for Adobe Monochrome and [12/19 for
Adobe Color](#recover-5d-mark-iv-adobe-color-highlights-at-iso-100). Sample 54 remains excluded. These results cover the
offline comparison with +8 Clarity omitted from Monochrome.

#### Recover 5D Mark IV Adobe Color highlights at ISO 100

The native `--5d4-sdr` Adobe Color comparison uses the same
[ISO 100 highlight check](#protect-5d-mark-iv-monochrome-highlights-at-iso-100)
as Adobe Monochrome. Four of 14 ISO 100 frames qualified, dkamera 02
through 05. On those frames, render directional ProPhoto RGB16 first.
Only bright pixels with sensor headroom need the second profile lookup
with green recovery and the early highlight curve.

Use half the product of two linear ramps as the blend weight.
The first rises from zero to one as the lowest directional output
channel rises from 49152 to 65536. The second falls from one to zero
as the lowest camera channel rises from 28672 to 45056. Clamp each
ramp to the unit interval. The second ramp keeps true sensor clipping
white. The first leaves shadows and saturated colours alone.

Compute the recovered minus directional change in encoded RGB16.
Share a quarter of the red change plus three quarters of the green
change across all channels. Add back half of each channel’s deviation
from this shared value. Fade that half to zero as the recovered
maximum minus minimum rises from 2048 to 4096. Multiply the result
by the blend weight, add it to the original code and clamp to RGB16.
Round ties to even.

| Four changed frames, controlled Adobe Color | Directional | Highlight blend |
| --- | ---: | ---: |
| Frames passing | 2/4 | 3/4 |
| Mean of frame means, ΔE00 | 1.02631 | 0.95222 |
| Mean of frame p95 values, ΔE00 | 2.40754 | 2.40438 |
| Mean Y SSIM | 0.996666 | 0.997031 |
| Mean linear Y RMSE | 0.014393 | 0.007948 |
| Pixels at ΔE00 ≥ 3 of 120,422,400 | 3,537,842 | 3,527,955 |
| Extra white pixels | 5,803,954 | 555,515 |
| Missed white pixels | 0 | 0 |
| Dense tiles aligned at zero | 294/308 | 307/308 |

Lightroom Classic 16.1, process 15.4. All 36 required tiles aligned.
The four frames informed the blend. On dkamera 05 mean ΔE00 fell
from 1.05122 to 0.99688, just inside the target. Dkamera 02 still
missed at 1.22419. Mean and p95 ΔE00, the count at ΔE00 ≥ 3, Y SSIM
and Y RMSE improved on each frame. Black clipping was unchanged.
All 61,278 reference white clips retained their original codes.
No new channel clipped. Some pixels went from several clipped channels
to just one, increasing the count with exactly one clipped channel on
dkamera 03 and 05.

All 32 gradient checks in the brightest band improved. The other
160 tied. On dkamera 05 the false colour count fell by just one.
The 4×4 block comparison improved seven event counts and tied five.
Colour edge gain moved slightly further from unity at pixel scale,
by at most 0.00043. Mean absolute edge error fell at both scales.
The other 16 Color renders retained their RGB16 values, including
excluded sample 54. This comparison leaves Adobe Monochrome,
neutral, untouched import and desktop rendering unchanged.

#### Compare ISO 100 shadow and highlight handling

Use public 983, 980 and the [five ISO 100 dkamera files](#compare-the-5d-mark-iv-recipes-on-six-new-files).
These cover two shoots with different bodies and lenses. All seven
informed the experiments. They provide no independent holdout.

For the first trial, add the existing automatic black estimate and
gain-dependent shoulder to the directional probe. Recover green before
the shoulder and apply the shoulder before both DCP tables. Keep the
estimated +0.35 EV baseline. With `canon_sdr` and the files defined
[above](#decode-a-5d-mark-iv-cr2-in-zig), run each treatment separately.

```sh
canon_range() {
  canon_sdr "$@" --auto-black --patch-shoulder --early-shoulder --recover-green
}
canon_range .build/5d-range-neutral.tif --prophoto-reference "$neutral"
canon_range .build/5d-range-color.tif --prophoto-reference "$controlled" --enhanced-profile "$color_xmp"
canon_range .build/5d-range-mono.tif --prophoto-reference "$monochrome" --monochrome-profile "$mono_xmp"
```

| Controlled treatment | Original passes | Trial passes | Original mean ΔE00 | Trial mean ΔE00 | Original p95 ΔE00 | Trial p95 ΔE00 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Neutral | 4/7 | 7/7 | 0.87962 | 0.69555 | 1.95759 | 1.86996 |
| Adobe Color | 4/7 | 6/7 | 0.90373 | 0.77059 | 2.23660 | 2.22888 |
| Adobe Monochrome | 6/7 | 7/7 | 0.76815 | 0.57056 | 1.71204 | 1.72375 |

Means and percentiles here average the seven full-frame values.
Monochrome still omits +8 Clarity. Its average p95 rose. Sample 983
also lost accuracy in neutral and Color. Keep this trial separate from
the native path and untouched import.

#### Test ISO 100 Adobe Color at fine transitions

This second offline experiment takes the same upright **directional**
probe directory, local Adobe Standard DCP, Adobe Color Look, controlled
ProPhoto reference and a new TIFF path. The reference supplies only
output geometry validation and the ICC profile.

```sh
"$py" Scripts/canon_color.py "$frame" "$dcp" "$color_xmp" "$controlled" .build/5d-iso100.tif
"$py" Scripts/reference_score.py .build/5d-iso100.tif "$controlled" "$controlled_repeat" --gradients
```

The matched DNG for 983 has +0.13 EV, white 14008 and black 512.
Translating just that span to the native scale gives
`0.13 + log2((16383 - 511) / (14008 - 512))`, about +0.364 EV.
Keep the measured plane blacks, As Shot balance and the first trial’s
shadow and highlight settings. This approximates exposure only. It
does not apply the DNG camera calibration.

The original correction compared L* with its four nearest neighbours. As the
absolute difference from their mean rises from 0.5 to 2 L*, move a*
and b* towards their respective means by up to 1/8 and 3/8. Taper
proposed chroma changes from two to four Lab units, leaving larger
steps alone. Preserve pixels with channel endpoints and reject any
change that would create an endpoint.

| ISO 100 Adobe Color | Directional | Adjusted exposure and range | With colour correction |
| --- | ---: | ---: | ---: |
| Frames passing | 4/7 | 6/7 | 7/7 |
| Mean of frame means, ΔE00 | 0.90373 | 0.73257 | 0.72725 |
| Mean of frame p95 values, ΔE00 | 2.23660 | 2.22439 | 2.19187 |
| Pixels at ΔE00 ≥ 3 of 210,739,200 | 5,470,881 | 5,370,199 | 5,049,768 |
| Reversed colour changes of 209,919,510 | 1,916,987 | 1,940,030 | 1,599,607 |
| Missed colour changes of 209,919,510 | 421,361 | 405,491 | 426,495 |

All 63 required and 539 dense tiles aligned at zero on the corrected
outputs. The closest pass was dkamera 01 at mean 0.97140, p95 2.99770
and Y SSIM 0.99851. The original p95 on that frame was 3.09192.
The correction held every endpoint in the adjusted renders. Those
renders missed all 62,146 pixels where Lightroom reached the high
endpoint. Against the directional control, p95 and the count at
ΔE00 ≥ 3 rose on both 983 and 980. On 983 mean error also rose from
0.54109 to 0.55928. Keep this a manual comparison. Desktop rendering,
native defaults and the high-ISO detail experiments are unchanged.

#### Check the ISO 100 Bayer phase correction

The command above now applies a correction for the position of each
pixel in the RGGB pattern. Use revision `409a450` for the original
four-neighbour comparison. Both runs use the same exposure, shadow
subtraction and highlight handling.

For each pixel, subtract its D50 Lab value from three means of four
neighbours each. Use the nearest horizontal and vertical sites, the
diagonals, then the horizontal and vertical sites two pixels away.
Fit these nine differences to the Lightroom minus rendered Lab residual
separately at red, green and blue sites, pooling both greens.

The fit used 983 and dkamera 01, 02 and 05. Sample every thirteenth
row and column after excluding eight pixels on each side. Use the
directional render for 983 and the adjusted exposure and range for
the three dkamera frames. For each frame and site colour, run three
weighted least squares solves with a diagonal penalty of 0.001 per
sample. Start with weights of `1 / sqrt(mean(input²) + 4)` and update
with `1 / sqrt(mean(residual²) + 0.5)` per sample. Take the median of
each coefficient across frames and round to three decimals. The
render uses fixed coefficients and reads no reference pixels.

Blend the predicted chroma with the four-neighbour correction. Average
a small part of the prediction across adjacent sites to limit false
colour. The original correction takes over where the darkest of the
centre and its four neighbours falls from 24 to 16 L*, or where the
centre rises from 90 to 95 L*. Limit the combined change to two Lab
units before RGB16 encoding. Retain the same endpoint checks.

| Controlled Adobe Color, seven ISO 100 frames | Four neighbours | Bayer phase |
| --- | ---: | ---: |
| Frames passing | 7/7 | 7/7 |
| Mean of frame means, ΔE00 | 0.72725 | 0.70137 |
| Mean of frame p95 values, ΔE00 | 2.19187 | 2.09213 |
| Highest frame p95, ΔE00 | 2.99770 | 2.86149 |
| Mean Y SSIM | 0.998773 | 0.999053 |
| Pixels at ΔE00 ≥ 3 of 210,739,200 | 5,049,768 | 4,377,316 |
| Missed colour changes of 209,919,510 | 426,495 | 383,895 |
| Reversed colour changes of 209,919,510 | 1,599,607 | 1,327,732 |
| False colour changes of 71,403,022 flat pairs | 436,465 | 388,079 |

Mean and p95 ΔE00, Y SSIM and Y RMSE improved on every frame.
All 63 required and 539 dense tiles aligned at zero. No frame lost
ground in any of the six brightness bands on Y or colour gradient
error, missed changes, reversals or false transitions. Endpoint counts
were unchanged, including the 62,146 missed highlight pixels.

This remains a manual comparison. The seven controls come from two
shoots and were all used to evaluate the guards. Against the original
directional render, p95 and Y RMSE remain higher on 983 and 980.
Mean ΔE00 and false colour transitions also remain higher on 983.
Desktop rendering, the native comparison and untouched import are unchanged.

#### Compare ISO 100 5D Mark IV Color and neutral at +1 EV

Use the same upright full-size directional probe and Adobe Standard DCP
as the [0 EV experiment](#test-iso-100-adobe-color-at-fine-transitions).
The reference supplies only the dimensions and ProPhoto ICC profile.
Omit the XMP and request neutral explicitly for the paired control.

```sh
"$py" Scripts/canon_color.py "$frame" "$dcp" "$color_xmp" "$controlled" .build/5d-color-plus.tif --perturbed
"$py" Scripts/canon_color.py "$frame" "$dcp" "$controlled" .build/5d-neutral-plus.tif --perturbed --neutral
"$py" Scripts/reference_score.py .build/5d-color-plus.tif "$look_plus" "$look_repeat_plus" --gradients
"$py" Scripts/reference_score.py .build/5d-neutral-plus.tif "$neutral_plus" "$neutral_repeat_plus" --gradients
"$py" Scripts/look_effect.py --neutral .build/5d-neutral-plus.tif "$neutral_plus" "$neutral_repeat_plus" \
    --look .build/5d-color-plus.tif "$look_plus" "$look_repeat_plus"
```

Both treatments double the scene gain and black adjustment before tone
mapping. The highlight curve still uses the baseline sensor gain. In the
last 1,024 output codes, isolated bright points get more lift when the
other camera channels support them. Broad highlights retain headroom
where green saturates or the output channels diverge. The two treatments
blend as the share of recoverable samples rises from 0.75% to 1.25%.
The Bayer correction gives the fitted chroma term more weight at edges
and keeps the two-unit Lab cap.

Use the [paired +1 EV exports](#compare-5d-mark-iv-profiles-at-1-ev)
from Lightroom Classic 16.1, process 15.4. Standard 983, Dual Pixel
primary 980 and dkamera 01, 02, 04 and 05 repeated across both capture
orders. Exclude dkamera 03 because Adobe Color changed. All six photos
informed this experiment. The native comparison uses `--5d4-sdr` with
`--perturbed`. Only three native neutrals aligned at all nine required
tiles, so the neutral rows below compare those same three files.

| Measure at +1 EV | Native | Offline replay |
| --- | ---: | ---: |
| Adobe Color passes | 4/6 | 6/6 |
| Mean frame ΔE00 | 1.01088 | 0.66644 |
| Mean frame p95 ΔE00 | 2.41124 | 1.97442 |
| Mean frame Y SSIM | 0.995686 | 0.998651 |
| Pixels at ΔE00 ≥ 3 of 180,633,600 | 5,257,864 | 3,475,129 |
| Extra high pixels of 180,633,600 | 2,079,988 | 192,918 |
| Registered neutral passes | 2/3 | 3/3 |
| Neutral mean frame ΔE00 | 1.04962 | 0.57454 |
| Neutral mean frame p95 ΔE00 | 2.16531 | 1.51705 |
| Mean neutral to Color residual RMS in Lab, three pairs | 0.69785 | 0.42078 |
| Reversed profile changes of 70,228,768 strong changes | 12,536 | 2,481 |
| Suppressed profile changes of 70,228,768 strong changes | 473,977 | 208 |

All six offline neutrals passed, with mean ΔE00 of 0.61118. All 108
required tiles aligned. One of 924 additional tiles was ambiguous on
dkamera 05 neutral. All other tiles aligned at zero displacement.

Count an extra high pixel when at least one output channel reaches
65535 and no reference channel does. The replay kept every clipped
reference channel in both treatments. In Adobe Color it introduced no
new false high channels relative to native. Dkamera 05 still accounts
for 188,358 extra high pixels in Color.

Each registered comparison improved all eight whole-frame Y and colour
gradient measures. Shadows remain a limitation. Below linear Y of 1/32,
missed brightness changes in Color rose from 158,058 to 166,150 of
16,483,808 strong pairs. In the three comparable neutrals, misses rose
from 51,763 to 53,758 of 8,137,707. This is an optional offline test.
Desktop rendering, native comparisons and untouched import are unchanged.

#### Compare ISO 100 import sharpening

The DNG converted from public 983 reports BaselineSharpness 1.20.
Test that value separately on the same seven ISO 100 originals using
their untouched Adobe Color pairs. With `canon_range` defined above,
keep both camera filters for this trial. Only import uses the ISO-based
scene colour filter. Values above 1 in the sharpening stage use a
wider kernel and restore the original D50 chroma after sharpening.

```sh
canon_range .build/5d-range-pre.tif --enhanced-profile "$color_xmp" \
  --prophoto-reference "$imported" --cross-chroma --green-detail --import-iso 100
"$py" Scripts/import_detail.py .build/5d-range-pre.tif .build/5d-range-import.tif \
  --stage sharpen --baseline-sharpness 1.20
"$py" Scripts/reference_score.py .build/5d-range-import.tif "$imported" "$imported_repeat" --gradients
```

| ISO 100 untouched import | Directional | Adjusted range at 1.00 | Adjusted range at 1.20 |
| --- | ---: | ---: | ---: |
| Frames passing | 3/7 | 4/7 | 6/7 |
| Mean of frame means, ΔE00 | 0.97780 | 0.84830 | 0.82099 |
| Mean of frame p95 values, ΔE00 | 2.26589 | 2.25580 | 2.19606 |
| Mean Y SSIM | 0.99193 | 0.99301 | 0.99453 |
| Pixels at ΔE00 ≥ 3 of 210,739,200 | 5,198,668 | 5,077,114 | 4,749,818 |

With the adjusted range, raising BaselineSharpness improved mean
ΔE00 and Y SSIM on all seven frames. It moved dkamera 02 and 05
over the pass thresholds. On 03 the p95 increased from 2.60932 to
2.62050. Among 99,406,861 strong reference colour changes, reversals rose from 646,808
to 844,630. Frame 01 still missed at mean 1.06380 and p95 3.00990.
Keep the default at 1.00.

As a separate check, use the +0.36395 EV span estimate from the
controlled Color experiment and remove both camera filters. Keep the
ISO-based scene filter and 1.20 sharpening. Omit the controlled Color
correction. Adding it to the filtered 1.20 trial at this exposure
raised dkamera 01 p95 from 3.00964 to 3.03750.

```sh
"$py" Scripts/profile_render.py "$frame" "$dcp" .build/5d-span-pre.tif \
  --baseline 0.36395205209930953 --fitted-tone --enhanced-profile "$color_xmp" \
  --prophoto-reference "$imported" --import-iso 100 --auto-black \
  --patch-shoulder --early-shoulder --recover-green
"$py" Scripts/import_detail.py .build/5d-span-pre.tif .build/5d-span-import.tif \
  --stage sharpen --baseline-sharpness 1.20
"$py" Scripts/reference_score.py .build/5d-span-import.tif "$imported" "$imported_repeat" --gradients
```

All seven frames passed. The closest mean was 0.99808 on dkamera 01,
with p95 2.83246 and Y SSIM 0.99372. Across seven frames the average
mean ΔE00 fell from 0.82099 to 0.78674 relative to the filtered 1.20
trial. Spurious colour changes rose from 431,030 to 754,097 out of
230,538,469 flat reference pairs. Both trials missed all 139,689
Lightroom high clips. Reject a default change despite the extra pass.

The scores use nine required registration tiles per frame. The separate
`Scripts.warp_probe.dense_report(candidate, reference)` check found
zero displacement on 539/539 additional tiles for this import trial and
539/539 for the corrected controlled Color trial.

### Check the higher 5D Mark IV black level

We repeated the sensor comparison on six [dkamera CR2s](https://www.dkamera.de/testbericht/canon-eos-5d-mark-iv/beispielaufnahmen.html)
in download order. The first five have the same black levels as the
original controls. The sixth, at ISO 6400, measured 2047, 2047, 2048
and 2047. The original probe rejected it. Use the lowest masked average
as the common pedestal for both interpolation and the scale of
65535 / (16383 − pedestal). Preserve the blue plane’s extra code when
restoring clipped measurements. ISO alone does not select the pedestal.

All 187,576,320 sensor values matched LibRaw. All 182,168,928 active
measurements matched the independent plane subtraction and scaling
check. The earlier seven ISO 100 decodes, including Dual Pixel,
retained identical camera RGB and metadata.

### Verify rotated and high-ISO Dual Pixel files

Five more [Photography Blog samples](https://www.photographyblog.com/reviews/canon_eos_5d_mark_iv_review/sample_images)
exercise the primary image in Dual Pixel CR2s. The previous decoder
accepted 28 and 99. It rejected 54 for orientation and 96 and 97 for
black level.

| Sample | ISO | EXIF orientation | Black levels in RGBG order |
|---|---:|---:|---|
| 28 | 6400 | 1 | 2047, 2048, 2048, 2048 |
| 54 | 2500 | 8 | 2048, 2048, 2047, 2047 |
| 96 | 4000 | 1 | 2048, 2048, 2048, 2048 |
| 97 | 8000 | 1 | 2048, 2048, 2048, 2048 |
| 99 | 2500 | 1 | 2048, 2048, 2048, 2047 |

Keep the full sensor, masked margins, Bayer pattern and crop in sensor
coordinates. On 54, the profile renderer turns the cropped image
counterclockwise once to produce 4480 × 6720 pixels. On 96 and 97,
subtract 2048 and use 14335 as the available range. The upper bound
remains 2048 on every plane.

All 156,313,600 sensor samples matched the independent LibRaw unpack.
Both directional and relative interpolation preserved all 151,807,440
scaled measured sites per method. The Monochrome experiment changes
measured sites by design. All three methods matched the independent
crop and orientation check. The previous eight CR2s retained identical
directional and relative camera RGB and metadata. The earlier ISO 6400
Monochrome reconstruction also repeated exactly.

### Compare the 5D Mark IV recipes on six new files

We kept the six files separate from the earlier comparisons.
Frame 06 informed the decoder’s additional black level. The first five
use ISO 100 and the sixth ISO 6400. They all use the EF 24–105 mm
f/4L IS USM. We reused the dedicated catalogue with Lightroom Classic
16.1, build 202612111216, process 15.4. The six As Shot white balances
ranged from 3250 K to 5650 K. Lightroom exported each treatment twice.
Each +1 EV neutral control also brightened.

The comparison covers two complete recipes. DHT/DCB enables cross
chroma and green detail throughout. The native path uses those filters
only for untouched import. Both use the fixed +0.35 EV estimate,
fitted tone response and the recorded ISO for import noise reduction.

The following table averages the six frame metrics for each treatment.
The p95 columns average the six percentiles. Each frame has 30,105,600
pixels. Pass counts are out of six for DHT/DCB (before) and the native
probe (after).

| Treatment | Passes before | Passes after | Mean ΔE00 before | Mean ΔE00 after | p95 ΔE00 before | p95 ΔE00 after | Y SSIM before | Y SSIM after |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| Adobe Color | 0 | 2 | 1.81777 | 1.33852 | 4.54525 | 3.21183 | 0.993300 | 0.994961 |
| Adobe Monochrome | 3 | 4 | 0.88409 | 0.85019 | 2.04020 | 1.93754 | 0.988332 | 0.990263 |
| Neutral | 0 | 2 | 1.82129 | 1.34876 | 4.27623 | 3.07321 | 0.992794 | 0.994490 |
| Untouched import | 1 | 1 | 1.99901 | 1.80559 | 4.81312 | 4.26283 | 0.983444 | 0.985387 |

The native probe gained five passes and lost none. All 24 pairs were
eligible. All nine required tiles aligned on each comparison. Of 1,848
dense tiles per method, 62 were ambiguous before and 59 after. All
other tiles aligned. The native renders repeated exactly.

Across 722,534,400 pixel comparisons, the count at ΔE00 ≥ 3 fell from
86,100,315 to 58,432,106. Frame 06 accounted for 43,144,661 of the
remaining large errors. The native probe improved p95 on all 24 pairs
and mean on 23. Frame 04 Monochrome mean rose from 0.90948 to 0.90980.
Linear Y RMSE rose on five pairs. Import Y SSIM fell on 01 and 02,
dropping below 0.99 on 01. High endpoint disagreements rose from
32,310,109 to 32,317,931. Of 864 gradient event counts, 107 got worse
across six brightness ranges for missed, reversed and spurious
changes in luminance and colour.
These failures rule out a default change.

The controlled Adobe Color and neutral passes were frames 03 and 04.
Monochrome passed on 01, 03, 04 and 05. Only 04 passed untouched import.
On frame 06, Adobe Color mean ΔE00 fell from 3.90989 to 2.77921.
Monochrome mean ΔE00 fell from 0.96189 to 0.82692 but Y SSIM only
reached 0.976739. Untouched import remained the worst miss at mean
ΔE00 5.24178 and Y SSIM 0.956530.

We isolated the two camera filters by repeating native Adobe Color with
`--cross-chroma --green-detail`. On frame 06, mean ΔE00 improved to
2.17425 at the cost of 77,039 more missed colour changes. Mean error
increased on all five ISO 100 frames. Only 04 passed. On frame 01,
mean ΔE00 rose from 1.14669 to 1.29708.
Frame 03 lost its pass as mean ΔE00 rose from 0.90590 to 1.04280.

Removing the filters from untouched import raised mean ΔE00 from
5.24178 to 5.64281 on 06 and from 1.11768 to 1.11879 on 05.
Spurious colour changes increased by 1,182,057 and 121,144 respectively.
Both still failed. Keep the tested settings separate for each treatment
and leave the desktop unchanged.

### Check high-ISO 5D Mark IV Monochrome

This optional offline reconstruction targets the higher black level
measured on frame 06 above. Reuse the [5D Mark IV setup](#decode-a-5d-mark-iv-cr2-in-zig)
with a new frame directory and the controlled Adobe Monochrome pair.

```sh
.build/toolchain/bin/python-zig run Zig/cr2_render.zig -OReleaseSafe -- "$raw" "$frame" --mono-noise
canon_sdr .build/5d-noise.tif --prophoto-reference "$monochrome" --monochrome-profile "$mono_xmp"
"$py" Scripts/reference_score.py .build/5d-noise.tif "$monochrome" "$monochrome_repeat" --gradients
```

The decoder requires all four plane black levels to be 2047 or 2048
for this option. It records `5d4-mono-noise` in `meta.json`. The profile renderer
requires the Monochrome Look for this reconstruction. The normal
directional and `--relative` paths keep their measured samples.

Frame 06 had 2,036,960 sub-black samples in the 30,105,600-pixel crop.
Subtract each plane's black level in signed arithmetic and apply As Shot
balance before Malvar, He and Cutler interpolation. Use a brightness
guide with camera RGB weights 0.2126, 0.7152 and 0.0722. Fit each
channel to brightness over 3×3 windows, regularising the slope towards
the local colour ratio. Average predictions from the windows covering
each pixel. At green sites, also estimate green from the other phase
with the diagonal kernel. Add half the difference from measured green
times the green weight to all three predictions. Restore the camera
balance and only then clamp to RGB16. This changes measured sites.

The following results use the full controlled Monochrome frame at
ISO 6400. All nine required tiles registered at zero. One of 77 dense
tiles was ambiguous on each render. The other 76 aligned.

| Reconstruction | Mean ΔE00 | p95 ΔE00 | Y SSIM | Pixels at ΔE00 ≥ 3 |
|---|---:|---:|---:|---:|
| Directional | 0.82692 | 2.51806 | 0.976739 | 827,746 |
| Signed fit alone | 0.72368 | 2.06836 | 0.987353 | 351,546 |
| Signed fit plus green correction | 0.61928 | 1.82217 | 0.991269 | 240,187 |

Only the last row passed. It repeated pixel for pixel. All 18 luminance
gradient error counts fell against directional across six brightness
bands. Low endpoint disagreements fell from 1,068,755 to 377,912 pixels,
but the two directions moved differently. Where Lightroom reached
black, misses fell from 1,053,306 to 150,257. Where Lightroom retained
a nonzero value, false blacks rose from 15,449 to 227,655. Mixing back
up to 1/16 of the directional signal near black reduced false blacks
to 11,645 but raised total low disagreements to 972,895. Four gradient
counts also got worse against the signed fit with green correction.

High endpoint disagreements fell from 145,602 to 144,562. Both renders
matched all 85,744 Lightroom whites. Adding `--patch-shoulder`,
`--early-shoulder` and `--recover-green` improved mean ΔE00 to 0.60842
but missed every white. Adding `--neutralize-white` as well restored
51,859 whites and reduced high disagreements to 35,677. Spurious
luminance changes in the brightest band rose from 45,309 to 68,351.
Leave both shadow and highlight variants out of the recipe.

Before restricting the probe, the ISO 100 pilot on frame 05 lost
a Monochrome pass. Y SSIM fell from 0.991808 to 0.989860. The scenes
differ as well as the ISO. On 06, a separate controlled Adobe Color
pilot reduced mean ΔE00 from 2.77921 to 2.37897 but raised reversed
colour changes from 4,027,010 to 4,534,403. Keep this opt-in experiment
separate from the defaults and the independent comparison set.

#### Check the recipes on high-ISO Dual Pixel frames

Use the [five additional Dual Pixel files](#verify-rotated-and-high-iso-dual-pixel-files)
separately from the six earlier comparisons. Lightroom Classic 16.1
build 202612111216, process 15.4, produced 45 full-size SDR exports.
All 20 reference pairs repeated exactly and all five +1 EV controls
brightened. The untouched Adobe Color imports used sharpening 40 and
colour noise reduction 25. Keep those settings separate from the
controlled Looks and Adobe Standard neutral.

Use the same +0.35 EV and fitted tone as above. All 25 offline renders
repeated exactly. On sample 54 the required tile at (672, 3360) was
ambiguous in every comparison. Even between the two identical Lightroom
imports, its peak margin was 0.02721 against a minimum of 0.03. Exclude
that frame. On 28, 96, 97 and 99 all nine required tiles aligned at
zero. Each row averages four frame scores, including four separate
p95 values. The last column gives a count out of 120,422,400 pixels.

| Reference | Reconstruction | Mean ΔE00 | Mean p95 ΔE00 | Mean Y SSIM | Pixels at ΔE00 ≥ 3 |
|---|---|---:|---:|---:|---:|
| Untouched import | Directional with import filters | 5.12895 | 11.14123 | 0.931680 | 81,087,994 |
| Controlled neutral | Directional | 2.39278 | 5.02046 | 0.975909 | 32,640,153 |
| Controlled Adobe Color | Directional | 2.54678 | 5.41860 | 0.974951 | 37,061,194 |
| Controlled Adobe Monochrome | Directional | 1.07158 | 2.59250 | 0.965623 | 3,672,106 |
| Controlled Adobe Monochrome | `--mono-noise` | 0.91465 | 2.08463 | 0.983342 | 1,065,715 |

None of these recipes passed on any of the four frames. The signed
Monochrome fit reduced the large error count by 71.0% and low endpoint
disagreements from 106,604 to 92,027. High endpoint disagreements rose
from 120,780 to 121,607. Y SSIM stayed below 0.99 on every frame.

Blue sites accounted for 137,097 of the 227,655 false blacks on the
earlier standard RAW 06. A bounded shadow lift at those sites recovered
9,669 false blacks without losing a true black on 06. On the four new
frames it reduced total low endpoint disagreements to 88,728 but
increased them on 96 and 99. Y SSIM fell slightly on all four.
Reject the lift.

In a separate experiment, use the square root of the blue As Shot
Neutral value for the signed fit and its inverse step. Keep the
original metadata for the profile. That change improved mean ΔE00,
p95 and Y SSIM on all four, but even 99 reached only 0.989995. Adding
the Sony probe's 8% point contrast brought 96 and 99 over all three
thresholds. On 96, linear Y RMSE rose from 0.012088 to 0.013292
against the signed recipe and four luminance gradient counts worsened.
On 06 mean ΔE00 rose from 0.61928 to 0.69619.

After inspecting those results, we tried moving the contrast pivot
to 0.30. For encoded ProPhoto gray z in [0, 1], add
`0.30 × (z − 0.30) × (1 − z)² × z / (z + 0.35)` to the blue-adjusted
render. The curve was monotonic over all 65,536 codes and preserved
both endpoints. On 96 mean ΔE00 reached 0.54668 and Y SSIM reached
0.992299. On 06 Y SSIM fell to 0.989827, losing a pass. Keep these
experiments out of the recipe.

#### Recover high-ISO 5D Mark IV Monochrome detail

`--mono-detail` is an offline experiment on the same high-pedestal
files. Keep `--mono-noise` as the signed control. Use a fresh frame
directory and the [5D Mark IV setup](#decode-a-5d-mark-iv-cr2-in-zig).

```sh
.build/toolchain/bin/python-zig run Zig/cr2_render.zig -OReleaseSafe -- "$raw" "$frame" --mono-detail
canon_sdr .build/5d-detail.tif --prophoto-reference "$monochrome" --monochrome-profile "$mono_xmp"
"$py" Scripts/reference_score.py .build/5d-detail.tif "$monochrome" "$monochrome_repeat" --gradients
```

Reconstruct the signed mosaic twice. In the second estimate halve the
blue gain in stops, keeping the original red and green gains. Take the
largest camera code in either estimate. Use the second estimate below
quarter scale and blend linearly to the original at half scale. This
keeps the full balance near clipping. The extra RGB16 frame costs
about 174 MiB. Neither reconstruction changes the As Shot metadata.

On the upright crop, sample the minimum balanced channel every 17 pixels
from (8, 8). Use the median of the darkest 1% to estimate scene black.
Limit subtraction to the smaller of half that median and its distance
to the first percentile. Without the half limit, false blacks on 28
rose from 2,896 to 4,122. With it they fell to 2,213 and missed blacks
fell from 21,529 to 18,103.

After the Look, apply the [Monochrome detail experiment](reference-rendering.md#measure-the-isolated-monochrome-detail-response)
to the full grayscale ProPhoto frame. For each encoded RGB16 gray code,
subtract the average of the four axial neighbours to get h. Add
`h / (8 × (1 + (h / 2048)²))`, round to the nearest code and fade the
change to zero over the top quarter of the range. Reject changes that create or
remove an endpoint. This last step recovered missed edges
without the extra spurious edges in the brightest measured band
(linear Y ≥ 0.125) on 06.

Compare the same Lightroom pairs as above. These frames informed the
experiment. On 54, (672, 3360) remained ambiguous. On the five scored
frames, all 45 required tiles aligned at zero, as did 381 of 385 dense
tiles. The same four dense tiles stayed ambiguous.

| Frame | Signed mean ΔE00 | Detail mean ΔE00 | Signed p95 ΔE00 | Detail p95 ΔE00 | Signed Y SSIM | Detail Y SSIM |
|---|---:|---:|---:|---:|---:|---:|
| 06 standard | 0.61928 | 0.54709 | 1.82217 | 1.59133 | 0.991269 | 0.992915 |
| 28 Dual Pixel | 0.88113 | 0.75160 | 2.07331 | 1.85519 | 0.981883 | 0.986029 |
| 96 Dual Pixel | 0.86755 | 0.65454 | 2.02603 | 1.57912 | 0.986570 | 0.991051 |
| 97 Dual Pixel | 1.09668 | 0.87256 | 2.41370 | 1.90841 | 0.978151 | 0.986337 |
| 99 Dual Pixel | 0.81323 | 0.61531 | 1.82550 | 1.33764 | 0.986765 | 0.993229 |

The standard RAW kept its pass. Dual Pixel passes rose from zero to
two of four. Only Y SSIM missed on 28 and 97. Across the five frames,
all 90 missed, reversed and spurious luminance counts fell. Mean
absolute gradient error fell in all 30 brightness bands. Both false
and missed black counts fell on every frame. White counts were
unchanged in both directions. All six renders repeated exactly,
including the excluded one. The directional and signed control camera
buffers also stayed identical.

#### Correct the remaining Bayer pattern in Monochrome

The current `--mono-detail` command adds this final correction to
the preceding experiment. To repeat the earlier result without it,
use revision `04cedf7`. The offline 5D Mark IV detail probe and native high-ISO
Monochrome comparison use the image's own grayscale neighbours
and the sensor orientation.

An 8 × 8 window diagnostic on 28 put Y SSIM at 0.987458 even with
the window mean term set to one. The contrast and structure term
still missed the 0.99 target. In flat midtones, differences from the
reference repeated at the spacing of the four Bayer sites.

Use a 9 × 9 window in sensor order. Rotate orientation 8 back before
filtering and restore it afterwards. For every offset, average over
reflections about both axes. At red and blue, group transposed offsets
too. Transpose the green kernel between the two green phases. Subtract
the centre from each group mean. This keeps a constant field unchanged.
Multiply by the fitted weights, sum to get e, and add
`e / (1 + (e / 1024)²)` to the centre in ProPhoto gray codes. This
limits the change to 512 codes. Round once and reject any change that
creates or removes black or white.

Fit only on 06, 96 and 99. Use the preceding experiment's gray output
and the matched Lightroom export, both divided by 65535. Sample centres
at (24, 24) plus each site's column and row parity, stepping by 40 on
each axis and stopping before the last 24 pixels. Keep centres between
0.15 and 0.85 with population standard deviation between 0.002 and
0.035 in the candidate window. Predict the reference minus candidate
at the centre after subtracting the window mean of that difference.
Accumulate normal equations for red, both greens together and blue.
Add 0.00001 to each diagonal entry before solving, then round the
weights to four decimals. Frames 28 and 97 were excluded from this
fit. All five scenes informed earlier stages.

| Frame | Detail mean ΔE00 | Corrected mean ΔE00 | Detail p95 ΔE00 | Corrected p95 ΔE00 | Detail Y SSIM | Corrected Y SSIM |
|---|---:|---:|---:|---:|---:|---:|
| 28 | 0.75160 | 0.68093 | 1.85519 | 1.67033 | 0.986029 | 0.990137 |
| 97 | 0.87256 | 0.80712 | 1.90841 | 1.72073 | 0.986337 | 0.990269 |
| 06 | 0.54709 | 0.47628 | 1.59133 | 1.43913 | 0.992915 | 0.994872 |
| 96 | 0.65454 | 0.61406 | 1.57912 | 1.46288 | 0.991051 | 0.992752 |
| 99 | 0.61531 | 0.59555 | 1.33764 | 1.27984 | 0.993229 | 0.994691 |

All four eligible Dual Pixel frames and the earlier standard RAW passed
controlled Adobe Monochrome. Frame 54 stayed ineligible. On the four
Dual Pixel frames, the count at ΔE00 ≥ 3 fell from 1,065,715 with the
signed control to 350,102 before the phase correction and 252,720
afterwards, out of 120,422,400 pixels. Across all five scored frames,
the correction improved all 90 luminance gradient error counts and
30 gradient error averages while preserving every endpoint count.
All six full renders matched the independent calculation pixel for
pixel. The two smallest SSIM margins were 0.000137 and 0.000269. Keep these results
separate from untouched import, controlled neutral, Adobe Color and the
desktop renderer. Check new exposures before drawing conclusions about
the camera.

### Check high-ISO 5D Mark IV Adobe Color

**Only frame 99 passed** the controlled SDR comparison. All five
scored frames cleared the Y SSIM threshold. Four still missed both
colour thresholds. The offline `--canon-color-detail` experiment
leaves desktop rendering, untouched import, neutral and Monochrome
unchanged.

Reuse the [5D Mark IV setup](#decode-a-5d-mark-iv-cr2-in-zig) with a
fresh directional decode, the Adobe Standard DCP, +0.35 EV and fitted
tone. The probe accepts the native crop, high black levels (2047 or
2048) and ISO 2500 to 8000. Use the two controlled Adobe Color exports
with sharpening and noise reduction at zero.

```sh
canon_sdr .build/5d-color-detail.tif --prophoto-reference "$controlled" \
  --enhanced-profile "$color_xmp" --canon-color-detail
"$py" Scripts/reference_score.py .build/5d-color-detail.tif "$controlled" "$controlled_repeat" --gradients
"$py" Scripts/colour_edges.py .build/5d-color-detail.tif "$controlled" "$controlled_repeat"
```

The comparison uses Lightroom Classic 16.1, process 15.4. Frame 06
is a standard CR2. The others use the Dual Pixel primary. Frame 54
remained ambiguous at (672, 3360) and is excluded. All 45 required
tiles on the scored frames aligned. Of 385 dense tiles, 383 aligned
and the same two were ambiguous throughout.

The table compares the same option at `37363d8` with the first
cross-channel correction, before the
[second pass at zero exposure](#recover-5d-mark-iv-adobe-color-detail-at-zero-exposure). For the directional control, omit
`--canon-color-detail`. Its frame averages were 2.59327 mean ΔE00,
5.64465 p95 ΔE00 and 0.977111 Y SSIM.

| Frame | ISO | Mean ΔE00 before | Mean ΔE00 after | p95 ΔE00 before | p95 ΔE00 after | Y SSIM before | Y SSIM after |
|---|---:|---:|---:|---:|---:|---:|---:|
| 06 | 6400 | 2.00815 | 1.74798 | 4.76631 | 4.27088 | 0.995321 | 0.997233 |
| 28 | 6400 | 1.76454 | 1.59445 | 4.11035 | 3.76960 | 0.992465 | 0.994635 |
| 96 | 4000 | 1.69353 | 1.55570 | 3.99897 | 3.89160 | 0.992899 | 0.994205 |
| 97 | 8000 | 2.17695 | 1.88257 | 5.27163 | 4.75321 | 0.988011 | 0.991005 |
| 99 | 2500 | 1.16047 | 0.98471 | 2.69769 | 2.38901 | 0.994503 | 0.995301 |
| Frame average |  | 1.76073 | 1.55308 | 4.16899 | 3.81486 | 0.992640 | 0.994476 |

Of 150,528,000 pixels, 20,867,799 had ΔE00 ≥ 3 before and 15,915,717
after. Endpoint counts stayed identical. All 180 gradient error counts
and 60 gradient error averages fell across six brightness bands.
Both pixels stayed identical to the directional control on all 3,079
adjacent pairs where Lightroom changed by at least 30 L*. On 300
synthetic lightness or equal-lightness colour steps, the new filter
preserved every pixel next to the step. Samples along each edge
agreed across Bayer phases in the interior.

On 14,798,622 strong changes between neighbouring 4×4 blocks, missed
changes fell from 2,466 to 1,927 and reversals from 1,329 to 1,239.
Nine of 90 block counts increased across the five frames, three error
types and six brightness bands. The largest increase was eight extra
reversals on 97. Colour gain on strong block changes fell from
0.98959 to 0.98350, further from unity. Linear Y RMSE between 8×8 block means
fell from 0.005114 to 0.005061 over 2,352,000 blocks. It improved at
all 64 grid offsets on every frame. Chroma RMS at 16×16 fell from
0.999 to 0.717 Lab units, but the magnitude of the mean chroma error
rose on 28, 96 and 99. Absolute mean Y bias rose on 97 and 99.

Frame 99 contributed to the fit. Repeating the fit with only 06
and 96 yielded a full-frame mean ΔE00 of 1.04794, p95 of 2.48985
and Y SSIM of 0.994895. Nine of its 48 gradient checks
worsened versus `37363d8` in that run. Keep this experiment optional
and test new scenes before changing any defaults.

#### Render high-ISO 5D Mark IV Color from the original

Use the same [CR2 and local profiles](#render-a-5d-mark-iv-sdr-comparison)
with a new TIFF for each run. This offline mode requires Adobe Color,
ISO 2500 to 8000 and optical black levels of 2047 or 2048. Use
`--5d4-sdr` with the same arguments for the directional control.

```sh
Scripts/zig.sh render -- --5d4-color-detail "$raw" "$dcp" .build/5d4-detail.tif "$color_xmp"
Scripts/zig.sh render -- --5d4-color-detail "$raw" "$dcp" .build/5d4-detail-plus.tif "$color_xmp" --perturbed
```

Before the [second pass at zero exposure](#recover-5d-mark-iv-adobe-color-detail-at-zero-exposure),
all six zero-exposure RGB16 results matched the earlier
`--canon-color-detail` probe pixel for pixel, including rotated frame 54.
The +1 EV results below precede the
[second pass at ISO 6400 to 8000](#recover-5d-mark-iv-adobe-color-detail-at-1-ev).
At +1 EV the filter allows twice the local L* standard deviation.
It keeps the same limit on isolated lightness steps and uses a
fourth-power falloff for weak chroma restoration. The correction runs
after the Look in sensor coordinates and preserves channel endpoints.

We compared [paired +1 EV Lightroom exports](#compare-5d-mark-iv-profiles-at-1-ev)
against the directional control and the optional filter. Frames 06 and
96 informed the +1 EV changes. We then captured 28, 54 and 97 twice in
opposite orders. All three repeated exactly. Frame 54 was ambiguous
at (672, 3360) on both renders and is excluded. Across the four stable
scored frames, all 36 required tiles and 305 of 308 dense tiles aligned.
The same three dense tiles remained ambiguous.

| Frame | ISO | Mean ΔE00 before | Mean ΔE00 after | p95 ΔE00 before | p95 ΔE00 after | Y SSIM before | Y SSIM after |
|---|---:|---:|---:|---:|---:|---:|---:|
| dkamera 06 | 6400 | 3.79858 | 2.45814 | 8.84015 | 6.35189 | 0.967779 | 0.994338 |
| Photography Blog 96 | 4000 | 2.60369 | 1.70270 | 5.59616 | 3.96578 | 0.979206 | 0.991474 |
| Photography Blog 28 | 6400 | 3.31146 | 1.86785 | 7.35675 | 4.48478 | 0.950393 | 0.989010 |
| Photography Blog 97 | 8000 | 3.56740 | 2.02412 | 8.09610 | 5.17286 | 0.956401 | 0.988580 |

Of 120,422,400 pixels, 55,683,775 had ΔE00 ≥ 3 before and 21,694,973
after. All 192 gradient checks improved. Only 06 and 96 clear Y SSIM.
All four still miss both colour thresholds. Frame 99 differed across
export orders. Its mean ΔE00 fell from 1.79962 to 1.12914 in the first
run and from 1.79983 to 1.12943 in reverse order. We excluded it from
the totals.

Keep the filter optional. Of 12,535,961 strong changes between
neighbouring 4×4 blocks, misses fell from 5,953 to 3,770 and reversals
from 6,151 to 3,800. Two of 72 block error counts worsened, both below
0.01 reference Y. Misses on 06 rose from 832 to 876 and reversals on 96
rose from one to three. On 06 the gain on supported pixel colour changes
fell from 1.085 to 0.892, further from unity. The corresponding block
gain on 97 fell from 1.022 to 0.966. Test additional scenes before
changing the default.

#### Fit the colour correction

Use the directional ProPhoto RGB16 output after the Look. Work in D50
Lab in sensor orientation. Fit frames 06, 96 and 99. All five scored
scenes informed the experiment. Starting at (24, 24), sample each
2×2 Bayer cell every 48 pixels along both axes, stopping before the
last 24 pixels. For each site predict the Lightroom minus control
difference at the centre less its 9×9 mean. Require centre L* strictly
between 5 and 89, L* population standard deviation below 5 over the
10×10 cell and halo, and absolute target components below 20.

Use the [Monochrome neighbour groups](#correct-the-remaining-bayer-pattern-in-monochrome)
within a 5×5 window. Subtract the centre Lab vector from each group
mean. For each component, multiply that difference by each of four
terms computed from the 9×9 mean Lab vector. With `s = max(24, L + 16)`,
use 1, a/s and b/s clipped separately to ±0.75, and `32/s - 0.67`
clipped to [−0.4, 0.65].

Predict all three target components together. Pool both green phases.
Fit 25,420 red, 50,707 green and 25,478 blue samples separately by
least squares. Add 300 to each normal matrix diagonal and round the
648 coefficients to four decimals.

The [Zig filter](../Zig/canon_color_detail.zig) processes 64 sensor
rows at a time with six reflected pixels on each side. The
[phase coefficients](../Zig/canon_color_phase.zig) and
[window statistics](../Zig/canon_color_window.zig) reproduced the
NumPy output at `474ee39` exactly on all six full-resolution RGB16
renders, including rotated frame 54. Its registration exclusion still
applies.

The filter limits large corrections.
To preserve colour boundaries even at constant lightness, compare
the squared mean chroma step over 144 adjacent pairs with the sum
of the two chroma variances. Add one to numerator and denominator.
Fade the correction from zero at a ratio of 0.10 to full at 0.20.
The filter also protects strong lightness steps, restores weak
colour differences and adjusts shadows and midtones. The highlight
adjustment reaches −0.025 L* at a surround of 98. Converting back to
RGB16 preserves any pixel with an existing or proposed channel endpoint.

#### Recover 5D Mark IV Adobe Color detail at +1 EV

For ISO 6400 through 8000, the optional `--5d4-color-detail` probe with
`--perturbed` now refines the preceding RGB16 result. On the same four
stable, aligned Adobe Color pairs, all four clear 0.99 Y SSIM, up from
two. **None meets either ΔE00 threshold.** Frame 96 at ISO 4000 stays
unchanged. The same exclusions apply to 54 and 99. The +1 EV correction
leaves the default SDR comparison, untouched import and desktop renderer
unchanged.

| Frame | ISO | Mean ΔE00 before | Mean ΔE00 after | p95 ΔE00 before | p95 ΔE00 after | Y SSIM before | Y SSIM after |
|---|---:|---:|---:|---:|---:|---:|---:|
| dkamera 06 | 6400 | 2.45814 | 2.26490 | 6.35189 | 5.86495 | 0.994338 | 0.995548 |
| Photography Blog 28 | 6400 | 1.86785 | 1.66899 | 4.48478 | 4.15431 | 0.989010 | 0.993484 |
| Photography Blog 97 | 8000 | 2.02412 | 1.86380 | 5.17286 | 4.76690 | 0.988580 | 0.993258 |

We fitted this stage on 06 and 28. All three changed frames informed
the choice of filters. We have no independent shoot at these settings.
On the three frames all 27 required tiles and 229 of 231 dense tiles
still aligned at zero. The endpoint counts stayed identical. Pixels
with ΔE00 ≥ 3 fell from 17,896,586 to 15,162,201 of 90,316,800.

All 144 full-resolution gradient measures improved across six
brightness bands. Supported colour reversals fell from 1,068,423 to
871,808 on 103,550,292 coherent changes. Misses, reversals and false
changes also fell for each frame on 4 × 4 colour blocks. There is
a tradeoff in local contrast. Gain on supported colour changes
fell from 0.892 to 0.869 on 06, from 0.942 to 0.899
on 28 and from 0.918 to 0.869 on 97. Restoring extra contrast in
an earlier trial increased false changes and reversals.

Across all four eligible frames the mean of frame means fell from
2.01320 to 1.87510 ΔE00. We also checked luminance gradients on the
three changed frames after averaging linear pixels. All 72 measures
improved at 2 × 2. At 4 × 4, 63 improved, one tied and eight worsened.
Frame 06 missed one more change in 72,029 strong pairs in one band.
The other seven losses were on 28 between Y = 0.01 and 1/32.
Mean ΔE00 and Y SSIM improved in all 192 regions at every scale.
Y RMSE improved in 191 regions at full size, 190 at 2 × 2 and 186 at
4 × 4. At full size it rose from 0.003486 to 0.003594 on 06 in the
region starting at (840, 560).

Where Lightroom clipped any channel, mean and p95 ΔE00 fell on each
frame. Fully black regions showed mixed results. On 97, false luminance
changes between adjacent black reference pixels rose from 422 to 425
of 922. On 06, mean ΔE00 rose from 0.077 to 0.140 for the 578 pixels
with a completely black 3 × 3 reference neighbourhood.

We also refitted just this stage three times, omitting one frame each
time. In 805 patches of 32 × 32 pixels per omitted frame, mean and p95
ΔE00 fell on each. False luminance changes on 06 rose from 12,279 to
12,861 in that refit. Keep this probe optional pending independent
validation. The Zig output matched the numerical prototype exactly
on all three full frames.

To reproduce the correction, start with the earlier optional result
in D50 Lab. Use the [same phase groups](#correct-the-remaining-bayer-pattern-in-monochrome)
over 9 × 9 pixels and subtract the centre Lab vector from each group
mean. For each Bayer phase start at (10, 10) plus its row and column
offsets, stepping by 32 up to but excluding row 4468 and column 6708
before adding the offsets. Predict the Lightroom minus render Lab
difference at the centre less its 9 × 9 mean. Fit each phase across
both frames, pooling the two greens. Interpolate linearly between
mean L* knots 10, 30, 50, 70 and 90, clamping outside. Divide squared
error by `1 + (σL/4)² + (σa/7)² + (σb/7)²` using the local population
standard deviations. Add 10 to the normal matrix diagonal and round
the [coefficients](../Zig/canon_color_residual.zig) to five decimals.

Apply three quarters of the L* estimate and five eighths of each
chroma estimate. Fade both weights to zero as the largest absolute
L* step to the four axial neighbours rises from 24 to 48. This protects
isolated bright detail. For each chroma difference vector `v` from a
neighbour to the centre, define `W(v) = v / (1 + (|v| / 0.30)⁸)`.
Add the sum of the four W terms and round to ProPhoto RGB16.

For each linear Y difference `x`, use `F(x) = x / (1 + (x / 0.0005)⁴)`.
Add 1/16 of the sum of the four F terms, fading in from Y = 1/32 to
1/16. Repeat on all overlapping 2 × 2 means with neighbours two pixels
away. Average the sums for the four cells containing the pixel, add
one quarter of that average and fade this second term in from Y = 1/16
to 1/8. Both use the same input Y. In the shadows, sum
`W(v) / 2 − v / (16 × (1 + (|v| / 4)⁴))` on the four chroma differences.
Use L* after both Y adjustments. Add the sum at full strength below
16, fading to zero at 36. Reflect at image borders without duplicating
the outermost sample. At each RGB16 step preserve pixels with any channel at either
endpoint and reject changes that would introduce a new endpoint.

#### Recover 5D Mark IV Adobe Color detail at zero exposure

The optional `--5d4-color-detail` and `--canon-color-detail` probes now
share a second pass at ISO 6400 through 8000. This comparison uses
the same five stable [controlled 0 EV pairs](#check-high-iso-5d-mark-iv-adobe-color).
Only 99 meets all three thresholds. Keep the second pass experimental.
The directional control, untouched import, desktop renderer, Monochrome
and +1 EV renders are unchanged.

| Frame | ISO | Mean ΔE00 before | Mean ΔE00 after | p95 ΔE00 before | p95 ΔE00 after | Y SSIM before | Y SSIM after |
|---|---:|---:|---:|---:|---:|---:|---:|
| dkamera 06 | 6400 | 1.74798 | 1.63681 | 4.27088 | 3.94842 | 0.997233 | 0.997843 |
| Photography Blog 28 | 6400 | 1.59445 | 1.42387 | 3.76960 | 3.45779 | 0.994635 | 0.996382 |
| Photography Blog 97 | 8000 | 1.88257 | 1.76685 | 4.75321 | 4.43032 | 0.991005 | 0.992266 |

Use the same [phase groups, sampling and fit](#recover-5d-mark-iv-adobe-color-detail-at-1-ev)
as at +1 EV, starting with the first pass and target at zero exposure.
Fit the three outputs jointly on 06 and 28. Frame 97 was held out of
this fit but informed filter selection. Frame 54 remains excluded for
registration. Frames 96 and 99 at ISO 4000 and 2500 are unchanged.

Transferring the +1 EV coefficients and both passes directly reduced
mean ΔE00 but worsened six native gradient measures and striped all
24 synthetic equal-lightness colour steps. Use the separate 0 EV
coefficients instead. Scale the predicted L* change by 3/4 and each
chroma change by 5/8. For the largest axial L* step, ramp the weight
from zero at 0.25 to full at 0.5, then fade from full at 24 to zero
at 48. This leaves even-lightness boundaries alone.

After applying the weighted prediction, take the four axial chroma
differences from each neighbour to the centre. For each difference
`v`, add the following contribution multiplied by the same weight.
Use the corrected centre L* for the shadow fade.

```text
s = clamp((20 − L*) / 12, 0, 1)
W(v) − s × (3/64) × v / (1 + (|v| / 4)⁴)
```

Use the same W, reflected borders and RGB16 endpoint rules as at
+1 EV. Finish here, skipping the additional luminance adjustment.
Applying the Python-bound filter to directional RGB16 matched the
CR2 pipeline pixel for pixel on all six frames, including the
rotated file excluded from scoring.

Across all five frames the mean of frame means fell from 1.55308
to 1.47359 ΔE00. Pixels with ΔE00 ≥ 3 fell from 15,915,717 to
13,921,206 of 150,528,000. All 45 required tiles and 383 of 385 dense
tiles stayed aligned. All 144 native gradient measures improved on
the three changed frames. Supported colour reversals fell from
826,416 to 632,476 on 102,255,275 coherent changes.

The correction reduces local colour contrast. Gain on supported
changes fell from 0.931 to 0.886 on 06, from 0.957 to 0.908 on 28 and
from 0.915 to 0.856 on 97. Group supported changes by the length of
the reference (a*, b*) step, using boundaries at 1, 2, 4, 8, 16 and 32.
Mean colour gradient error fell in each band up to 16 and rose in
both stronger bands on all three frames. For example, on 97 between
16 and 32 it rose from 4.640 to 4.967 across 3,670,573 changes.

Y RMSE and SSIM improved in all 192 native
regions. Mean ΔE00 improved in 191. It rose from 1.9162 to 1.9198 in
the top left region on 97. On that frame false brightness changes
between adjacent black reference pixels rose from 1,556 to 1,562
of 6,723. At 2 × 2 and 4 × 4 pooling, 130 of 144 luminance gradient
checks improved, four tied and ten worsened. On 28 the RMS error of
16 × 16 mean L* rose from 0.34609 to 0.34640.

Withholding each frame in turn from this second fit reduced mean and
p95 ΔE00 in sampled patches on all three. Some gradient counts rose
in each refit. A new shoot is still needed to test transfer.

#### Calibrate an offline 5D Mark IV Adobe Color replay

This local experiment covers paired Adobe Color SDR exports at 0 and
+1 EV on upright, full-size ISO 4000 to 8000 CR2s. The desktop renderer,
untouched import, neutral and Monochrome controls and both native Color
commands are unchanged. Keep the captures and weights local.

Use the [Q3 calibration environment](#calibrate-an-offline-q3-import-replay)
on Apple Silicon with Zig 0.17.1 and the RenderPairs executable built
above. Supply the 5D Mark IV Adobe Standard DCP and Adobe Color XMP.
Each example needs a CR2 and two complete Lightroom capture directories.
The script checks the original digest, Adobe Standard profile name, exposure,
readback, repeats and a common Lightroom release, build and process version.
Older 0 EV captures identify Color by name.
The +1 EV capture must include its digest. Training also checks the
Lightroom revision and numeric white balance across batches. Both batches
must have identical neutral pixels at 0 EV and identical perturbed pixels
at +1 EV. Verify repeatability across export orders separately.

The historical run used dkamera 06, then Photography Blog 28, 97 and 96.
The last three are Dual Pixel primary images. The archived 28 pair fails
the cross-batch check despite matching white balance and exact repeats
within each capture. Its neutral exports differed at 7,372,806 pixels
and its perturbed exports at 5,391,742. Use fresh matching captures for
28 before retraining. A new pair passed both checks and all nine
registration tiles at each comparison. Its 0 EV Adobe Color export
matched the archived one exactly. Its +1 EV Adobe Color export differed
at 5,650,783 pixels. The measurements below still describe the original
training run.

To replay from a CR2, use the saved weights and local profiles.
Append `--perturbed` to the raw command for +1 EV.

```sh
renderer=.build/release/RenderPairs
weights=.build/5d4-color.safetensors
"$py" -m Scripts.canon_color_replay train "$weights" "$dcp" "$color_xmp" --refine \
  --renderer "$renderer" \
  --example "$raw06" "$zero06" "$plus06" \
  --example "$raw28" "$zero28" "$plus28" \
  --example "$raw97" "$zero97" "$plus97" \
  --example "$raw96" "$zero96" "$plus96"
"$py" -m Scripts.canon_color_replay raw "$weights" "$raw" "$dcp" "$color_xmp" \
  .build/5d4-replay.tif --renderer "$renderer"
```

Zig measures each optical black level before cropping and packs the signed
red, two green and blue samples. The model predicts Lab corrections to
the directional render. Start with 672 contexts of 57×57 sites per frame
and exposure. Omit both training flags to stop there. With either
`--refine` or `--midtones`, continue on
1,536 contexts. Add nonoverlapping windows in the least sampled areas.
Each of 384 cells reserves a 40×40 check and
18 sites of surrounding context on every side. Both exposures use the
same locations.

Reflecting odd windows keeps red and blue on their original phases.
During refinement, average the predictions for each window and its
transpose before measuring error. The `--refine` option adds 70 epochs and
keeps the same model size. Replay still averages eight reflected and transposed predictions before balancing weak steps.
A smooth toe retains colour corrections near black. Preserve the original
pixel at channel endpoints. Earlier weights still replay unchanged.

All four originals contributed to fitting. Each row covers 30,105,600
pixels against verified Lightroom Classic 16.1, build 202612111216,
process 15.4 repeats. Native is `--5d4-color-detail`. Replay uses the
refined local weights. Require mean ΔE00 below 1, p95 below 3 and
linear Y SSIM above 0.99 per frame.

| Frame | EV | Native mean ΔE00 | Replay mean ΔE00 | Native p95 ΔE00 | Replay p95 ΔE00 | Native Y SSIM | Replay Y SSIM |
|---|---:|---:|---:|---:|---:|---:|---:|
| 06 | 0 | 1.63681 | 0.74792 | 3.94842 | 1.87515 | 0.99784 | 0.99915 |
| 28 | 0 | 1.42387 | 0.69610 | 3.45779 | 1.76579 | 0.99638 | 0.99884 |
| 97 | 0 | 1.76685 | 0.76807 | 4.43032 | 1.99996 | 0.99227 | 0.99904 |
| 96 | 0 | 1.55570 | 0.57720 | 3.89160 | 1.62926 | 0.99421 | 0.99913 |
| 06 | +1 | 2.26490 | 0.99268 | 5.86495 | 2.50694 | 0.99555 | 0.99799 |
| 28 | +1 | 1.66899 | 0.78987 | 4.15431 | 2.10002 | 0.99348 | 0.99783 |
| 97 | +1 | 1.86380 | 0.86113 | 4.76690 | 2.36704 | 0.99326 | 0.99790 |
| 96 | +1 | 1.70270 | 0.62951 | 3.96578 | 1.77747 | 0.99147 | 0.99699 |

The default fit passed 4/4 at 0 EV and 2/4 at +1 EV. After refinement
both exposures passed 4/4. Native passed 0/4 at each exposure on this
subset. The separate ISO 2500 pass at 0 EV is outside this experiment.
Exclude 99 at +1 EV because export order changed its Lightroom pixels.

Compared with the default fit, the count at ΔE00 ≥ 3 fell from
2,473,664 to 1,437,145 at 0 EV and from 4,499,105 to 2,667,934 at +1 EV, each
out of 120,422,400 pixels. All 72 required registration tiles and 611
of 616 dense tiles stayed at zero displacement. The reserved regions
come from the same four photos and cannot establish transfer.

Local detail remains mixed. Relative to the default fit, 368 of 384
gradient measures improved, one stayed unchanged and 15 worsened.
On 06 at 0 EV, supported missed colour transitions rose from 1,919 to
2,232. Spurious transitions on 06 rose from 105,716 to 115,662 at 0 EV
and from 238,091 to 246,504 at +1 EV. Across all eight renders the
spurious count fell from 741,952 to 677,640. In shadows below 0.01
linear Y it rose from 284,728 to 314,180 out of 2,972,703 flat reference
pairs. This is one reason to keep refinement optional.

To check transfer, refit on 06, 97 and 96 only, then replay both
exposures of 28. That photo informed earlier development. Its mean ΔE00
fell from 1.10926 and 1.28029 to 1.00222 and 1.17215 at 0 and +1 EV
respectively. Its p95 fell from 2.55276 and 3.14022 to
2.25302 and 2.84707. Both exposures still miss the mean limit.
This checks sensitivity to removing one original. Transfer to a new
shoot remains unverified.

#### Compare midtone detail on the same CR2s

To run the second experiment, use a new weights filename and replace
`--refine` with `--midtones` in the training command. The raw command
reads either format. The new file holds the 70-epoch refinement and a
copy after 12 more paired epochs. Both run on every strip, doubling
the number of model evaluations. The app and native renderer do not
load these weights.

Use the earlier fit’s L* to blend the two results. The second fit
contributes colour and the lightness difference left after subtracting
a 3×3 binomial blur from its change in L*. Its contribution rises
smoothly from zero at L* 16 to full at 24, then falls from full at 84
to zero at 94. Keep the strip halo through this operation.

On the same four originals at 0 and +1 EV, both methods pass eight
of eight fitted comparisons. The last two rows use separate fits that
exclude 28. The midtone replay clears the mean limit at zero on that
photo and still misses at +1 EV.

| Frame | EV | Refine mean ΔE00 | Midtones mean ΔE00 | Refine p95 ΔE00 | Midtones p95 ΔE00 | Refine Y SSIM | Midtones Y SSIM |
|---|---:|---:|---:|---:|---:|---:|---:|
| 06 | 0 | 0.74792 | 0.74531 | 1.87515 | 1.86924 | 0.99915 | 0.99916 |
| 28 | 0 | 0.69610 | 0.69161 | 1.76579 | 1.75528 | 0.99884 | 0.99886 |
| 97 | 0 | 0.76807 | 0.76249 | 1.99996 | 1.99014 | 0.99904 | 0.99905 |
| 96 | 0 | 0.57720 | 0.57395 | 1.62926 | 1.62132 | 0.99913 | 0.99914 |
| 06 | +1 | 0.99268 | 0.98657 | 2.50694 | 2.49328 | 0.99799 | 0.99800 |
| 28 | +1 | 0.78987 | 0.78181 | 2.10002 | 2.08238 | 0.99783 | 0.99785 |
| 97 | +1 | 0.86113 | 0.85357 | 2.36704 | 2.34907 | 0.99790 | 0.99792 |
| 96 | +1 | 0.62951 | 0.62521 | 1.77747 | 1.76574 | 0.99699 | 0.99700 |
| 28 excluded | 0 | 1.00222 | 0.99245 | 2.25302 | 2.23552 | 0.99789 | 0.99790 |
| 28 excluded | +1 | 1.17215 | 1.16071 | 2.84707 | 2.82409 | 0.99637 | 0.99639 |

All ten comparisons also lowered linear Y RMSE and the number of
pixels with ΔE00 ≥ 3. Each of the 384 reserved 40×40 regions per
comparison matched the corresponding full render exactly when scored
with its surrounding context. At linear Y below 0.01 the three colour
transition counts stayed the same as with `--refine`, including its
extra false transitions relative to the default fit.

Detail results remain mixed. Over the eight fitted renders, 209 of 384
gradient measurements improved, 96 tied and 79 worsened. Compared with
`--refine`, there were 4,055 fewer false and 2,985 fewer reversed
single-pixel colour transitions, but 132 more missed ones. The two
excluded renders added 2,928 reversals. At 4×4 scale all three pooled
counts fell for both the fitted and excluded sets. Keep these results
separate from new-photo accuracy.

### Check high-ISO 5D Mark IV import

The untouched import reference for 06 uses sharpening 40 and colour
noise reduction 25. The controlled Adobe Color pair uses zero for both.
With the same DCP, Look, +0.35 EV and sharpening, raising the offline
noise model's ISO cap from 500 to 6400 helped colour more than luminance.
For the last two trials use signed, white-balanced interpolation and
the local fit above with a 15-pixel radius, skipping cross chroma and
green detail. In the last trial only, average both green phases in the
brightness used to evaluate the fitted lines. The controlled Monochrome
experiment instead adds the green correction after the fit.

| Untouched import trial | Mean ΔE00 | p95 ΔE00 | Y SSIM | Pixels at ΔE00 ≥ 3 |
|---|---:|---:|---:|---:|
| Directional | 5.24178 | 12.84396 | 0.956530 | 20,023,572 |
| Higher cap only | 4.07883 | 9.94656 | 0.956530 | 16,772,774 |
| Higher cap and local fit | 1.77927 | 4.13038 | 0.980785 | 4,249,923 |
| Also average green phases | 1.63560 | 3.81953 | 0.986898 | 3,155,624 |

All four missed all three targets. The last render reduced the large
error count by 84.2% against directional, yet missed more
[coherent colour edges](#check-coherent-colour-edges). Across 60,155,208
pixel pairs, the reference had 2,660,784 coherent changes and 18,161,089
flat pairs. Reversals fell from 377,087 to 138,553 and spurious changes
from 10,766,412 to 2,190,648. Misses rose from 10,108 to 76,555.
At 4×4 block scale, gain fell from 1.169 to 0.805. Reject these import
changes. The next test should preserve colour transitions while
suppressing noise in flat neighbourhoods.

### Test Q3 detail correction on the 5D Mark IV

We froze the [Q3 replay and GR III blend](#check-q3-detail-transfer-on-the-gr-iii)
before applying them to the two Canon files. No Canon pixels went into
training or choosing the blend. Use the same replay command with
`.build/5d-import.tif` and `.build/5d-color.tif` as inputs, orientation 1
and a new TIFF destination. The blend keeps a quarter of the L* change
and uses the 0.025 floor and slope 64. Both variants repeated exactly
and kept the native channel clipping masks.

| RAW | Import | Mean ΔE00 | p95 ΔE00 | Y SSIM | Spurious Y changes | Worse checks out of 48 |
|---|---|---:|---:|---:|---:|---:|
| Standard | Native | 0.62323 | 1.47909 | 0.993557 | 617,718 | 0 |
| Standard | Q3 replay | 0.63369 | 1.41813 | 0.995870 | 796,433 | 16 |
| Standard | GR III blend | 0.60560 | 1.41622 | 0.994626 | 643,038 | 10 |
| Dual Pixel | Native | 0.62959 | 1.64909 | 0.994160 | 546,659 | 0 |
| Dual Pixel | Q3 replay | 0.62976 | 1.55504 | 0.996046 | 721,549 | 13 |
| Dual Pixel | GR III blend | 0.60409 | 1.56841 | 0.995096 | 569,898 | 8 |

The Ricoh blend improved both full-frame means on the Canon holdout.
It also increased false luminance changes by 25,320 on standard RAW
and 23,239 on Dual Pixel. Both replays regressed on multiple brightness
ranges against the native import. We rejected both corrections for this
camera. The comparison uses the same six brightness ranges and eight
gradient checks per range as the GR III trial.

### Check lens shading

Two offline tests use the recorded lens data to correct dark corners in linear camera RGB. Apply the same gain to all three channels at the green source position after resampling, before the colour filters. Use a new output and keep the uncorrected version for comparison. Both use [the heavier green blend](#weight-the-missing-green-samples-separately), green detail, the lens settings above and the same tone and detail settings within each treatment.

- **Sony α7 IV import.** Add `--sony-vignette "$lcp"` to `--lens-source "$raw" --sony-distortion`. Supply the matching local RAW LCP for the FE 50mm F2.5 G. This test uses the single centred calibration matching the EXIF aperture at f/5.6. There is no interpolation across aperture or focus distance. Assume a 36 mm frame width. For squared source radius u in focal length units, divide by the profile's relative illumination 1 + au + bu² + cu³. Keep this off for the neutral comparison, where the optional lens profile was disabled. The +0.35 EV exposure was fitted on this frame.
- **Nikon ZR lossless.** Add `--nikon-vignette` to `--lens-source "$raw"` for both comparisons. Read the even powers in [NEFInfo record 6](https://github.com/exiftool/exiftool/blob/master/lib/Image/ExifTool/Nikon.pm#L12257-L12294). Test a linear blend between unity and the eighth-degree polynomial at the corrected radius, using the fraction at offset 96. This interpretation is experimental. Keep the +0.25 EV exposure and 16383 sensor white fixed. The HE★ rescue does not use this correction.

Lightroom Classic 16.1, process 15.4. One original per body. All repeats matched and all 9 registration and 77 dense tiles aligned. None reached all three targets.

| Target | Mean ΔE00 before | Mean ΔE00 after | p95 ΔE00 before | p95 ΔE00 after | Y SSIM before | Y SSIM after |
|---|---:|---:|---:|---:|---:|---:|
| α7 IV import | 2.435 | 1.415 | 5.100 | 3.553 | 0.97368 | 0.98485 |
| ZR neutral | 1.932 | 1.504 | 5.080 | 4.750 | 0.98901 | 0.99275 |
| ZR import | 1.879 | 1.430 | 4.760 | 4.285 | 0.98052 | 0.98553 |

Black endpoint disagreements on Sony rose by 47 of 32,741,376 pixels. White disagreements on the ZR neutral rose by two of 24,385,536. Other endpoint counts stayed fixed. Test additional scenes, apertures and focus distances before considering a default.

### Render a Nikon ZR SDR comparison

The [desktop profile export](../README.md#export-a-nikon-zr-profile-tiff)
shares the 0 EV Adobe Color and Adobe Monochrome renderer below. It
checks the original against the import digest and verifies the lossless
layout, embedded correction data and ISO 100–400 before rendering.
For the optional distortion mode with shading disabled, the controlled
render retains lateral colour correction and leaves the green plane unwarped.
At ISO 100 with active shading, choose
[Adobe Color with Import Detail](#export-adobe-color-with-import-detail)
for the untouched import approximation. Neutral and +1 EV remain separate
comparisons.

For the tested upright lossless layout, RenderPairs reads the original
14-bit NEF directly. Supply a matching local Nikon ZR Adobe Standard DCP
and a new TIFF path. Use the local Adobe Color or Adobe Monochrome XMP
for the corresponding controlled comparison.

```sh
Scripts/zig.sh render -- --zr-sdr "$raw" "$dcp" .build/zr-neutral.tif
Scripts/zig.sh render -- --zr-sdr "$raw" "$dcp" .build/zr-color.tif "$color_xmp"
Scripts/zig.sh render -- --zr-sdr "$raw" "$dcp" .build/zr-mono.tif "$mono_xmp"
```

The decoder reads the lossless strip and as-shot gains from the NEF.
It keeps the 6064 × 4040 sensor margins for the [paired reconstruction](#compare-relative-reconstruction-on-lossless-nikon-zr-files),
lens correction and shading. The six corresponding DNG conversions
established identity calibration, black 1008, white 15892 and a +0.25 EV
baseline. The command applies those assumptions without a DNG conversion
and writes the 6048 × 4032 crop in 16-bit ProPhoto RGB.

At zero user exposure the fitted response uses the early highlight
shoulder and green recovery. Neutral and Adobe Color use the bounded
colour detail pass. Adobe Monochrome omits +8 Clarity. This path requires
active embedded shading and the supported lens map. It excludes HE and
HE★ and other orientations. [Untouched imports](#compare-an-untouched-zr-import-from-the-original)
use a separate command.

Before the [ISO 100 Color](#check-zr-shadow-colour-at-iso-100) and
[Monochrome corrections](#check-local-contrast-on-zr-monochrome),
all six public frames passed the three gates in each treatment against
repeat-matched Lightroom Classic 16.1 exports (process 15.4). Each row
averages six frames of 24,385,536 pixels. The p95 column averages
the per-frame percentiles.

| Controlled treatment | Passes | Mean ΔE00 | Average p95 ΔE00 | Mean Y SSIM |
| --- | ---: | ---: | ---: | ---: |
| Neutral | 6/6 | 0.78652 | 2.20717 | 0.997820 |
| Adobe Color | 6/6 | 0.86272 | 2.48106 | 0.997652 |
| Adobe Monochrome | 6/6 | 0.63085 | 1.87583 | 0.995172 |

These are repeat comparisons on known scenes from one zoom lens. They
do not add scenes to the earlier offline totals or measure the app.
To exercise the optional CLI tests in `Scripts/test_reference_render.py`,
set `RENDER_PAIRS`, `ZR_NEF`, `ZR_DCP`, `ZR_COLOR_XMP` and `ZR_MONO_XMP`.
`ZR_SAMPLES` selects the directory containing `ZR-HEstar.NEF` for rejection
testing. `Q3_DCP` enables the mismatched-profile check.

#### Check ZR shadow colour at ISO 100

At 0 EV the desktop TIFF export and RenderPairs apply the same Adobe
Color correction. Near black, extend the influence of the first
neutral node using the saturation in gamma 1.8 ProPhoto. Fade the
extra weight over the first saturation interval and half the first
value interval as the signal approaches zero. When saturation changes,
preserve the midpoint of the RGB range before tone mapping. Keeping the
peak fixed made some already bright shadows lighter.

The 3 × 3 colour detail pass restores weak differences between axial
neighbours. Larger chroma differences receive a bounded pull towards
the local mean. The extra detail fades from L* 32 to 42. Extending
it through the midtones added 28 missed profile changes and recovered
only nine. A neutral centre keeps its original colour.

Compare the same six ISO 100 lossless NEFs against repeat-matched
Lightroom Classic 16.1 exports, process 15.4. Each frame has 24,385,536
pixels. The rows average the six frame scores, including the per-frame
percentiles. All six frames improved on each measure and passed before
and after. All 54 required and 462 supplementary tiles aligned at
zero displacement. Endpoint disagreement counts stayed fixed.

| Adobe Color | Mean ΔE00 | Average p95 ΔE00 | Linear Y SSIM | Linear Y RMSE |
| --- | ---: | ---: | ---: | ---: |
| Before | 0.862578 | 2.481040 | 0.997655 | 0.003855 |
| After | 0.844227 | 2.414750 | 0.997664 | 0.003851 |

Across 292,565,952 adjacent pixel pairs, missed colour transitions
fell from 352,161 to 346,081, reversed transitions from 1,058,361
to 1,042,936 and spurious transitions from 425,548 to 401,600.
[Change from neutral](reference-rendering.md#measure-the-change-from-neutral)
improved from 0.472951 to 0.434437 Lab RMS. Of 106,469,232 strong
profile changes, reversals fell from 5,405 to 1,529. The same 274
changes were missed. Of the reversals, 3,893 were corrected and 17
were new.

Some local errors increased. Across six brightness bands per frame,
251 of 288 gradient measurements improved, 16 tied and 21 worsened.
The largest count increase was 91 reversed colour transitions in
one band.

All six scenes informed the tuning. They share a shoot and zoom lens.
Keep independent shoots, other ISOs and other lenses open. Untouched
import, neutral and Adobe Monochrome use separate paths.

#### Compare Nikon ZR at +1 EV

Append `--perturbed` to the controlled command. Use a new path for
each TIFF. The flag is unavailable on `--zr-import`.

```sh
Scripts/zig.sh render -- --zr-sdr "$raw" "$dcp" "$neutral_out" --perturbed
Scripts/zig.sh render -- --zr-sdr "$raw" "$dcp" "$color_out" "$color_xmp" --perturbed
Scripts/zig.sh render -- --zr-sdr "$raw" "$dcp" "$mono_out" "$mono_xmp" --perturbed
```

The comparison doubles scene gain after accounting for the NEF baseline
and DCP offset. Only highlight curve selection stops at the largest
measured peak gain of four. Both exposures use the same sensor black,
shading, lens correction and interpolation. Monochrome still omits
the profile's +8 Clarity. This is an offline test of six public ISO 100
frames with one zoom lens. The desktop renderer is unchanged.

We exported the same six files twice in the same order with
[`--look-plus-one`](reference-rendering.md#check-adobe-color-and-adobe-monochrome-together)
in Lightroom Classic 16.1 (build 202612111216, process 15.4).
Each Adobe profile repeated exactly within each run. Camera settings
and readbacks were identical between runs. Both Adobe profiles matched
pixel for pixel on five frames across runs. On the first frame,
4,332,612 Adobe Color pixels and 1,987,019 Adobe Monochrome pixels
differed. Both runs passed separately for each profile on that frame.
Count it once.

The following results predate the [Color shadow correction at +1 EV](#check-zr-shadow-colour-at-plus-one-ev) and the [ISO 100 Monochrome correction](#check-local-contrast-on-zr-monochrome).
Each row averages per-frame scores, including the per-frame p95.
Each comparison covers 24,385,536 pixels. All 9 required and 77
additional alignment tiles matched.

| +1 EV comparison | Passed / scored | Mean ΔE00 | Average p95 ΔE00 | Linear Y SSIM |
|---|---:|---:|---:|---:|
| Adobe Color, first run | 6/6 | 0.773535 | 2.335539 | 0.998384 |
| Adobe Color, second run | 6/6 | 0.773507 | 2.335533 | 0.998385 |
| Adobe Monochrome, first run | 6/6 | 0.638938 | 2.306049 | 0.995578 |
| Adobe Monochrome, second run | 6/6 | 0.638879 | 2.306027 | 0.995579 |
| Neutral, same sequence | 5/5 | 0.732346 | 2.077678 | 0.998346 |
| Neutral, separate run without Looks | 3/3 | 0.713938 | 2.084852 | 0.998526 |

The neutral sequence exports +1 EV once, then resets to zero for its
repeat. Compare the two `perturbed` exports across runs. We excluded
one unstable neutral pair from the identical sequences and three when
comparing the first run with a separate neutral-only sequence. The two
neutral sets overlap. Neither supplies six stable pairs.

For a control we kept +1 EV and selected the zero-exposure highlight
curve. Selecting the curve at the lifted exposure lowered mean ΔE00
on every Adobe comparison in the first run. White clipping disagreements
fell from 1,880,445 to 150,179 for Adobe Color and from 1,838,905 to
119,938 for Adobe Monochrome, each over 146,313,216 pixels. The lifted
curve also recovered the one additional alignment tile missed by the
control in each profile. Across 292,565,952 neighbouring pairs per
profile, Adobe Color missed 55,972 fewer brightness changes and 3,081
more colour changes. Monochrome mean Y SSIM fell from 0.995580 to
0.995578. All 24 Silvergrain outputs for zero exposure and untouched
import stayed pixel-identical to the previous version.

We also checked what each profile changed relative to neutral on the
five frames that matched between full runs. Each row pools 121,927,680
pixels. The residual measures the RMS difference between Silvergrain's
profile change and Lightroom's change. The control and lifted curves
both use +1 EV scene gain.

| Change from neutral | Units | Lightroom RMS change | Control RMS residual | Lifted RMS residual |
|---|---|---:|---:|---:|
| Adobe Color | Lab vector length | 2.283369 | 0.389306 | 0.340672 |
| Adobe Monochrome | L* | 2.219604 | 0.910561 | 0.909703 |

The final Monochrome score hides some local differences. Among
72,864,411 pixels where Lightroom changed lightness by more than one
L* unit, Silvergrain moved 1,946,093 in the opposite direction and
changed 1,254,185 by less than 0.25 L*. These counts can overlap.

#### Check ZR shadow colour at plus one EV

The offline Adobe Color comparison on lossless ISO 100 NEFs uses the
[zero-exposure correction](#check-zr-shadow-colour-at-iso-100) with
two extra fades. At +1 EV the same value comes from half the sensor
signal. Ramp up the Look correction between 0.025 and 0.05, where
the original near-black fade ends before and after the lift. Fade in
the extra detail between L* 16 and 24. Desktop export stays at 0 EV.

All six frames passed before and after against both Lightroom runs.
Each row averages the six frame metrics from the first run. All six
improved on each measure, as did the alternate first frame from the
second run. Clipping disagreement counts stayed fixed.

| +1 EV Adobe Color | Mean ΔE00 | Average p95 ΔE00 | Linear Y SSIM | Linear Y RMSE |
| --- | ---: | ---: | ---: | ---: |
| Before | 0.773535 | 2.335539 | 0.998384 | 0.004821 |
| After | 0.769614 | 2.320223 | 0.998387 | 0.004820 |

Over 292,565,952 adjacent pairs, missed colour transitions fell from
323,785 to 322,106, reversed from 1,102,845 to 1,099,242 and spurious
from 368,022 to 364,910. Across brightness bands 187 of 288 gradient
measures improved, 74 tied and 27 worsened. The largest count increase
was 13 missed colour transitions in one band.

On the five stable neutral pairs the Adobe Color change residual fell
from 0.340672 to 0.330590 Lab RMS. Among 95,180,046 strong changes,
reversals fell from 2,844 to 1,618. The same 262 changes were missed.

Four frames also shared identical Lightroom neutral pixels at 0 EV
between the two exposure studies. Compare the change from neutral at
+1 EV minus the change from neutral at 0 EV. Across 97,542,144 pixels
the residual fell from 0.526284 to 0.523958 Lab RMS. Applying the full
0 EV correction at both exposures increased missed changes from 1,959
to 2,152. With the fades the count was 1,960. The additional miss was
already reversed. One blue code moved it closer to Lightroom while
reducing the predicted change from 0.25238 to 0.24999 Lab units,
just below the 0.25 cutoff. Reversals fell from 29,513 to 29,274.
These Color references come from separate batches and all six scenes
informed tuning.

#### Check local contrast on ZR Monochrome

The controlled `--zr-sdr` command applies this correction to lossless
ISO 100 NEFs with the Monochrome Look at 0 and +1 EV. It also runs in the desktop Monochrome TIFF export. Neutral, Adobe Color
and untouched import remain unchanged.
Other ISO values and missing ISO metadata keep the previous rendering.

From equal-channel ProPhoto RGB16, compute a full-frame L\* pyramid.
Use its signed contrast before the replay experiment's lightness
weighting. Taper the gain in deep shadows and from L\* 64 to 88.
Estimate fine detail separately from axial and diagonal neighbours
in the original image. Restore weak differences in textured areas
using the separation in linear Y, with more gain in shadows.
Round once after both adjustments and preserve the original black
and white masks. This approximates the measured profile effect.
The command still omits Lightroom's +8 Clarity control.

We repeated the six public frames above at each exposure with the
same Lightroom Classic 16.1, process 15.4 references. We chose the
initial settings on two scenes. The other four exposed a rise in
linear Y RMSE on one frame and more missed edges on another. We
rejected that version, tapered the highlights earlier and extended
weak detail recovery beyond shadows. All six scenes therefore informed
the final choice. Validation on independent shoots remains open.

Each row averages six frame scores over 146,313,216 pixels. The p95
is the mean of the six percentiles. All twelve comparisons passed
before and after, including all 9 required and 77 supplementary
alignment tiles per pair. Each improved on all four measures below.

| EV | Detail | Mean ΔE00 | Average p95 ΔE00 | Linear Y SSIM | Linear Y RMSE |
|---:|---|---:|---:|---:|---:|
| 0 | Before | 0.630854 | 1.875828 | 0.995172 | 0.008382 |
| 0 | After | 0.398113 | 1.206975 | 0.997577 | 0.006711 |
| +1 | Before | 0.638938 | 2.306049 | 0.995578 | 0.010733 |
| +1 | After | 0.384182 | 1.243039 | 0.997660 | 0.008505 |

The +1 EV rows use the first batch. The frame that differed in the
second batch also improved there, reaching mean ΔE00 0.364972,
p95 1.125189 and Y SSIM 0.997618. Count that exposure once.
Across the five repeatable +1 EV neutral pairs above, the profile
change residual fell from 0.909703 to 0.586589 L\* RMS. Of 72,864,411
strong Lightroom changes, opposite directions fell from 1,946,093 to
345,831 and missed changes from 1,254,185 to 369,145.

Each frame had fewer missed, reversed and spurious edges and lower
mean absolute gradient error across 48,760,992 neighbouring pairs.
Across 1,135,106 right and down pairs in flat areas (3 × 3 reference
Y range below 0.00025), mean absolute gradient error fell from
0.00003931 to 0.00003481. It fell on every frame.
We also averaged linear Y in non-overlapping square blocks with
sides of 2, 4, 8, 16 and 32 pixels. On all twelve comparisons at
each scale, mean absolute error and RMSE fell and Y SSIM rose.

Some local errors increased. In six brightness bands per frame,
257 of 288 gradient checks improved, one tied and 30 worsened. On
an 8 × 8 grid per frame, mean ΔE00 rose in 64 of 768 regions, p95
rose in 55 and Y SSIM fell in 47. The largest regional increases
were 0.142 in mean ΔE00 and 0.704 in p95. The largest Y SSIM loss
was 0.000888.

### Compare an untouched ZR import from the original

For the same lossless inputs as the [controlled ZR command](#render-a-nikon-zr-sdr-comparison),
pass Adobe Color and a new output path. The renderer reads ISO from EXIF.

```sh
Scripts/zig.sh render -- --zr-import "$raw" "$dcp" .build/zr-import.tif "$color_xmp"
```

This selects the [shadow-protected detail experiment](#protect-shadows-on-lossless-zr-imports).
It applies half the estimated scene black offset, filters scene colour
and develops the plain and detailed camera data separately. After the Look,
it blends the two RGB16 results using the darkest pixel in each 7×7 window.
Sharpening adjusts lightness while retaining the blended chroma.
At ISO 100 a final pass reduces one-pixel overshoot and corrects alternating
horizontal and vertical colour differences. It fades out on flat areas and
highlights. It skips pixels where the centre or an immediate axial neighbour
is at or below 50 L*. A pixel keeps its original RGB16 codes if any channel
was or would become black or saturated.

All six public ISO 100 NEFs passed before and after the final pass.
Each frame contributes equally to the averages. The last row counts
pixels across all six full-size exports.

| Adobe Color import | Before | After |
| --- | ---: | ---: |
| Average mean ΔE00 | 0.77354 | 0.77131 |
| Average p95 ΔE00 | 2.32083 | 2.31221 |
| Highest p95 ΔE00 | 2.99879 | 2.98600 |
| Average linear Y SSIM | 0.997464 | 0.997484 |
| Average linear Y RMSE | 0.005567 | 0.005549 |
| Pixels at ΔE00 ≥ 3 out of 146,313,216 | 3,440,349 | 3,394,987 |

Lightroom Classic 16.1 produced matching repeats within each batch.
Five frames also had a second repeatable result in other batches.
All five measures improved on every frame against both sets of
available targets. The highest alternate p95 fell from 2.99888 to
2.98603, still close to the strict limit of 3. Of the 288 luminance
and colour gradient checks on the primary references, 48 improved
and 240 tied. All six scenes came from one shoot with one zoom lens
and were used to tune the correction. This comparison only covers
`--zr-import`, shared by the desktop Adobe Color with Import Detail export.
The controlled profiles are separate.

### Compare a reduced Nikon ZR import preview

[The offline ZR comparison](../Scripts/zr_preview.py) measures upright
ISO 100 lossless NEFs at 2048 × 1366. It leaves Develop, cached previews
and exports unchanged. Use the local Nikon ZR Adobe Standard DCP, the
Adobe Color XMP and two independent full-size ProPhoto RGB16 TIFFs from
the same untouched Lightroom import. Verify the treatment and As Shot
white balance in the [capture readback](reference-rendering.md).

The [renderer](../Zig/zr_preview.zig) reconstructs camera RGB and applies
the lens correction at full resolution. It averages the corrected camera
samples over each preview pixel before highlight recovery and the profile.
This avoids full-size profile processing. It retains the import black
adjustment and skips sharpening and detail filters designed for the
sensor grid. Reducing the Bayer mosaic before reconstruction left colour
fringes on textured regions in the two development frames.

Run the control with the comparison environment. Training and calibrated
scoring use the [local MLX environment](#calibrate-an-offline-q3-import-replay).
Choose a new weights path. Keep originals, profiles, references and
weights local. Use different originals for training and evaluation.

```sh
python Scripts/zr_preview.py score "$dcp" "$color" "$nef" "$ref" "$repeat"
python Scripts/zr_preview.py train "$dcp" "$color" "$weights" \
  --pair "$first" "$first_ref" "$first_repeat" \
  --pair "$second" "$second_ref" "$second_repeat"
python Scripts/zr_preview.py score "$dcp" "$color" "$nef" "$ref" "$repeat" --weights "$weights"
```

The [optional correction](../Scripts/zr_residual.py) estimates a local
D50 Lab change from lightness, colour and detail at two scales. It
preserves channel endpoints. The reference averages full-size Lightroom
pixels in linear ProPhoto RGB. Scoring checks both the control and the
corrected image for alignment. Exit 0 requires all nine tiles at zero
displacement, mean ΔE00 below 1, p95 below 3 and linear Y SSIM above
0.99. Exit 1 indicates a threshold miss and 2 an input or registration
failure.

Six public NEFs from one shoot had matching Lightroom Classic 16.1
repeats. We fitted the correction on two frames and froze it before
scoring the other four. All six had informed earlier full-size renderer
work. The table reports only the four frames excluded from this fit.

| 2048 × 1366, four frames | Control | Calibrated |
| --- | ---: | ---: |
| Preview passes | 2 | 4 |
| Average mean ΔE00 | 0.95026 | 0.57816 |
| Highest frame p95 ΔE00 | 2.88855 | 1.66696 |
| Lowest frame linear Y SSIM | 0.99037 | 0.99847 |
| Pixels at ΔE00 ≥ 3 out of 11,190,272 | 306,240 | 50,593 |

Both fit frames passed after calibration. All 54 standard and 462
additional dense tiles across the six frames aligned before and after.
This comparison covers one lens and one shoot. Independent shoots and
interactive display latency remain unverified.

### Replay the projected ZR lens map

The earlier ZR shading comparison used the direct NEF polynomial. The current offline renderer shares [the app’s lens projection](reference-rendering.md#nikon-zr-lens-alignment) and samples the full camera RGB buffer with cubic interpolation. The optional vignette gain still uses the native green source radius. For a matching lossless ZR conversion, `--reference-dng` supplies calibration, the baseline and white level. The original NEF supplies the lens geometry. The app needs no conversion.

For the six upright frames below, black was 1008, native white 16383, DNG white 15892 and baseline +0.25 EV. The renderer rounds shaded camera values to RGB16 before scaling them by (16383 − 1008) / (15892 − 1008) and rounding again. This precedes colour filtering and highlight recovery. The original sensor values stay intact. Use a conversion of the exact same exposure, with no other input substitutions.

```sh
LIBRAW_ROOT="$PWD/.build/LibRaw" Scripts/profile-probe.sh "$raw" "$dcp" auto --output "$frame" --dht-dcb
"$py" Scripts/profile_render.py "$frame" "$dcp" "$out" --reference-dng "$converted" \
  --lens-source "$raw" --nikon-vignette --measured-tone "$ramp" --prophoto-reference "$neutral" \
  --cross-chroma --green-detail --patch-shoulder --early-shoulder --recover-green
"$py" Scripts/reference_score.py "$out" "$neutral" "$repeat"
```

Use fresh output files and the corresponding reference pair for each treatment. Controlled Adobe Color adds `--enhanced-profile "$look"`. Untouched import also adds [both detail simulations](#compare-untouched-import-detail). These are offline profile comparisons on one zoom lens at 24,385,536 pixels per frame. Each metric averages per-frame scores. All 17 Lightroom pairs repeated exactly and all 153 coarse and 1,309 dense tiles aligned at zero.

| Treatment | Frames passing | Mean ΔE00 | Mean p95 ΔE00 | Mean Y SSIM |
|---|---:|---:|---:|---:|
| Neutral | 1/6 | 1.158 | 3.407 | 0.99689 |
| Adobe Color | 0/5 | 1.282 | 3.752 | 0.99636 |
| Untouched import | 1/6 | 1.137 | 3.281 | 0.99193 |

The same frame passed neutral (0.99859 mean ΔE00) and untouched import (0.94619). Its Adobe Color mean was 1.06963. The original development exposure had no separate Adobe Color pair. All six still miss the Apple RAW colour targets.

### Directional interpolation on lossless ZR files

Use the same inputs as [the projected ZR comparison](#replay-the-projected-zr-lens-map) and new output paths. This experiment changes the offline decoder only. Develop and JPEG export still use Apple RAW.

```sh
LIBRAW_ROOT="$PWD/.build/LibRaw" Scripts/profile-probe.sh "$raw" "$dcp" auto --output "$frame" --zr-directional
"$py" Scripts/profile_render.py "$frame" "$dcp" "$out" --reference-dng "$converted" \
  --lens-source "$raw" --nikon-vignette --measured-tone "$ramp" --prophoto-reference "$neutral" \
  --patch-shoulder --early-shoulder --recover-green
"$py" Scripts/reference_score.py "$out" "$neutral" "$repeat"
```

LibRaw unpacks the original NEF without interpolating it. The probe accepts only the tested upright, full-size 6064 × 4040 lossless RGGB layout, with black 1008 and white 16383. It checks every measured site before and after using the [Zig Bayer interpolator](../Zig/bayer.zig) for the missing channels. A separate 6048 × 4032 crop and lens correction follow. The camera buffer retains the original white level until the matched conversion sets the reference scale. HE★ and converted DNG inputs do not qualify for this mode.

On the five additional neutral frames, disabling both camera filters alone dropped DHT/DCB from 1/5 to 0/5 passes. With directional interpolation, 2/5 passed with the filters and 4/5 without. Omit `--cross-chroma` and `--green-detail` for the directional comparison. Keep the same local profile, tone, lens, black and highlight settings in both arms.

The [first directional test](https://github.com/paulbalaji/silvergrain/commit/9a2236f1e1d4c8b3d5682cdebe9e3517c2009110) included the original frame. These are equal-weight averages of 24,385,536-pixel comparisons on a single zoom lens. The previous column in each pair uses DHT/DCB with the filters. Every mean and p95 colour error decreased and every luminance SSIM increased. All 17 directional outputs repeated exactly in RGB16. All 153 required and 1,309 additional registration tiles aligned at zero displacement.

| Treatment | Passed before | Passed after | Mean ΔE00 before | Mean ΔE00 after | Mean p95 ΔE00 before | Mean p95 ΔE00 after | Y SSIM before | Y SSIM after |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| Neutral | 1/6 | 5/6 | 1.158 | 0.903 | 3.407 | 2.659 | 0.99689 | 0.99761 |
| Adobe Color | 0/5 | 2/5 | 1.282 | 1.005 | 3.752 | 2.938 | 0.99636 | 0.99715 |
| Untouched import | 1/6 | 3/6 | 1.137 | 1.031 | 3.281 | 2.945 | 0.99193 | 0.99255 |

The remaining neutral miss measured 1.053 mean and 3.471 p95 ΔE00. Another frame passed narrowly at 0.997 mean. Neutral white endpoint disagreements fell from 17,449 to 16,530 across 146,313,216 pixels, including one frame with two more disagreements. Check another lens and lighting conditions before generalising.

### Green detail at edges

The [directional Bayer method](../Zig/bayer.zig) treats the estimated colour curvature differently on a ramp and at a step. On a smooth quadratic, the measured colour samples at distance two have four times the curvature contribution of the green pair at distance one. After compensating for camera neutral, subtract one quarter of the difference between the outer colour mean and the centre. Increase this to one half as contrast across the perpendicular green pair rises. Use the absolute difference divided by the black-subtracted sum, with a one-code floor and a maximum of one. The existing noise, border and saturation guards still apply.

On 1,746 generated charts, the 1,164 axial and 45° cases retained the same metrics. On sharp oblique grey edges, alternating colour error fell from 2.720 to 2.664 percentage points of balanced linear white. Always using one quarter increased it to 2.775. The contrast adjustment still increased that error on oblique clipped edges from 3.327 to 3.376 and on oblique green and magenta edges from 7.324 to 7.390. These are synthetic edge measurements.

Separately, the [highlight recovery filter](../Zig/profile_headroom.zig) now includes green when deciding whether adjacent pixels can contribute to the estimate. A saturated green pixel with tiny, equal red and blue samples used to borrow highlight detail from white neighbours. On synthetic tests with four clipped neighbours and 192 green levels, changing red and blue from zero to one camera code caused a jump of up to 3.933 ΔE00 across six local profiles. The largest jump after the change was 0.0021. This checks continuity, independent of any Lightroom reference.

The next test kept the measured response and changed only the green interpolation and highlight handling from the first directional test. Each frame has equal weight. All 13 neutral and 12 Adobe Color comparisons improved in both mean and p95 ΔE00. The extra Nikon Adobe Color pass is marginal at 0.99977 mean. On untouched imports, mean colour error improved on 11 of 13 frames but luminance SSIM fell slightly on all 13. Check the interaction with sharpening before changing any import defaults.

| Camera and treatment | Passed before | Passed after | Mean ΔE00 before | Mean ΔE00 after | Mean p95 ΔE00 before | Mean p95 ΔE00 after | Y SSIM before | Y SSIM after |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| Q3 neutral | 5/7 | 5/7 | 0.821 | 0.811 | 2.427 | 2.377 | 0.99912 | 0.99914 |
| Q3 Adobe Color | 5/7 | 5/7 | 0.908 | 0.897 | 2.735 | 2.686 | 0.99909 | 0.99911 |
| Q3 untouched | 3/7 | 3/7 | 1.087 | 1.084 | 2.934 | 2.917 | 0.99567 | 0.99563 |
| ZR neutral | 5/6 | 5/6 | 0.903 | 0.890 | 2.659 | 2.606 | 0.99761 | 0.99763 |
| ZR Adobe Color | 2/5 | 3/5 | 1.005 | 0.992 | 2.938 | 2.885 | 0.99715 | 0.99718 |
| ZR untouched | 3/6 | 3/6 | 1.031 | 1.027 | 2.945 | 2.928 | 0.99255 | 0.99252 |

### Directional interpolation on the Ricoh GR III

Use an upright, full-size GR III mosaic DNG and a matching local profile. Set the paths as in [the camera comparison](#compare-the-additional-cameras). Develop and JPEG export still use Apple RAW.

```sh
LIBRAW_ROOT="$PWD/.build/LibRaw" Scripts/profile-probe.sh "$raw" "$dcp" auto --output "$frame" --gr3-directional
"$py" Scripts/profile_render.py "$frame" "$dcp" "$out" --reference-dng "$raw" \
  --linear-gain --auto-black --measured-tone "$ramp" --prophoto-reference "$neutral"
"$py" Scripts/reference_score.py "$out" "$neutral" "$repeat"
```

The probe checks the lossless DNG decoder, RGGB layout, orientation, margins, crop and sensor levels. The 6020 × 4024 active area starts at (58, 28) in a 6112 × 4064 mosaic. Zig uses black 64 and white 16314. The test file had one 14-bit sample above white. The probe caps it for interpolation only. All 24,224,480 scaled photosites matched LibRaw exactly. Set `GR3_DNG` to the input file and `LIBRAW_ROOT` to the pinned build to run the optional measured-site test in `Scripts/test_profile_probe.py`.

The previous arm uses DHT/DCB with cross chroma and green detail. The directional arm omits both filters. Both arms use the same measured tone, camera profile and black estimation. For untouched import, add the Adobe Color Look, use the import ICC and apply [both detail stages](#compare-untouched-import-detail). Each comparison below uses the same single 24 MP scene. All nine required and 77 additional tiles aligned exactly.

| Treatment | Passed before | Passed after | Mean ΔE00 before | Mean ΔE00 after | p95 ΔE00 before | p95 ΔE00 after | Y SSIM before | Y SSIM after |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| Neutral | 0/1 | 1/1 | 1.155 | 0.739 | 3.374 | 2.358 | 0.99749 | 0.99860 |
| Untouched import | 0/1 | 0/1 | 1.086 | 1.027 | 2.987 | 2.752 | 0.98933 | 0.98958 |

With the filters retained, directional interpolation also passed neutral using the fitted response at 0.866 mean and 2.603 p95. With the filters off, both tone choices repeated exactly in RGB16 for each treatment. Black endpoint disagreements increased by 1,092 pixels on neutral and 1,215 on import with the measured response. White disagreements stayed at one and two respectively. Test independent scenes, especially deep shadows, before drawing camera-wide conclusions.

### Compare an untouched iPhone 18 Pro import

For a [public linear DNG](reference-rendering.md#compare-iphone-18-pro-linear-dngs)
set `pair` to the completed capture and choose a fresh TIFF path. The
renderer needs only the original DNG. The two untouched Lightroom TIFFs
are inputs to the scorer.

```sh
frame=Frame001
out="$frame-import.tif"
Scripts/zig.sh render -- --iphone-import "$pair/inputs/$frame.DNG" "$out"
python3 Scripts/reference_score.py "$out" "$pair/imported/$frame.tif" \
  "$pair/imported_repeat/$frame.tif" --gradients
```

This test targets the Apple Embedded Color Profile and Apple ProRaw Look
that Lightroom Classic 16.1 selected at import, with sharpening 50 and
colour noise reduction 25. Use `--iphone-sdr` below for the controlled
Adobe profiles and +1 EV.

In the app, select one supported original and choose **File → Export
Unedited ProRAW TIFF…**. This runs the same embedded-profile renderer.
It ignores all Develop settings and requires a new TIFF path. The app
verifies the selected original against its catalogue digest. Develop
and JPEG export continue to use Apple RAW.

The Zig path accepts the measured 48 MP rear-camera layout with
orientation 6. It recovers the as-shot white from AnalogBalance and
the two embedded colour matrices. After baseline exposure, it samples
the [DNG 1.6 ProfileGainTableMap](https://www.paulbourke.net/dataformats/dng/dng_spec_1_6_0_0.pdf#page=70)
in sensor coordinates using linear ProPhoto RGB. The map has 12 rows,
16 columns and 257 gains per site. RGB can exceed one until after gain.
The renderer subtracts 0.005, divides by 0.995 and compresses the last
4% of the range by up to 0.002 before applying the embedded 257-point
tone curve. It sharpens fine texture less in shadows than in midtones.
After sharpening, it compares each pixel’s colour with its four nearest
neighbours. In midtones it smooths changes in hue more than changes in
saturation. It skips the preview and semantic mask.
Unsupported tables or curves fail without a fallback.

We tested one development scene per lens. The default Apple RAW path
missed all three import targets. Unedited ProRAW TIFF export passed all
three and matched RenderPairs exactly, including on edited photos.
Each 6048 × 8064 ProPhoto RGB16 render repeated exactly. All 27
required tiles and 231 additional tiles aligned at zero displacement.

| Rear camera | Apple RAW mean ΔE00 | ProRAW TIFF mean ΔE00 | Apple RAW p95 ΔE00 | ProRAW TIFF p95 ΔE00 | Apple RAW Y SSIM | ProRAW TIFF Y SSIM |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Main | 1.74554 | 0.69010 | 3.30584 | 2.15385 | 0.98709 | 0.99708 |
| Ultra wide | 1.91247 | 0.42489 | 3.00712 | 1.19686 | 0.99151 | 0.99792 |
| Telephoto | 1.03140 | 0.50739 | 2.56512 | 1.35291 | 0.98942 | 0.99812 |

Pixels with ΔE00 ≥ 3 fell from 6,806,933 to 1,448,525 of 146,313,216.
Of 292,584,096 adjacent pixel pairs, Apple RAW produced 287,882 false
colour edges. The embedded renderer produced 284,427, down from 319,526
with its previous detail filter. All three frames improved on mean and
p95 ΔE00, Y SSIM, Y RMSE and the count of pixels with ΔE00 ≥ 3 against
that filter. The new filter also reduced missed, reversed and false
edges in both brightness and colour on each frame.

The fitted offsets and detail filter still need independent scenes.
Compared with the previous filter, eight of 144 gradient checks across
six brightness bands got worse. Fine colour edges were slightly weaker
on all three frames. Telephoto missed 102 of 1,048,568 strong colour
edges between 4 × 4 blocks, up from 98. It still had 3,061 more false
colour edges and 1,866 more reversed colour edges than Apple RAW. White clipping
disagreements fell from 35,210 to 6,467 pixels on ultra wide but rose
from 3,419 to 4,158 on main and from zero to 139 on telephoto.

### Render an iPhone 18 Pro SDR comparison

Use the three [public rear-camera controls](reference-rendering.md#compare-iphone-18-pro-linear-dngs)
and a [paired capture](reference-rendering.md#check-adobe-color-and-adobe-monochrome-together)
with explicit `--color` and `--monochrome` for scoring. Set
`pair` to the completed capture. For each frame set `dcp` to its
installed Adobe Standard DCP. The three model names start with
`iPhone19,2` and end in `back camera`, `back ultra wide camera` and
`back telephoto camera` respectively. Set `color_xmp` and `mono_xmp`
to the local Adobe profiles used for capture.

The native comparison reads the original DNG and local profiles directly.
It requires no Lightroom export or Python decoder to render. Use new
TIFF paths for each frame.

```sh
frame=Frame001
raw="$pair/inputs/$frame.DNG"
Scripts/zig.sh render -- --iphone-sdr "$raw" "$dcp" neutral.tif
Scripts/zig.sh render -- --iphone-sdr "$raw" "$dcp" color.tif "$color_xmp"
Scripts/zig.sh render -- --iphone-sdr "$raw" "$dcp" mono.tif "$mono_xmp"
```

The Zig decoder handles the measured big-endian DNG 1.6 layout with
48 interleaved lossless JPEG tiles, predictor 7 and orientation 6.
It skips the preview and mask. Native Monochrome now
[approximates +8 Clarity](#check-iphone-monochrome-contrast) at 0 and +1 EV.
For the Python comparisons below, append `--replay-source` to the
Monochrome command before any `--perturbed` flag. This omits local
contrast and retains the earlier matching projection. Leave neutral
and Adobe Color unchanged.

To cross-check using the comparison environment, install a lossless
JPEG decoder and supply the matching reference TIFF.

```sh
py=.build/metrics-env/bin/python
"$py" -m pip install --only-binary=:all: imagecodecs
frame=Frame001
"$py" Scripts/profile_render.py --iphone-dng "$pair/inputs/$frame.DNG" "$dcp" \
  .build/phone-color.tif --auto-black --fitted-tone --enhanced-profile "$color_xmp" \
  --prophoto-reference "$pair/look/$frame.tif"
"$py" Scripts/reference_score.py .build/phone-color.tif "$pair/look/$frame.tif" \
  "$pair/look_repeat/$frame.tif" --gradients
```

For neutral, omit `--enhanced-profile` and use `neutral` and `repeat`.
For Monochrome, replace it with `--monochrome-profile "$mono_xmp"`
and use `mono` and `mono_repeat`. Use a new output file each time.
The reference provides the Python renderer with the output ICC profile
and dimensions.

The three DNGs have a full-size JPEG preview, a tiled 10-bit linear
RGB image and a separate mask. The reader selects the linear image,
applies the 1,024-entry linearization table once and turns orientation 6
upright. All 438,939,648 camera channel values matched LibRaw before
rotation. The controlled Adobe path omits the Apple profile tone curve,
gain table and mask.

All three files report a neutral of (1, 1, 1). Treating this as an
Adobe camera neutral missed on every sampled colour comparison. The
renderer removes AnalogBalance from that white, solves for the scene
illuminant with the two embedded colour matrices, then projects it
through the matching DCP matrices and restores AnalogBalance. The
estimated temperatures were 5,333 K, 5,161 K and 5,335 K in camera
order. The renderer uses each file’s baseline exposure, automatic black
estimate and fitted SDR response. The [current highlight comparison](#compare-iphone-highlight-compression-at-both-exposures)
covers Adobe Standard and Adobe Color at 0 and +1 EV. The earlier
0 EV comparison below used a fixed shoulder with a knee at 0.5.
Where the gain-dependent curve with a knee at 0.25 was darker,
the renderer blended halfway toward it. Monochrome keeps the fixed
shoulder, as does the separate neutral
input to the [paired Monochrome replay](reference-rendering.md#check-the-native-iphone-monochrome-baseline).

Each row covers 48,771,072 pixels. All 81 required and 693 additional
registration tiles matched at zero displacement. The nine renders
repeated exactly in RGB16.

| Rear camera | Controlled profile | Mean ΔE00 | p95 ΔE00 | Linear Y SSIM |
| --- | --- | ---: | ---: | ---: |
| Main | Neutral | 0.423400 | 0.821620 | 0.999502 |
| Main | Adobe Color | 0.452338 | 0.888457 | 0.999437 |
| Main | Adobe Monochrome | 0.817107 | 1.857274 | 0.997108 |
| Ultra wide | Neutral | 0.494413 | 0.840273 | 0.999417 |
| Ultra wide | Adobe Color | 0.531992 | 0.856743 | 0.999315 |
| Ultra wide | Adobe Monochrome | 0.627086 | 1.357853 | 0.998255 |
| Telephoto | Neutral | 0.336224 | 0.730314 | 0.999593 |
| Telephoto | Adobe Color | 0.384984 | 0.844628 | 0.999568 |
| Telephoto | Adobe Monochrome | 0.753159 | 1.444075 | 0.996272 |

At 0 EV, Adobe Color also extends the influence of the zero-saturation
node near black. The linear Look table gives this node too little
weight on these three files. Estimate its additional weight from
saturation in gamma 1.8 ProPhoto, then apply 11/16 of the difference
to hue and saturation only. Fade in between linear peaks 0.01 and
0.025. Reduce the extra hue rotation within 12.5° of the steep
transition centred at 185°. The correction vanishes at a linear peak
of 1/15. Applying the same correction at +1 EV added false edges
on Main. The [+1 EV comparison](#compare-both-iphone-profiles-at-1-ev)
uses a smaller adjustment.

Against the fixed shoulder and original Look, all six neutral and
Color frames improved mean and p95 ΔE00, linear Y SSIM and Y RMSE.
Pixels at ΔE00 ≥ 3 fell from 31,602 to 39, all in neutral. All six
kept their black and white masks. Of 288 brightness-band gradient
checks, 140 improved and 147 tied. Ultra wide neutral Y gradient MAE
rose by less than 3 × 10⁻¹¹ in the 1/16 to 1/8 band.

With the highlight curve held fixed, the Color adjustment alone cut
pixels at ΔE00 ≥ 3 from 31,106 to zero. No band gained missed, false
or reversed edges. Telephoto Y gradient MAE rose by 9.15 × 10⁻⁹ in
the brightest band. All three files informed the fit. Check a new
shoot before drawing conclusions about other scenes.

The first neutral prototype disagreed with Lightroom about white
clipping on 945,770 main-camera pixels. Highlight compression reduced
that count to 3,434. The app still had 1,580 fewer disagreements on
neutral and 1,575 fewer on Monochrome. Compared with the app across
the six neutral and Monochrome pairs, 205 gradient checks improved,
81 tied and two worsened. Both misses were extra luminance edges on
the main-camera Monochrome frame. A further fade to white reduced its
clipping disagreement but added false edges. We dropped that change.

These are development frames from one review. Test other orientations,
light sources and exposure levels before changing the desktop renderer.
The comparison covers controlled SDR only. The default Apple ProRaw
import, mosaic files and Develop edits remain separate.

#### Check iPhone Monochrome contrast

The iPhone profile TIFF export converts linear colour to gray using
the measured hue response before both tone curves. It approximates
+8 Clarity on the upright frame. The File menu uses As Shot at 0 EV.
RenderPairs uses the same conversion at 0 and +1 EV. The
[offline replay](reference-rendering.md#check-the-native-iphone-monochrome-baseline)
keeps its calibrated inputs.

The first contrast pass used the four adjacent pixels to preserve
weak edges. The measurements below trace its development.

We used one public 48 MP DNG from each rear camera at both exposures.
All six Lightroom Classic 16.1 Monochrome references at process 15.4
repeated exactly. All 54 required tiles and 462 extra tiles aligned at
zero displacement. These three photographs came from the same shoot
and informed the adjustment. Each comparison covers 48,771,072 pixels.

| Adobe Monochrome at 0 and +1 EV | Before | After |
|---|---:|---:|
| Average frame mean ΔE00 | 0.78315 | 0.68283 |
| Average frame p95 ΔE00 | 1.75901 | 1.60494 |
| Average linear Y SSIM | 0.996759 | 0.997453 |
| Average linear Y RMSE | 0.012057 | 0.011733 |
| Pixels with ΔE00 ≥ 3 of 292,626,432 | 634,956 | 87,207 |
| Mean absolute Y gradient error across 585,168,192 adjacent pairs | 0.000876 | 0.000855 |
| Missed gradients | 805,921 | 604,267 |
| Reversed gradients | 261,365 | 230,187 |
| Spurious gradients | 4,344,348 | 3,829,916 |

All six passed before and after. Each improved on the first four
measures and all four whole-frame gradient measures. The black and
white masks stayed identical. The change resolved 548,657 severe
errors and introduced 908. Some brightness bands lost detail. The
largest increases in a single band were 17 missed, 150 reversed and
311 spurious gradients.

Against 218,129,801 strong Lightroom changes from neutral, reversals
fell from 1,933,532 to 1,640,487 and misses from 3,224,713 to 2,817,250.
Pooled RMS error in the L* change from 0 to +1 EV fell from 0.99561 to
0.96135. All three cameras improved on this measure. The Ultra Wide
added nine pixels with exposure response error of at least three L*
units, while the Main removed 149. Repeat on an independent shoot
before extending this result to other scenes. Untouched import,
Develop and unedited ProRAW exports are separate.

On the same six exports, a follow-up lowered the highlights
by up to 0.1 L* between L* 91 and 98. It reinforced weak detail over
a wider range, limiting each adjustment at the midpoint between
neighbours. Flat patches follow the same tone curve. The peak lands
at L* 94 to 95 and the curve returns to the original white point.

| iPhone Monochrome, three rear cameras | Before | After |
|---|---:|---:|
| Mean ΔE00 across six frames | 0.682833 | 0.680516 |
| Mean linear Y SSIM | 0.997453 | 0.997536 |
| Missed gradients | 604,267 | 597,770 |
| Reversed gradients | 230,187 | 230,062 |
| Spurious gradients | 3,829,916 | 3,815,398 |
| RMS error in profile change from neutral (L*) | 0.843867 | 0.843100 |
| One-stop RMS error (L*) | 0.961354 | 0.951896 |
| One-stop errors ≥ 3 L* across 146,313,216 pixels | 5,502 | 5,488 |

The six frames kept identical black and white masks and the same
87,207 pixels at ΔE00 ≥ 3. Individual gradients still changed in
both directions. For example, 7,920 missed gradients recovered and
1,423 new misses appeared. Above L* 98, the RMS error in the change
from neutral rose by 0.000020 L* across 6,880,708 pixels.

All three one-stop comparisons used
matching neutral captures at both exposures. This is a development
set from one shoot. We have yet to verify other lighting and scenes.

#### Separate grayscale conversion from local contrast on iPhone

On Main and Ultra Wide, correcting the grayscale response alone would
reduce the one-stop error in the final image but increase it in the
profile effect. The two measurements use different baselines.

For each pixel, take L* at +1 EV minus L* at 0 EV. Compare that
change in normal Adobe Monochrome with the native profile TIFF. For
the profile effect, first subtract each renderer’s ordinary neutral
L* at the same exposure. Keep these neutral values fixed during subtraction.

To isolate the error before local contrast, set Lightroom Clarity to
−8 to cancel the profile’s +8 and compare with `--replay-source`.
Subtract this signed one-stop error from the normal error at each
pixel, then compute RMS. This leaves the measured contrast difference,
including the native finishing pass. The subtraction uses Lightroom
as a diagnostic and produces no new render.

| Rear camera | Final RMS (L*) | Final RMS after subtraction (L*) | Profile effect RMS (L*) | Profile effect RMS after subtraction (L*) |
|---|---:|---:|---:|---:|
| Main | 1.1102 | 0.3631 | 0.6664 | 0.7327 |
| Ultra Wide | 1.0557 | 0.2414 | 0.5864 | 0.6042 |
| Telephoto | 0.6092 | 0.2434 | 0.4086 | 0.2989 |

Each row covers all 48,771,072 pixels from one public frame at both
exposures. The Lightroom Classic 16.1 repeats matched for all six
neutral, six normal and six Clarity controls. Across the three pairs,
the subtraction removed all 5,488 final errors and 3,388 profile effect
errors of at least 3 L* in magnitude. Test grayscale conversion and
the ordinary neutral response together before changing either default.

#### Compare the two grayscale projections

Use the same six controls and repeats as above. The earlier export
computed D50 luminance after tone mapping. The current export applies
the hue fit from the synthetic chart before tone mapping and uses
that result for local contrast. It retains half the broad difference
toward D50, increasing the weight in shadows when D50 is darker.
One eighth of the fine difference restores edges that hue alone loses.
The broad component uses two reflected 33-pixel box means per axis.

An initial trial improved all six final images but increased reversed
one-stop profile changes on Main from 1,983 to 2,374. A smooth
highlight adjustment of up to 1/16 L* from L* 70 to 95 reduced that
count to 1,335. Both exposures use the same curve. The correction
fades over 2,048 codes at each end of the ProPhoto RGB16 range.

| Three iPhone rear cameras | Earlier export | Current export |
|---|---:|---:|
| Mean ΔE00 | 0.680516 | 0.505005 |
| Mean frame p95 ΔE00 | 1.604932 | 1.084325 |
| Mean linear Y SSIM | 0.997536 | 0.998248 |
| Pixels at ΔE00 ≥ 3 | 87,207 | 680 |
| Missed gradients | 597,770 | 133,056 |
| Reversed gradients | 230,062 | 2,622 |
| Spurious gradients | 3,815,398 | 46,490 |
| One-stop RMS error (L*) | 0.951896 | 0.645729 |
| One-stop errors ≥ 3 L* | 5,488 | 0 |
| One-stop profile effect RMS error (L*) | 0.564211 | 0.363812 |
| One-stop profile effect errors ≥ 3 L* | 3,388 | 0 |
| Reversed one-stop profile changes | 9,566 | 2,346 |

The six exports cover 292,626,432 pixels and 585,168,192 adjacent
pairs. Each one-stop measure covers 146,313,216 matched pixels. The
profile effect uses ordinary neutral at each exposure. All six exports
improved mean and p95 ΔE00 and Y SSIM and retained the same black and
white masks. These results cover one shoot and do not establish parity
on other scenes or in Develop.

#### Check iPhone neutral at +1 EV

The reference capture already exports a neutral frame with
`Exposure2012=1` in `perturbed`. Use a second capture of the same files
and settings as `pair2`. The ordinary `repeat` directory contains
zero-exposure controls. Compare against the two +1 EV exports.

```sh
"$py" Scripts/profile_render.py --iphone-dng "$pair/inputs/$frame.DNG" "$dcp" \
  .build/phone-plus.tif --auto-black --fitted-tone --perturbed \
  --prophoto-reference "$pair/perturbed/$frame.tif"
"$py" Scripts/reference_score.py .build/phone-plus.tif "$pair/perturbed/$frame.tif" \
  "$pair2/perturbed/$frame.tif"
```

The renderer adds one stop to the DNG baseline before the profile
tone response. The report keeps the recorded `baselineEV` and the
requested `exposureEV` separate. For this neutral control, omit both Adobe Looks.

The earlier +1 EV neutral and Adobe Color comparison used a
gain-dependent shoulder after the DCP tables and before black
adjustment. The fit used exposure and
the smallest normalized camera white component. Peak gains on these
frames ranged from 3.17 to 40.37. Only the fit stopped at 40. The curve
sampled inside the RGB range, extended back to the endpoints and kept
the middle channel's relative position. Mixing three eighths of this
response with the fixed shoulder reduced missed edges. The full
replacement lost luminance detail. Monochrome retains the fixed
shoulder because the new one increased missed edges on all three
frames. The [hue and detail replay](reference-rendering.md#check-the-native-iphone-monochrome-baseline)
also uses a fixed-shoulder calibration input.

| Rear camera | App mean ΔE00 | Offline mean ΔE00 | Offline p95 ΔE00 | Offline linear Y SSIM |
| --- | ---: | ---: | ---: | ---: |
| Main | 15.251559 | 0.639406 | 1.262044 | 0.999051 |
| Ultra wide | 6.726029 | 0.454612 | 1.178744 | 0.999479 |
| Telephoto | 6.215034 | 0.401232 | 0.817892 | 0.999068 |

The same three public frames repeated exactly in RGB16. All 27 required
and 231 supplementary tiles aligned for the offline comparison. All
three passed the thresholds, though the main frame still missed
3,551 pixels where Lightroom reached white in at least one channel.
In the app, both exposure routes produced identical pixels and missed
the thresholds on every frame. Develop cannot apply Adobe Standard at
+1 EV. The separate [iPhone profile export](../README.md#export-an-iphone-profile-tiff)
uses Adobe Standard at 0 EV. This test covers one exposure change on three
development frames. Other exposure values and Develop edits remain open.

#### Compare both iPhone profiles at +1 EV

Use a new [paired capture](reference-rendering.md#check-adobe-color-and-adobe-monochrome-together)
with `--look-plus-one` and both explicit local profiles. Set `plus` to
that run and keep the frame and DCP matched to the rear camera. For the
native comparison, append `--perturbed` after the optional Look. Both
renderers apply one stop before the profile tone response.

```sh
raw="$plus/inputs/$frame.DNG"
Scripts/zig.sh render -- --iphone-sdr "$raw" "$dcp" neutral-plus.tif --perturbed
Scripts/zig.sh render -- --iphone-sdr "$raw" "$dcp" color-plus.tif "$color_xmp" --perturbed
Scripts/zig.sh render -- --iphone-sdr "$raw" "$dcp" mono-plus.tif "$mono_xmp" --perturbed
```

To cross-check with Python and score the matched reference pairs, run
the following commands. Substitute the native output paths in the
scoring commands to check RenderPairs directly.

```sh
"$py" Scripts/profile_render.py --iphone-dng "$plus/inputs/$frame.DNG" "$dcp" \
  .build/phone-color-plus.tif --auto-black --fitted-tone --perturbed \
  --enhanced-profile "$color_xmp" --prophoto-reference "$plus/look/$frame.tif"
"$py" Scripts/reference_score.py .build/phone-color-plus.tif \
  "$plus/look/$frame.tif" "$plus/look_repeat/$frame.tif" --gradients
"$py" Scripts/profile_render.py --iphone-dng "$plus/inputs/$frame.DNG" "$dcp" \
  .build/phone-mono-plus.tif --auto-black --fitted-tone --perturbed \
  --monochrome-profile "$mono_xmp" --prophoto-reference "$plus/mono/$frame.tif"
"$py" Scripts/reference_score.py .build/phone-mono-plus.tif \
  "$plus/mono/$frame.tif" "$plus/mono_repeat/$frame.tif" --gradients
```

This table predates the shared highlight curve and uses the earlier
Monochrome projection before local contrast.
All 15 control exports matched the earlier capture in RGB16. All six
profile pairs repeated exactly, with 54 required and 462 additional
tiles aligned at zero displacement. Each row covers 48,771,072 pixels.

| Rear camera | Profile | Mean ΔE00 | p95 ΔE00 | Linear Y SSIM |
| --- | --- | ---: | ---: | ---: |
| Main | Adobe Color | 0.624610 | 1.186950 | 0.999094 |
| Main | Adobe Monochrome | 0.787105 | 1.884777 | 0.996481 |
| Ultra wide | Adobe Color | 0.486955 | 1.202691 | 0.999404 |
| Ultra wide | Adobe Monochrome | 0.742565 | 1.761371 | 0.997706 |
| Telephoto | Adobe Color | 0.434982 | 0.859086 | 0.998996 |
| Telephoto | Adobe Monochrome | 0.971907 | 2.248690 | 0.994731 |

All six passed. Measuring the change from the matching +1 EV neutral
with `Scripts/look_effect.py` also showed lower RMS error than leaving
neutral unchanged on every pair.

At +1 EV the near-black Adobe Color adjustment starts at half the
0 EV strength and decreases further below a linear peak of 1/30.
Scale the distance from the hue transition by the saturation in
table intervals and the square root of the peak relative to 1/30.
This limits the extra rotation where the hue is least reliable.
With the highlight curve held fixed, the adjustment reduced pixels
at ΔE00 ≥ 3 from 6,858 to 4,175 across the three Color frames.
Of 144 brightness-band gradient checks, 89 improved and 55 tied.

With the earlier curve, reversing the camera LookTable and highlight
compression added 30,853 false luminance edges on Main Color. The
previous +1 EV renderer sampled the table in both orders for neutral
and Adobe Color. It transferred five eighths of the hue difference
in bright saturated pixels and compensated for the resulting change
in linear Y.

This reduced pixels at ΔE00 ≥ 3 from 4,175 to 676 in Color and from
2,079 to 1,431 in neutral. Each treatment covers 146,313,216 pixels.
Main and Ultra wide improved. Telephoto stayed identical. Across the
six frames, 15 of 280 populated brightness-band gradient checks
improved and 265 tied. No individual pair acquired a missed, reversed
or false luminance or colour edge. Main Color RMS error relative to
neutral fell from 0.243878 to 0.243266 Lab units. Its full-frame gain
moved further from one, from 0.961907 to 0.961784. The affected pixels
had the opposite bias, with excessive profile strength.

Compared with the fixed shoulder and original Look, mean Adobe Color ΔE00 fell from
0.789007, 0.614067 and 0.514419 in camera order. Across the six
neutral and Color renders, pixels at ΔE00 ≥ 3 fell from 12,562 to
2,107. All six kept identical per-channel clipping masks. None of
the 35 populated brightness bands gained missed, reversed or false
luminance or colour edges.

On 116,277,776 strong Lightroom Color changes from neutral, reversals
fell from 628 to 18 and misses from four to zero. The change to neutral
also reduced Monochrome reversals from 1,352,766 to 1,127,079 without
changing any Monochrome pixels. Two Monochrome measures worsened.
Ultra wide Monochrome gain moved from 0.998643 to 1.007851, further
from one. Telephoto Monochrome cosine fell from 0.989417 to 0.987556.
See the [Clarity comparison](reference-rendering.md#isolate-the-clarity-built-into-adobe-monochrome).

These are offline results from one public
scene per lens. See the [separate Apple ProRaw test](#compare-an-untouched-iphone-18-pro-import)
for untouched imports. Desktop editing remains open.

#### Compare iPhone highlight compression at both exposures

At `d89f2bc`, the iPhone 18 Pro profile TIFF and offline renderer use one
gain-dependent highlight curve for Adobe Standard and Adobe Color.
The app exports at 0 EV. The offline comparison also covers +1 EV.
Use the same DNG, camera DCP and repeated Classic exports as above.

Divide the exposure multiplier by the smallest normalized camera white
component. Limit this gain to 1.58–40.38 only when fitting the curve.
Keep the toe linear. Join the inverse fifth-power shoulder to an
inverse square tail with the same slope. Evaluate the brightest
channel directly so extrapolation cannot push it past white. Use an
interior secant to estimate the darkest channel and preserve the
middle channel’s relative position.

Below a linear peak of 0.5, apply the camera LookTable before
compression. From 0.5 to 1, gradually move the table after compression
using the peak of the uncompressed table output. This replaces the
separate +1 EV hue correction. Black adjustment and the optional Adobe
Color Look follow the blend. Monochrome and its calibration input
keep the fixed shoulder.

The same three public rear-camera DNGs at both exposures give
292,626,432 pixels per profile. Each lens improved mean ΔE00 at both
exposures. Black and white mismatch counts stayed unchanged.

| Profile | Mean ΔE00 before | Mean ΔE00 after | Pixels ≥3 before | Pixels ≥3 after |
| --- | ---: | ---: | ---: | ---: |
| Adobe Standard | 0.458215 | 0.314083 | 1,470 | 0 |
| Adobe Color | 0.485977 | 0.348122 | 676 | 56 |

Results by lens at `d89f2bc` show the largest improvement on Main.
The app exports Adobe Color at 0 EV. The Adobe Standard results
and the +1 EV Adobe Color values are offline comparisons.

| Rear camera | Profile | Mean ΔE00 at 0 EV | Mean ΔE00 at +1 EV |
| --- | --- | ---: | ---: |
| Main | Adobe Standard | 0.274906 | 0.259027 |
| Main | Adobe Color | 0.300255 | 0.277505 |
| Ultra wide | Adobe Standard | 0.482765 | 0.250839 |
| Ultra wide | Adobe Color | 0.520544 | 0.289326 |
| Telephoto | Adobe Standard | 0.328070 | 0.288895 |
| Telephoto | Adobe Color | 0.378550 | 0.322551 |

At that checkpoint all 56 Color errors at ΔE00 ≥3 were on Telephoto at +1 EV.
Across 585,168,192 adjacent pairs per profile, reversed linear Y
edges fell from 459 to 114 in Color. In Standard, reversals rose
from 109 to 155, misses from 5,679 to 5,953 and false edges from
5,328 to 5,523.

Use [the one-stop response check](../Scripts/exposure_response.py)
with `--gradients` to compare the change from 0 to +1 EV. Across
292,584,096 adjacent pairs per profile, errors of at least 1 L* in
the spatial gradient of that change fell from 634,885 to 108 for
Adobe Color and from 515,271 to 85 for Adobe Standard. Of the 108
Color errors, 96 persisted and 12 were new. Of the 85 Standard
errors, 82 persisted and 3 were new.

These are development frames from one shoot. Other scenes, untouched
imports and desktop Develop edits require separate checks.

#### Compare iPhone shadows at both exposures

Repeat the comparison above against Lightroom Classic 16.1, process
version 15.4. Check both equal and unequal channels in the shadows.
On Main, different input colors sometimes give exactly equal green
and blue codes in the Classic Adobe Standard export. Rounding only
the final TIFF misses these ties.

For controlled Adobe Standard and Adobe Color, round As Shot to
50 K and integer tint before interpolating the camera profile.
Round the baseline exposure to 0.01 EV. In the shadows, round to
white-normalized linear 16-bit steps after the HueSatMap. Estimate
the loss at the peak separately from the change in channel spread,
then apply the camera and optional Color tables together. Fade back
to the previous treatment near clipped channels and highlights, at
low black levels and when the linear steps get large. This is a fit
to the three public DNGs, not a measured Adobe processing sequence.

All 12 lens, exposure and profile combinations improved in mean
ΔE00 relative to `d89f2bc`. The counts cover 292,626,432 pixels per
profile. Black and white mismatch masks stayed identical. All 12
Monochrome and calibration renders matched the earlier RGB16 pixels.

| Profile | Mean ΔE00 before | Mean ΔE00 after | Pixels ≥3 before | Pixels ≥3 after |
| --- | ---: | ---: | ---: | ---: |
| Adobe Standard | 0.314083 | 0.128391 | 0 | 0 |
| Adobe Color | 0.348122 | 0.167744 | 56 | 0 |

Use the same one-stop response check on 292,584,096 adjacent
pairs per profile. Also compare signed differences between adjacent
pixels after simulated sRGB8 conversion at each exposure, counting
pairs with an error of at least eight codes in any channel. This
second check covers 585,168,192 pairs per profile.

| Profile | Response errors ≥1 L* before | Response errors ≥1 L* after | sRGB8 errors before | sRGB8 errors after |
| --- | ---: | ---: | ---: | ---: |
| Adobe Standard | 85 | 32 | 647 | 27 |
| Adobe Color | 108 | 41 | 2,306 | 138 |

No new response errors crossed that threshold. Color introduced 51
sRGB8 errors and Standard introduced none. Linear Y reversals fell
from 155 to 147 in Standard and 114 to 86 in Color, including 18
and four new reversals respectively. On Main at +1 EV, the Color
95th percentile rose from 0.480658 to 0.505843 ΔE00. These results
cover one shoot. Only the 0 EV Adobe Color path here ships in the
profile TIFF export. Untouched import and desktop Develop edits
need separate comparisons.

### Compare a reduced GR III preview

[Scripts/gr3_preview.py](../Scripts/gr3_preview.py) tests a 2048 × 1366
preview (1366 × 2048 in portrait) at 0 EV. It decodes the original 24 MP
lossless DNG and reduces the mosaic before applying the camera profile.
Develop, proxies and full-size exports still use their existing renderers.

Use the local Ricoh GR III Adobe Standard DCP and the corresponding Adobe
XMP. Supply separate, identical, full-size ProPhoto RGB16 Lightroom
Classic exports of the same original. For Adobe Color use the untouched
import and its repeat. For Adobe Monochrome use the controlled As Shot
comparison and its repeat. Check the source, profile and treatment in
the [capture readback](reference-rendering.md) first. Matching pixels
alone cannot establish which settings generated the pair.

```sh
.build/metrics-env/bin/python Scripts/gr3_preview.py "$raw" "$dcp" \
  "$imported" "$imported_repeat" --import-color "$color_xmp"
.build/metrics-env/bin/python Scripts/gr3_preview.py "$raw" "$dcp" \
  "$mono" "$mono_repeat" --mono "$mono_xmp"
```

The [sensor reducer](../Zig/gr3_reduce.zig) integrates each preview
footprint in sensor coordinates. It interpolates missing green along
the flatter axis and uses the local colour-to-green ratio to move red
and blue to the same footprint. The [renderer](../Zig/gr3_preview.zig)
uses the reduced camera samples for black estimation and the SDR Look.
It omits native-scale sharpening and Bayer-phase corrections. For
import colour it fits a* and b* against L* in 3 × 3 and 5 × 5 windows.
It favours the smaller window at edges and keeps channel endpoints.

The reference is an exact area average in linear ProPhoto RGB, encoded
once at RGB16. The score covers the entire preview. The script returns
0 for a pass, 1 for a threshold miss and 2 for invalid inputs or failed
registration. A pass requires nine aligned tiles, mean ΔE00 below 1,
p95 below 3 and linear Y SSIM above 0.99.

We chose the reduction and colour treatment on five public ISO 320–500
originals, then applied them unchanged to another 29 at ISO 100–200.
Each original contributed one reference pair per treatment. All 612
tiles aligned. Five older originals lack the historical Adobe Color XMP
digest. The following counts measure the reduced previews only.

| Lightroom target | Development passes | Remaining passes | Total passes | Highest mean ΔE00 | Highest p95 ΔE00 | Lowest Y SSIM |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Untouched Adobe Color import | 4/5 | 18/29 | 22/34 | 1.429742 | 4.776641 | 0.987292 |
| Controlled Adobe Monochrome | 5/5 | 29/29 | 34/34 | 0.800622 | 2.580913 | 0.990507 |

Eleven Adobe Color previews missed p95, eight missed the mean and two
missed SSIM. These counts overlap. Check colour detail at high-contrast
edges before considering this path for the workspace.

#### Check colour detail at both resolutions

Add `--refine` to the Adobe Color command to render the same source twice.
The second pass uses the full 24 MP [GR III import](#compare-gr-iii-imports-at-iso-100-to-400)
and reduces its output in linear light. This costs a full import and an
extra RGB16 frame. The top-level score measures a blend of the two previews.
The JSON also contains the separate `native` and `reduced` scores. All
three previews must align. A threshold miss on a component alone does
not disqualify the blend.

The blend starts with the native result. For a D50 Lab distance *d*
between the two previews, the reduced sample contributes
`0.5 / (1 + d² / 4)`. At two Lab units its share falls to one quarter.
This limits false colour where the mosaic reduction loses edge detail.
Keep native pixels at channel limits and reject edits that create new
limits. Neither render nor the blend reads Lightroom pixels.

This follow-up reused all 34 originals after examining the misses.
There was no new holdout. All 918 tiles aligned. Each column averages
one whole-frame value per original.

| Adobe Color at 2048 px | Passes | Mean ΔE00 | Frame p95 ΔE00 | Linear Y SSIM | Linear Y RMSE |
| --- | ---: | ---: | ---: | ---: | ---: |
| Reduce the mosaic first | 22/34 | 0.833066 | 2.533320 | 0.994788 | 0.006590 |
| Reduce the full import | 34/34 | 0.563486 | 1.404455 | 0.999400 | 0.002050 |
| Combine both previews | 34/34 | 0.550601 | 1.379575 | 0.998928 | 0.002463 |

The blend improved all four measures over the reduced mosaic on every
original. Endpoint disagreements still rose on six originals at black
and five at white. The blend retains the full import's endpoint masks.
Against the full import it improved mean ΔE00 on 21 and p95
on 20, but increased Y RMSE on all 34. Keep the native import unchanged.
The reduced path samples black on an upright grid, so changing only EXIF
orientation can shift shadow values. These comparisons use the original
orientation tags throughout.

### Render a GR III SDR comparison

The [GR III TIFF export](../README.md#export-a-gr-iii-profile-tiff) in the
File menu runs the same 0 EV Adobe Color and Adobe Monochrome paths.
It reads the profiles from the local Lightroom Classic installation.
With a valid EXIF ISO, [Adobe Color with Import Detail](#export-adobe-color-with-import-detail)
also runs the `--gr3-import` path. Neutral and +1 EV remain in RenderPairs.

On 34 public GR III DNGs at ISO 100 to 500, all 68 desktop TIFFs matched
the corresponding RenderPairs RGB16 pixels exactly. Exposure and a square
crop were set in the catalogue. Repeating both exports on four of the files
without those edits produced identical pixels.

The comparison uses repeated Lightroom Classic 16.1 exports at 0 EV.
One portrait had two stable reference versions per profile, giving 35
targets for each Look. The columns show the worst value of each metric
independently. All 630 required tiles aligned. Of 5,390 additional tiles,
11 were ambiguous and the rest aligned.

| Profile | Targets passed | Highest mean ΔE00 | Highest p95 ΔE00 | Lowest linear Y SSIM |
|---|---:|---:|---:|---:|
| Adobe Color | 35/35 | 0.86568 | 2.82886 | 0.997339 |
| Adobe Monochrome | 35/35 | 0.77539 | 2.51215 | 0.994220 |

These results reuse the [34-file set](#check-clockwise-gr-iii-portraits),
including similar scenes. They cover the controlled profiles only.

RenderPairs can decode the [GR III sensor layout](#directional-interpolation-on-the-ricoh-gr-iii)
directly in Zig. Supply an original 14-bit, single-strip lossless DNG,
the matching local Adobe Standard DCP and, for the Looks, the local
Adobe Color and Adobe Monochrome XMP files. Use a new destination for
each ProPhoto RGB16 TIFF. The reader crops in sensor coordinates,
then writes 6000 × 4000 for orientation 1. Portraits measure
4000 × 6000 after a 90° turn clockwise for orientation 6 or
counterclockwise for orientation 8. It rejects embedded XMP, other
orientations and unmeasured sensor layouts.

```sh
Scripts/zig.sh render -- --gr3-sdr "$raw" "$dcp" .build/gr3-neutral.tif
Scripts/zig.sh render -- --gr3-sdr "$raw" "$dcp" .build/gr3-color.tif "$color_xmp"
Scripts/zig.sh render -- --gr3-sdr "$raw" "$dcp" .build/gr3-mono.tif "$mono_xmp"
Scripts/zig.sh render -- --gr3-import "$raw" "$dcp" .build/gr3-import.tif "$color_xmp"
```

The comparison uses As Shot white balance, the DNG baseline plus the
profile exposure offset, automatic black estimation and the fitted
SDR response. Controlled Monochrome keeps B&W Mix at zero. At ISO 320
to 500 it approximates the Look’s +8 Clarity at both exposures. Other
ISO values and missing ISO skip this adjustment. For the +1 EV
comparison, append `--perturbed` to the SDR command. The desktop
export stays at 0 EV. For the [offline replay](reference-rendering.md#render-a-monochrome-tiff-from-one-raw-file),
add `--replay-source` after the Monochrome XMP and before any
`--perturbed` flag.

We reused five public files from the set above at ISO 320, 400 and
500. A direct transfer of the Q3 adjustment brightened some midtones
too much. On the Ricoh, contrast increases with the magnitude of the
local lightness difference and falls off earlier in highlights. The
renderer protects dark neighbours before rotating clockwise portraits.

| Monochrome at 0 EV | Before | After |
|---|---:|---:|
| Targets passed | 5/5 | 5/5 |
| Mean ΔE00 | 0.461279 | 0.457575 |
| Mean frame p95 ΔE00 | 1.365881 | 1.350310 |
| Mean linear Y SSIM | 0.996584 | 0.996637 |
| Pixels at ΔE00 ≥ 3 | 258,958 | 246,054 |
| Spurious Y gradients | 1,308,685 | 1,277,815 |
| Neutral to Monochrome RMS error in L* | 0.791333 | 0.783092 |

Each frame improved on all seven measures. The comparison covers
120 million pixels and 239,950,000 adjacent pairs, including 21,241,439
flat reference pairs. Of 120 gradient checks across six brightness
ranges, 20 improved and 100 tied. Black and white masks stayed
identical, including 163,915 extra whites. These development scenes
still need an independent check.

At +1 EV, lift moderate positive contrast and protect steep edges and
near-white highlights. The same five public files each improved on
mean and p95 ΔE00, severe errors, Y SSIM, Y RMSE and all four gradient
measures. Twenty brightness-band checks improved and 100 tied.
Endpoint masks stayed identical, including 106,522 extra white pixels.

| Monochrome at +1 EV | Before | After |
|---|---:|---:|
| Targets passed | 5/5 | 5/5 |
| Mean ΔE00 | 0.576955 | 0.566812 |
| Mean frame p95 ΔE00 | 1.533558 | 1.517174 |
| Mean linear Y SSIM | 0.994645 | 0.994709 |
| Pixels at ΔE00 ≥ 3 | 582,358 | 552,989 |
| Spurious Y gradients | 1,645,408 | 1,599,164 |
| Neutral to Monochrome RMS error in L* | 0.914668 | 0.900418 |

Across 120 million pixels, RMS error in the L* change from 0 to
+1 EV fell from 0.558390 to 0.553323. Each file improved. Errors of
at least 3 L* fell from 553,292 to 541,533. The mean signed error
rose from +0.00456 to +0.02234 L*. Two files had higher mean absolute
response error. Reversals stayed at 57,145 among 119,086,634 strong
changes, 14 above the original count before either exposure changed.
Each Monochrome reference repeated exactly. Two files had neutral
drift between capture batches. On the three with identical controls,
response RMS fell from 0.537264 to 0.534523 L*.

**GR III Monochrome with matched exposure controls**

We repeated both Lightroom Classic 16.1 batches (build 202612111216,
process 15.4) with the [Clarity control](reference-rendering.md#isolate-the-clarity-built-into-adobe-monochrome).
The [five public Photography Blog originals](https://www.photographyblog.com/reviews/ricoh_gr_iii_review)
produced 110 TIFFs. Immediate repeats matched. Four fresh pairs also
matched at both Adobe Standard exposures. Sample 44 failed that check.
Keep the original three eligible pairs (02, 32 and 44). For 27 and 33,
the new 0 EV batch matches both neutral controls of the earlier +1 EV
batch. This gives five distinct eligible originals. Require matching RAW
and Look digests, As Shot white balance, exact neutral and perturbed
pixels and nine aligned tiles at each registration check before comparing
the change in L*.

An offline trial moved the gray mix between the Monochrome Look table
and both tone curves. On mapped linear RGB, interpolate the gray
fraction by hue between red, yellow, green, cyan, blue and magenta
(0.286426, 1, 0.768079, 0.525731, 0.066230, 0.245656, rounded).
Add that fraction of the channel span to the minimum channel. Apply
the fitted and composite curves to the gray value. Before the existing
local contrast pass, blend from the original luminance `a` to this
luminance `b` with weight `t²(3 − 2t)`, where `t` is the product of
`128 min(a,b)` and `8 (13/16 − max(a,b))`, each clamped to [0,1].
The six fractions came from 20 GR III originals, including 02, 32
and 44. Samples 27 and 33 were excluded from that fit.

Each row compares 24,000,000 pixels from 0 to +1 EV. The baseline is
`84d6220`. The trial changes only controlled Monochrome at ISO 320–500.

| Sample | ISO | Baseline RMS L* | Trial RMS L* | Baseline errors ≥3 L* | Trial errors ≥3 L* |
| --- | ---: | ---: | ---: | ---: | ---: |
| 02 | 500 | 0.357453 | 0.305781 | 11,808 | 1,455 |
| 27 | 320 | 0.696685 | 0.417644 | 136,337 | 14,910 |
| 32 | 320 | 0.371649 | 0.320566 | 12 | 3 |
| 33 | 400 | 0.444120 | 0.363519 | 618 | 922 |
| 44 | 500 | 0.768927 | 0.457807 | 392,781 | 1,263 |

**Rejected.** Response RMS fell on all five originals. Across 120 million
pixels, errors of at least 3 L* fell from 541,556 to 18,553. Missed and
reversed response counts stayed unchanged. Sample 33 had 304 more
severe response errors. The earlier three eligible pairs alone would
have missed this regression.

Import requires a valid EXIF ISO, filters colour
noise before Adobe Color and sharpens all three channels at unit
BaselineSharpness. The Q3 import restores the original chroma after
sharpening. Develop and JPEG export still use Apple RAW.

With the original directional interpolation on one public ISO 100
scene, all 24,839,168 decoded sensor samples
matched an independent lossless decoder. The cropped camera RGB16
values matched the directional LibRaw probe. Each treatment repeated
exactly and matched the fitted offline renderer on all 72,000,000
channel values. Against the corresponding full-size Lightroom Classic
16.1 exports, all nine registration tiles and all 77 additional tiles
aligned in each comparison.

| Treatment | Mean ΔE00 | p95 ΔE00 | Linear Y RMSE | Linear Y SSIM | Passed |
|---|---:|---:|---:|---:|---:|
| Controlled neutral | 0.74133 | 2.35886 | 0.002445 | 0.998588 | 1/1 |
| Controlled Adobe Color | 0.86602 | 2.73668 | 0.002540 | 0.998560 | 1/1 |
| Controlled Adobe Monochrome | 0.40607 | 1.11036 | 0.004421 | 0.996357 | 1/1 |
| Untouched import | 0.90185 | 2.44142 | 0.005709 | 0.993239 | 1/1 |

In a separate offline trial we increased the estimated shadow offset
by 25% before applying the cap. This reduced Adobe Color black endpoint
disagreements from 41,484 to 32,109 pixels and Monochrome mean ΔE00
from 0.40607 to 0.35842. We kept the original estimate. Untouched
import p95 rose from 2.44142 to 2.45448, and the number of pixels with
ΔE00 ≥ 3 rose from 626,218 to 634,827. Across 47,990,000 adjacent pairs,
spurious colour changes on import rose from 296,698 to 308,433.

All four Q3 treatments on landscape frame B retained their previous
RGB16 hashes after sharing the SDR renderer. Changing only the GR III
EXIF ISO to 3200 on a test copy gave the same import as the offline
pipeline. This checks the ISO input and noise filter on the same data.

#### GR III clipped highlights in Adobe Monochrome at ISO 200

At 0 EV, clipping in camera space could leave a highlight brighter
than its +1 EV counterpart. The native SDR renderer now makes a second
estimate for bright pixels using the same camera samples, black level
and Look with the [GR III highlight shoulder](#recover-gr-iii-highlights-at-0-ev).
It uses the darker estimate only where the sensor retains headroom.
Even with full support the change cannot exceed 1/64 in linear Y.

This applies to controlled 0 EV Adobe Monochrome at ISO 200 with black
64, white 16312 and gain above one. The weight rises from zero to full
as the fraction of pure white output goes from 0.75% to 1.25%. Inside
a 29 × 29 window it also requires more than one eighth of the pixels
above 0.75 linear Y and reaches full local weight at three eighths.
Small speculars alone were unreliable. Adobe Color, untouched import,
neutral, replay and the separate reduced preview skip this step.

Three of 34 Photography Blog originals triggered recovery. All three
informed the fit, and 10 and 11 are similar. Each row compares
24,000,000 pixels with the repeated Lightroom Classic 16.1 export at
0 EV. A white disagreement means exactly one image reached code 65535.

| Sample | Mean ΔE00 before | Mean ΔE00 after | White disagreements before (pixels) | White disagreements after (pixels) | Y SSIM before | Y SSIM after |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 65 | 0.560020 | 0.552856 | 299,898 | 10,182 | 0.994338 | 0.994808 |
| 10 | 0.622982 | 0.614956 | 738,384 | 284,973 | 0.994220 | 0.994720 |
| 11 | 0.503813 | 0.499911 | 363,702 | 113,472 | 0.996017 | 0.996311 |

The change introduced 22 new white disagreements. Each frame improved
overall on that count, p95 ΔE00 and linear Y RMSE. All 27 registration
tiles stayed aligned. All 360 gradient checks across the five scales
and six bands below improved or tied.

Only 65 and 10 had matching neutral controls for the 0 to +1 EV
comparison. Of 46,922,830 pixels where Lightroom changed by more
than 1 L* in either direction, 458,630 moved the opposite way before
recovery and 2,225 after. Sample 11 counts only at 0 EV. Transfer to
other shoots remains unverified.

#### Compare Monochrome projection order on the GR III

Projecting the mapped colour to grey before tone mapping reduced
large exposure errors in this test. It also increased some edge
errors and made individual exports worse. The native renderer keeps
its existing projection.

We rendered 12 public ISO 100 DNGs at 0 and +1 EV with the native
camera path from `2d44385`. The controls were repeated Lightroom
Classic 16.1 exports with process 15.4, As Shot white balance and
Adobe Monochrome. All 24 default renders reproduced the previous
RGB16 hashes. Each frame has 24,000,000 pixels.

Both experiments took linear RGB immediately after the Look table.
One used D50 luminance. The other used the 72 weights from the
[synthetic hue chart](reference-rendering.md#measure-monochrome-by-hue-before-tone)
with `grayByHue`. Each applied the fitted camera response and then the
Look curve to that grey value. Both bypassed the native blue and red
adjustments. Comparing the two early projections isolates the hue
weights. Comparing either with the default also includes the change
in finishing.

Only six originals had matching neutral controls at both exposures.
The [exposure comparison](reference-rendering.md#compare-the-change-from-0-to-1-ev)
counts absolute errors of at least 3 L* in the change from 0 to +1 EV.
The other six originals contribute only to the individual export scores.

| Photography Blog sample | Default (pixels) | Early D50 (pixels) | Early hue chart (pixels) |
| --- | ---: | ---: | ---: |
| 23 | 261 | 28,429 | 83 |
| 28 | 24,742 | 96 | 77 |
| 29 | 6,018 | 31 | 31 |
| 41 | 74,818 | 247 | 212 |
| 43 | 424,933 | 241 | 233 |
| 57 | 176,716 | 342 | 340 |
| Total across 144,000,000 pixels | 707,488 | 29,386 | 976 |

Across the six pairs, exposure RMS error fell from 0.59815 L* to
0.43677 with early D50 and 0.42215 with the hue chart. The chart
raised RMS error on samples 23 and 29. On 23 it rose from 0.51282 to
0.59436 L* even as the count fell from 261 to 83.

Across all 24 exports, mean ΔE00 fell from 0.42282 to 0.40121 with
the chart, but rose on six exports. Sample 23 at +1 EV added 21,209
pixels at ΔE00 ≥ 3. The chart also regressed 122 of 2,880 luminance
gradient checks across 19 exports. We used the four measures and six
bands in the [blue tone comparison](#gr-iii-blue-tones-in-adobe-monochrome-at-iso-100)
at five scales. We found 21 regressions at native resolution and
101 after pooling.
Check the reduced scales and the individual exposures before moving
the projection earlier.

#### Isolate the neutral input to GR III Monochrome

The [early hue chart](#compare-monochrome-projection-order-on-the-gr-iii)
raised response RMS on Photography Blog sample 23. We tested
whether the difference came from the input to the Look, the tone
curve round trip or colour detail processing.

We repeated the same six ISO 100 pairs in Classic 16.1 with process
15.4 and As Shot white balance. All 12 Adobe Monochrome targets and
their corresponding neutral exports matched the archived pixels.
We used the renderer at `b7f89d0` and the same 72 chart weights in
every row. For each RGB16 input we decoded ProPhoto and inverted
the fitted camera curve before applying the Look. The target was
normal Adobe Monochrome, including its built-in Clarity.

| Input to the early projection | 0 EV RMS (L*) | +1 EV RMS (L*) | Response RMS (L*) | Response errors ≥ 3 L* (pixels) |
| --- | ---: | ---: | ---: | ---: |
| Monochrome path before the Look | 0.64322 | 0.88038 | 0.42215 | 976 |
| Neutral path before tone mapping | 0.64431 | 0.88038 | 0.41390 | 944 |
| Neutral RGB16 before colour detail | 0.64431 | 0.88038 | 0.41390 | 945 |
| Final Silvergrain neutral RGB16 | 0.64340 | 0.87931 | 0.41371 | 921 |
| Lightroom neutral RGB16 | 0.48741 | 0.63002 | 0.25953 | 0 |

Each column covers 144 million pixels. At +1 EV the first two
projections gave identical grey codes. At 0 EV they differed on
6,142,713 pixels. The neutral path changes camera clipping, recovery
and highlight compression together. Applying the camera curve and
its inverse in double precision on that path changed no grey codes
at either exposure. Rounding through float32 and RGB16 changed the
exposure response by 0.00118 L* RMS. Colour detail then changed it
by 0.00838 L* RMS. The difference between the two final neutral
replays was much larger at 0.33534 L* RMS.

To separate hue from channel range, sample every 17th row and column
starting at zero-based row 2 and column 4. In decoded neutral RGB,
express each channel as a fraction between the pixel minimum and
maximum. Keep the original pixel if the donor has no channel span.
Across 499,848 paired sites, response RMS was 0.41325 L* using
Silvergrain neutral. Taking just the fractions from Lightroom gave
0.41037 L*. Taking just the minimum and maximum gave 0.26158 L*.

The Lightroom inputs are diagnostic controls. Using Silvergrain's
neutral still raised response RMS on sample 23 from the default
0.51282 to 0.58973 L*. Keep the existing renderer and investigate
the neutral channel range before changing the hue weights.

#### Test highlight compression order on the GR III

Moving highlight compression between the two DCP tables cut large
errors on synthetic patches at +1 EV. It raised Monochrome exposure
error on all six photographs. Keep the existing order.

Use the same Adobe Standard profile and Classic 16.1 settings as
[the neutral comparison](#isolate-the-neutral-input-to-gr-iii-monochrome).
Make two RGGB charts with the As Shot white balances of Photography
Blog 23 and 43 (6150 K and 5000 K). Multiply the 16 camera RGB bands
in [profile_patches.py](../Scripts/profile_patches.py) by each level
below and the corresponding AsShotNeutral channel. Round to the nearest
sensor code between black 64 and white 16312. Set BaselineExposure to
−33188/65536 EV. Compare median RGB16 values in the central 24 × 24
pixels of each 64 × 64 patch at 0 and +1 EV.

```text
0 .005 .02 .06 .10 .125 .15 .18 .20 .225 .25 .30
.35 .40 .45 .50 .55 .60 .65 .70 .775 .85 .925 .975
```

Keep the fitted camera curve and the same gain lookup at each
exposure. Apply the shoulder to the exposed minimum and maximum and
interpolate the middle channel. For the first two placements undo the
exposure multiplier before HueSatMap and restore it afterwards. The
last placement uses the existing late path, which clips negative
channels before compression.

| Compression placement | +1 EV mean ΔE00 | +1 EV p95 ΔE00 | +1 EV patches ≥ 3 ΔE00 | Colour response RMS (Lab units) |
| --- | ---: | ---: | ---: | ---: |
| ProPhoto before HueSatMap (current) | 0.77311 | 3.09862 | 41 | 2.46656 |
| White-balanced camera RGB before the matrix | 0.66442 | 2.26478 | 6 | 2.03949 |
| Between HueSatMap and LookTable | 0.42198 | 1.61655 | 6 | 1.29362 |
| After LookTable | 0.63527 | 2.21916 | 6 | 1.51451 |

The first three metrics cover 768 patches. The last column measures
the RMS length of the difference between Silvergrain and Lightroom
0 to +1 EV Lab changes on the same 720 non-grey band samples.
At +1 EV all four placements gave identical grey patch codes.

Repeat the Monochrome comparison on the 499,848 paired sites above.
Use the neutral path before colour detail, its scene black estimate
and the same early chart projection after the RGB16 round trip.
Changing compression at +1 EV alone raised response RMS from 0.41342
L* to 0.42947 L* between the tables. Moving it at both exposures
gave 0.42404 L*. The camera-space and late placements at +1 EV alone
also raised RMS, to 0.43787 and 0.42501 L* respectively.

#### Separate GR III colour detail from the Adobe Color response

Keep colour detail after the Look. Applying it to neutral first lowered
the pooled exposure error but increased mean ΔE00 at 0 EV on all 23
photographs and at +1 EV on 21. The larger discrepancy was already
present in the range of the neutral RGB channels.

Use Photography Blog samples 2, 4, 5, 6, 10, 17, 21, 22, 23, 24, 25,
27, 28, 29, 32, 33, 37, 41, 43, 56, 57, 65 and 66. Match the same
original, As Shot temperature and tint across the 0 and +1 EV batches
in Classic 16.1 build 202612111216, process 15.4. Require identical
Adobe Standard neutral exports at each exposure across batches and
an exact repeat of each Adobe Color target. All 207 registration tiles
aligned. Sample 44 lacked a matching 0 EV Color profile digest.

Use the controlled GR III path at `52cc99a` with its full-frame black
estimate, highlight recovery and RGB16 boundary. Sample every 17th
row and column starting at zero-based row 2 and column 4 after rotation.
Retain each site's 3 × 3 neighbourhood for the GR III colour detail pass.
For replay, decode the neutral ProPhoto codes, invert the fitted camera
curve and apply Adobe Color. Apply detail once, either to the decoded
neutral or to the replayed Color codes. Native Color skips the neutral
round trip. On samples 23, 28, 29, 41, 43 and 57, the sampled native
codes matched all 24 full-size Silvergrain controls exactly across both
profiles and exposures.

Over 1,916,084 paired sites, subtract Lightroom's 0 to +1 EV change
in Lab from Silvergrain's. Report the RMS length of that vector and
count lengths of at least 3 Lab units. Absolute scores are mean ΔE00
against Adobe Color at each exposure.

| Colour path | 0 EV mean ΔE00 | +1 EV mean ΔE00 | Response RMS (Lab) | Errors ≥3 (sites) |
| --- | ---: | ---: | ---: | ---: |
| Native without detail | 0.54994 | 0.65446 | 0.68235 | 9,292 |
| Native with detail | 0.54123 | 0.64453 | 0.67576 | 9,096 |
| Detail after replay | 0.54124 | 0.64453 | 0.67576 | 9,099 |
| Detail before replay | 0.54182 | 0.64493 | 0.67314 | 8,962 |

For a diagnostic control, replace the minimum and maximum of each
detailed neutral pixel with Lightroom's in linear ProPhoto. Keep each
channel's fractional position between the extrema. If the source of
the fractions is grey, use the range donor's pixel. Replay the Look
without further filtering. Response RMS fell to 0.34117 Lab and the
count fell to 1,213. Transferring only the fractions instead gave
0.63435 Lab and 7,795 sites. Using Lightroom's entire neutral gave
0.22763 Lab and 41 sites. These substitutions require measured target
pixels and serve only to locate the error.

One possible cause was a discontinuity in missing-colour interpolation.
To reproduce it, call `gr3EdgeGreen` on a 10 × 10 RGGB mosaic with
levels 64 and 16314 and neutral (0.5, 1, 0.625). Set red, green and
blue sites to 1064, 2064 and 1314 in the first six columns and add
6000 in the other four. Change the green site at zero-based column 5,
row 4 from 2016 to 2017. Its scaled green crosses the lower neighbour
at 7875, enabling the slope correction. Reconstructed red falls from
10034 to 4331.

Clamping green to the two neighbours' range only for the slope
correction gave 4329 and 4331. But on the same grid for samples 23
and 28, mean Color ΔE00 rose from 0.59116 to 0.59289 at 0 EV and
from 0.67869 to 0.68051 at +1 EV. Both photographs regressed at
both exposures with unchanged black estimates. Keep the existing
interpolation until a smooth alternative also passes the photo checks.

#### GR III warm highlights in Adobe Monochrome at ISO 100

At +1 EV the brightest red areas in two public GR III originals were
too dark. The renderer measures red above 11/16 and above 1.5 times
both green and blue in the linear Look. It averages that excess across
neighbouring Bayer phases. The lift starts above 7/16 linear luminance
and fades out where fewer than half the sites in the 29 × 29 window
qualify. At one quarter coverage or less the original grey stays exact.
The separate 0 EV blue correction, replay source, import and Adobe Color
paths are unchanged.

These Photography Blog samples both informed the fit. Each has
24,000,000 pixels. The numbers compare +1 EV against its own repeated
Lightroom Classic 16.1 Adobe Monochrome export.

| Sample | Mean ΔE00 before | Mean ΔE00 after | ΔE00 ≥ 3 before (pixels) | ΔE00 ≥ 3 after (pixels) | Y SSIM before | Y SSIM after |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 43 | 0.351657 | 0.351191 | 151,126 | 149,481 | 0.997121 | 0.997127 |
| 42 | 0.458272 | 0.457695 | 168,130 | 167,914 | 0.997036 | 0.997055 |

All 240 gradient checks across the two frames improved or tied using
the five scales and six bands below. Neither endpoint mask changed.
On 43, the number of errors of at least 3 L* in the change from 0 to
+1 EV fell from 429,739 to 424,933. Sample 42 has dissimilar neutral
captures, so only its absolute +1 EV result counts. The ten other
ISO 100 originals did not trigger the lift. Transfer to other shoots
with broad red highlights remains unverified.

#### GR III blue tones in Adobe Monochrome at ISO 100

At 0 EV, projecting the Monochrome Look directly to D50 luminance
made some saturated blues too light. That understated the change in
lightness at +1 EV. The renderer now retains the linear ProPhoto Look
channels alongside the original grey code until it can measure blue
coverage in a 29 × 29 neighbourhood. The adjustment starts above one
eighth coverage and fades near the boundaries of the blue region.
Averaging red over the four adjacent Bayer sites and limiting the
correction at weak edges preserves more local contrast than subtracting
blue excess directly.

The blue adjustment applies only to controlled 0 EV Adobe Monochrome
at ISO 100. The table below predates the +1 EV warm highlight change. The [seven-camera baseline](reference-rendering.md#seven-camera-sdr-exposure-response)
predates this adjustment.

Both affected originals are from the same Photography Blog shoot.
Both informed the fit. Each has 24,000,000 pixels. The two Lightroom
batches agreed on the neutral exports at both exposures for each file.
The last two rows measure the error in the lightness change from
0 to +1 EV. The other rows compare 0 EV alone.

| Measure | 41 before | 41 after | 43 before | 43 after |
|---|---:|---:|---:|---:|
| Mean ΔE00 | 0.25828 | 0.24396 | 0.29601 | 0.29187 |
| p95 ΔE00 | 1.20573 | 1.10763 | 1.43699 | 1.38837 |
| Linear Y SSIM | 0.998387 | 0.998514 | 0.998140 | 0.998176 |
| Pixels at ΔE00 ≥ 3 | 11,111 | 8,383 | 248,701 | 246,001 |
| Response RMS (L*) | 0.62027 | 0.53582 | 0.84665 | 0.83582 |
| Response error ≥ 3 L* in magnitude (pixels) | 324,077 | 74,818 | 488,304 | 429,739 |

Neither frame changed its black or white mask. We checked mean absolute
gradient error and counts of missed, reversed and spurious gradients
in six reference brightness bands. All four measures improved or tied
in every band at full resolution and after averaging linear Y in 2 × 2,
4 × 4, 8 × 8 and 16 × 16 blocks. An earlier correction reduced the
response error further on 41 but introduced extra coarse edges.

The other ten ISO 100 originals retained identical RGB16 pixels.
None had a comparable area of saturated blue. This leaves transfer to
an independent shoot with similar blues unverified.

#### GR III Adobe Monochrome at ISO 500

For full-size controlled Monochrome on the two supported ISO 500
black and white level pairs (256/15867 and 512/15355), project the
mapped colour to grey both before and after the tone curve. Integrate
the weight between those projections in linear light before the
existing local contrast pass. This preserves tone order as either
projection increases. Keep the +1 EV blue response and both clipping
masks. Untouched import, neutral, Adobe Color and replay are unchanged.

Compared with `8af6697`, both public Photography Blog originals improved
against Lightroom Classic 16.1, process 15.4. Use the matched reset and
+1 EV pair for each scene. Sample 44's later reset has different neutral
controls and only supports a separate absolute comparison.

| Sample | EV | Mean ΔE00 before | Mean ΔE00 after | p95 ΔE00 before | p95 ΔE00 after |
| --- | ---: | ---: | ---: | ---: | ---: |
| 02 | 0 | 0.27657 | 0.23348 | 0.83741 | 0.72965 |
| 02 | +1 | 0.36151 | 0.29559 | 1.06023 | 0.85090 |
| 44 | 0 | 0.54552 | 0.50695 | 1.39015 | 1.22034 |
| 44 | +1 | 0.67106 | 0.57837 | 1.73719 | 1.38547 |

The absolute error in the 0 to +1 EV change reached 3 L* or more
at 6,436 of 24 million sites on sample 02 (previously 11,808) and
1,493 of 24 million on sample 44 (previously 392,781). Across the four
exports, 417 of 480 gradient checks improved and 63 tied. Neither
scene regressed on the signed profile effect against neutral. Both
scenes informed the change. Independent ISO 500 coverage remains open.

#### GR III Adobe Monochrome at ISO 320 and 400

The same integrated projection now runs at ISO 320 (levels 128/16249)
and ISO 400 (128/16122). At 0 EV, shrink small changes in shadow
brightness toward the original projection. Taper this correction
near black and above 1/16 linear luminance. In the midtones, restore
up to 0.5 L* of the difference between the original projection and
the neutral tone curve. Taper the shift using the blended lightness
to keep flat tones from reversing. Both inputs come from the same camera pixel.
At +1 EV, use the ISO 500 projection directly.

The three public Photography Blog originals below informed the change.
Compared with `3d5b3b8`, all six exports improved against the matched
Lightroom Classic 16.1 controls. Each comparison covers 24 million
pixels. The black and white clipping masks stayed identical.

| Sample | ISO | EV | Mean ΔE00 before | Mean ΔE00 after | p95 ΔE00 before | p95 ΔE00 after |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 27 | 320 | 0 | 0.51217 | 0.41314 | 1.49011 | 1.25699 |
| 27 | 320 | +1 | 0.68003 | 0.48620 | 1.80842 | 1.25241 |
| 32 | 320 | 0 | 0.42602 | 0.38756 | 1.29165 | 1.17551 |
| 32 | 320 | +1 | 0.48869 | 0.40867 | 1.42299 | 1.13140 |
| 33 | 400 | 0 | 0.52311 | 0.47874 | 1.74212 | 1.40096 |
| 33 | 400 | +1 | 0.63278 | 0.54649 | 1.55704 | 1.27104 |

Across 72 million matched sites, 9,491 had an absolute error of at
least 3 L* in the 0 to +1 EV change, down from 136,967. Sample 27
accounts for 127,025 of the 127,476 net repairs. The signed profile
effect against neutral improved or tied on every pair. Of 720 gradient
checks, 597 improved and 123 tied. Independent scenes remain untested.

#### Ten GR III scenes at ISO 100 to 500

We added nine public DNGs from the [Photography Blog GR III review](https://www.photographyblog.com/reviews/ricoh_gr_iii_review)
(samples 39, 12, 08, 03, 27, 33, 02, 44 and 32) to raw.pixls.us #3115.
Three needed a quarter turn. We used the DNG black and white levels
for interpolation and scaling. The measured pairs were 64/16314,
64/16312, 128/16249, 128/16122, 256/15867 and 512/15355. The two
ISO 500 files used different pairs. Sample 27 at ISO 320 contained six
zero-valued blue samples with no repair opcode. We preserve them as
below-black values.

On each file, all 24,839,168 decoded samples matched LibRaw and all
24,000,000 measured sites in the oriented crop matched the scaled
sensor codes. The four #3115 outputs stayed identical in RGB16.
The table covers the original directional renders at 0 EV and untouched import.
We scored full frames against separate, pixel-repeatable Lightroom
Classic 16.1 exports at process 15.4. All nine required and 77 extra
registration tiles aligned on each pair. The worst values in each
column can come from different scenes.

| Treatment | Passed | Highest mean ΔE00 | Highest p95 ΔE00 | Lowest linear Y SSIM |
|---|---:|---:|---:|---:|
| Controlled neutral | 10/10 | 0.76220 | 2.48938 | 0.998386 |
| Controlled Adobe Color | 10/10 | 0.88805 | 2.73668 | 0.998202 |
| Controlled Adobe Monochrome | 10/10 | 0.55822 | 1.76819 | 0.995444 |
| Untouched Adobe Color import | 8/10 | 1.07076 | 2.44142 | 0.990708 |

Both ISO 500 imports missed the mean ΔE00 limit of 1. Samples 02
and 44 measured 1.07076 and 1.07006 respectively. Both passed p95
and structural similarity. Import used sharpening 40 and colour noise
reduction 25.

For the optional native tests in `Scripts.test_reference_render`, set
`RENDER_PAIRS`, `GR3_DNG`, `GR3_DCP`, `GR3_COLOR_XMP` and `GR3_MONO_XMP`
to local absolute paths. Run the separate LibRaw comparator in
`Scripts.test_profile_probe` with `GR3_DNG` set to #3115. That probe
still expects the upright 64/16314 layout.

#### Compare GR III green interpolation at 0 EV

For controlled SDR, `--gr3-sdr` uses the [same missing-green blend](#compare-the-gr-iii-at-1-ev)
at 0 and +1 EV. The input DNG and As Shot gains are the same. Only
exposure and the later profile steps depend on the edit. At this stage both
import modes and the LibRaw probe used directional interpolation.
The [later import comparison](#compare-gr-iii-imports-at-iso-100-to-400)
covers the default at ISO 100 to 400.
The desktop renderer is unchanged.

We compared the two reconstructions on the ten scenes above and
eight more Photography Blog DNGs (20, 23, 21, 24, 37, 22, 17 and 25).
The eight new 0 EV pairs used Lightroom Classic 16.1, process 15.4.
All eight scenes had been studied at +1 EV. Every target matched its
own repeat. Sample 20’s neutral differed from its earlier capture,
so we used the matching 0 EV batch throughout. All 486 required
registration tiles aligned. Of 4,158 additional tiles, 4,155 aligned
and three were ambiguous in both runs.

Each of the 54 comparisons improved mean and p95 ΔE00, linear Y SSIM
and the number of reversed Y gradients. Pass counts stayed the same.
Each mean weights frames equally. Reversals count horizontal and
vertical pairs with opposite Y changes above 0.001 on both images.

| Treatment | Passed | Mean ΔE00 before | Mean ΔE00 after | Strong reference pairs | Reversals before | Reversals after |
|---|---:|---:|---:|---:|---:|---:|
| Neutral | 17/18 | 0.56148 | 0.52547 | 593,363,456 | 6,741,065 | 4,942,935 |
| Adobe Color | 17/18 | 0.64943 | 0.61042 | 579,407,659 | 7,102,846 | 5,275,261 |
| Adobe Monochrome | 18/18 | 0.41329 | 0.40534 | 577,666,412 | 8,722,793 | 7,028,096 |

Both misses were on sample 17. Neutral p95 fell from 3.94244 to
3.56196 and Adobe Color from 3.85393 to 3.28246. In the 320 × 320
tile centred at (3120, 3536), Adobe Color p95 rose from 10.121 to
10.690. Excluding the tile still left p95 at 3.239.

Across 1,296,000,000 pixels, the count at ΔE00 ≥ 3 fell from
16,415,467 to 12,171,662. Sample 22 Monochrome gained 7,482 such
pixels. Seven comparisons missed more strong Y gradients despite
the total falling from 16,876,481 to 16,401,669. On sample 44,
averaging neutral Y in 2 × 2 blocks increased reversals from 20,922
to 22,011. All 54 controlled +1 EV results and the ten original
default imports stayed identical in RGB16.

We also reran the [offline Monochrome detail trial](reference-rendering.md#compare-hue-and-detail-against-normal-monochrome)
with the nine Photography Blog neutral renders from the original ten.
Only the neutral input changed. Mean ΔE00 fell from 0.32684 to 0.31816
and reversals fell from 3,325,799 to 2,697,270 of 288,012,666 strong
pairs. Mean and p95 ΔE00 and Y SSIM improved on each frame. The
native Monochrome command does not apply this trial.

#### Measure green at red sites on GR III profiles

Full-size GR III neutral and Adobe Color profile renders
estimate missing green at red sites using the As Shot
red neutral. The camera's measured samples stay fixed. The ISO 500
detail option, Adobe Monochrome and both calibrated replays keep
their previous interpolation. For ordinary imports see the
[sharpening comparison](#rebalance-gr-iii-sharpening-after-interpolation).

The green neighbours sit one pixel away. Red samples along the same
axes are two pixels away. For a smooth quadratic signal, the second
difference over one pixel is one quarter of that over two pixels.
In the symmetric green estimate the coefficient on red minus the
average of its four axial red neighbours therefore tends towards
`1 / (4 n)`, where `n` is the red neutral relative to green.
It returns towards the previous `1/2` near black or saturation
and where the channels disagree after white balance. The directional
estimate and the blend with relative interpolation are unchanged.

We compared two synthetic RGGB charts with the As Shot settings of
Photography Blog samples 24 and 34. Flat colour patches estimated
the response to small channel changes. At red sites, the quarter
estimate was closer than half in all eight comparisons at ±16 and
±64 sensor codes. The result did not extend to large impulses.
These are responses of the rendered image, including the profile and Look.

We compared full 24 MP SDR renders against Lightroom Classic 16.1,
process 15.4. We average frame metrics equally and sum pixel counts.
The following measurements use controlled profile renders with
sharpening and colour noise reduction set to zero.

| Adobe Color at 0 EV, 8 originals | Before | After |
| --- | ---: | ---: |
| Mean ΔE00 | 0.624207 | 0.603774 |
| Mean frame p95 ΔE00 | 1.840892 | 1.799674 |
| Pixels with ΔE00 ≥ 3 | 2,528,546 | 2,359,997 |
| Pixels with ΔE00 ≥ 10 | 26,086 | 25,309 |
| Linear Y SSIM | 0.998812 | 0.998883 |

Photography Blog samples 04, 11, 23, 27, 33, 37, 39 and 65 all
improved on these five metrics. Across 192 million pixels there
were 1,898 more missed chroma gradients. Sample 27 also had more
reversed chroma gradients. We used these scenes during development.

We also tested this interpolation on Adobe Monochrome in `c109aea`.
It changed which pixels fell at zero compared with the calibrated
Monochrome replay. The public raw.pixls.us sample 3115 had two such
differences at 0 EV. We restored the earlier green estimate for
Monochrome. The following results describe the trial.

| Adobe Monochrome trial, 22 originals | 0 EV before | 0 EV after | +1 EV before | +1 EV after |
| --- | ---: | ---: | ---: | ---: |
| Mean ΔE00 | 0.429768 | 0.428756 | 0.507283 | 0.506138 |
| Mean frame p95 ΔE00 | 1.379166 | 1.376395 | 1.481981 | 1.478186 |
| Pixels with ΔE00 ≥ 3 | 1,503,512 | 1,491,385 | 2,028,967 | 2,012,159 |
| Linear Y SSIM | 0.996808 | 0.996898 | 0.995476 | 0.995653 |

Monochrome SSIM improved in all 44 comparisons. Mean ΔE00 improved
in 39. It rose on samples 22 and 43 at both exposures and on 41 at
+1 EV. Eight comparisons had more pixels at ΔE00 ≥ 3.

We reserved samples 06 and 17 at ISO 200 for this change. Earlier
studies used these photographs. Adobe Color mean ΔE00 improved from
0.44578 to 0.43015 and 0.83536 to 0.81737 at 0 EV, and from
0.49309 to 0.47540 and 0.94386 to 0.92491 at +1 EV. Sample 17
had more missed black channel values. At +1 EV it had 664 fewer
pixels at ΔE00 ≥ 10 overall but 197 more among the 573,462 red
sites with reference linear Y ≥ 0.85. L* RMS error also rose.
During that trial, the two untouched imports and all six import and
Monochrome replay comparisons matched the previous RGB16 output exactly.

In the Monochrome trial, mean ΔE00 rose on sample 17 by 0.00075 at 0 EV and
0.00275 at +1 EV. Across the four reserved Monochrome renders,
mean ΔE00 rose from 0.47194 to 0.47269 while the number of pixels
at ΔE00 ≥ 3 fell by 2,140 and the number at ΔE00 ≥ 10 fell by 32.


#### Recover GR III highlights at 0 EV

On the same 18 scenes, the native renderer now passes all 54 controlled
0 EV comparisons. We kept exposure fixed. Neutral and Adobe Color use
the [green recovery, highlight curve and 3 × 3 colour detail pass](#compare-the-gr-iii-at-1-ev)
from +1 EV. White balance and exposure set the peak gain. Below the
first measured gain of 1.5, 0 EV keeps the previous rendering. Above 4
only the curve lookup stops at 4. The exposure multiplier stays intact.

The baseline below includes the green interpolation change above.
Adding the colour detail pass alone left both misses on sample 17.
With recovery and highlight compression, its neutral p95 ΔE00 fell
from 3.56196 to 2.61630 and Adobe Color from 3.28246 to 2.82886.
In the same 320 × 320 tile, Adobe Color p95 fell from 10.690 to 9.260.
These are development scenes. The full-frame limit of 3 does not
guarantee a local match.

| Treatment | Passed before | Passed after | Mean ΔE00 before | Mean ΔE00 after | White disagreements before | White disagreements after |
|---|---:|---:|---:|---:|---:|---:|
| Neutral | 17/18 | 18/18 | 0.52547 | 0.49738 | 814,360 | 84,423 |
| Adobe Color | 17/18 | 18/18 | 0.61042 | 0.58585 | 272,879 | 64,525 |

Each row covers 432 million pixels. The count of black disagreements stayed
unchanged. Among 36 comparisons, mean error rose on ten, p95 rose on
five and Y SSIM fell on 14. The largest mean increase was 0.03120
on sample 25 in Adobe Color. On sample 44, the 200 × 200 tile starting
at (800, 4800) darkened. Its mean Adobe Color error rose from 1.400
to 1.463. Across all 1,172,771,115 strong reference pairs, reversed
Y gradients fell from 10,218,196 to 10,186,496 and missed gradients
from 10,106,750 to 9,457,747. Sample 17 neutral gained 10,524 reversals.

All 18 native 0 EV Monochrome results, 54 controlled +1 EV results and
ten earlier default imports stayed identical in RGB16. In the separate
nine-scene Monochrome detail trial above, changing the neutral input
reduced mean ΔE00 from 0.31816 to 0.30869 and reversals from 2,697,270
to 2,677,249. Samples 12 and 44 regressed on both mean and p95 ΔE00.

Before the import change, untouched Adobe Color import passed 15/18. Of the eight added DNGs,
two were ISO 100 and six were ISO 200. All eight imports matched
their Lightroom repeats within the batch. Seven passed. All 72
required tiles aligned, as did 614 of 616 additional tiles. Sample
17 missed at mean ΔE00 1.11910 and p95 3.38184. The two original ISO
500 misses remained.

#### Rebalance GR III sharpening after interpolation

For ordinary Adobe Color imports at ISO 100 to 400 with the 0 EV
highlight curve, the renderer now uses the same red-site green
estimate as the controlled profile. It also halves the contribution
of the red-green colour difference (Δa*) to the final lightness
correction at each Bayer phase. On Photography Blog sample 24, changing
interpolation alone added 35,023 reversed luminance gradients.
Halving the Δa* contribution as well removed 70,057 relative to the
previous renderer. Samples 24 and 34 informed the choice.

We used 32 public 24 MP originals at ISO 100 to 400. We compared
both renders of each photo to the same repeated untouched import
in Lightroom Classic 16.1, process 15.4, with sharpening 40 and
colour noise reduction 25. The Lightroom output for seven of the
32 differed from earlier batches. Both columns below use the
matched reference for each comparison.

| GR III import, 768 million pixels | Before | After |
| --- | ---: | ---: |
| Mean ΔE00 | 0.663934 | 0.658717 |
| Mean frame p95 ΔE00 | 1.722749 | 1.710825 |
| Pixels with ΔE00 ≥ 3 | 7,008,075 | 6,880,113 |
| Pixels with ΔE00 ≥ 10 | 66,776 | 66,335 |
| Linear Y SSIM | 0.997349 | 0.997461 |
| Reversed luminance gradients | 19,778,391 | 18,275,494 |
| Missed chroma gradients | 1,711,086 | 1,691,046 |

Mean ΔE00, p95 and Y SSIM improved on all 32 photos. Samples 28,
37 and 42 gained 211, 190 and 22 pixels at ΔE00 ≥ 3. Samples 12,
28, 37 and 42 each gained one or two at ΔE00 ≥ 10. Across the set,
channel disagreements at zero increased by 593 and those at 65,535
fell by 92. On sample 17, 619 of the 672 pixels with a new
black-channel disagreement stayed identical in an 8-bit sRGB
simulation. The rest moved by one code. Both ISO 500 controls retained their previous RGB16
values in ordinary, detail and replay modes. All 34 ordinary
imports passed the frame checks before and after this change.

#### Compare GR III imports at ISO 100 to 400

Before [fine detail recovery](#compare-default-gr-iii-detail-on-26-scenes),
`--gr3-import` passed 16 of 18 untouched imports.
At ISO 100 to 400, when the 0 EV highlight curve is available, the
renderer blends missing green and recovers highlights before colour
noise reduction. It still sharpens all three channels. It skips the
controlled 3 × 3 colour detail pass. Other imports keep directional
interpolation, including both [ISO 500 modes](#compare-native-gr-iii-detail-at-iso-500).

These comparisons use the same 18 Lightroom imports and their repeats.
The two ISO 500 files are included in each row. The middle row adds
only highlight recovery and compression to the directional rendering.
The last row also changes green interpolation.

| Import | Passed | Mean ΔE00 | Mean frame p95 ΔE00 | Mean Y SSIM | Pixels at ΔE00 ≥ 3 | White disagreements |
|---|---:|---:|---:|---:|---:|---:|
| Directional | 15/18 | 0.81097 | 2.02394 | 0.994381 | 6,545,720 | 287,486 |
| With highlight recovery | 15/18 | 0.79471 | 1.99383 | 0.994351 | 6,049,429 | 82,319 |
| With both changes | 16/18 | 0.78149 | 1.93458 | 0.994645 | 5,263,143 | 82,315 |

Each row covers 432 million pixels. On sample 17 mean ΔE00 fell from
1.11910 to 1.02398 with highlight recovery and to 0.99403 with both
changes. Its p95 reached 2.77305. In the same 320 × 320 crop as the
controlled test, import p95 rose from 5.852 to 6.422.

Compared with the directional baseline, all 16 changed imports had
fewer reversed and spurious Y gradients. Reversals fell from 20,276,144
to 18,087,615 of 617,542,881 strong pairs. Nine scenes missed more
gradients. Mean ΔE00 rose on samples 21, 24 and 25. The largest increase
was 0.02060 on 25, where highlights got darker. Y SSIM fell on 25 and
32. Only sample 21 regressed on p95, by 0.00595.

Both ISO 500 imports missed in this comparison. The measured ISO values below 500
were 100, 200, 320 and 400. All scenes informed this comparison.
The desktop renderer is unchanged.

#### Compare the GR III at +1 EV

Append `--perturbed` after the optional Look. Both GR III import modes
reject the flag. Use the same local profiles as for 0 EV.

```sh
Scripts/zig.sh render -- --gr3-sdr "$raw" "$dcp" .build/gr3-plus.tif --perturbed
Scripts/zig.sh render -- --gr3-sdr "$raw" "$dcp" .build/gr3-color-plus.tif "$color_xmp" --perturbed
Scripts/zig.sh render -- --gr3-sdr "$raw" "$dcp" .build/gr3-mono-plus.tif "$mono_xmp" --perturbed
```

At +1 EV the renderer recovers green near sensor white and compresses
exposed highlights before the profile hue and saturation maps. Above
the calibrated peak gain of four, only the curve selection stops at
four. The full gain still applies to the scene and the black estimate.
Simply doubling the gain clipped at least one channel on 1,119,507
pixels that Lightroom kept below white in sample 32’s neutral render.
Highlight compression reduced that count to six.

At red and blue sensor sites we blend the directional estimate of
missing green with a relative estimate. The relative weight is
`g² / (g² + 16s)`, rounded to the nearest 1/1024. Here `g` is the
larger absolute difference between opposing green neighbours and
`s` is the sum of the four green samples after subtracting the black
level, with a minimum of one. The factor 16 is empirical. The blend
keeps the directional estimate where the green samples agree.
Using relative interpolation alone increased sampled Adobe Color
error on samples 32 and 33. The GR III still uses the original red
and blue interpolation and keeps measured samples.

Neutral and Color also use a 3 × 3 colour detail pass. The centre
pixel’s lightness difference from its local average limits the chroma
correction in flat areas. On #3115 this reduced Adobe Color p95 ΔE00
from 3.16780 to 2.99549 before the green change. With both changes
it reached 2.73627. All ten original scenes informed the colour
detail adjustment. The limit is 3.

Monochrome omits +8 Clarity. On sample 22, the D50 projection of
the Monochrome Look rendered saturated blues too dark. For the GR III
at +1 EV only, compute the excess of linear ProPhoto blue over the
largest of one third, twice red and twice green. Add the positive
excess times the smaller of Y and 1/8 to Y before encoding. The
one-third cutoff is empirical. The bound keeps the result monotone
in each channel and preserves neutral greys. On sample 22, before
the green change, mean ΔE00 fell from 0.85012 to 0.71158 and p95
from 3.29973 to 2.34408.

Use [the +1 EV capture procedure](reference-rendering.md#check-adobe-color-and-adobe-monochrome-together)
with both Adobe profiles. Compare neutral against another `perturbed`
export of the same original. The ordinary `repeat` is at 0 EV.
Samples 24, 27 and 32 varied across captures despite matching settings.
Use only exact repeats. We paired 24 and 27 with separate single-frame
captures and 32 with its earlier capture.

We added Photography Blog samples 20, 23, 21, 24, 37 and 22 to the
original ten before choosing the blue correction. We then tested
samples 17 and 25 from the same review with the correction fixed.
Both passed Monochrome with lower mean and p95 errors. Sample 17
initially missed both colour error limits in neutral and Adobe Color.
It motivated the green blend, so the 18 scenes are a calibration set.
On sample 17, neutral p95 fell from 3.49052 to 2.79087 and Adobe
Color p95 from 3.66938 to 2.94260.

All 54 renders repeated exactly. All nine required tiles aligned on
each 24 MP comparison. Of 4,158 supplementary tiles, 4,154 aligned
and four were ambiguous.

| +1 EV treatment | Passed | Highest mean ΔE00 | Highest p95 ΔE00 | Lowest linear Y SSIM |
|---|---:|---:|---:|---:|
| Neutral | 18/18 | 0.893308 | 2.790870 | 0.997036 |
| Adobe Color | 18/18 | 0.943864 | 2.942598 | 0.995736 |
| Adobe Monochrome | 18/18 | 0.699099 | 2.307306 | 0.993127 |

We also [measured the change from neutral](reference-rendering.md#measure-the-change-from-neutral).
Both profiles reduced RMS error relative to leaving the image neutral
on every scene. Before the green blend, the blue correction reduced
the number of Monochrome pixels at ΔE00 ≥ 3 by 1,953,694 across
432 million pixels. Across
863,820,000 adjacent pairs it missed 11,913 fewer strong gradients and
reversed 21,275 fewer, but added 4,019 spurious gradients. Of
306,135,698 pixels with a strong Monochrome change from neutral,
the correction missed 87,338 more changes and reversed 78,181 fewer.

The green blend lowered mean and p95 ΔE00 and improved linear Y SSIM
in all 54 comparisons. Across 1,296,000,000 pixels it reduced the
count at ΔE00 ≥ 3 from 19,659,685 to 13,321,101. Disagreements at
black in any channel fell from 597,452 to 593,465. At white they
rose from 696,125 to 699,467. Across 2,591,460,000 adjacent pairs,
missed strong brightness gradients fell from 18,716,633 to 18,534,361,
but increased on samples 02, 32, 33 and 44. Local errors remain
even on aligned tiles. In the 320 × 320 tile centred at (3120, 3536)
on sample 17, Adobe Color p95 rose from 6.116 to 8.261. At that stage
the 30 native 0 EV renders and ten default imports kept their RGB16 hashes.

#### Compare native GR III detail at ISO 500

The two ISO 500 imports above missed on mean colour error. Reducing
sharpening uniformly made both worse. The optional detail comparison
instead uses the difference between controlled Adobe Color and the
default import to recover fine lightness changes at red, green and
blue sites. It computes both treatments in strips from the same DNG.
A 5 × 5 neighbourhood controls the colour correction. The filter
protects dark neighbours, bright highlights and channel endpoints.

Use the same Adobe Standard DCP and Adobe Color Look as for
`--gr3-import`. The command checks EXIF ISO 500 and accepts only
black/white levels of 256/15867 or 512/15355. It requires no fitted
detail weights or Lightroom exports.

```sh
Scripts/zig.sh render -- --gr3-import-detail "$raw" "$dcp" .build/gr3-detail.tif "$color_xmp"
"$py" Scripts/reference_score.py .build/gr3-detail.tif "$imported" "$imported_repeat" --gradients
```

Both 24 MP frames passed against their own repeated Lightroom imports.
Sample 02 was upright. Sample 44 required orientation 8. Here, default
means `--gr3-import` before [fine detail recovery](#compare-default-gr-iii-detail-on-26-scenes).

| Sample | Default mean ΔE00 | Detail mean ΔE00 | Default p95 ΔE00 | Detail p95 ΔE00 | Default Y SSIM | Detail Y SSIM | Default pixels at ΔE00 ≥ 3 | Detail pixels at ΔE00 ≥ 3 |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| 02 | 1.070763 | 0.998128 | 2.411234 | 2.349480 | 0.990708 | 0.996206 | 530,582 | 496,144 |
| 44 | 1.070058 | 0.996707 | 2.371036 | 2.262424 | 0.992217 | 0.995865 | 532,840 | 460,828 |

On each frame, 32 of 48 gradient checks improved and 16 tied across
47,990,000 adjacent pairs. All 9 required and 77 additional tiles
aligned. The channel clipping masks stayed identical. Both renders
repeated exactly in RGB16. We used both scenes to tune the filter.
The smaller margin on mean ΔE00 was 0.0019. Both corrections still
need independent ISO 500 tests.

Both ISO 500 import modes use the smaller of two automatic black
estimates on the supported level pairs. The first samples every 17th
pixel from (8, 8). The second reflects those sites along the long
axis. A quarter turn exchanges the two grids. Taking the smaller
subtraction protects the shadows. Controlled renders keep one grid.

We scored the original orientations against Lightroom. For a separate
rotation check, we changed only the orientation tag on a copy of each
DNG and turned the output back. The single grid gave differences up
to 449 RGB16 codes on sample 02 and 540 on sample 44. The two grids
gave identical RGB16 pixels in both modes on both frames.

Sample 44 kept its original render. On sample 02, 68 fewer pixels
disagreed with Lightroom at black in each mode. Compared with the
previous version, 14 of 48 gradient checks worsened on the default
import and 13 on detail. The default added 71 spurious brightness
gradients across 47,990,000 adjacent pairs. Detail reduced the totals
for missed, reversed and spurious gradients in both brightness and
colour.

Keep the [offline Q3 replay](#replay-gr-iii-imports-at-iso-400-and-500)
separate. Use `--gr3-import` with `--replay-source` after the Adobe Color
XMP. Using the original directional Adobe Color input, applying replay to the
detail output raised the count of pixels at ΔE00 ≥ 3 on sample 02 by 5,361 compared
with replay on the default import. It also worsened one colour gradient
check per frame. Develop and JPEG export still use Apple RAW.

#### Compare default GR III detail on 26 scenes

The default `--gr3-import` passed all 26 untouched imports. At ISO
100 to 400 it recovers fine detail when the highlight curve is
available. At ISO 500 the default applies fine detail recovery only
to the two level pairs above.
Other imports keep their earlier processing.

The renderer compares the sharpened import with the same Adobe Color
Look before noise reduction and sharpening. The first pass uses the same 5 × 5
lightness correction as `--gr3-import-detail`, then blends colour
halfway towards a 3 × 3 binomial average away from shadows and bright
highlights. The optional ISO 500 comparison keeps its wider adaptive
colour correction.

We added eight ISO 100 and 200 DNGs from the same [Photography Blog
review](https://www.photographyblog.com/reviews/ricoh_gr_iii_review).
Samples 28, 29, 43, 57, 05, 65, 10 and 66 passed all three controlled
treatments at both exposures. Their repeated Lightroom imports
matched across batches. Seven passed the earlier import. We used
sample 65 to investigate the remaining error, so the eight are part
of the development set.

| Untouched import | Before detail | With detail |
|---|---:|---:|
| Scenes passed | 23/26 | 26/26 |
| Mean ΔE00 | 0.75185 | 0.71121 |
| Mean frame p95 ΔE00 | 1.87654 | 1.79870 |
| Mean Y SSIM | 0.994951 | 0.997135 |
| Pixels at ΔE00 ≥ 3 | 7,440,970 | 6,312,336 |
| Reversed Y gradients | 24,430,318 | 17,285,533 |
| Missed Y gradients | 11,509,107 | 9,073,783 |
| Spurious Y gradients | 8,827,710 | 8,263,540 |
| Reversed colour gradients | 1,589,604 | 1,382,623 |
| Missed colour gradients | 1,365,095 | 1,483,615 |
| Spurious colour gradients | 7,651,620 | 5,549,038 |

Each column covers 624 million pixels and 1,247,740,000 adjacent
pairs across 26 scenes. Every scene improved on mean ΔE00, p95 and Y SSIM. All
234 required tiles aligned in each version. The channel clipping
masks stayed identical. Five scenes gained spurious Y gradients and
21 missed more colour gradients. On sample 65, mean ΔE00 fell from
1.09771 to 0.97483 while missed colour gradients rose from 94,295 to
112,069.

The two ISO 500 scenes passed at mean ΔE00 of 0.99635 on sample 02
and 0.99292 on 44. Sample 02 was closest to the limit of 1. Compared
with the optional detail mode, sample 44 had 8,164 more pixels at
ΔE00 ≥ 3 with the new default. Only these two scenes cover ISO 500.

Controlled neutral, Adobe Color and Adobe Monochrome each passed
26/26 at 0 EV and 26/26 at +1 EV. All 156 controlled renders and
both optional detail renders kept identical RGB16 pixels. These
results cover native RenderPairs. Develop and JPEG export still use Apple RAW.

#### Refine GR III imports at ISO 500

On the two supported ISO 500 layouts, the default `--gr3-import` now
uses a second pass. It recovers texture from the lightness change
across two scales and smooths isolated colour noise while preserving
weak edges. It leaves the first pass intact around deep shadows,
in highlights and at channel endpoints.

We used both scenes for tuning. Each row compares 24 million pixels
against repeated untouched Lightroom Classic 16.1 imports.

| Sample | Previous mean ΔE00 | New mean ΔE00 | Previous p95 ΔE00 | New p95 ΔE00 | Previous pixels at ΔE00 ≥ 3 | New pixels at ΔE00 ≥ 3 |
|---|---:|---:|---:|---:|---:|---:|
| 02 | 0.996348 | 0.996154 | 2.331670 | 2.331170 | 477,337 | 476,694 |
| 44 | 0.992922 | 0.992399 | 2.263149 | 2.262595 | 468,992 | 468,648 |

Across 95,980,000 adjacent pairs, the second pass missed 1,777 fewer
brightness gradients and 4,888 fewer colour gradients. Of 96 gradient
checks by brightness, 48 improved and 48 tied. Both clipping masks
stayed identical. The other 24 imports at ISO 100 to 400 kept their
RGB16 values. The pass count remains 26/26. Both ISO 500 scenes
remain close to the mean ΔE00 limit of 1. Independent ISO 500
scenes are still needed.

#### Check clockwise GR III portraits

The native renderer now accepts orientation 6. It keeps the same
portrait grid as orientation 8 for the automatic black estimate and
sensor detail. Reversing the finished pixels in place turns the
result 180° without changing the order of the colour channels.

We first checked the [26-file default](#compare-default-gr-iii-detail-on-26-scenes)
on six further [Photography Blog DNGs](https://www.photographyblog.com/reviews/ricoh_gr_iii_review).
Samples 41, 42, 45, 11, 34 and 56 passed untouched import and all
three controlled treatments at 0 EV. Sample 11 resembles sample 10
from the earlier set. Across the other five, the detail pass reduced
mean import ΔE00 from 0.59047 to 0.56620. We then repeated these six
in reverse order with both Looks at +1 EV and ran a third batch
in the original order for the neutral check.

The same review supplied two original ISO 200 clockwise portraits,
04 and 06. The previous renderer rejected both. Lightroom Classic
16.1, process 15.4, exported both files four times in two different
orders. Some exports changed between runs despite matching recorded
settings. We scored every version that repeated exactly. Each file
had one additional +1 EV neutral export without a match. We excluded
those two exports. Only four of the 14 file and treatment combinations
matched across all applicable runs.

| Treatment | Files passed | Repeated versions passed | Highest mean ΔE00 | Highest p95 ΔE00 | Lowest Y SSIM |
|---|---:|---:|---:|---:|---:|
| Untouched import | 2/2 | 4/4 | 0.814365 | 2.543782 | 0.995865 |
| Neutral at 0 EV | 2/2 | 4/4 | 0.669468 | 2.222351 | 0.998325 |
| Adobe Color at 0 EV | 2/2 | 3/3 | 0.713477 | 2.493907 | 0.998445 |
| Adobe Monochrome at 0 EV | 2/2 | 3/3 | 0.477444 | 1.609007 | 0.995136 |
| Neutral at +1 EV | 2/2 | 2/2 | 0.843024 | 2.480324 | 0.996862 |
| Adobe Color at +1 EV | 2/2 | 3/3 | 0.899058 | 2.783301 | 0.997057 |
| Adobe Monochrome at +1 EV | 2/2 | 3/3 | 0.555233 | 1.706860 | 0.994578 |

Each comparison covers 24 million pixels. All nine required tiles
aligned. For each of the 14 native renders we changed only the
orientation tag to 8 on a copy and ran the previous renderer. Turning
that output 180° reproduced the new RGB16 pixels exactly.

We also changed the tags on copies of samples 33, 02 and 44 at
ISO 400 or 500. The two portrait directions matched after the same
half turn on import, controlled Adobe Color and the optional Q3
replay. Both ISO 500 detail renders matched too. These are rotation
checks on existing files. The two original clockwise files are
outside the optional replay’s ISO range.

On the six additional files, both +1 EV Looks repeated exactly
within the new batch. Each file had two versions of +1 EV neutral
across three batches. Only one version per file repeated, so we
excluded six single exports. Import and neutral at 0 EV each had two
repeated versions per file. All 24 of those comparisons passed.

| Six additional files at +1 EV | Files passed | Highest mean ΔE00 | Highest p95 ΔE00 | Lowest Y SSIM |
|---|---:|---:|---:|---:|
| Neutral | 6/6 | 0.852465 | 2.147744 | 0.998072 |
| Adobe Color | 6/6 | 0.975780 | 2.436408 | 0.997963 |
| Adobe Monochrome | 6/6 | 0.665555 | 2.759998 | 0.993292 |

Each row had 54/54 required tiles and 460/462 additional tiles
aligned at zero. The other two tiles on sample 34 were ambiguous.

Across all 34 files, untouched import passed 34/34. Neutral, Adobe
Color and Adobe Monochrome each passed 34/34 at 0 and +1 EV. We
count each file once per treatment, including development files and
similar scenes.
Develop and JPEG export still use Apple RAW.

### Check Q3 detail transfer on the GR III

We applied the [Q3 import replay](#calibrate-an-offline-q3-import-replay)
without retraining to the public GR III scene above, using the original
directional reconstruction. The first input
was the native untouched import and the second was controlled Adobe Color
with no detail filtering. Both came directly from RenderPairs. With the
local weights, comparison environment and paths from the Q3 experiment,
run this from the repository root.

```sh
"$py" -m Scripts.q3_replay apply "$weights" .build/gr3-import.tif .build/gr3-color.tif \
  .build/gr3-replay.tif --orientation 1
"$py" Scripts/reference_score.py .build/gr3-replay.tif "$imported" "$imported_repeat" --gradients
```

Replay reduced the number of pixels with ΔE00 ≥ 3 from 626,218 to
482,391 out of 24,000,000. It introduced 8,678 more spurious luminance
changes across the 47,990,000 adjacent pixel pairs. These pairs changed
by less than 0.00025 in Lightroom and by more than 0.001 in the render.

We then kept replay’s Lab colour coordinates and interpolated L* from
the native import toward replay. The last three trials also attenuated
the entire Lab correction near shadows. For each pixel, take the minimum
linear Y of the native 3 × 3 neighbourhood, subtract the listed floor,
multiply by the listed slope and clamp the weight to [0, 1]. Convert
with `Scripts.prophoto.from_lab` using the native RGB16 samples to
protect channel endpoints.

| Trial | Mean ΔE00 | p95 ΔE00 | Linear Y SSIM | Spurious Y changes | Worse checks out of 48 |
|---|---:|---:|---:|---:|---:|
| Native import | 0.90185 | 2.44142 | 0.993239 | 406,056 | 0 |
| Q3 replay | 0.80629 | 2.23454 | 0.996323 | 414,734 | 4 |
| Half L* change | 0.82589 | 2.28275 | 0.995468 | 397,736 | 3 |
| Quarter L* change | 0.84596 | 2.32900 | 0.994528 | 398,644 | 2 |
| Quarter L*, floor 1/64, slope 64 | 0.85069 | 2.34579 | 0.994505 | 399,616 | 1 |
| Quarter L*, floor 1/32, slope 32 | 0.86481 | 2.38249 | 0.994354 | 401,226 | 1 |
| Quarter L*, floor 0.025, slope 64 | 0.85747 | 2.36667 | 0.994450 | 400,672 | 0 |

Each of six brightness ranges contributes eight checks against the
native import. We count missed, reversed and spurious changes and
measure mean absolute gradient error for both linear Y and Lab colour.
Even an increase below 2 × 10⁻⁹ counts. The two intermediate shadow
floors each missed one Y error check by less than this amount.

The last trial used the Q3 replay’s existing bright-edge shadow floor
across the frame. It reduced the count of pixels at ΔE00 ≥ 3 to
571,535, preserved all channel clipping masks and repeated exactly
with 111-row and 128-row strips. All 9 registration tiles and 77
additional tiles aligned. The Q3 weights were fixed before this test,
but the Ricoh scene informed the blending choices. Test independent
GR III scenes before adopting a correction. Neither the native import
nor the desktop app uses this replay.

#### Replay GR III imports at ISO 400 and 500

With the same [local Q3 weights](#calibrate-an-offline-q3-import-replay),
the offline replay passed all three ISO 400 and 500 imports against Lightroom
Classic 16.1, process 15.4. The native renderer passed 1/3. The guard
reduced mean ΔE00 below 1 on both ISO 500 scenes.

Supply the original GR III DNG with `--gr3-dng` in place of
`--orientation`. Use the full-size native import and controlled Adobe
Color TIFFs from that exposure. Replay reads orientation 1, 6 or 8 and
accepts only the [measured ISO and sensor levels](#ten-gr-iii-scenes-at-iso-100-to-500)
for ISO 400 and 500. Append `--replay-source` to the import command
to skip the second ISO 500 pass and reproduce the input used for
calibration. ISO 400 is unchanged. Keep the ordinary controlled
Adobe Color TIFF. The replay leaves the native pixel unchanged when
the minimum linear Y in its 5 × 5 neighbourhood is at most 0.020.
Above that floor the colour correction increases more slowly than
the lightness correction.

```sh
Scripts/zig.sh render -- --gr3-import "$raw" "$dcp" .build/gr3-import-source.tif "$color_xmp" --replay-source
"$py" -m Scripts.q3_replay apply "$weights" .build/gr3-import-source.tif .build/gr3-color.tif \
  .build/gr3-guarded.tif --gr3-dng "$raw"
"$py" Scripts/reference_score.py .build/gr3-guarded.tif "$imported" "$imported_repeat" --gradients
```

With [green interpolation alone](#compare-gr-iii-green-interpolation-at-0-ev)
as the Adobe Color input and the same native import, all three replays
still passed. Mean ΔE00 was 0.85604 on sample 33, 0.99468 on 02 and
0.98283 on 44. After [0 EV highlight recovery](#recover-gr-iii-highlights-at-0-ev),
all three still passed at 0.86450, 0.99475 and 0.98266 respectively.
Using the [updated import](#compare-gr-iii-imports-at-iso-100-to-400)
on sample 33 lowered replay mean ΔE00 to 0.82393. The two ISO 500
inputs stayed the same. With [default detail](#compare-default-gr-iii-detail-on-26-scenes),
all three replays passed again. Mean ΔE00 was 0.81540 on sample 33,
0.97499 on 02 and 0.96731 on 44.
The table below uses the original directional input.

The calibration below includes an initial ISO 320 trial on sample 27.
We excluded that ISO after testing sample 32 independently.

| Sample | ISO | Native mean ΔE00 | Replay mean ΔE00 | Native p95 ΔE00 | Replay p95 ΔE00 | Native Y SSIM | Replay Y SSIM |
|---|---:|---:|---:|---:|---:|---:|---:|
| 27 | 320 | 0.892219 | 0.835432 | 1.936780 | 1.865081 | 0.994232 | 0.996724 |
| 33 | 400 | 0.920827 | 0.858256 | 2.067219 | 1.991277 | 0.994429 | 0.997084 |
| 02 | 500 | 1.070763 | 0.997814 | 2.411234 | 2.307023 | 0.990708 | 0.995244 |
| 44 | 500 | 1.070058 | 0.986669 | 2.371036 | 2.223830 | 0.992217 | 0.995322 |

On each of these four frames, 32 of 48 gradient checks improved and 16 tied.
All nine required and 77 additional tiles aligned. The RGB16 channel
endpoint masks stayed identical. Across 96 million pixels, the number
at ΔE00 ≥ 3 fell from 1,525,996 to 1,310,413. Of those that crossed
the threshold, 259,205 fell below it and 43,622 newly reached it.

In separate trials, samples 39, 12, 08 and 03
at ISO 100 or 200 regressed on 1, 7, 5 and 5 checks respectively.
We used these eight scenes to select the guard and its limits. The
weights stayed fixed. Sample 02 cleared the mean limit by only 0.002.

We then ran the frozen settings on sample 32, a second ISO 320 DNG.
All four native treatments passed. On untouched import, replay reduced
mean ΔE00 from 0.874479 to 0.830381. Linear Y RMSE rose from 0.008404
to 0.008449. Spurious colour changes among the 11,284,230 brightest-band
pairs rose from 11,048 to 11,223. Both renders repeated exactly.
Keep the native import at ISO 320. Across all ten scenes the native
import passed 8/10. Develop and JPEG export still use Apple RAW.

### Six-camera offline comparison

This comparison starts with the same 48 eligible pairs and the [earlier sensor paths](https://github.com/paulbalaji/silvergrain/tree/cca831c). It includes the new directional ZR and GR III paths, the edge changes on Q3 and ZR and the highlight guard. Both arms use the measured response. The averages weight each full-resolution frame equally.

| Treatment | Passed before | Passed after | Mean ΔE00 before | Mean ΔE00 after | Mean p95 ΔE00 before | Mean p95 ΔE00 after | Y SSIM before | Y SSIM after |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| Neutral | 9/18 | 14/18 | 0.957 | 0.840 | 2.735 | 2.393 | 0.99814 | 0.99846 |
| Adobe Color | 7/14 | 10/14 | 1.023 | 0.914 | 2.999 | 2.665 | 0.99812 | 0.99842 |
| Untouched import | 5/16 | 7/16 | 1.103 | 1.057 | 3.037 | 2.882 | 0.99288 | 0.99310 |

The [fitted response](#render-without-a-lightroom-capture) reproduced all 31 passes and 17 misses with the updated pipeline. Several treatments use the same exposure. The 48 comparisons cover 18 scenes, with one each for the GR III, α7 IV and 5D Mark IV. This set excludes the iPhone 18 Pro. Untouched R6 Mark III exports remain unstable. This comparison excludes the app and Develop edits.

### Directional interpolation on Sony α7 IV ARW2

Use an upright, full-size ILCE-7M4 compressed ARW2, a matching standalone profile and a lossless DNG conversion of **the same exposure**. The conversion supplies the calibration and baseline exposure. The original supplies the mosaic and lateral chromatic aberration tables. Use fresh destinations for each comparison.

```sh
LIBRAW_ROOT="$PWD/.build/LibRaw" Scripts/profile-probe.sh "$raw" "$dcp" auto --output "$frame" --a7iv-directional
"$py" Scripts/profile_render.py "$frame" "$dcp" "$out" --reference-dng "$converted" \
  --lens-source "$raw" --auto-black --patch-shoulder --early-shoulder --recover-green \
  --measured-tone "$ramp" --prophoto-reference "$neutral"
"$py" Scripts/reference_score.py "$out" "$neutral" "$repeat"
```

The verified frame has a 7040 × 4688 stored mosaic, a 7028 × 4688 visible area and a 7008 × 4672 crop at (12, 8). Use black 512 and white 16383. Skip the padded columns and cap the interpolation copy at white. The probe checks all 32,947,264 scaled measured sites against LibRaw, including 57,780 above white. Set `A7IV_ARW` and `LIBRAW_ROOT` for the optional measured-site and orientation tests.

For lateral correction only, the directional probe now uses the [camera warp sampler](../Zig/warp_probe.zig) for each nonidentity plane. Its cubic kernel assigns weight to neighbouring samples even at zero fractional displacement. A zero knot inside a red or blue correction table still needs that footprint. Green and wholly uncorrected planes pass through exactly. The ordinary DHT/DCB and combined distortion paths keep Keys interpolation.

The following results use one 32,741,376-pixel controlled neutral pair with a stable Lightroom repeat. Its conversion confirmed +0.35 EV and unity reference scale. Both arms use the same measured response and camera profile. The earlier arm uses DHT/DCB with cross chroma and green detail. The new arm omits both filters.

| Measurement | Previous | Directional |
|---|---:|---:|
| Mean ΔE00 | 1.286 | 0.815 |
| p95 ΔE00 | 3.509 | 2.213 |
| Y SSIM | 0.99787 | 0.99866 |
| Black disagreements in pixels | 5,380 | 5,419 |
| White disagreements in pixels | 215 | 132 |
| Passed frames | 0/1 | 1/1 |

Directional interpolation with Keys alone missed at 1.150 mean and 3.458 p95. Changing the sampler alone on the earlier decoder also missed at 1.088 mean and 2.718 p95. Both the measured and fitted curves passed with the changes together. All nine required and 77 additional tiles aligned.

Untouched import remains open. With directional interpolation and distortion enabled, replacing Keys with the same cubic sampler lowered Y SSIM from 0.98418 to 0.98272 and raised mean ΔE00 from 1.372 to 1.377. Keep that change out of the distortion path. Check another scene and lens before generalising.

With this neutral result, the [six-camera offline comparison](#six-camera-offline-comparison) moves from 14/18 to 15/18 neutral passes. Adobe Color stays at 10/14 and untouched import at 7/16. This six-camera comparison excludes the iPhone 18 Pro and Develop edits.

#### Decode the compressed Sony mosaic in Zig

The [native probe](../Zig/arw2_render.zig) reads one upright, full-size
ILCE-7M4 compressed RAW layout. It writes the visible camera RGB16
buffer and metadata consumed by the same offline renderer as the
LibRaw probe. No desktop setting changes. See the [lossless tests](#decode-lossless-sony-tiles-and-check-both-adobe-profiles)
below. Uncompressed RAW, smaller images and other orientations are untested.

Use Zig 0.17.1 and a new private output directory. Keep the original
and its matching DNG conversion together. Verify the sensor samples
before reusing the conversion’s calibration, crop and warp.

```sh
.build/toolchain/bin/python-zig run Zig/arw2_render.zig -OReleaseSafe -- "$raw" "$frame"
"$py" Scripts/profile_render.py "$frame" "$dcp" "$out" \
  --reference-dng "$converted" --camera-warp --bicubic --auto-black \
  --patch-shoulder --early-shoulder --recover-green --fitted-tone \
  --enhanced-profile "$look" --prophoto-reference "$colour"
"$py" Scripts/reference_score.py "$out" "$colour" "$colour_repeat" --gradients
```

Set `dcp` to Sony ILCE-7M4 Adobe Standard, `look` to Adobe Color and
`colour` and `colour_repeat` to the controlled Adobe Color pair. For each
other treatment use its own ProPhoto pair and a fresh destination.

* For neutral, omit the enhanced profile. Test both the converted DNG
  warp above and the original ARW optics. For the latter replace
  `--camera-warp --bicubic` with `--lens-source "$raw"`.
* For Adobe Monochrome, use the original lens source and replace the
  enhanced profile with `--monochrome-profile "$mono"`. This direct
  projection omits the profile’s +8 Clarity.
* For untouched import, retain the converted warp and Adobe Color.
  Add `--sony-distortion --sony-vignette "$lcp" --import-iso 250 --import-detail`
  for the tested FE 50mm F2.5 G, ISO 250 frame. The conversion supplies
  BaselineSharpness 1.33. The matching local lens profile supplies shading.

The [unpacker](../Zig/arw2_decode.zig) reads alternating even and odd
groups of 16 samples. The four knees in tag `0x7010` expand the stored
codes. The [reader](../Zig/arw2_input.zig) validates both green gains
in `0x7313` and takes the As Shot neutral from those RGGB gains.

On raw.pixls.us 6932 the unpacked mosaic matched LibRaw on all
33,003,520 samples, including padding. The paired DNG clipped 57,978
above-white samples to 16383, including 57,780 visible samples. All
other codes matched. The probe caps the visible copy before interpolation
and restores measured channels with single-precision scaling and
truncation. All 98,841,792 visible RGB16 channel values matched the
LibRaw-backed directional probe. Compare the `camera.bin` files with
`cmp` after running the two probes to separate directories.

Append `--relative` after `"$frame"` to compare the relative interpolation
used on the Q3 at these same sensor levels. Both methods keep the same
32,947,264 measured sites. Here are the fitted SDR results against
Lightroom Classic 16.1, process 15.4, on **one** public exposure. Each
comparison covered 32,741,376 pixels.

| Treatment | Mean ΔE00 before | Mean ΔE00 relative | p95 ΔE00 before | p95 ΔE00 relative | Y SSIM before | Y SSIM relative |
|---|---:|---:|---:|---:|---:|---:|
| Neutral, ARW optics | 0.81550 | 0.72782 | 2.21258 | 1.88387 | 0.998660 | 0.998927 |
| Neutral, DNG optics | 0.72965 | 0.63355 | 1.90716 | 1.52175 | 0.998679 | 0.998948 |
| Adobe Color | 0.81658 | 0.71889 | 2.09899 | 1.72909 | 0.998636 | 0.998911 |
| Adobe Monochrome | 0.55549 | 0.50417 | 1.34454 | 1.17865 | 0.996047 | 0.997085 |
| Untouched import | 0.98106 | 0.94429 | 2.29777 | 2.14325 | 0.994180 | 0.995028 |

All comparisons passed and all nine primary and 77 dense tiles aligned.
The two neutral rows share a reference. The original directional path
reproduced all five existing RGB16 outputs exactly. Adobe Color and
untouched import also passed with both methods on the measured ramp.

Relative interpolation reduced the count of pixels at ΔE00 ≥ 3 from
683,854 to 406,524 in Adobe Color and from 84,800 to 25,141 in Adobe
Monochrome. It added two white disagreements in each neutral check
and one black disagreement on untouched import.
On untouched import it increased missed luminance transitions from
661,478 to 687,936 and spurious colour transitions from 161,088 to
173,694 over 65,471,072 adjacent pairs. Keep it opt-in pending another
scene and a check of shadow detail.

#### Test the Q3 correction on the compressed α7 IV import

Use the [frozen Q3 replay and GR III blend](#check-q3-detail-transfer-on-the-gr-iii)
on the 50mm frame above, orientation 1. For the second input render the
same Adobe Color import without `--import-iso` or `--import-detail`.
Keep distortion and lens shading on both inputs so their geometry matches.
For the half-chroma trial, keep replay lightness and average each D50 Lab
colour coordinate with the corresponding native value. Preserve the native channel
endpoints with `Scripts.prophoto.from_lab`.

| Import | Mean ΔE00 | p95 ΔE00 | Y SSIM | Spurious colour changes | Worse checks out of 48 |
|---|---:|---:|---:|---:|---:|
| Directional | 0.98106 | 2.29777 | 0.994180 | 161,088 | 0 |
| Q3 replay | 0.86241 | 2.07191 | 0.996701 | 179,119 | 9 |
| GR III blend | 0.91331 | 2.18848 | 0.995101 | 181,672 | 9 |
| Half chroma | 0.88266 | 2.09032 | 0.996701 | 161,519 | 3 |

The replay reduced missed luminance transitions by 167,073 across
65,471,072 adjacent pairs. Even at half chroma it introduced 431 extra
spurious colour changes. We rejected all three corrections.

#### Decode lossless Sony tiles and check both Adobe profiles

The [same Zig probe](../Zig/arw2_render.zig) also reads upright, full-size
lossless α7 IV ARWs. We used the six original [dkamera sample RAWs](https://www.dkamera.de/testbericht/sony-alpha-7-iv/beispielaufnahmen.html)
in order, with the FE 24–105mm F4 G OSS. Frames 01–05 are ISO 100 and
06 is ISO 12,800. Keep these separate from the compressed 50mm exposure
and the earlier six-camera comparison.

The [lossless decoder](../Zig/sony_lossless.zig) reads 140 tiles of
512 × 512 samples per file. Each JPEG uses four 14-bit components and
horizontal prediction. Each group supplies a 2 × 2 RGGB cell. The TIFF
index lists tiles across rows, while the strip stores them down columns.
All 220,200,960 samples in the six 7168 × 5120 buffers matched LibRaw,
including padding. The ISO 12,800 frame had 1,496 zero codes in the
visible area. This layout retains them below the black level of 512.

Convert each original to a separate lossless DNG in Lightroom. All six
7038 × 4686 DNG mosaics matched the top left of their respective sensor
buffers. Both interpolators use the same 7028 × 4688 visible area as
LibRaw and preserve all 197,683,584 measured channels across the six
files. The converted warp uses the intersection, **7028 × 4686**, with
its optical centre at (3519, 2343) in DNG coordinates. The crop remains
7008 × 4672 at (12, 8).

Repeat the fitted SDR commands above using each RAW and its own DNG.
Use the converted bicubic warp for Adobe Color and the original ARW
optics for controlled neutral and Adobe Monochrome. The Monochrome
projection still omits +8 Clarity. Lightroom Classic 16.1, process 15.4,
repeated the untouched, neutral, Color and Monochrome exports exactly
on each frame. Each comparison covers 32,741,376 pixels.

All five ISO 100 frames passed all three treatments with both methods.
The ISO 12,800 frame missed all three with both methods. All nine primary
and 77 dense tiles aligned in each of these 36 comparisons. ISO 100
values average the five frame scores with equal weight, including the
per-frame p95. ISO 12,800 is a single frame.

| ISO | Treatment | Mean ΔE00 directional | Mean ΔE00 relative | p95 ΔE00 directional | p95 ΔE00 relative | Y SSIM directional | Y SSIM relative |
|---|---|---:|---:|---:|---:|---:|---:|
| 100 | Neutral | 0.68487 | 0.62558 | 2.03141 | 1.78545 | 0.998849 | 0.998994 |
| 100 | Adobe Color | 0.73611 | 0.66788 | 2.28245 | 2.01300 | 0.998811 | 0.998979 |
| 100 | Adobe Monochrome | 0.47697 | 0.47013 | 1.50101 | 1.47338 | 0.996494 | 0.996874 |
| 12,800 | Neutral | 3.59027 | 4.29490 | 8.44588 | 10.47326 | 0.982799 | 0.974303 |
| 12,800 | Adobe Color | 3.50441 | 4.24020 | 8.38148 | 10.67118 | 0.982695 | 0.974364 |
| 12,800 | Adobe Monochrome | 1.02918 | 1.18743 | 2.93888 | 3.50208 | 0.973476 | 0.963317 |

Relative interpolation lowered the mean Adobe Color error on every
ISO 100 frame. Across 163,706,880 pixels, the number with ΔE00 ≥ 3
fell from 4,720,740 to 3,398,819. Frame 05 lost luminance similarity in
Adobe Color. The ISO 12,800 frame got worse on all three measures for
both profiles. We kept directional interpolation as the default. Adding
`--cross-chroma` to directional Adobe Color on 06 raised mean ΔE00
from 3.50441 to 3.57685. Adding `--green-detail` as well raised it to
3.60796.

The first zoom import trial missed the targets. Five files use a different
scale for the first distortion coefficient at 24mm. A separate trial
decoded that scale, allowed the centre to expand inside the available
margins and interpolated local lens shading by aperture and focal length.
None of the five eligible comparisons passed. Frame 04 at 42mm failed
registration. We rejected that trial and kept the 50mm settings specific
to the original exposure.

#### Test lossless Sony Monochrome at ISO 12800

For the sixth lossless α7 IV exposure only, try the offline
`--mono-noise` option. Use new paths for both the probe and the TIFF.
Supply the original ARW, its Lightroom DNG conversion, the matching Adobe
Standard DCP, the local Adobe Monochrome XMP and both controlled
Monochrome exports from the same batch.

```sh
.build/toolchain/bin/python-zig run Zig/arw2_render.zig -OReleaseSafe -- "$raw" "$frame" --mono-noise
"$py" Scripts/profile_render.py "$frame" "$dcp" "$out" \
  --reference-dng "$converted" --lens-source "$raw" --auto-black \
  --patch-shoulder --early-shoulder --recover-green --fitted-tone \
  --monochrome-profile "$mono" --prophoto-reference "$gray"
"$py" Scripts/reference_score.py "$out" "$gray" "$gray_repeat" --gradients
```

The [signed reconstruction](../Zig/cr2_noise.zig) subtracts 512 before
interpolating the two green phases and fitting local colour. It uses
the square root of the as-shot gains during reconstruction and keeps the
original neutral for development. It replaces measured samples, including
those below black. After the usual projection to ProPhoto RGB16, apply
`z + 0.08 z (1 − z) (2 z − 1)` to each encoded grey value scaled to
[0, 1]. This point curve preserves both endpoints. We still omit
the profile’s +8 Clarity adjustment.

All three rows use the same 32,741,376 pixels. This exposure informed
both the reconstruction and contrast experiments. It is the only
ISO 12,800 example. Both final runs matched in RGB16 and aligned at zero
on all nine primary and 77 dense tiles.

| Method | Mean ΔE00 | p95 ΔE00 | Y SSIM | Pixels with ΔE00 ≥ 3 | Black disagreements |
|---|---:|---:|---:|---:|---:|
| Directional | 1.02918 | 2.93888 | 0.973476 | 1,528,235 | 589,145 |
| Signed, before contrast | 0.73407 | 2.00120 | 0.989348 | 313,473 | 406,517 |
| Signed with contrast | 0.67339 | 2.03415 | 0.990449 | 386,682 | 406,517 |

Only the last row passed. Contrast increased p95 and added 73,209
pixels with ΔE00 ≥ 3 over signed reconstruction alone. Compared with
directional, missed, reversed and spurious luminance changes fell in
each of six brightness bands. White disagreements stayed at 9,692.
Pixels black only in the candidate rose from 3,625 to 35,419.

On frame 05 at ISO 100 the same trial raised mean ΔE00 from 0.52103
to 0.58108, worsened all 18 luminance event counts and left one dense
tile ambiguous. The option accepts only lossless ISO 12,800. Keep the
default for all other exposures. Controlled Adobe Color and untouched
import at ISO 12,800 remain open.

#### Correct Sony zoom geometry on import

We repeated the six lossless exposures above with three Lightroom Classic
16.1 treatments. Export each twice in ProPhoto RGB16. Keep Adobe Color,
as-shot white balance, sharpening 40, luminance NR 0 and colour NR 25.
Start with untouched import, set only lens vignetting to zero, then turn
off the lens profile. All 18 pairs repeated exactly within this batch.
Four imports differed from the earlier batch, so both columns below use
the new references. All six exposures informed the experiment.

Use the directional probe and the fitted SDR Adobe Color command above
with each matching DNG, `--camera-warp --bicubic` and the import ICC.
Add `--sony-distortion --sony-vignette "$lcp" --import-iso "$iso" --import-detail`
for untouched import. Use the recorded ISO and the local RAW LCP for the
FE 24–105mm F4 G OSS. Omit only `--sony-vignette "$lcp"` for the second
treatment. Use new output paths for every comparison.

The [reader](../Scripts/sony_ca.py) decodes the first distortion term
in Q15 at 24mm and Q30 at 42mm. The other terms are Q30. For the lossless
zoom, interpolate shading first in APEX aperture and then in focal length
in mm at the single calibrated focus distance. Keep the 50mm prime on
its exact calibration.

For radial polynomial P in squared radius, find the largest multiple
of 1/32768 with `0 < s ≤ 1/r` and `s P((s r)²) ≤ 1`. Use the farthest crop corner
for pincushion distortion. When the centre expands, reserve one sample
at the nearest crop edge. Measure r in half-diagonals of the converted
sensor. This gave 32763/32768 at 24mm and 32775/32768 at 42mm. Scale
the four terms by s, s³, s⁵ and s⁷ before [cubic sampling](../Zig/sony_ca.zig).
The lens-only check compared profile off against vignetting off on 1,461
common tiles out of 1,482. The mean of the six median displacements
fell from 0.372 to 0.013 pixels.

Each untouched comparison covers 32,741,376 pixels. The baseline is the
earlier experimental zoom correction without crop normalization. Frame
04 failed registration there and has no eligible baseline score.

| Frame | ISO | Mean ΔE00 before | Mean ΔE00 after | p95 ΔE00 before | p95 ΔE00 after | Y SSIM before | Y SSIM after |
|---|---:|---:|---:|---:|---:|---:|---:|
| 01 | 100 | 1.05963 | 0.79328 | 3.66477 | 2.52514 | 0.985874 | 0.994676 |
| 02 | 100 | 0.88848 | 0.70348 | 2.96115 | 2.07198 | 0.990001 | 0.996406 |
| 03 | 100 | 1.14069 | 0.84837 | 3.55364 | 2.41308 | 0.986426 | 0.996391 |
| 04 | 100 | — | 0.38528 | — | 1.21861 | — | 0.995823 |
| 05 | 100 | 1.14856 | 0.88568 | 3.69293 | 2.57050 | 0.979391 | 0.993601 |
| 06 | 12,800 | 7.69828 | 7.55672 | 18.23877 | 18.22711 | 0.934276 | 0.950693 |

Only 02 passed before. After correction, 01–05 passed with and without
shading. All 12 comparisons aligned on all nine primary and 77 dense
tiles. On 03, black endpoint disagreements rose from 275 to 279. No
gradient measure worsened on the four comparable ISO 100 imports. On 06,
six of 48 gradient measures worsened and both treatments still missed.
These are offline results on one lens, with no held-out exposure.

#### Render a Sony SDR comparison

For a supported upright, full-size α7 IV ARW, RenderPairs can go straight
from the original to a new 7008 × 4672 ProPhoto RGB16 TIFF. Supply the
local Sony ILCE-7M4 Adobe Standard DCP. For either Look, also supply its
local XMP. Rendering needs no converted DNG or Lightroom export.

```sh
Scripts/zig.sh render -- --a7iv-sdr "$raw" "$dcp" "$neutral_out"
Scripts/zig.sh render -- --a7iv-sdr "$raw" "$dcp" "$color_out" "$color"
Scripts/zig.sh render -- --a7iv-sdr "$raw" "$dcp" "$mono_out" "$mono"
# Only for lossless ISO 12800 with the Adobe Monochrome Look
Scripts/zig.sh render -- --a7iv-mono-noise "$raw" "$dcp" "$noise_out" "$mono"
```

The [desktop TIFF command](../README.md#export-a-sony-α7-iv-profile-tiff)
uses the same controlled Adobe Color and Adobe Monochrome renderer at
0 EV. It checks the original for the ILCE-7M4 model, upright orientation,
the full-size mosaic and active lateral correction tables. Use compressed at ISO 100–250 or lossless at ISO 100–6400.
Monochrome approximates +8 Clarity on compressed ISO 250 and lossless ISO 100. Both profiles skip optional import
distortion and shading, import detail
and Develop adjustments. Neutral and +1 EV remain offline.

Before the contrast pass, desktop exports matched the offline renderer exactly on six public ARWs
per Look, one compressed and five lossless. All 12 TIFFs passed against
repeat Lightroom Classic 16.1 exports. Each frame had 32,741,376 pixels,
nine aligned registration tiles and 77 aligned dense tiles. The table
shows the worst value of each metric across the six frames.

| Desktop Look | Highest mean ΔE00 | Highest p95 ΔE00 | Lowest Y SSIM |
|---|---:|---:|---:|
| Adobe Color | 0.91469 | 2.70188 | 0.998258 |
| Adobe Monochrome | 0.55331 | 1.71044 | 0.995293 |

On the single compressed ISO 250 original, a local lightness pass now
reduces fine peaks and adds broader contrast in the midtones. It leaves
deep shadows and highlights alone. At +1 EV the correction reaches
further into the shadows.

Each row covers 32,741,376 pixels from the same ARW against repeated
Lightroom Classic 16.1 exports (build 202612111216, process 15.4).
All 9 required and 77 additional tiles aligned at each exposure.

| Exposure | Mean ΔE00 before | Mean ΔE00 after | p95 ΔE00 before | p95 ΔE00 after | Y SSIM before | Y SSIM after | Pixels ≥3 before | Pixels ≥3 after |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| 0 EV | 0.55331 | 0.51999 | 1.33550 | 1.24749 | 0.996091 | 0.996460 | 83,307 | 77,682 |
| +1 EV | 0.61928 | 0.58392 | 1.65279 | 1.55949 | 0.994921 | 0.995222 | 131,853 | 110,415 |

Mean ΔE00 fell in all 128 regions across the two 8×8 grids. At pixel
and 4×4 scales we measured Y gradient error and counts of missed,
reversed and spurious gradients in six brightness bands. Of 96 checks,
73 improved and 23 tied. Black and white masks stayed unchanged.
At +1 EV, 262,792 pixels still disagree with Lightroom on white clipping.

We also compared the change in L* from 0 to +1 EV across the two
reference batches. A stronger correction reduced error at each exposure
but raised the RMS error in the change from 0.3750 to 0.3918 L*. With
the lower gains above it fell to 0.3546 L*. Pixels with an error of
at least 3 L* in the change fell from 10,827 to 10,795. The two
exposures do not establish transfer to another scene.

The first lossless ISO 100 pass used a lighter correction. Applying the
compressed settings at 0 EV missed 599 additional edges on one frame
after 4×4 pooling. Reducing the fine correction and tapering contrast
below 30 L* at 0 EV and 36 L* at +1 EV cut misses by 19 on that frame.
At +1 EV that pass brightened only the lighter side of edges.

These are averages of full-frame measurements against repeated controlled
Lightroom exports from the same version. Each frame has 32,741,376 pixels.
All nine required tiles aligned. At +1 EV one frame aligned on 76 of 77
additional tiles. We excluded a fifth +1 EV frame with only eight required
tiles aligned.

| Exposure | Frames | Mean ΔE00 before | Mean ΔE00 after | Mean p95 ΔE00 before | Mean p95 ΔE00 after | Y SSIM before | Y SSIM after |
|---|---:|---:|---:|---:|---:|---:|---:|
| 0 EV | 5 | 0.47516 | 0.46427 | 1.49499 | 1.44229 | 0.996506 | 0.996668 |
| +1 EV | 4 | 0.51243 | 0.50383 | 1.46667 | 1.43873 | 0.996291 | 0.996443 |

Every frame improved on the three measures above, Y RMSE, the change
in L* from neutral and the count of pixels at or above 3 ΔE00. On the
four matched pairs, mean RMS error in the change from 0 to +1 EV fell
from 0.37672 to 0.36870 L*. Pixels with at least 3 L* of error in that
change fell from 105,192 to 103,414 across 130,965,504 pixels.

Whole-frame gradient error and missed, reversed and spurious edge counts
fell at both scales. Across brightness bands, 250 of 432 checks improved,
164 tied and 18 worsened, including up to 25 more misses in a pooled band.
Mean ΔE00 rose in 45 of 576 regions across the 8×8 grids, by at most
0.03260. Black and white masks stayed unchanged. These are calibration
results on five public files from one zoom lens.

A later experiment projected saturated blues to grey before both tone
curves. It faded in between 50% and 75% saturation after the Look table.
On the four matched pairs above, this cut the count of exposure errors
of at least 3 L* from 103,414 to 14,130. It also raised at least one
whole-frame edge count on seven of the nine renders.

The [neutral comparison](reference-rendering.md#compare-the-change-from-0-to-1-ev)
found a second problem. Of 130,965,504 pixels, Lightroom’s Monochrome
effect relative to neutral changed by more than 1 L* at 61,483,244.
The experiment reduced the pooled RMS error in that change from
0.37083 to 0.36642 L*, but reversed its direction at 72,641 pixels,
up from 72,054. Reversals increased on two of the four pairs. We rejected
that blue-only adjustment.

**Lossless ISO 100 Monochrome.** The current renderer keeps two grey
values from one Look table lookup. One uses D50 luminance after both
curves. The other projects hue before the curves, using the same chart
fit as the iPhone. Two 33×33 box means separate the broad difference
in L* from fine detail. The early projection supplies one eighth of
the broad change. Between 16 and 44 L*, its share of fine detail rises
from one eighth to five eighths and the local contrast gain rises from
one eighth to one half. The same rule applies at both exposures.

Against the first lossless pass on the same five public zoom files,
all nine registered renders improved on the measures below, Y RMSE
and the count of pixels at or above 3 ΔE00. The fifth +1 EV frame
remains excluded.

| Exposure | Frames | Mean ΔE00 before | Mean ΔE00 after | Mean p95 ΔE00 before | Mean p95 ΔE00 after | Y SSIM before | Y SSIM after |
|---|---:|---:|---:|---:|---:|---:|---:|
| 0 EV | 5 | 0.46427 | 0.42314 | 1.44229 | 1.31602 | 0.996668 | 0.997307 |
| +1 EV | 4 | 0.50383 | 0.45303 | 1.43873 | 1.26419 | 0.996443 | 0.997296 |

Across the four matched pairs, mean RMS error in the change from 0 to
+1 EV fell from 0.36870 to 0.31152 L*. Errors of at least 3 L* fell
from 103,414 to 22,653 of 130,965,504 pixels. Of 432 gradient checks
by brightness band at native size and after 4×4 pooling, 383 improved
and 49 tied. Black and white masks stayed identical. Mean ΔE00 rose in
58 of 576 regions on the 8×8 grids, by at most 0.04993. These files
are a calibration set from one zoom lens.

We rejected a further change to the shared reconstruction on these
lossless ISO 100 files. In blue areas the trial lifted interpolated
green toward the lowest of four brighter measured green neighbours,
with less correction across high-contrast edges. On frame 3 it removed
1,285 Adobe Color and 1,288 Adobe Monochrome one-stop errors of at least
3 L* each across 32,741,376 pixels. At 0 EV, fewer native Y edges
reversed direction but more reversed at [quarter size](#check-shadow-detail).

| Frame and treatment | Scale | Strong reference Y pairs | Reversed before | Reversed in trial |
|---|---|---:|---:|---:|
| 1 Adobe Color | Native | 48,783,710 | 760,944 | 760,931 |
| 1 Adobe Color | 4×4 | 3,123,175 | 1,776 | 1,777 |
| 3 Neutral | Native | 45,873,608 | 544,602 | 544,202 |
| 3 Neutral | 4×4 | 2,930,888 | 1,453 | 1,459 |

The [paired replay](reference-rendering.md#compare-the-paired-replay-on-the-sony-α7-iv)
supplies its own contrast. To reproduce its original Monochrome input,
append `--replay-source` after the Monochrome XMP and before any
`--perturbed` flag. The lens comparisons below predate the contrast pass.

Both measured layouts use +0.35 EV before the profile offset. The renderer
uses the ARW as-shot neutral and the DCP directly. The diagonal calibration
in the DNG conversions varied across the sample set. Applying the prime
frame’s diagonal to every file raised its own Adobe Color mean ΔE00 from
0.90702 to 0.90729 with interpolated lens tables. We dropped that trial.
The fitted shoulder requires a peak gain between 1.5 and 4.

The original must signal lateral correction and contain 16 signed knots
per corrected plane. Project them using the [radial fit](#check-the-converted-α7-iv-warp)
and sample the visible margins before cropping. The centre is half the
7040 × 4688 compressed or 7038 × 4686 lossless conversion extent. Green
stays fixed. All 56 red and blue coefficients on the seven public files
matched their individual DNG conversions within 1.4 × 10⁻¹⁴.

We compared two native runs with identical reconstruction, white balance,
profiles and tone. Only the lens calculation changed from interpolating
the ARW tables to projecting them. Each row averages six per-frame results
from Lightroom Classic 16.1, process 15.4, on one compressed ISO 250 frame
and five lossless ISO 100 frames. Each frame has 32,741,376 pixels.

| Controlled treatment | Mean ΔE00 before | Mean ΔE00 after | Mean p95 ΔE00 before | Mean p95 ΔE00 after | Mean Y SSIM before | Mean Y SSIM after |
|---|---:|---:|---:|---:|---:|---:|
| Neutral | 0.70393 | 0.67795 | 2.06175 | 1.96538 | 0.998815 | 0.998828 |
| Adobe Color | 0.77426 | 0.74795 | 2.34701 | 2.25267 | 0.998765 | 0.998779 |
| Adobe Monochrome | 0.48903 | 0.48818 | 1.47215 | 1.46841 | 0.996419 | 0.996437 |

All 18 passed both ways. Mean and p95 error fell on every comparison.
One Monochrome Y SSIM fell by 0.000004. Across 196,448,256 Adobe Color
pixels the count at ΔE00 ≥ 3 fell from 5,965,783 to 5,408,009. Black
disagreements rose from 31,452 to 31,468. White disagreements held at 94,297.

The remaining lossless frame is the single ISO 12800 example. The last
row uses [signed reconstruction and contrast](#test-lossless-sony-monochrome-at-iso-12800)
before the [detail correction](#recover-sony-monochrome-detail-at-iso-12800).

| ISO 12800 treatment | Mean ΔE00 before | Mean ΔE00 after | p95 ΔE00 before | p95 ΔE00 after | Y SSIM before | Y SSIM after |
|---|---:|---:|---:|---:|---:|---:|
| Neutral | 3.58946 | 3.57335 | 8.44299 | 8.38992 | 0.982724 | 0.982713 |
| Adobe Color | 3.52086 | 3.50575 | 8.43611 | 8.38223 | 0.982613 | 0.982598 |
| Adobe Monochrome | 1.03146 | 1.03229 | 2.94489 | 2.94648 | 0.973394 | 0.973358 |
| Adobe Monochrome with signed reconstruction | 0.67139 | 0.67009 | 2.02655 | 2.02262 | 0.990473 | 0.990502 |

Only the signed Monochrome comparison passed at ISO 12800. Its black
disagreements rose from 406,517 to 409,353. Directional Monochrome
worsened on all three measures. The signed option remains explicit.
All 22 projected outputs aligned on all 9 required and 77 additional
tiles and repeated with identical RGB16 pixels. Count the two Monochrome methods as one exposure.

#### Compare Sony neutral and Adobe Color at ISO 12800

Use `--a7iv-sdr-noise` with an upright, full-size lossless ISO 12800
α7 IV ARW and the same Adobe Standard DCP as above. Add the Adobe Color
XMP only for the second comparison. Use a new output path for each.

```sh
Scripts/zig.sh render -- --a7iv-sdr-noise "$raw" "$dcp" "$neutral_out"
Scripts/zig.sh render -- --a7iv-sdr-noise "$raw" "$dcp" "$color_out" "$color"
```

The experiment uses the [signed Monochrome reconstruction](#test-lossless-sony-monochrome-at-iso-12800)
with the square roots of the as-shot gains. It restores half the chroma
residual from the local fit. As white-balanced brightness rises from
512 to 1024 in 16-bit camera codes, the blend shifts linearly to
directional chroma. It preserves the brightness of the signed estimate
before clipping. The Monochrome contrast curve stays off.
The following table isolates reconstruction before the
[final colour detail pass](#recover-sony-colour-detail-at-iso-12800).

We compared both modes with repeated Lightroom Classic 16.1 exports
at 0 EV, process 15.4. The single [lossless frame 06](#decode-lossless-sony-tiles-and-check-both-adobe-profiles)
informed the experiment. All 9 required and 77 additional tiles aligned
on each comparison. Both filtered renders cleared the Y SSIM threshold.
All four renders missed the mean and p95 colour targets.

| Measure | Neutral standard | Neutral filtered | Adobe Color standard | Adobe Color filtered |
|---|---:|---:|---:|---:|
| Mean ΔE00 | 3.57335 | 2.74409 | 3.50575 | 2.72861 |
| p95 ΔE00 | 8.38992 | 6.39022 | 8.38223 | 6.55165 |
| Linear Y SSIM | 0.982713 | 0.991603 | 0.982598 | 0.991387 |
| Pixels with ΔE00 ≥ 3 | 16,127,926 | 11,124,065 | 15,572,147 | 11,003,399 |
| Black disagreements | 4,518,654 | 4,327,457 | 4,659,789 | 4,468,558 |
| White disagreements | 3,684 | 3,683 | 9,886 | 9,886 |

Each column covers 32,741,376 pixels and 65,471,072 adjacent pairs.
All 96 gradient checks improved across both treatments. Each of six
brightness bands had fewer missed, reversed and spurious changes and a
lower mean absolute error for both luminance and colour. With a quarter
of the chroma residual, Adobe Color mean ΔE00 fell further to 2.69935
but neutral missed 3,275 more colour edges than standard in the darkest
band and 93 more in the next. We kept half the residual.

Pixels black only in the candidate rose from 7 to 553 for neutral and
from 7 to 536 for Adobe Color. Lightroom clipped one or two channels to
black on 3,979,189 neutral pixels and 4,119,468 Adobe Color pixels.
Neither native mode reproduced partial black clipping. Test another
exposure before changing defaults. The standard `--a7iv-sdr` mode,
untouched import and desktop app are unchanged.

#### Compare Sony at +1 EV

Append `--perturbed` as the last argument on the three controlled α7 IV
commands. `--a7iv-mono-noise` requires the Monochrome Look. Both import commands reject it. For example, run

```sh
Scripts/zig.sh render -- --a7iv-sdr "$raw" "$dcp" "$color_plus" "$color" --perturbed
Scripts/zig.sh render -- --a7iv-sdr "$raw" "$dcp" "$mono_plus" "$mono" --perturbed
```

The following comparison predates local contrast on both measured layouts.
Lightroom Classic 16.1 reproduced all nine exports per frame across two
runs on seven public ARWs. We compared the +1 EV Looks to their own repeats
and the neutral render to the two independent +1 EV neutral exports. Each
comparison covers 32,741,376 pixels. The compressed ISO 250 frame and four
lossless ISO 100 frames passed all three treatments. Another ISO 100 frame
had only eight reliable registration tiles out of nine. We excluded it
from all scores. The five passing frames had 384 of 385 dense tiles at
zero displacement per Look. The averages below give each frame equal weight.

| Treatment at +1 EV | Passed / eligible | Mean ΔE00 | Mean frame p95 ΔE00 | Mean Y SSIM |
|---|---:|---:|---:|---:|
| Neutral | 5/5 | 0.681024 | 2.037340 | 0.998526 |
| Adobe Color | 5/5 | 0.710407 | 2.246161 | 0.998436 |
| Adobe Monochrome | 5/5 | 0.533801 | 1.503892 | 0.996017 |

The renderer doubles scene gain and keeps the base highlight curve.
Advancing its lookup by one stop up to the calibrated limit reduced mean
Adobe Color error by 0.000011 ΔE00 but increased white disagreements on
all five frames. With the base curve, Adobe Color white disagreements fell
from 745,036 to 722,106 and Monochrome from 660,198 to 637,246 per
163,706,880 pixels. Adobe Color missed 1,399 fewer luminance changes
but reversed 158 more colour changes over 327,355,360 adjacent pairs.


| ISO 12800 at +1 EV | Mean ΔE00 | p95 ΔE00 | Y SSIM |
|---|---:|---:|---:|
| Neutral | 4.859275 | 11.853751 | 0.964586 |
| Neutral filtered before detail correction | 3.658802 | 8.638074 | 0.982497 |
| Adobe Color | 4.868943 | 11.807021 | 0.964167 |
| Adobe Color filtered before detail correction | 3.695078 | 8.773585 | 0.981963 |
| Adobe Monochrome | 1.649920 | 4.528114 | 0.949356 |
| Adobe Monochrome filtered before detail correction | 1.008979 | 2.773677 | 0.980913 |

Filtering Adobe Color missed 3,537 more colour changes in the darkest
band. Removing the existing Monochrome contrast correction reduced missed
luminance changes by 35,618 but raised mean ΔE00 to 1.192616 and p95 to
3.115097, and lowered Y SSIM to 0.977690. One noisy scene cannot establish
a general noise correction. Monochrome still omits the Look’s +8 Clarity.

#### Recover Sony colour detail at ISO 12800

The offline `--a7iv-sdr-noise` comparison now corrects fine detail after
projection to ProPhoto RGB16. Use the same commands above, adding
`--perturbed` last for +1 EV. The standard renderer, Monochrome and
untouched imports bypass this step.

We compared the signed reconstruction alone with the final render
against Lightroom Classic 16.1, process 15.4. Each row covers 32,741,376
pixels of the same public lossless ARW. Each reference had a matching
repeat. The native renders repeated exactly in RGB16 and aligned on
all 9 required and 77 dense tiles.

| Profile | EV | Mean ΔE00 before | Mean ΔE00 after | p95 ΔE00 before | p95 ΔE00 after | Y SSIM before | Y SSIM after | Pixels at ΔE00 ≥ 3 before | Pixels at ΔE00 ≥ 3 after |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| Neutral | 0 | 2.744089 | 2.210493 | 6.390216 | 5.229779 | 0.991603 | 0.994911 | 11,124,065 | 7,150,933 |
| Adobe Color | 0 | 2.728613 | 2.201685 | 6.551648 | 5.263762 | 0.991387 | 0.994726 | 11,003,399 | 7,146,325 |
| Neutral | +1 | 3.658802 | 2.859601 | 8.638074 | 7.178125 | 0.982497 | 0.989460 | 16,275,572 | 11,050,799 |
| Adobe Color | +1 | 3.695078 | 2.878281 | 8.773585 | 7.119553 | 0.981963 | 0.988795 | 16,418,218 | 11,198,322 |

Only the two 0 EV renders cleared Y SSIM. All four missed both colour
thresholds. Mean and p95 ΔE00 fell and Y SSIM rose in every region of
an 8×8 grid per comparison. All 192 native gradient checks improved
over the signed filter alone. Each row covers 65,471,072 adjacent pairs,
six brightness bands and four measures for both luminance and colour.

At both pixel and 4×4 block scale, colour edge error fell along with
missed, reversed and spurious changes. There was a cost in contrast.
At +1 EV the [supported colour edge](../Scripts/colour_edges.py) gain
for Adobe Color fell from 0.9992 to 0.9194 while mean vector error fell
from 6.5498 to 5.0445. Colour RMS error on 16×16 block means rose by
0.015 to 0.040 Lab units across the four comparisons. Black and white
channel masks stayed unchanged. Lightroom clipped one or two channels
to black on 4,254,133 pixels of the +1 EV Adobe Color reference. The
native comparison still has no partial blacks. On those pixels mean
ΔE00 fell from 3.364 to 3.240, though the blue channel's mean absolute
error rose from 1,034 to 1,150 RGB16 codes. Pixels with no clipped
reference channels accounted for 84.5% of the remaining total ΔE00.

##### Reproduce the Sony colour detail fit

Fit only the +1 EV Adobe Color pair before this pass. Use the same
[2×2 sampling grid](#recover-sony-monochrome-detail-at-iso-12800)
at a 32-pixel stride, keeping all sites. Convert both images to D50 Lab.
For each centre, subtract the 9×9 window mean of the Lightroom minus
render residual from the centre residual. Predict this three-component
target using the Lab mean of each group in the 5×5 neighbourhood minus
the centre. Reflect about each axis, pooling exchanged axes on red and
blue sites and transposing the green sites on blue rows.

Split the predictors between two sets of coefficients by linearly
interpolating at the 9×9 mean L* between 25 and 75, holding the end
weights outside that interval. Weight squared errors by
`1 / (1 + (σL/4)² + (σa/8)² + (σb/8)²)` using the source window's
population standard deviations. Solve separately for red, pooled green
and blue sites with no intercept and 64 added to the diagonal. Round to
multiples of 1/1024. The other three comparisons checked transfer across
settings on this one scene. All four informed selection of the filter.

The renderer uses the 5×5 mean L* for interpolation, reflects at the
image boundary and limits each predicted change `d` to `d/(1+(d/16)²)`.
Both the prediction and the subsequent weak edge correction fade in
linearly from zero at L* 0 to full strength at L* 20. For each of four
axial neighbours use the centre minus neighbour Lab difference. Scale
L* by `0.25/(1+(ΔY/0.00031)⁶)` and the chroma vector by
`0.7/(1+(|Δab|/0.3)⁶)`. Skip missing neighbours. Each estimate reads
unchanged inputs from its own stage. Keep the original RGB triplet if
any old or new channel reaches either endpoint.

##### Calibrate an offline Sony Adobe Color replay

This optional SDR experiment uses one public, upright, lossless α7 IV
ARW at ISO 12800. It improves both controlled Adobe Color exposures.
Mean ΔE00 still exceeds 1 at both settings and p95 exceeds 3 at +1 EV.
The desktop app, native `--a7iv-sdr-noise`, untouched import and neutral
renders are unchanged.

Use the [Q3 calibration environment](#calibrate-an-offline-q3-import-replay)
on Apple Silicon with Zig 0.17.1 and the RenderPairs build above. Supply
the Sony ILCE-7M4 Adobe Standard DCP, Adobe Color XMP and complete 0 and
+1 EV Lightroom capture directories with readbacks and repeat exports of
the same original. Frame numbers can differ. The Lightroom revision,
numeric white balance and both neutral exposure controls must match
[across captures](#calibrate-an-offline-5d-mark-iv-adobe-color-replay).
Keep the files local and choose new destinations for the weights and both
ProPhoto RGB16 TIFFs.

```sh
renderer=.build/release/RenderPairs
weights=.build/sony-color.safetensors
"$py" -m Scripts.sony_color_replay train "$weights" "$raw" "$dcp" "$color_xmp" \
  "$zero_capture" "$plus_capture" --renderer "$renderer"
"$py" -m Scripts.sony_color_replay apply "$weights" "$raw" "$dcp" "$color_xmp" \
  "$out_zero" --renderer "$renderer"
"$py" -m Scripts.sony_color_replay apply "$weights" "$raw" "$dcp" "$color_xmp" \
  "$out_plus" --renderer "$renderer" --perturbed
```

Only training reads the Lightroom exports. Replay combines native D50
Lab with the original signed RGGB samples before lens correction. Subtract
512 and divide by 15871 on all four phases. The model shares the 5D Mark
IV colour architecture but has its own weights. Average eight views that
preserve Bayer phase, balance local gradients and preserve native endpoint
masks. Fade the RGB correction linearly from full strength at native
linear Y of 0.875 to zero at 0.9375 to avoid adding texture near white.

Lightroom Classic 16.1 build 202612111216, process 15.4, supplied the
references. Each exposure covers 32,741,376 pixels. Train for 48 perceptual
and 16 edge epochs on the same 3,072 disjoint 57×57 patches per exposure.
Reflect before cropping to 56×56. Reserve every fifth site on the staggered
64-pixel grid before sampling. The 1,570 reserved 32×32 centres cover
1,607,680 pixels per exposure. Their 18-pixel borders avoid this training
set. The earlier native +1 EV fit used 157,000 of the scored pixels.
These checks informed selection. Transfer to another scene is untested.

| Sample | Exposure | Mean ΔE00 native | Mean ΔE00 replay | p95 ΔE00 native | p95 ΔE00 replay | Y SSIM native | Y SSIM replay |
|---|---|---:|---:|---:|---:|---:|---:|
| Full frame | 0 EV | 2.201685 | 1.133232 | 5.263762 | 2.749055 | 0.994726 | 0.998649 |
| Full frame | +1 EV | 2.878281 | 1.556325 | 7.119553 | 3.914763 | 0.988795 | 0.996508 |
| Reserved centres | 0 EV | 2.203641 | 1.139192 | 5.280861 | 2.769550 | 0.994649 | 0.998609 |
| Reserved centres | +1 EV | 2.873960 | 1.558877 | 7.116600 | 3.929941 | 0.988505 | 0.996362 |

All 64 regions in the full-frame grid improved on all three measures at
each exposure. On the smaller reserved squares, mean and p95 colour error
never increased. Y SSIM fell on 7 of 1,570 squares at 0 EV and 4 of 1,570
at +1 EV. The largest drop was 0.002267 in a dark area at +1 EV.

The number of pixels at ΔE00 ≥ 3 fell from 7,146,325 to 1,286,157 at
0 EV and from 11,198,322 to 3,228,831 at +1 EV. All 48 gradient checks
improved at each exposure across 65,471,072 adjacent pairs. The unguarded
shorter fit added spurious gradients near white.

#### Recover Sony Monochrome detail at ISO 12800

`--a7iv-mono-noise` now corrects fine detail after signed reconstruction
and contrast. The first comparison isolates the grey filter. The
[final render](#retain-sony-sensor-detail-in-shadows) also uses the mosaic
in shadows. We compared one public lossless ARW at two exposure settings
against separate Lightroom Classic 16.1 Monochrome repeats.
Each row covers 32,741,376 pixels.

| Exposure | Mean ΔE00 before | Mean ΔE00 after | p95 ΔE00 before | p95 ΔE00 after | Y SSIM before | Y SSIM after | Pixels at ΔE00 ≥ 3 before | Pixels at ΔE00 ≥ 3 after |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| 0 EV | 0.670087 | 0.615432 | 2.022622 | 1.884099 | 0.990502 | 0.992178 | 378,401 | 298,972 |
| +1 EV | 1.008979 | 0.898536 | 2.773677 | 2.497457 | 0.980913 | 0.984633 | 1,242,877 | 892,774 |

The 0 EV render passed. At +1 EV, only Y SSIM missed the 0.99 target.
Both repeated exactly in RGB16 and aligned on all 9 required and 77
dense tiles. Black and white masks stayed identical. Missed, reversed
and spurious Y changes and mean absolute gradient error fell in each
of six brightness bands at both settings, over 65,471,072 adjacent
pairs per render. After averaging 2×2 and 4×4 blocks in linear Y, all
gradient totals improved, but 14 of the 96 band checks worsened. The
largest increase was 141 extra misses among 2,606,631 strong changes
at 0 EV after 2×2 averaging. Twelve other Sony comparisons including Adobe Color
and untouched imports retained their previous RGB16 hashes.

The filter reads encoded grey values in a 5×5 window. It groups neighbours
by reflections about each axis, exchanging axes for red and blue sites
and transposing the second green site to match the first. Each group
contributes its mean minus the centre. The window mean blends two sets
of weights linearly between codes 16384 and 49152, holding the nearest
weights outside that interval. For a predicted change `d`, add
`d / (1 + (d / 3072)²)` and round to the nearest code. Keep the original
if either code is an endpoint or the result lies outside the original
window range. Leave the two-pixel border alone.

To reproduce the fit, use the +1 EV render before this step. Sample all
four sites of each 2×2 block starting at (8, 8) every 32 pixels, with
block origins below x = 6996 and y = 4660. Keep 9×9 source windows with
codes strictly between 128 and 65407 and population standard deviation
below 5000. At each of the 87,756 retained sites, subtract the window
mean of (Lightroom minus render) from the centre difference. Use the 9×9
source mean for the two blend weights during fitting. Divide the weighted
5×5 predictors and target by 2048 and solve ridge regression without
an intercept, adding 0.25 to the diagonal for each of red, pooled green
and blue. Round group weights to multiples of 1/128 and divide evenly
among taps.

We compared variants on 7,957 separate 8×8 windows. Both settings
informed selection on this one scene. A second high-ISO scene is still
needed to assess generalisation.

##### Retain Sony sensor detail in shadows

The final `--a7iv-mono-noise` render also uses the original mosaic in
shadows. The decoder keeps its lossless buffer until the Monochrome pass
finishes. Read the crop starting at (12, 8) with a compacted row stride
of 7028 samples. Green keeps its original coordinates. Red and blue
undergo lateral lens correction in the colour projection, so their raw
samples serve as predictors on the original grid.

| Exposure | Mean ΔE00 grey | Mean ΔE00 final | p95 ΔE00 grey | p95 ΔE00 final | Y SSIM grey | Y SSIM final | Pixels at ΔE00 ≥ 3 grey | Pixels at ΔE00 ≥ 3 final |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| 0 EV | 0.615432 | 0.600532 | 1.884099 | 1.860320 | 0.992178 | 0.992411 | 298,972 | 289,054 |
| +1 EV | 0.898536 | 0.882287 | 2.497457 | 2.443327 | 0.984633 | 0.985019 | 892,774 | 826,390 |

Both renders repeated exactly and aligned on all 9 required and 77 dense
tiles. All three measures improved in each region of an 8×8 grid per setting.
The 0 EV render passed. At +1 EV, Y SSIM still fell short. Both retained
the previous black and white masks.

All 48 full-resolution gradient checks improved again. After 2×2 and
4×4 averaging, 88 of 96 band checks improved over grey alone. The largest
loss was 119 extra misses among 2,999,327 strong changes at 0 EV after
2×2 averaging. Against the original signed result before either detail
correction, 143 of 144 checks improved across all three scales. The
exception was 106 extra misses among 2,377,661 strong changes at +1 EV
in the 2×2 band from Y = 1/16 up to 1/8.

On a finer grid of 1,944 complete 128×128 blocks per exposure, all three
measures worsened together in six blocks at 0 EV and two at +1 EV versus
grey alone. The largest mean increase at both exposures was in the block
starting at (6528, 3200). At 0 EV its mean ΔE00 rose from 0.921008 to
0.943698 and 21 more pixels reached ΔE00 ≥ 3.

For the shadow fit, repeat the +1 EV regression above with extra columns
from the same 5×5 groups of sensor codes. In row-major order of absolute
offsets, including the centre first, subtract the first group mean of
the same colour from each subsequent one. Keep the green phases separate
at green centres. Multiply these differences by eight and quantise their
coefficients to 1/1024. Keep the grey coefficients at 1/128. At 0 EV,
halve only the sensor contribution. Apply the same bound and range check
to both estimates, then blend their rounded results using the original
centre code. Use the shadow estimate through 8192 and fade linearly to
grey alone at 24576. Extending it across the full range added 11,614
spurious bright changes at +1 EV.

##### Calibrate an offline Sony Monochrome replay

On the same public ISO 12800 frame, a local fit brought both controlled
Adobe Monochrome renders inside the three targets. These are SDR calibration
results for one upright lossless α7 IV ARW. The desktop renderer,
`--a7iv-mono-noise`, Adobe Color and untouched import are unchanged.
The native render still omits the Look's +8 Clarity step.

Use the [Q3 calibration environment](#calibrate-an-offline-q3-import-replay)
on Apple Silicon with Zig 0.17.1. Build RenderPairs using the native command
above. Supply the Sony ILCE-7M4 Adobe Standard DCP, Adobe Monochrome XMP
and two complete Lightroom capture directories, one per exposure. Each
must include the same original, the matching Look, readbacks and repeat
exports. Frame numbers can differ. The Lightroom revision, numeric white
balance and both neutral exposure controls must match
[across captures](#calibrate-an-offline-5d-mark-iv-adobe-color-replay).
Keep all inputs, weights and outputs local. Choose new paths for the
weights and both ProPhoto RGB16 TIFFs.

```sh
renderer=.build/release/RenderPairs
weights=.build/sony-mono.safetensors
"$py" -m Scripts.sony_mono_replay train "$weights" "$raw" "$dcp" "$mono_xmp" \
  "$zero_capture" "$plus_capture" --renderer "$renderer"
"$py" -m Scripts.sony_mono_replay apply "$weights" "$raw" "$dcp" "$mono_xmp" \
  "$out_zero" --renderer "$renderer"
"$py" -m Scripts.sony_mono_replay apply "$weights" "$raw" "$dcp" "$mono_xmp" \
  "$out_plus" --renderer "$renderer" --perturbed
```

Replay needs no Lightroom export. It combines native grey with the four
original Bayer phases, retaining signed noise after black subtraction.
A shared model learns the correction at both settings. Fade the correction
from code 58368 to zero at 62464. Preserve both endpoint masks. To limit
brightness shifts, subtract up to three quarters of the mean correction
in a 5×5 neighbourhood. This fraction peaks at code 32768 and falls
linearly to zero at 16384 and 49152.

We used Lightroom Classic 16.1 build 202612111216, process 15.4. Each
full frame contains 32,741,376 pixels. The fit used the same 6,144
nonoverlapping 56×56 squares per exposure for 48 epochs. Reserve every
fifth position on the staggered 64-pixel grid before sampling. The spatial
check pools the 32×32 centres of those 1,570 reserved squares per exposure,
or 1,607,680 pixels in 25,120 local SSIM windows. No input borders overlap
the training squares. These checks informed model selection. A second
scene is still needed to test transfer.

| Sample | Exposure | Mean ΔE00 native | Mean ΔE00 replay | p95 ΔE00 native | p95 ΔE00 replay | Y SSIM native | Y SSIM replay |
|---|---|---:|---:|---:|---:|---:|---:|
| Full frame | 0 EV | 0.600532 | 0.366232 | 1.860320 | 1.103972 | 0.992411 | 0.996902 |
| Full frame | +1 EV | 0.882287 | 0.576386 | 2.443327 | 1.638947 | 0.985019 | 0.993307 |
| Reserved | 0 EV | 0.605583 | 0.369388 | 1.875083 | 1.114125 | 0.992332 | 0.996809 |
| Reserved | +1 EV | 0.881661 | 0.576493 | 2.440078 | 1.635570 | 0.984880 | 0.993148 |

Two fits reproduced the same RGB16 pixels. Both settings aligned on
9 required and 77 dense tiles. All three measures improved in each
region of an 8×8 grid per setting. All 144 gradient checks improved
across native, 2×2 and 4×4 scales. Pixels at ΔE00 ≥ 3 fell from 289,054
to 60,347 at 0 EV and from 826,390 to 213,034 at +1 EV. At least
one measure worsened in 55 reserved squares at 0 EV and 29 at +1 EV.
All three worsened in one square at 0 EV and none at +1 EV.

#### Compare a Sony import directly from the original

Use the offline RenderPairs command with the upright, full-size α7 IV
ARW, Sony ILCE-7M4 Adobe Standard DCP, Adobe Color XMP and matching RAW
lens profile. Supply a new destination for the 7008 × 4672 ProPhoto RGB16
TIFF. All three profiles are local inputs. The [desktop import detail
command](#export-adobe-color-with-import-detail) uses the same renderer
at ISO 250 on the prime and ISO 100 on the zoom. It reads the lens name
and ISO from the catalogue for the menu and rechecks the original’s layout,
lens and correction data before rendering. [SonyShading](../Sources/Grain/SonyShading.swift)
reads the corresponding RAW lens profile from Lightroom Classic’s
`LensProfiles/1.0/Sony` directory. Missing or incompatible calibration
stops the export. The controlled choices need no lens profile.

```sh
Scripts/zig.sh render -- --a7iv-import "$raw" "$dcp" "$out" "$color" "$lcp"
```

The measured combinations are compressed ARW with the FE 50mm F2.5 G
and lossless ARW with the FE 24–105mm F4 G OSS. The command rejects
mismatched lenses and requires a valid ISO. A prime needs an exact
aperture calibration. For the zoom, interpolate first in APEX aperture
and then in focal length in mm, without extrapolation.

The [distortion fit](../Zig/sony_distortion.zig) projects the signed
ARW 0x7037 samples on the same grid as lateral correction, with a divisor
of 16,384. Fit the frame boundary before the crop. The largest scale
can occur between a side and a corner on the 50mm prime. Round to the
conversion’s coefficient precision and apply the [second crop fit](#correct-sony-zoom-geometry-on-import)
on the zoom. The first camera warp retains two real pixels around the
crop for the second pass. Apply shading after distortion using the
measured square sensor pitch of 64,449,339/32,768 pixels/cm.

Both layouts measured 1.33 BaselineSharpness. The [scene colour
filter](../Zig/import_chroma.zig) uses the original ISO, limited to
100 through 500 for its noise estimate. The ISO 12800 exposure
therefore uses the ISO 500 estimate. After the Look and tone,
sharpen lightness while retaining D50 chroma and protecting channel
endpoints. The wider kernel needs four rows of context outside each
output strip, in addition to the seven rows for scene colour.

The original ARW and LCP reproduced all 28 shading values exactly and
the 28 distortion coefficients within 2 × 10⁻¹⁸ after crop scaling.
The native renderer uses the original’s as-shot neutral directly and
omits the per-body diagonal found in the conversions. The comparison
below holds the seven public exposures and their paired Lightroom
Classic 16.1, process 15.4 exports fixed. The control is the offline
recipe using a converted DNG. Each frame covers 32,741,376 pixels.
These measurements precede the final detail pass described below.
The first row averages six per-frame results, including the compressed
ISO 250 prime and five lossless ISO 100 zoom exposures.

| Untouched import | Mean ΔE00 control | Mean ΔE00 native | Mean p95 ΔE00 control | Mean p95 ΔE00 native | Mean Y SSIM control | Mean Y SSIM native |
|---|---:|---:|---:|---:|---:|---:|
| ISO 100–250 | 0.76619 | 0.76474 | 2.18285 | 2.18247 | 0.995179 | 0.995183 |
| ISO 12800 | 7.55672 | 7.55459 | 18.22711 | 18.22585 | 0.950693 | 0.950443 |

Both paths passed the same six exposures. All seven native outputs
repeated exactly and aligned on all 9 required and 77 additional tiles.
Over the six passes, pixels with ΔE00 ≥ 3 fell from 4,731,310 to
4,727,765 out of 196,448,256. Three frames gained pixels in this tail
and some gradient counts worsened on every frame. The ISO 12800 import
still missed all three thresholds and lost Y SSIM. Keep this command
separate from the existing comparisons.

#### Refine Sony import detail

On compressed ISO 250 and lossless ISO 100 inputs with measured lateral
correction, `--a7iv-import` now reads two more rows on each side of the
sharpened strip. The [detail pass](../Zig/import_texture.zig) works from
unchanged D50 Lab neighbours. It reduces one-pixel overshoot and restores
small colour steps using the row and column phase of the full crop.
It leaves shadows and nearly flat patches alone and fades the colour
correction near highlights. It skips the ISO 12800 frame.

On the same six passing frames above, the full-size metrics improved
on every frame. The table averages per-frame scores with equal weight.
The last row counts pixels across all 196,448,256 samples.

| Adobe Color import | Before | After |
|---|---:|---:|
| Mean ΔE00 | 0.764741 | 0.762387 |
| Mean p95 ΔE00 | 2.182473 | 2.173325 |
| Mean Y SSIM | 0.995183 | 0.995370 |
| Mean Y RMSE | 0.008421 | 0.008140 |
| Pixels at ΔE00 ≥ 3 | 4,727,765 | 4,664,968 |

Four of the six originals had a second distinct, repeatable Lightroom
export. All five measures improved against all ten targets. Each aligned
on 9 required and 77 dense tiles. Across six brightness bands, 80 of 480
luminance and colour gradient checks improved and 400 tied. Clipping
masks stayed identical. These frames informed the fit.

As a separate check, averaging linear RGB in 2×2 and 4×4 blocks improved
all five measures on six reference pairs. With 8×8 blocks, mean ΔE00
rose by up to 0.00125 on three frames and Y RMSE rose by 0.000063 or less
on one. These reductions simulate smaller views of full-size TIFFs.
Lightroom preview rendering remains untested.

#### Compare a noisy Sony import

Use the same local profiles and a fresh destination with a lossless
ISO 12800 α7 IV ARW from the FE 24–105mm F4 G OSS.

```sh
Scripts/zig.sh render -- --a7iv-import-noise "$raw" "$dcp" "$noise_out" "$color" "$lcp"
```

This experiment reuses the signed Sony reconstruction from the
Monochrome comparison. It estimates black after lens correction, then
[fits camera colour](../Zig/camera_guide.zig) to local brightness over
a 33 × 33 window before the DCP transform. The scene filter still caps
its noise estimate at ISO 500 and sharpening stays at 1.33.

On the single public ISO 12800 exposure above, all 9 required and 77
additional tiles aligned. Both commands used the same repeated
Lightroom export. The filtered result still missed all three thresholds.

| Untouched import | Standard | Filtered |
|---|---:|---:|
| Mean ΔE00 | 7.55459 | 2.72463 |
| p95 ΔE00 | 18.22585 | 6.36711 |
| Y SSIM | 0.950443 | 0.978284 |
| Pixels with ΔE00 ≥ 3 out of 32,741,376 | 26,603,363 | 10,478,663 |
| False colour changes among 2,616,024 flat 4 × 4 block pairs | 2,060,945 | 274,375 |
| Reversed colour changes among 337,562 block edges | 55,087 | 2,214 |
| Missed colour changes among 337,562 block edges | 1,259 | 1,304 |
| Missed colour changes among 5,322,470 supported pixel edges | 9,850 | 84,240 |

The [signed colour check](../Scripts/colour_edges.py) shows why this
remains optional. Tripling the guide’s directional support lowered
mean ΔE00 to 2.22390 but missed 146,304 supported pixel edges. Check
fine detail on an independent high-ISO exposure before changing the
standard import. The six ISO 100 to 250 controls use the standard path.

#### Check the converted α7 IV warp

For a second neutral measurement, replace `--lens-source "$raw"` above with `--camera-warp --bicubic`. Use the same directional probe and conversion. The DNG declares all 7040 columns active. Its optical centre is (3520, 2344) and its radius is half the stored diagonal. The decoder supplies only 7028 columns. Silvergrain keeps the DNG coordinates and rejects a sample if its filter needs any missing column.

An independent check projected the two ARW tag 0x7035 tables onto the DNG radial polynomial. At each of the 16 radii r = i/15, fit the displacement r × knot[i] / 2,048,000 by least squares on r, r³, r⁵ and r⁷. Add one to the constant term of the resulting scale polynomial. On this exposure the eight coefficients matched the conversion within 2 × 10⁻¹⁵. The same cubic sampler produced identical camera values across all three planes. This check uses no Lightroom image pixels to determine the warp.

| Controlled neutral, one exposure | ARW tables | Converted DNG |
|---|---:|---:|
| Mean ΔE00 | 0.81543 | 0.72958 |
| p95 ΔE00 | 2.21253 | 1.90699 |
| Y SSIM | 0.998660 | 0.998679 |
| Linear Y RMSE | 0.004228 | 0.004192 |
| Black disagreements per 32,741,376 pixels | 5,419 | 5,418 |
| White disagreements per 32,741,376 pixels | 132 | 135 |

Both tone methods passed and repeated exactly. All 9 required and 77 additional tiles aligned. Three additional red values rounded from 65,534 to 65,535. Keep the ARW path unchanged pending another exposure. The converted green plane is identity, so this test cannot verify optional import distortion. The two measurements count as one neutral pass.

#### Separate optional Sony optics from lateral CA

To test the optional profile, keep the converted warp above and add
`--sony-distortion --sony-vignette "$lcp"`. Omit `--lens-source` on this path.
Use the local matching FE 50mm F2.5 G RAW calibration described above.
For untouched import, also apply the Adobe Color Look and both import
detail stages. Leave both optional lens switches off for the controlled
Adobe Standard and Adobe Color pairs.

The first cubic pass runs the mandatory three-plane correction on camera
RGB, including a two-pixel margin around the crop. The second uses the
four signed Q30 coefficients from the conversion's outer XMP
`aux:LensDistortInfo`. With the stored half-diagonal R and squared
pixel-centre distance t = ((x + 0.5 − cx)² + (y + 0.5 − cy)²) / R², the
source scale is p₀ + p₁t + p₂t² + p₃t³. These coefficients already include
the crop scale. All planes use the same 1/32-phase cubic sampler. Shading
uses the source radius and EXIF focal-plane resolution, which gives
35.631 mm for the width of this crop. The ARW-only experiment is unchanged.

On one public α7 IV exposure we switched the optional profile on and off
separately for Adobe Standard and import. Each setting repeated exactly
three times with automatic lateral CA off. With it enabled, repeats
differed at 8 to 301 pixels, so we excluded those pairs. The lens-enabled
Adobe Standard diagnostic gave 0.69665 mean ΔE00, 1.81758 p95 and 0.999070
Y SSIM. It is an additional treatment of the same exposure.

| Untouched import, same new Lightroom pair | DHT/DCB and ARW | Directional and converted optics |
|---|---:|---:|
| Mean ΔE00 | 1.36335 | 1.09401 |
| p95 ΔE00 | 3.50574 | 2.55259 |
| Y SSIM | 0.987095 | 0.991048 |
| Linear Y RMSE | 0.015272 | 0.011402 |
| Black disagreements per 32,741,376 pixels | 1,376 | 1,396 |
| White disagreements per 32,741,376 pixels | 44,849 | 44,849 |

Both columns include the import filters at `21a0b73`. The comparison also
changes demosaicing and calibration. Holding directional decoding and the
converted calibration fixed with the earlier `e3d8371` filters, replacing
the one-pass ARW optics lowered mean ΔE00 from 1.33649 to 1.13454. All 9
required and 77 additional tiles aligned. The new import misses the mean
threshold and leaves more Lightroom black pixels above zero. Keep this
diagnostic opt-in pending independent scenes. Use one Lightroom batch per
comparison because shadow values changed between sessions.

#### Check sharpening after the Sony lens correction

The matched lossless α7 IV conversion stores DNG BaselineSharpness
(tag 50732) as 133/100. On the two-pass output, multiplying the existing
sharpening lift by this value before the range and endpoint guards gave
mixed results. The Lightroom import and controlled Look also differ in
colour noise reduction, so the effect of sharpening alone is uncertain.

| Same Sony import pair | Existing amount | Amount × 1.33 |
|---|---:|---:|
| Mean ΔE00 | 1.09401 | 1.03271 |
| p95 ΔE00 | 2.55259 | 2.41891 |
| Y SSIM | 0.991048 | 0.993580 |
| Linear Y RMSE | 0.011402 | 0.009678 |
| Missed changes per 59,378,228 strong pairs | 668,818 | 687,426 |
| Spurious changes per 1,922,044 flat pairs | 499,088 | 512,050 |

Compare all horizontal and vertical neighbours in linear ProPhoto Y.
A strong reference change exceeds 0.001 in magnitude. A flat pair differs
by less than 0.00025. A miss is strong in the reference and flat in the
candidate. A spurious change is the reverse. Restricting the boost to
stronger midtone detail raised misses to 704,313. The original sharpening
remains in use. The separate tests below isolate sharpening and colour
noise reduction on the same four public exposures.

#### Complete the controlled Adobe Color pairs

For the remaining four public exposures, use `--look-pair "Adobe Color"`
with the [reference capture](reference-rendering.md#capture-two-baselines).
Use the neutral processing for each camera plus the Adobe Color Look.
The Sony row uses the converted mandatory correction alone. The 5D Mark IV
still uses its same-frame +0.35 EV estimate. Keep the strict DNG level check,
since its original channel black levels differ.

| Camera | Pixels | Mean ΔE00 | p95 ΔE00 | Y SSIM | Linear Y RMSE |
|---|---:|---:|---:|---:|---:|
| EOS 5D Mark IV | 30,105,600 | 0.78371 | 1.98219 | 0.997700 | 0.003279 |
| GR III | 24,000,000 | 0.86508 | 2.73653 | 0.998568 | 0.002539 |
| α7 IV | 32,741,376 | 0.81663 | 2.09899 | 0.998636 | 0.004433 |
| ZR | 24,385,536 | 0.88819 | 2.95563 | 0.998837 | 0.003392 |

All four measured results repeated exactly, all four fitted responses
also passed, and every registration tile aligned. Combining these four
new comparisons with the earlier saved controls and the import results at
`21a0b73` gives 15/18 neutral, 14/18 controlled Adobe Color and 9/16
untouched import passes. That is 38/52 offline comparisons on 18 exposures.
Two unstable EOS R6 Mark III imports remain excluded. No iPhone 18 Pro
Lightroom pair, app comparison or Develop result is included.

#### Isolate sharpening and colour noise reduction in Adobe Color

In a separate SDR capture, Lightroom Classic 16.1 (process 15.4) rendered
the four exposures above with the same As Shot settings and both optional
lens switches off. After the controlled Adobe Color pair, retain the Look
and export each combination of `Sharpness` and `ColorNoiseReduction`
below twice. Compare the full recorded settings to the controlled pair.
Only the stage name and these two values may differ. Use the two
independent exports of each treatment as its reference and repeat.
The readback covers the two amounts. It does not verify radius, detail,
masking or colour smoothness independently.

Apply `Scripts/import_detail.py` to the measured Adobe Color output
before any detail filtering. Use `--stage sharpen` for 40/0,
`--stage chroma` for 0/25 and `--stage both` for 40/25. All 12 Lightroom
pairs repeated exactly within this capture. All 9 registration tiles
and all 77 additional tiles aligned for each comparison. The Sony
exports changed slightly between sessions, so use one batch throughout.

| Camera | Sharpness | Colour NR | Mean ΔE00 | p95 ΔE00 | Y SSIM | Result |
|---|---:|---:|---:|---:|---:|---|
| EOS 5D Mark IV | 40 | 0 | 0.82072 | 2.03067 | 0.993056 | Pass |
| EOS 5D Mark IV | 0 | 25 | 0.64907 | 1.64139 | 0.997115 | Pass |
| EOS 5D Mark IV | 40 | 25 | 0.68519 | 1.69021 | 0.992408 | Pass |
| GR III | 40 | 0 | 0.96080 | 3.02090 | 0.994339 | Miss |
| GR III | 0 | 25 | 0.88004 | 2.32807 | 0.997775 | Pass |
| GR III | 40 | 25 | 0.98155 | 2.62153 | 0.993248 | Pass |
| α7 IV | 40 | 0 | 1.14541 | 3.16644 | 0.988235 | Miss |
| α7 IV | 0 | 25 | 0.90816 | 2.06447 | 0.997643 | Pass |
| α7 IV | 40 | 25 | 1.14277 | 2.68159 | 0.989503 | Miss |
| ZR | 40 | 0 | 0.94885 | 3.15292 | 0.996581 | Miss |
| ZR | 0 | 25 | 0.81591 | 2.46201 | 0.998155 | Pass |
| ZR | 40 | 25 | 0.88978 | 2.70078 | 0.995794 | Pass |

All four colour-only comparisons passed. Sharpening alone missed the
p95 limit on the GR III and ZR. The α7 IV missed all three limits with
sharpening alone. With both filters, it missed mean ΔE00 and Y SSIM.
The 5D Mark IV still uses its same-frame exposure estimate. These
diagnostics reuse existing scenes and do not change the 38/52 count.

#### Separate the two detail controls on the Q3

On each of two public 60 MP Q3 frames, Lightroom’s controlled Adobe
Color render with sharpening 40 and colour noise reduction 25 matched
its untouched import pixel for pixel. All recorded settings matched, too.
The four treatments below isolate those controls on the same files.
They add no exposures to the import count.

Repeat the capture above with Adobe Standard v2, As Shot, Lightroom
Classic 16.1 and process 15.4. All 12 pairs repeated exactly, including
untouched and neutral. There was also one unpaired +1 EV check per
frame. Each comparison covers 60,318,720 pixels. All 72 primary tiles
aligned. Of 616 dense tiles, 612 aligned and the same tile on E was
ambiguous in all four treatments.

Use the [relative Q3 decoder](#test-relative-interpolation-on-the-q3)
with bicubic correction, automatic black, early shoulder, green
recovery, the measured SDR response and Adobe Color. Start before the
separate controlled colour detail pass. For colour noise reduction 25,
add `--import-iso 100` during profile rendering. Both exposures used
ISO 100. For sharpening 40, follow with `Scripts/import_detail.py`
using `--stage sharpen-lightness`. Compare each result to its matching
Lightroom pair. The 40/25 output reproduced the prior offline import
pixels on both frames.

| Frame | Sharpness | Colour NR | Mean ΔE00 | p95 ΔE00 | Y SSIM | Result |
|---|---:|---:|---:|---:|---:|---|
| D | 0 | 0 | 0.92138 | 2.96635 | 0.999500 | Pass |
| D | 40 | 0 | 1.05093 | 3.42629 | 0.997715 | Miss |
| D | 0 | 25 | 0.98166 | 3.11408 | 0.999121 | Miss |
| D | 40 | 25 | 1.05021 | 3.42095 | 0.997306 | Miss |
| E | 0 | 0 | 0.85575 | 2.63891 | 0.998714 | Pass |
| E | 40 | 0 | 0.95703 | 2.97666 | 0.997167 | Pass |
| E | 0 | 25 | 0.88776 | 2.64676 | 0.998586 | Pass |
| E | 40 | 25 | 0.94538 | 2.86987 | 0.997124 | Pass |

On D, either control alone took p95 above 3. To measure the response
to each slider, subtract the two Lab images within each renderer.
For colour noise reduction, hold sharpening at zero and measure the
RMS change in L\*. For sharpening, hold colour noise reduction at 25
and measure the RMS length of the change in (a\*, b\*). Include every
pixel.

| Frame | NR ΔL\* Lightroom | NR ΔL\* offline | Sharpen Δab Lightroom | Sharpen Δab offline |
|---|---:|---:|---:|---:|
| D | 0.32170 | 0.00064 | 0.68620 | 0.00216 |
| E | 0.26658 | 0.00062 | 0.63719 | 0.00191 |

The offline pipeline restores L\* after colour filtering and retains
the filtered a\* and b\* during sharpening. Lightroom shows both kinds of
change. In the Lightroom sharpening pairs at both noise settings,
multiplying the original (a\*, b\*) by `(L_after + 16) / (L_before + 16)`
predicted the final pair with RMS vector error below 0.01 on both
frames. This check excludes RGB endpoints and requires all three XYZ
components to use the cube-root branch of Lab before and after the edit.
It uses the measured lightness change and cannot predict sharpening
strength or establish internal processing order.

Use `metrics.delta_e_00_ge_3` in the
[reference score](reference-rendering.md) to separate large errors.
On D with both controls active, 3,988,689 pixels reached ΔE00 3.
For 2,644,558 of them only colour reached 3 on its own. For 380,653
only lightness did. Both reached 3 on 337,544 pixels. The remaining
625,934 crossed the threshold only when combined.

To isolate the effect of colour noise reduction, compare the same
coordinates across all four comparisons on each frame. Count pixels
below ΔE00 3 at both sharpening settings with noise reduction off,
then at or above 3 at both settings with noise reduction on.
The last column counts the subset where the colour error reached
3 on its own in both noise-reduced comparisons.

| Frame | Pixels per comparison | Crossed at both sharpening settings | Colour reached 3 in both |
|---|---:|---:|---:|
| D | 60,318,720 | 1,444,856 | 1,308,228 |
| E | 60,318,720 | 1,016,636 | 917,598 |

Split the last column by [row and column alignment](#sample-every-row-and-column-alignment).
Count from zero at the top left of each upright export, including
the borders. Each alignment covers 15,079,680 pixels. Both frames
have the most errors on even rows and even columns in this subset.

| Frame | Even/even | Even/odd | Odd/even | Odd/odd |
|---|---:|---:|---:|---:|
| D | 356,309 | 321,602 | 328,261 | 302,056 |
| E | 249,575 | 228,318 | 226,712 | 212,993 |

#### Keep the Q3 sampling grid aligned through rotation

D and E are landscape frames. For an even-width image with
orientation 8, rotate the grid with the image.
Source column `x` becomes output row `width - 1 - x`. Even columns
therefore map to odd rows. On portrait frame C, using an even row
origin changed the result of this offline colour noise reduction trial.

To repeat the trial, start with [the measured import](#preserve-colour-when-sharpening-a-q3-import).
Work in scene Lab after colour filtering and before the Look. Use
a grid spaced two pixels apart along each axis. For each grid point,
sum the four axial neighbours two pixels away. Scale their summed
(a\*, b\*) by the centre’s L\* + 16 divided by the sum of their
individual L\* + 16 values. Add a quarter of the difference between
the centre vector and this estimate to the centre vector.

Interpolate these adjusted vectors and the original L\* + 16
bilinearly. Multiply the interpolated colour by the ratio of the
pixel’s L\* + 16 to the interpolated value. Blend one quarter of
this result with three quarters of the original filtered colour.
Leave L\* and the three-pixel border unchanged. Provide 12 rows of
context on each side of each 128-row strip where available.
Leave the subsequent Look, lightness restoration and sharpening
unchanged.

Each row covers 60,318,720 pixels and 120,621,584 neighbouring
pairs. Grid origins refer to the upright output, row first. The
baseline uses the existing scene filter without the grid.

| Frame | Grid origin | Mean ΔE00 | p95 ΔE00 | Reversed colour changes |
|---|---|---:|---:|---:|
| C | Baseline | 0.93122 | 2.11762 | 147,679 |
| C | Even/even | 0.93224 | 2.12213 | 157,123 |
| C | Odd/even | 0.92583 | 2.10286 | 127,772 |
| D | Baseline | 1.05021 | 3.42095 | 760,345 |
| D | Even/even | 1.04224 | 3.39578 | 652,533 |

With the grid aligned to the sensor, both frames had fewer missed,
reversed and spurious colour changes and the same black and white
mismatch counts. We rejected the trial. C added 435 missed and 100
spurious luminance changes. D added 83 reversed and 58 spurious
luminance changes and still missed both ΔE00 limits. Linear Y SSIM
fell by less than 0.0000001 on each frame.

#### Check for regressions on individual Q3 imports

We rejected a two-stage correction despite better mean and p95 ΔE00
on each of [seven untouched Q3 imports](#preserve-colour-when-sharpening-a-q3-import).
This offline trial used the measured SDR response, each frame’s
recorded ISO and the same `--stage sharpen-lightness` pass.

* At red and blue sites, change the cost of each diagonal from the
  absolute difference between its two green samples to the sum of
  their absolute differences from the centre green. A diagonal that
  brackets the centre keeps its cost. After the highlight fallback,
  blend the original and new estimates linearly from centre green
  code 512 to 1,536 on the camera RGB16 scale.
* After the Look, measure `I = sqrt(R) + 2 sqrt(G) + sqrt(B)` in
  linear ProPhoto RGB. Compare the original pixel with the colour
  filtered pixel after restoring lightness. Multiply the latter by
  `((1 + I(original) / I(restored)) / 2)²`. Limit the change to half
  the available distance to the RGB16 half-code limits in each
  direction, using one gain for all three channels. Keep endpoints.

The first four rows average the seven per-frame scores. Counts cover
422,231,040 pixels and 844,351,088 horizontal and vertical neighbour
pairs. A black mismatch means only one render has any channel at zero.
Use `Scripts/reference_score.py --gradients` to compare transitions.

| Measure | Previous | Trial |
|---|---:|---:|
| Mean ΔE00 | 0.852865 | 0.838478 |
| Frame p95 ΔE00 | 2.344722 | 2.320293 |
| Linear Y SSIM | 0.997209 | 0.997611 |
| Linear Y RMSE | 0.006949 | 0.006654 |
| Black mismatches | 176,551 | 176,553 |
| Missed Y changes | 7,701,333 | 6,744,287 |
| Reversed Y changes | 11,750,195 | 9,429,870 |
| Spurious Y changes | 5,354,750 | 4,298,507 |
| Missed colour changes | 1,822,777 | 1,817,160 |
| Reversed colour changes | 2,186,604 | 2,176,029 |
| Spurious colour changes | 1,615,878 | 1,541,075 |

On C the trial added 1,255 reversed colour changes. A and D each had
one more black mismatch. D improved to 1.03493 mean and 3.38382 p95
ΔE00 but still missed both limits. Two further checks also regressed
against the original baseline.

* On D, blending by minimum green in a 7 × 7 neighbourhood restored
  the baseline black mismatch count. Keep the original three-pixel
  border. This missed 273,505 colour changes, 139 more than baseline
  and 320 more than the centre-only trial.
* On B, C, D, E and G, keep the centre-based blend and restore the
  filtered a\* and b\* after applying the gain. C now had 785 fewer
  reversed colour changes. Spurious colour changes increased by 16
  on B, 128 on C and 5 on D. D still had one extra black mismatch
  and missed both ΔE00 limits at 1.03439 mean and 3.38174 p95.

#### Test the raised DNG sharpening baseline

For a separate untouched SDR comparison, add `--import-detail` to the
[converted α7 IV optics](#separate-optional-sony-optics-from-lateral-ca)
command with the Adobe Color Look, measured or fitted tone and a full-size
ProPhoto TIFF reference. Without `--import-iso` the command runs both post-tone filters. Do not
apply `import_detail.py` again. Keep this switch off for neutral and
controlled Look comparisons.

This offline experiment reads BaselineSharpness (50732) from the matched
DNG. A missing tag or unity uses the original filters. For values above
one through 4/3, the experiment changes how it sharpens fine detail and
scales the lift by the tag. Other values are unsupported. The empirical
filter switch is specific to this experiment. The DNG tag alone cannot
identify Lightroom's filter.

With B the separable binomial blur [1, 2, 1]/4, replace the original
0.4(B−B²) term with 2B(I−B)² alongside I−B² in square-root luminance. Remove the axial
response (I−Bx)⁴By² and its transpose so alternating rows or columns
receive no extra contrast. Retain the 5×5 variance and halo guards.
Apply only the resulting L* change to the colour-filtered D50 Lab
pixels, keeping a* and b* and restoring the original at gamut limits.

| α7 IV, measured response | Two-pass optics | Raised baseline with Lab chroma |
|---|---:|---:|
| Mean ΔE00 | 1.09401 | 0.98573 |
| p95 ΔE00 | 2.55259 | 2.34033 |
| Y SSIM | 0.991048 | 0.994176 |
| Linear Y RMSE | 0.011402 | 0.009383 |
| Missed changes per 59,378,228 pairs | 668,818 | 661,318 |
| Reversed changes per 59,378,228 pairs | 2,366,136 | 2,065,206 |
| Spurious changes per 1,922,044 pairs | 499,088 | 489,745 |

Reversals count opposite signs when both changes exceed 0.001 in
magnitude. Both columns had 1,396 black and 44,849 white disagreements
per 32,741,376 pixels. The earlier DHT/DCB control had 20 fewer black
disagreements. All 9 registration and 77 dense tiles aligned. Replaying
the same output against three other Lightroom batches of this exposure
gave mean ΔE00 from 0.98479 to 0.98573. These are repeat checks on one
scene. The lens-off 40/25 diagnostic still missed at 1.02437. Keep the
experiment opt-in pending independent scenes and separate app checks.

The fitted tone replay of the same import also passed (mean ΔE00
0.98578). Substituting this one Sony import in the 38/52 comparison
above gives 10/16 untouched passes and 39/52 overall. All other entries
are carried forward. This count covers the offline experiments only.

#### Combine scene colour and DNG sharpening

Keep the same converted α7 IV optics, Lightroom import and DNG sharpening
as above. Add `--import-iso 250` for this exposure alongside
`--import-detail`. This moves colour filtering before the Look and keeps
the 1.33 sharpening baseline after it. The single command produced the
same RGB16 pixels as the two separate stages with both tone curves.

| Same α7 IV exposure, measured response | Post-tone colour | Scene colour |
|---|---:|---:|
| Mean ΔE00 | 0.98573 | 0.98112 |
| p95 ΔE00 | 2.34033 | 2.29776 |
| Y SSIM | 0.994176 | 0.994179 |
| Linear Y RMSE | 0.009383 | 0.009363 |

The fitted response also passed at 0.98106 mean ΔE00. The older
Lightroom import of this same exposure differs by 40 white endpoints.
Against that earlier pair the measured mean moved from 0.98479 to
0.98027. Count the exposure once.

Keeping the converted Sony settings fixed and applying the
[scene filter](#filter-colour-before-adobe-color) across all 16 public
imports, the pass count rose from 10 to 12. Mean frame ΔE00 fell from
0.99166 to 0.91391. The two new passes are both Q3 frames. Two other
Q3 frames and two ZR frames still miss. Carrying forward 15/18 neutral
and 14/18 controlled Adobe Color passes gives 41/52 offline comparisons.
The 5D Mark IV still uses a same-frame exposure estimate. These are
development results, with no independent camera or app sign-off.

### Check colour detail on controlled Q3 renders

Use the unsharpened RGB16 ProPhoto output from the Q3 directional
renderer with the matching DCP, camera warp and measured or fitted
response. Run neutral and Adobe Color separately. Use a new output
path for each comparison.

```sh
python Scripts/colour_detail.py "$controlled" "$filtered"
python Scripts/reference_score.py "$filtered" "$reference" "$repeat" --gradients
```

The [offline filter](../Zig/colour_detail.zig) estimates colour detail
from local lightness changes in a 3×3 neighbourhood. It reduces the
correction where the RGB samples follow a single line, as they do
across an antialiased edge between two colours. It holds D50 L* fixed
before RGB16 rounding and limits all three channel changes together
near black and white.

Each row below uses the same seven public Q3 frames, 60,318,720
pixels per frame, and the measured response. Means weight each frame
equally. The p95 columns average the seven frame percentiles.

| Treatment | Mean ΔE00 before | Mean ΔE00 after | Average p95 before | Average p95 after | Passes before | Passes after |
|---|---:|---:|---:|---:|---:|---:|
| Neutral | 0.81073 | 0.79117 | 2.37726 | 2.29846 | 5/7 | 6/7 |
| Adobe Color | 0.89729 | 0.87548 | 2.68588 | 2.60445 | 5/7 | 5/7 |

The new neutral pass moved from 0.98138 to 0.95682 mean ΔE00 and
3.10098 to 2.98451 p95. The same frame still misses in Adobe Color
at 1.02018 mean and 3.23731 p95. Both treatments retained 9/9
registration tiles and 76/77 dense tiles on that frame. The other
six retained 77/77. Black and white disagreement counts stayed fixed.

Keep this experiment separate from untouched imports and Monochrome.
A sampled 5D Mark IV check increased p95 by 0.00083 ΔE00. Clean
synthetic two-colour edges stayed unchanged, but noisy textures can
change. On one Q3 Adobe Color sample, missed colour transitions rose
from 1,277 to 1,318 of 694,400 adjacent pairs. This check counted a
Lab a*, b* distance above 1 in the reference and below 0.25 in the
candidate. There is no change to app rendering.

Both responses improved mean and p95 ΔE00 in all 14 comparisons
and agreed on every pass. RGB16 rounding changed Y SSIM by less
than 0.00000003. On the measured response, missed luminance edges
increased by up to 123 of 120,621,584 pairs per frame. With the Q3
filter applied only to these controlled comparisons, the public
offline total moves from 41/52 to 42/52. That includes 16/18 neutral,
14/18 Adobe Color and the previous 12/16 untouched imports.

### Check colour detail and lens alignment on lossless Nikon ZR files

Use the [directional ZR renderer](#directional-interpolation-on-lossless-zr-files)
with its fractional optical centre. Run the [same colour detail
comparison](#check-colour-detail-on-controlled-q3-renders) on unsharpened
neutral and Adobe Color exports separately. The original development
exposure now has a repeated Adobe Color pair. All six public frames
used the same zoom lens and Lightroom Classic 16.1, process 15.4.
Each row weights the six 24,385,536-pixel frames equally and averages
their individual p95 values.

| Treatment | Mean ΔE00 before | Mean ΔE00 after | Average p95 before | Average p95 after | Passes before | Passes after |
|---|---:|---:|---:|---:|---:|---:|
| Neutral | 0.89042 | 0.87598 | 2.60588 | 2.54504 | 5/6 | 5/6 |
| Adobe Color | 0.97449 | 0.95757 | 2.89712 | 2.82873 | 4/6 | 4/6 |

The table uses the measured response. Both measured and fitted responses
lowered mean and p95 ΔE00 on all 12 comparisons. Every comparison
retained 9/9 registration tiles and 77/77 dense tiles at zero displacement.
Black and white disagreement counts stayed fixed. Y SSIM changed by
less than 0.00000003. Rebuilding the filter reproduced all 12 measured
outputs exactly in RGB16.

Keep this filter experimental. Across the 48,760,992 horizontal and
vertical pairs per frame, missed colour transitions increased on eight
of the 12 measured comparisons, by up to 1,506 using the Q3 definition
above. Missed luminance edges increased by up to 50. The public offline
pass count stays at 42/52. This test leaves untouched import, Monochrome
and the app unchanged.

A separate geometry test rounded the optical centre to the nearest
sensor pixel while retaining the original radius. Across 44,035,538
neutral reference edges, linear Y mean squared error fell 6.96% in the
offline camera sampler and rose 0.23% in the app. The mask used reference
Y from 0.04 to 0.90 and a fourth-order central gradient magnitude from
0.02 inclusive to 0.25 exclusive per pixel. The offline change also
added nine white endpoint disagreements on one frame. Keep the fractional
centre in both renderers.

The new `gradients[].colour` counts show why per-frame checks matter.
On those six Adobe Color pairs the filter reduced spurious changes
from 649,560 to 626,177 of 73,254,030 flat reference pairs. Misses
rose from 449,881 to 451,501 of 145,349,070 strong reference pairs.
Neutral misses fell from 431,932 to 431,213 of 142,032,728 strong
pairs overall, even though four individual frames lost transitions.

### Isolate reconstruction with matched RGGB and LinearRaw inputs

Prepare two synthetic DNGs in a new run directory. Use the existing
[SilvergrainReference catalogue](reference-rendering.md#reuse-the-silvergrain-catalogue)
and run its capture script before measuring.

```sh
python Scripts/bayer_controls.py prepare "$run" --lightroom 16.1 --process 15.4 --reuse-catalogue "$previous"
python Scripts/bayer_controls.py measure "$run"
```

Both inputs have the same embedded profile, unit neutral, black level
512 and white level 16383. Every RGGB reading equals the corresponding
channel of the full RGB input. The top rows provide flats and isolated
or paired impulses. The first edge grid contains steps and 1.5-pixel
lines at four orientations and four sampling phases. The second grid
shifts the same targets by one row and one column.

Measurement validates the capture, regenerates the first two inputs
to check their hashes and requires identical import and neutral repeats.
Only the neutral pair contributes to the score. Use the first grid,
exclude 12 pixels at each tile boundary and retain pixels within three
pixels of the step or line centre. Each of eight combinations of
geometry, colour and pixel coverage contributes 12,190 pixels.

On Lightroom Classic 16.1 build 202612111216, process 15.4, the two
neutral exports differed by 5.8554 mean and 24.9962 p95 ΔE00.
Of 97,520 pixels, 39,728 reached ΔE00 of at least 3. This measures
Lightroom against itself with different sensor inputs. It includes
any input-dependent processing and does not count towards the public
camera pass totals.

### Test relative interpolation on the Q3

Pass `--relative` after the new output directory in the
[Q3 sensor export](#compare-the-q3-sensor-path-with-a-local-profile).

```sh
.build/toolchain/bin/python-zig run Zig/q3_render.zig -OReleaseSafe -- "$raw" "$frame" --relative
```

The optional export records `silvergrain-q3-relative` in the frame
metadata. The default export, `--q3-profile`, ordinary RenderPairs batches
and the app keep their existing decoders. This experiment applies only to the Q3 sensor path.

At red and blue sites, the [Bayer filter](../Zig/bayer.zig) estimates
green along each axis using a geometric mean corrected for curvature
in the measured colour. Relative changes in green and the measured
colour determine how much to trust each direction. At missing red
or blue sites, the filter estimates a local colour-to-green ratio
with a bias towards the as-shot neutral. It falls back to additive
interpolation near clipping and for large extrapolations. The filter
retains the measured channel at every site.

For the controlled comparison, use the measured response, the same
camera profile and warp, and the [colour detail filter](#check-colour-detail-on-controlled-q3-renders)
in both arms. Each of seven public frames contributes 60,318,720
pixels. Means and percentiles below are averaged over frames.

| Treatment | Mean ΔE00 before | Mean ΔE00 after | Average p95 before | Average p95 after | Passes before | Passes after |
|---|---:|---:|---:|---:|---:|---:|
| Neutral | 0.79117 | 0.66379 | 2.29846 | 1.80697 | 6/7 | 7/7 |
| Adobe Color | 0.87548 | 0.74081 | 2.60445 | 2.13156 | 5/7 | 7/7 |

Mean and p95 ΔE00, Y SSIM and linear Y RMSE improved in all 14
comparisons. The largest Adobe Color p95 fell from 3.73580 to
2.95785. All 126 coarse registration tiles and 1,076 reliable dense
tiles retained zero shift. Two dense tiles had weak correlations.

Across the seven frames, disagreement at black fell from 227,111
to 221,715 pixels for neutral and from 231,002 to 227,082 for
Adobe Color. One frame gained 188 neutral and 175 Adobe Color
disagreements at black. Each treatment covers 422,231,040 pixels.
On the synthetic edge controls, an affine transform estimated from
the flats put the reconstructed mosaic closer to Lightroom's mosaic
in the edge band (4.743 to 3.076 mean ΔE00). Against Lightroom's
full RGB reference, the fraction at or above 3 increased from 40.58%
to 44.10%. These estimates are specific to the chart.

Keep the result separate from Monochrome and untouched import.
Substituting only these controlled comparisons in the earlier public
set gives 17/18 neutral, 16/18 Adobe Color and 12/16 untouched,
or 45/52 offline. These are development measurements on six bodies.

### Preserve colour when sharpening a Q3 import

Use the [relative Q3 export](#test-relative-interpolation-on-the-q3)
with the same measured response and camera warp. In
`Scripts/profile_render.py`, use the untouched import as the ProPhoto
reference, add `--enhanced-profile "$look" --import-iso "$iso"` for
Adobe Color and the exposure's recorded ISO, and leave `--import-detail`
off. Use the following separate pass on that output.

```sh
.build/metrics-env/bin/python Scripts/import_detail.py "$out" "$result" --stage sharpen-lightness
.build/metrics-env/bin/python Scripts/reference_score.py "$result" "$imported" "$imported_repeat"
```

The scene filter has already reduced colour noise. This pass takes
D50 L* from the sharpened image and a* and b* from the input, retaining
the original pixels at endpoints and outside the representable gamut.
The existing `sharpen` and `both` treatments are unchanged.

| Untouched Q3, seven public frames | Original | Relative sensor only | Relative sensor and lightness sharpening |
|---|---:|---:|---:|
| Mean ΔE00 | 0.91517 | 0.87046 | 0.85287 |
| Average frame p95 ΔE00 | 2.57246 | 2.37739 | 2.34472 |
| Mean Y SSIM | 0.996830 | 0.997209 | 0.997209 |
| Passes | 5/7 | 6/7 | 6/7 |

With ordinary sharpening, relative interpolation increased mean
ΔE00 by 0.000034 and p95 by 0.000701 on one import. The combined
experiment improved both metrics, Y SSIM and linear Y RMSE against
the original on every frame. One frame gained 165 black endpoint
disagreements. The remaining miss measured 1.05021 mean and 3.42095
p95 ΔE00. Carrying forward the controlled scores gives 13/16 untouched
and 46/52 overall. The additional pass is a Q3 import. This comparison
excludes Monochrome, HDR and the app's rendering path.

### Check the sensor white cast

For the [relative Q3 comparison](#test-relative-interpolation-on-the-q3),
run `Scripts/profile_render.py` twice with the same measured response,
`--patch-shoulder --early-shoulder --recover-green` and separate outputs.
Add `--neutralize-white` only on the second run. Keep colour detail on
both controlled renders and lightness sharpening on both imports.
For [Monochrome replay](reference-rendering.md#controlled-monochrome-measurements),
use each neutral before colour detail, without Clarity.

Green recovery and the camera profile can tint a fully clipped patch.
The optional correction develops a synthetic white through those steps
and reduces the matching tint in bright pixels. It leaves the largest
channel unchanged before black adjustment and the creative Look.
The correction fades out as the weakest camera channel falls from full
to half scale. These are processed values after warp and filtering.
They can reach full scale even when the original sensor sites did not.

Two public Q3 frames with clipped highlights informed this experiment.
Each comparison covers 60,318,720 RGB16 pixels. A white disagreement
means that all three channels reached 65,535 in only one image.

| Frame and treatment | White disagreements before | White disagreements after | Mean ΔE00 before | Mean ΔE00 after |
|---|---:|---:|---:|---:|
| E neutral | 1,683,401 | 248,827 | 0.79920 | 0.76525 |
| E Adobe Color | 1,734,396 | 250,754 | 0.85458 | 0.84759 |
| E untouched | 1,751,430 | 229,424 | 0.94538 | 0.93833 |
| E Monochrome | 1,782,609 | 221,147 | 0.74583 | 0.74398 |
| G neutral | 1,582 | 426 | 0.55766 | 0.55754 |
| G Adobe Color | 1,686 | 496 | 0.67029 | 0.67025 |
| G untouched | 1,760 | 422 | 0.74629 | 0.74625 |
| G Monochrome | 2,202 | 231 | 0.432104 | 0.432098 |

On E neutral, the correction missed 6,828 white pixels and turned
241,999 others white. At those extra whites the weakest Lightroom
channel was a median of two codes below white and at most 185 codes
below. The neutral render missed 535 more colour transitions, and
untouched Y SSIM fell from 0.9971242 to 0.9971234. The correction
remains an offline option. All eight comparisons already passed.
It adds no passes to the six-camera result above.

Across all seven Q3 frames the correction preserved the pass counts
for all four treatments. Mean ΔE00 and linear Y RMSE fell in all 28
comparisons. Seven comparisons lost some Y SSIM, and one import
increased p95 ΔE00 by less than 0.000001. Each row covers 422,231,040
pixels. Most of the white disagreement reduction came from frame E.

| Treatment | White disagreements before | White disagreements after | Mean ΔE00 before | Mean ΔE00 after |
|---|---:|---:|---:|---:|
| Neutral | 1,684,984 | 249,254 | 0.66379 | 0.65868 |
| Adobe Color | 1,736,083 | 251,251 | 0.74081 | 0.73968 |
| Untouched import | 1,753,190 | 229,846 | 0.85287 | 0.85173 |
| Monochrome without Clarity | 1,784,813 | 221,380 | 0.53474 | 0.53446 |

### Compare relative reconstruction on lossless Nikon ZR files

For the six [directional ZR comparisons](#directional-interpolation-on-lossless-zr-files),
replace the sensor export with the following command and use a new
frame directory.

```sh
LIBRAW_ROOT="$PWD/.build/LibRaw" Scripts/profile-probe.sh "$raw" "$dcp" auto --output "$frame" --zr-relative
```

This optional probe keeps the existing lossless layout checks, measured
photosites and black level of 1008. At each missing channel it averages
the directional and relative estimates in camera RGB16, rounding halves
up. The two demosaic passes reuse one RGB buffer. Using the relative estimate
alone increased Adobe Color mean ΔE00 on one frame from 1.06183 to
1.06937. Averaging reduced it to 0.98659. The original probe and app
decoder are unchanged.

Hold the fractional lens centre, vignette correction, local DCP and
measured response fixed. For controlled renders apply the
[colour detail filter](#check-colour-detail-and-lens-alignment-on-lossless-nikon-zr-files)
after rendering. For untouched imports use the scene colour filter at
the recorded ISO, then `Scripts/import_detail.py --stage sharpen`.
Lightness-only sharpening increased p95 on four of the six directional
imports and is excluded here.

| Six frames per treatment | Mean ΔE00 before | Mean ΔE00 after | Average p95 before | Average p95 after | Passes before | Passes after |
|---|---:|---:|---:|---:|---:|---:|
| Neutral | 0.87598 | 0.78640 | 2.54504 | 2.20707 | 5/6 | 6/6 |
| Adobe Color | 0.95757 | 0.86261 | 2.82873 | 2.48084 | 4/6 | 6/6 |
| Untouched import | 0.94503 | 0.90531 | 2.76277 | 2.60575 | 4/6 | 4/6 |

Each image contains 24,385,536 pixels. All 18 comparisons improved mean
and p95 ΔE00, linear Y RMSE and Y SSIM. All repeats matched and every
comparison retained 9/9 coarse and 77/77 dense tiles at zero shift.
On the 12 controlled comparisons, black endpoint disagreements
rose from 172,152 to 172,154 and white disagreements fell from
22,263 to 22,226 across 292,626,432 pixels.

On controlled Adobe Color, missed luminance edges fell from 1,285,813
to 1,116,688 and missed colour transitions fell from 451,501 to
352,195. The same checks improved on neutral. Untouched imports
missed more luminance edges on all six frames, rising from 3,449,994
to 3,559,899 in total. Each treatment covers 292,565,952 neighbouring
pixel pairs, measured with `reference_score.py --gradients`.
This checkpoint retained the directional probe for imports.

The [previous public set](#preserve-colour-when-sharpening-a-q3-import)
now passes 49 of 52 offline comparisons. All 18 neutral and 18
controlled Adobe Color comparisons pass. The three remaining misses
are untouched imports. The Q3 missed at 1.05021 mean and 3.42095
p95 ΔE00. The two directional ZR imports measured 1.08551 mean and
3.52424 p95, and 1.06043 mean and 2.72506 p95 respectively. These are
measured-response results on known scenes from six bodies. They exclude Monochrome and app output.

### Recover weak detail on lossless ZR imports

The [paired decoder](#compare-relative-reconstruction-on-lossless-nikon-zr-files)
passed 5/6 untouched imports before [shadow protection](#protect-shadows-on-lossless-zr-imports). Use
the same upright NEF, matched DNG, mandatory lens correction, local
profile and measured response as the controlled run. Use the ISO from
the original NEF. All six files have DNG BaselineSharpness 1.

```sh
.build/metrics-env/bin/python Scripts/profile_render.py "$frame" "$dcp" "$candidate" \
  --reference-dng "$dng" --lens-source "$raw" --nikon-vignette \
  --patch-shoulder --early-shoulder --recover-green --auto-black \
  --measured-tone "$ramp" --enhanced-profile "$look" \
  --prophoto-reference "$imported" --import-iso "$iso" --import-detail
.build/metrics-env/bin/python Scripts/reference_score.py "$candidate" "$imported" "$imported_repeat" --gradients
```

The scorer checks nine tiles for eligibility. To repeat the additional
77-tile alignment check for either camera, point `candidate` at the
rendered TIFF and `imported` at the matching Lightroom export. A dense
tile can be ambiguous even when all nine required tiles align.

```sh
.build/metrics-env/bin/python - "$candidate" "$imported" <<'PY'
from pathlib import Path
import sys
from Scripts.warp_probe import dense_report

report = dense_report(*map(Path, sys.argv[1:]))
print(report["zero"], "aligned of", report["total"], "tiles", report["status"])
PY
```

With `--zr-relative`, `--nikon-vignette` and `--import-iso`, the renderer
uses half the estimated black offset when `--auto-black` is enabled.
The full estimate increased black clipping disagreements on two frames.
The paired reconstruction smooths weak transitions. Lowering the
sharpening noise floor in square-root luminance from 0.004 to 0.00225
recovers detail. Reducing the lift from 0.8 to 0.72 limits the effect
on stronger edges. Sharpening retains the scene filter’s rendered D50
a* and b*. To run this last step separately, omit `--import-detail`
and run `Scripts/import_detail.py` with `--stage sharpen-zr` on the
intermediate ProPhoto RGB16 TIFF.

| Six ZR imports | Directional | Paired with import adjustment |
| --- | ---: | ---: |
| Mean ΔE00 | 0.94503 | 0.81828 |
| Average frame p95 ΔE00 | 2.76277 | 2.44843 |
| Mean Y SSIM | 0.994286 | 0.995729 |
| Black clipping disagreements (pixels) | 69,656 | 68,730 |
| White clipping disagreements (pixels) | 21,920 | 21,919 |
| Missed luminance transitions (pairs) | 3,449,994 | 3,321,605 |
| Missed colour transitions (pairs) | 983,869 | 873,150 |

Each render covers 24,385,536 pixels. All repeats matched, with 9/9 coarse
and 77/77 dense tiles at zero shift. Mean and p95 ΔE00, Y SSIM and linear
Y RMSE improved on every frame. Across 292,565,952 adjacent pixel pairs,
missed, reversed and spurious transitions decreased for both luminance
and colour on each frame, including the subset below Y 0.01.

The offline total was **50/52** on known scenes from six bodies. Controlled
neutral and Adobe Color remain at 18/18 each. Untouched imports rose to
14/16. The remaining ZR miss measured 0.99186 mean and 3.20604 p95 ΔE00.
The Q3 miss remains at 1.05021 and 3.42095. The two unstable R6 Mark III
repeat pairs, Monochrome, app output and iPhone 18 Pro are outside this total.

### Protect shadows on lossless ZR imports

All six untouched Nikon ZR imports pass when adding `--zr-detail` to
the [paired import command](#recover-weak-detail-on-lossless-zr-imports).
Leave it off to reproduce the 5/6 control.

The paired offline decoder uses red and blue texture to recover fine
brightness changes after lens correction and DNG white scaling. It
compares a 3×3 weighted average with a 5×5 mean to suppress colour
noise while retaining broader colour contrast. The correction fades
out in dark camera samples and skips channel endpoints.

The Look can still move a sample into deep shadow. The offline renderer
therefore develops each strip twice, with and without the correction.
Before sharpening it uses the uncorrected pixels wherever the lowest
linear ProPhoto Y in a 7×7 neighbourhood is at most 1/64. It blends in
the correction up to Y = 1/48. This experiment requires BaselineSharpness 1
when sharpening and cannot be combined with another camera chroma filter.
Controlled neutral and Adobe Color runs omit `--import-iso` and keep
their existing paths.

| Six ZR imports | Previous paired decoder | With protected detail |
| --- | ---: | ---: |
| Mean ΔE00 | 0.81828 | 0.77350 |
| Average frame p95 ΔE00 | 2.44843 | 2.32077 |
| Mean Y SSIM | 0.995729 | 0.997465 |
| Pixels at ΔE00 ≥ 3 of 146,313,216 | 4,073,142 | 3,440,423 |
| Missed luminance transitions of 292,565,952 pairs | 3,321,605 | 2,487,263 |
| Missed colour transitions of 292,565,952 pairs | 873,150 | 855,095 |

Each frame improved on mean and p95 ΔE00, Y SSIM and linear Y RMSE.
Missed, reversed and spurious transitions fell for luminance and colour
on every frame. The same counts and mean gradient errors below reference
Y 0.01 stayed unchanged. Black and white clipping masks were identical.
Lightroom repeats matched, with zero shifts on all 9 coarse and 77
dense tiles per frame.

These gains vary with brightness. Across six frames, six brightness
bands and eight gradient measurements, 25 of 288 measurements worsened.
For example, one frame had 885 more spurious luminance transitions at
Y from 1/16 to 1/8. Another missed 643 more at Y from 1/32 to 1/16.

The closest pass moved from 0.991862 to 0.918441 mean ΔE00 and from
3.206036 to 2.998868 p95. That leaves little margin against the p95
limit of 3. Using `--fitted-tone` instead of the measured response
also moved the same six imports from 5/6 to 6/6. The closest frame
then measured 0.918803 mean and 2.998794 p95. These are known public
scenes with one zoom lens.

The offline total is **51/52** across six bodies. Controlled neutral
and Adobe Color each pass 18/18. Untouched imports pass 15/16, with
one Leica Q3 miss at 1.05021 mean and 3.42095 p95. The two unstable
R6 Mark III repeats, Monochrome, app output and iPhone 18 Pro remain
outside this total.

### Share green interpolation directions on the Nikon ZR

Sharing direction votes reduced colour and lightness errors on all six
public lossless NEFs. These ISO 100 frames came from one shoot used in
earlier tuning. We froze the Q3 weights (20/8/2/1), tested three frames
first and reserved three more and +1 EV for this comparison. Independent
shoots still need testing.

Compared with `f5b04b9`, `4bdbdf7` shares votes in the relative green
pass only for lossless ZR files at ISO 100 with a parsed Look. The red
curvature floor applies only to the Q3. Other ISOs, neutral without a Look, HE★, previews
and the profile probe retain local directions. All 42 RGB16 renders
matched the expected pixels, including 12 unchanged neutral controls.

Each row covers 146,313,216 pixels (six 6048 × 4032 frames) against
repeated Lightroom Classic 16.1 exports, build 202612111216, process 15.4.
The nine registration tiles per frame aligned at zero. The +1 EV test
uses an offline exposure change. Colour scores average frame means and
frame p95s of ΔE00. Counts sum pixels at or above each threshold.

| Adobe Color | Mean before | Mean after | p95 before | p95 after | ≥3 before | ≥3 after | ≥10 before | ≥10 after |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| Controlled 0 EV | 0.844227 | 0.806908 | 2.414750 | 2.279251 | 3,462,391 | 2,760,394 | 38,420 | 28,026 |
| Controlled offline +1 EV | 0.769614 | 0.733980 | 2.320223 | 2.200299 | 3,478,662 | 2,903,546 | 54,516 | 41,806 |
| Untouched import | 0.771305 | 0.752694 | 2.312215 | 2.250851 | 3,394,987 | 3,082,817 | 21,852 | 17,747 |

At each controlled exposure, 11 more channels missed black and one fewer
hit false black out of 438,939,648 channels. At +1 EV, false whites rose
by 16 (40 new, 24 fixed), all by one code. On one frame the L\* response
error rose from 0.549409 to 0.549470 RMS and 0.417002 to 0.417168 MAE.

On import, 37,232 of 12,505,170 pixels below 1% Classic linear Y reached
ΔE00 ≥3, up from 37,224. False colour edges rose from 13,475 to 13,633
across 23,443,422 adjacent pairs below that cutoff. One frame added 805
false luminance edges despite 2,110 fewer across 292,565,952 pairs.
Black channel mismatches appeared on 10 channels and cleared on 13.

Adobe Monochrome uses pooled L\* RMS and absolute L\* errors. The change
row compares each renderer’s signed increase from 0 to +1 EV.

| Adobe Monochrome | RMS before | RMS after | ≥3 before | ≥3 after |
|---|---:|---:|---:|---:|
| Controlled 0 EV | 0.770881 | 0.762249 | 454,585 | 405,639 |
| Controlled offline +1 EV | 0.739959 | 0.733383 | 579,958 | 540,577 |
| Change | 0.467517 | 0.465593 | 38,019 | 36,445 |

Each exposure missed four more black pixels. False whites rose by five
at +1 EV. Mean L\* bias increased by 0.00182 at 0 EV and 0.00223 at +1 EV.
Where Classic brightened, 22 pixels darkened, up from 20. Five new
reversals appeared near white and three cleared. The largest new drop
was 0.049 L\*.

### Sample every row and column alignment

An even sampling stride can reverse the result of a colour detail test.
On the closest ZR pass above, moving each pixel's a\* and b\* one quarter
towards the mean of its four axial neighbours looked helpful on an
odd-row, odd-column grid. Sampling every 14 pixels from (9, 9), with
the blend fading in from L\* 28 to 36, lowered p95 ΔE00 from 2.920 to
2.892. Starting at (8, 8) raised it from 3.085 to 3.193. Full-frame
p95 rose on **all six** ZR imports. The renderer omits this blend.

To check for this effect in Lightroom, use upright ProPhoto RGB16
exports and convert to D50 Lab with `Scripts/prophoto.py`. Ignore two
pixels at each border. Subtract the mean a\* and b\* of the four axial
neighbours from the centre a\* and b\*. Average the length of this
two-component difference separately for each combination of row and
column parity. Count from zero at the top left, before trimming.

The [Q3 detail controls](#separate-the-two-detail-controls-on-the-q3)
show the effect with colour noise reduction alone. Each cell below
averages 15,063,828 pixels in Lab units. Even and odd refer to row
first, then column.

| Q3 frame | Sharpening | Colour noise reduction | Even/even | Even/odd | Odd/even | Odd/odd |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| D | 0 | 0 | 1.891 | 1.888 | 1.887 | 1.885 |
| D | 40 | 0 | 1.879 | 1.876 | 1.875 | 1.872 |
| D | 0 | 25 | 0.929 | 0.831 | 0.845 | 0.755 |
| D | 40 | 25 | 0.924 | 0.824 | 0.838 | 0.747 |
| E | 0 | 0 | 1.571 | 1.569 | 1.569 | 1.567 |
| E | 40 | 0 | 1.555 | 1.553 | 1.554 | 1.551 |
| E | 0 | 25 | 0.790 | 0.711 | 0.710 | 0.637 |
| E | 40 | 25 | 0.779 | 0.700 | 0.699 | 0.626 |

Across the six ZR and seven Q3 Lightroom imports, the highest group
mean exceeded the lowest by 13% to 42%. In the corresponding controlled
neutral exports the spread stayed below 0.4%. All pairs repeated
exactly. The highest group varied with the frame. For quick trials,
sample every alignment equally. Use full frames for acceptance.

### Compare native Q3 import detail

For a full-size Q3 DNG at ISO 100 to 500, use the same local Adobe
Standard v2 DCP and Adobe Color XMP as the
[native import](#compare-a-q3-untouched-import). At ISO 100 to 500
with Adobe Standard v2, `--q3-import` and the explicit detail command
below produce identical pixels. Choose a new TIFF.

```sh
Scripts/zig.sh render -- --q3-import-detail "$raw" "$dcp" "$out" "$color_xmp"
```

This correction needs no trained weights. It computes the two
[import images](#calibrate-an-offline-q3-import-replay) in strips.
In D50 Lab it estimates the lightness detail still missing after
sharpening. It compares colour differences along each axis, accounting
for the alternating pixel grid and the quarter turn on portrait frames.
Two passes of a three-tap binomial blur provide local contrast and
colour detail estimates. A bright edge widens the protected shadow
range. The filter preserves clipped channels and rejects changes that
would introduce new clipping.

We compared 14 public untouched imports with Lightroom Classic 16.1
build 202612111216, process 15.4. All used Adobe Color, As Shot white
balance, sharpening 40 and colour noise reduction 25. A through G,
Q1 through Q5, Q7 and Q8 all informed development. We tested Q6 at
ISO 8000 in the [high-ISO comparison](#compare-high-iso-q3-import-detail).
Each reference repeated exactly within its batch. The first four rows average 14 full-frame measurements.

| Measure | Before detail | With detail |
|---|---:|---:|
| Mean ΔE00 | 0.786043 | 0.758932 |
| p95 ΔE00 | 2.176970 | 2.107786 |
| Y SSIM | 0.996900 | 0.997995 |
| Linear Y RMSE | 0.006265 | 0.005067 |
| Pixels at ΔE00 ≥ 3 out of 844,462,080 | 19,301,063 | 17,364,926 |
| Frames passing all three gates | 12/14 | 12/14 |

Each frame improved on all five error and similarity measures. On D,
mean ΔE00 fell from 1.050740 to 1.018192 and p95 from 3.420945 to
3.281165. Q4 cleared the p95 limit, down from 3.084163 to 2.925361.
Its mean fell from 1.196052 to 1.137066 and still missed the limit
of 1. All 126 required tiles and all 1,075 reliable dense tiles aligned
at zero shift. Three further tiles were ambiguous. Endpoint masks were
identical. No pixel below 0.01 linear Y in the reference changed.

All 14 frames had fewer missed, reversed and spurious transitions
and lower mean absolute gradient error for both luminance and colour.
These counts cover 1,688,702,176 adjacent pairs. Splitting those
eight measures into six brightness ranges revealed 16 regressions
in 672 comparisons. The largest increase in missed colour transitions
was on Q5, from 29,862 to 30,515 for pairs whose brighter reference
pixel had linear Y from 1/32 up to but excluding 1/16. Controlled
profile commands and the desktop renderer stay unchanged.

Separate Lightroom batches gave distinct repeatable targets on Q2 and
Q4. Against those targets, mean ΔE00 fell from 0.500355 to 0.478371
on Q2 and from 1.196347 to 1.137361 on Q4. The pass decisions stayed
the same. These are two checks on existing exposures.

#### Check three more Q3 imports

We repeated the comparison on three other 60 MP exposures from the
same two shoots. All were upright, ISO 100, 28 mm, without digital
zoom. We used DNG 22 from [Photography Blog](https://www.photographyblog.com/reviews/leica_q3_review)
and 0197 and 0236 from [Fotopolis](https://www.fotopolis.pl/testy/aparaty/36832-leica-q3-pierwsze-wrazenia-i-zdjecia-przykladowe-raw).
The detail algorithm was fixed before capture. Each untouched Adobe
Color export repeated exactly in Lightroom Classic 16.1, process
15.4. All 27 required and 231 additional tiles aligned with zero
displacement. The first four rows average three full frames.

| Measure | Before detail | With detail |
|---|---:|---:|
| Mean ΔE00 | 0.522913 | 0.503653 |
| p95 ΔE00 | 1.481136 | 1.438233 |
| Linear Y SSIM | 0.996891 | 0.998187 |
| Linear Y RMSE | 0.004327 | 0.003679 |
| Pixels with ΔE00 ≥ 3 of 180,956,160 | 1,479,221 | 1,328,016 |
| Missed Y gradients of 361,864,752 adjacent pairs | 6,119,910 | 3,568,273 |
| Missed colour gradients of 361,864,752 adjacent pairs | 462,153 | 446,050 |
| Frames passing all three limits | 3/3 | 3/3 |

Each frame improved on all five whole-image measures and all eight
gradient measures. Black and white masks stayed identical. Nine of
144 gradient checks split by brightness regressed. On 0197, in the
same 1/32 to 1/16 band, missed linear Y gradients rose from 104,246
to 131,032 of 8,567,686 strong changes. Spurious Y gradients rose from
32,585 to 39,585 of 957,232 flat pairs. Check this range on another
shoot before drawing wider conclusions.

#### Check Q3 lightness near the frame edges

At ISO 100 to 500 the import detail pass estimates a small inward
shift in L* from the radial gradient. It uses full-frame pixel centres,
including in rotated images and across strip boundaries. The fitted
shift scales as the seventh power of distance from the centre and
reaches 1/32 pixel at the midpoint of the left and right edges of a
landscape frame. It leaves the crop and the controlled profiles alone.

The two previously failing public imports above still miss the limits.
Both primary Lightroom repeats matched exactly and all 18 registration
tiles aligned. Each frame contains 60,318,720 pixels.

| Scene | Mean ΔE00 before | Mean ΔE00 after | p95 before | p95 after | Pixels at ΔE00 ≥ 3 before | Pixels at ΔE00 ≥ 3 after |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| D, ISO 100 | 1.018192 | 1.017803 | 3.281165 | 3.280510 | 3,663,865 | 3,661,859 |
| Q4, ISO 250 | 1.137066 | 1.135950 | 2.925361 | 2.921332 | 2,804,861 | 2,793,654 |

Reversed luminance transitions fell by 1,788 on D and 8,673 on Q4,
each across 120,621,584 adjacent pairs. Some colour edges regressed.
On D, missed colour transitions rose from 267,320 to 267,341 and
spurious ones from 168,474 to 168,518. Black and white clipping
counts stayed fixed. Treat these as development scenes.

### Measure the effect of distant RAW samples

On two public Leica Q3 ISO 100 originals, changing only the outer mosaic
changed shadows well inside the untouched centre. The effect persisted
in neutral exports with sharpening and colour noise reduction disabled.
A model that only sees a small neighbourhood cannot recover this part
of the rendering unless its input already includes the scene adjustment.

For each 9536 × 6344 mosaic, leave the outer 32 samples and the rectangle
[2384, 7152) × [1586, 4758) untouched. Make three lossless copies.

1. Re-encode the control. Require the original compressed strip exactly.
2. Brighten the remaining samples by two stops above black (512),
   preserving values below black and clipping at 16383.
3. Instead, copy those sites from the other frame at identical coordinates.

Verify the decoded samples and metadata. Allow a fresh raw identifier
and updated strip length. Use the same Adobe Standard v2 profile,
As Shot white balance and export settings within each triplet. Do not
judge these copies by their embedded previews. Use the
[reference catalogue](reference-rendering.md#reuse-the-silvergrain-catalogue)
and compare one repeated treatment at a time. The box is zero-based
x, y, width and height in the 9520 × 6336 output.

```sh
.build/metrics-env/bin/python Scripts/reference_surround.py \
  "$original" "$original_repeat" "$changed" "$changed_repeat" \
  --box 2896 2098 3728 2140
```

The tool requires exact full-frame repeats and nine reliable zero-offset
tiles in the box. Separately verify that the RAW samples, readbacks and
geometry meet the conditions above. For each half of the box, group
original L* values into quarter-unit bins. Retain bins with at least
32 pixels. Interpolate their mean shifts at the other half's original
lightness, holding the endpoints constant. Swap halves and pool both
predictions for 2 ≤ L* < 60. The `explained` field gives the reduction
in squared error relative to predicting no shift. It can be negative
and is null for zero change. This tests transfer across the same frame,
not prediction on another scene.

Lightroom Classic 16.1, process 15.4. Both control imports matched the
archived originals. All 18 repeat pairs matched and all 108 primary
tiles aligned. The table covers untouched Adobe Color import alone.
Each box contains 7,977,920 pixels. Shadow means use original 5 ≤ L* < 10.

| Centre | Surround | Shadow pixels | Mean shift (L*) | Evaluated pixels | RMS before (L*) | RMS after (L*) |
|---|---|---:|---:|---:|---:|---:|
| D | Brighter | 1,195,538 | −1.5024 | 6,943,150 | 1.14285 | 0.12705 |
| D | E | 1,195,538 | +0.3833 | 6,943,150 | 0.27663 | 0.03021 |
| E | Brighter | 1,598,291 | −0.1708 | 6,468,135 | 0.13526 | 0.01344 |
| E | D | 1,598,291 | −0.1933 | 6,468,135 | 0.15491 | 0.01487 |

The curve reduced squared error by 98.76% to 99.08% on import, 99.75%
to 99.93% on controlled Adobe Color and 99.78% to 99.96% on neutral.
A separate check sampled the existing black estimate before local
chroma filtering on the 17-pixel grid. For E with D outside, controlled
Adobe Color darkened by 0.199 L* on 5,611 shadow sites. The isolated
Silvergrain adjustment brightened them by 0.075 L*. Test the scene
estimate before tuning local detail. These interventions do not add
independent originals or change desktop rendering.

#### Check whether the surround effect repeats

A pair can repeat exactly within a batch and still differ from an
earlier export. Repeat both pairs with fresh input copies and the same
settings. Pass all eight exports in the same order across batches.

```sh
.build/metrics-env/bin/python Scripts/reference_surround.py \
  "$original" "$original_repeat" "$changed" "$changed_repeat" \
  --rerun "$next_original" "$next_original_repeat" "$next_changed" "$next_changed_repeat" \
  --box 2896 2098 3728 2140
```

Each pair must match pixel for pixel across the full frame. Register
the other three regions to the first original. The `rerun` result uses
only sites where that original has L* in [5, 10). It is null if there
are none. Control drift is the second original minus the first. The
effect within each batch is the changed export minus its own original.
Report both the mean and the RMS of the pixelwise change in effect.
The RMS catches changes of opposite signs that cancel in the mean.

For a fixed-area check on D and E, re-encode the original as above.
Set a 224 × 224 square starting at sensor (1648, 1474) to the black
code 512. The two batches used identical decoded samples for each
input. Only the raw identifiers differed between corresponding copies.
All eight pairs in each batch repeated exactly. The 108
registration tiles aligned. Lightroom Classic 16.1, process 15.4,
same catalogue and protected rectangle as above. All changes are in L*.

| Frame | Treatment | Shadow pixels | Control drift | First effect | Second effect | Change in effect | RMS change |
|---|---|---:|---:|---:|---:|---:|---:|
| D | Import | 1,195,538 | 0.0000 | 1.2033 | 1.1931 | -0.0102 | 0.0138 |
| D | Neutral | 987,083 | 0.0000 | 1.2904 | 1.2503 | -0.0401 | 0.0511 |
| E | Import | 1,598,291 | -0.0201 | 0.4797 | 0.4859 | 0.0062 | 0.0173 |
| E | Neutral | 2,088,704 | -0.0506 | 0.5279 | 0.5289 | 0.0010 | 0.0248 |

On E neutral the control shifted by −0.0506 L*, yet the mean response
to the square changed by only 0.0010 L*. On D neutral the control
repeated exactly while the response moved by −0.0401 L*. Compare
the paired responses before attributing small changes to a renderer.
These diagnostics add no new originals to the camera counts.

#### Separate the size and position of dark areas

Start with the same two Q3 originals and the 224 × 224 black square
above. Redistribute its 50,176 sites inside [1312, 2208) × [1138, 2034).
Space square origins four side lengths apart on both axes. Start at
the top left of the region or offset both axes by eight sensor sites.
Swap whole 2 × 2 Bayer cells in row order between
the parts of the original and new masks that do not overlap. Re-decode
each file. Require identical histograms for each of the four Bayer
positions across the modified copies and unchanged samples outside
the region. The ordinary control retains its own histogram.

The table gives mean changes in L* for the same protected rectangle.
Select shadow sites in [5, 10) on the unmodified export in this batch
for each frame and treatment. Import covered 1,195,538 sites on D and
1,565,336 on E. Neutral covered 987,083 and 2,068,344 respectively.
Each pair of columns gives offsets of zero and eight sites. The
24 inputs include the ordinary and compact controls.
All 48 import and neutral pairs repeated exactly and 396 tiles aligned
across 44 comparisons. Exclude the 24 unpaired +1 EV exports.

| Side (sites) | D import 0 | D import 8 | E import 0 | E import 8 | D neutral 0 | D neutral 8 | E neutral 0 | E neutral 8 |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 16 | 0.000 | 0.000 | 0.000 | 0.019 | 0.000 | 0.000 | 0.000 | 0.051 |
| 28 | -0.017 | -0.017 | 0.019 | 0.000 | -0.049 | -0.049 | 0.051 | 0.000 |
| 32 | -0.003 | 0.071 | 0.135 | 0.019 | -0.033 | 0.078 | 0.147 | 0.051 |
| 56 | 0.269 | 0.871 | 0.379 | 0.365 | 0.295 | 0.941 | 0.447 | 0.397 |
| 112 | 1.203 | 1.193 | 0.501 | 0.488 | 1.290 | 1.250 | 0.579 | 0.529 |

On E the shifted 16-site pattern matched the previous batch’s
unshifted pattern exactly throughout the rectangle in both treatments.
Small differences against the current control can reflect export
variation. The much larger change on D at 56 sites makes position
worth testing independently of area and block size. A histogram of
individual sensor values cannot explain these results.

#### Test a scene black estimate on the Q3

For a separate trial, compute a mean for each Bayer position within
32 × 32 sensor blocks. Cover the unrotated 9520 × 6336 crop with
complete blocks, starting at (0, 0). Map each centre back through
the green lens correction at full precision.
Keep the block size fixed. Round the origin to the nearest multiple
of four and clamp it inside the sensor.
Average the two greens. Subtract 512, divide by 15871 and divide each
channel by the corresponding camera white. Take the 0.05th percentile
of the minimum channel across blocks. Repeat with the grid shifted by
16 pixels along both axes. Use half the mean of the two estimates,
clamped to [0, 1/256], in place of the import black adjustment.

These settings were selected on the same two shoots. Compare untouched
SDR Adobe Color on 17 original Q3 files at ISO 100 to 500. Average the
first three metrics by frame. Counts cover 1,025,418,240 pixels per
method. All 153 registration tiles aligned. One file already at the cap
retained its pixel hash.

| Measure | Current import | Block estimate |
|---|---:|---:|
| Mean ΔE00 | 0.713426 | 0.701643 |
| Mean frame p95 ΔE00 | 1.988108 | 1.980204 |
| Y SSIM | 0.998039 | 0.998147 |
| Pixels at ΔE00 ≥ 3 | 18,648,208 | 18,558,592 |
| Black mask disagreements | 298,298 | 268,085 |
| White mask disagreements | 2,321,251 | 2,321,251 |

On a separate 17-pixel grid starting at (8, 8), 444,327 samples had
reference L* between 5 and 15, excluding both bounds. Mean absolute
lightness error in this range fell from 0.4291 to 0.3209 L* averaged
by frame. Both methods passed the same 15 of 17 full frames. On D,
p95 rose from 3.2805 to 3.2823 and 4,845 more pixels reached ΔE00 ≥ 3.
On Q4 the cap left mean ΔE00 at 1.13595. Across the 17 files mean
ΔE00 fell on 14, rose on two and stayed unchanged on Q4.

The trial also missed the large position effect on D. On the same
4,140 import shadow sites sampled every 17 pixels in the protected
rectangle, the isolated black adjustment before local filtering
predicted +0.134 and +0.130 L* for the two 56-site patterns. Lightroom
gave +0.270 and +0.873 L*. The desktop renderer remains unchanged.

#### Check brightness at Q3 colour edges

The **Adobe Color with Import Detail** TIFF export and `--q3-import`
use this correction with Adobe Standard v2 at ISO 100 to 500. They
estimate brightness before white balance with one red, two green and
one blue sample. The renderer maps those weights through the camera
transform, then rescales the filtered scene colour before applying the
Look. The weights approximate sensor brightness after nonlinear profile
corrections. The plain Look supplies local contrast over a 3×3 window.
The correction fades in shadows and areas of uniform lightness. Only
the remaining share of the colour correction contributes to lightness
after sharpening.

To isolate the effect, add `--isolate-color-noise` to a
[reference capture](reference-rendering.md#check-adobe-color-and-adobe-monochrome-together)
with explicit Adobe Color. Keep sharpening at zero. In Lightroom Classic
16.1 build 202612111216, process 15.4, we compared signed single-pixel
colour changes with a matching neutral change on a synthetic Q3 LinearRaw
chart. At an As Shot neutral of 13:16:6, the predicted sensor brightness
ratio came within 0.05 of the measured ratio in all 180 cases. Applying
the same weights after white balance passed 20. Larger patches retain
more colour, which changes the measured lightness response.

We compared 17 full-size untouched Q3 imports from two shoots. Each
Lightroom reference repeated exactly within its batch. The 17 originals
informed development. We excluded the second batches for Q2 and Q4 from
the totals and scored those separately. The first three rows average
per-frame measurements. The counts cover 1,025,418,240 pixels per renderer.

| Measure | Previous detail | Sensor brightness |
|---|---:|---:|
| Mean ΔE00 | 0.713426 | 0.712297 |
| p95 ΔE00 | 1.988108 | 1.984044 |
| Linear Y SSIM | 0.9980386 | 0.9980660 |
| Pixels at ΔE00 ≥ 3 | 18,648,208 | 18,504,651 |
| Pixels at ΔE00 ≥ 10 | 136,129 | 132,254 |

Mean ΔE00 fell on 16 frames and p95 fell on 17. All per-channel
clipping masks matched the previous renderer. Fifteen of 17 imports met
the comparison thresholds with either version. D and Q4 still missed.

On X1, mean ΔE00 rose from 0.649954 to 0.650788 and Y SSIM fell
from 0.997521 to 0.997514. Q8 had 379 pixels at ΔE00 ≥ 10, up
from 377. Across all 17 frames, the number of pixels at ΔE00 ≥ 3
where Lightroom linear Y was at least 0.9375 rose from 9,272 to
9,512. All 153 standard registration tiles aligned. A denser check
found three unreliable tiles and no shifts.

#### Check red-site green interpolation on the Q3

At ISO 100 to 500 with Adobe Standard v2, the Q3 renderer estimates
missing green at red sites with a minimum relative exponent of ¼.
This applies to controlled Adobe Color, ordinary
Adobe Color import, the detail export and both import pair modes.
The neutral render without a Look, Adobe Monochrome, its calibrated
replay and higher sensitivities keep the earlier reconstruction.

The green neighbours are one pixel from the centre. The red neighbours
are two pixels away. For a smooth quadratic signal, the curvature
contribution at half the distance is one quarter as large. On
low-contrast axes the renderer applies that relationship to the
ratio of the central red sample to its neighbours. It keeps the
previous exponent when half the red neutral already exceeds ¼.
The estimate at blue sites and all measured samples stay unchanged.

We initially tried ¼ in both directions. Only Q5 had a red neutral
above 0.5. Decreasing the exponent there raised the count of pixels
at ΔE00 ≥ 3 by 614 in controlled Color and 166 in ordinary import.
That result motivated the lower
bound. Q5 keeps its original pixels and supplies no independent
evidence for warmer lighting.

We compared 17 public 60 MP photos from two shoots, ISO 100 to 500,
against repeated Lightroom Classic 16.1 exports at 0 EV with process
15.4. These photos informed development. Each table covers 1,025,418,240
pixels. The controlled exports had sharpening and colour noise reduction
set to zero. Untouched imports used 40 and 25. Three controlled
Color manifests recorded the Look file hash. The older fourteen
identified Adobe Color by name. Each photo contributes equally to
the mean and the average frame p95.

We rendered all 17 photos with the old exponent and with a fixed
quarter. The after column uses the old output for Q5 and a quarter
for the other 16, as selected by the new lower bound. We checked
the final renderer against those outputs at full resolution on
C, D and Q5 for controlled Color and C, X2 and Q5 for import.
The RGB16 pixels matched exactly.

| Controlled Adobe Color | Before | After |
| --- | ---: | ---: |
| Mean ΔE00 | 0.630382 | 0.623501 |
| Mean frame p95 ΔE00 | 1.862829 | 1.842683 |
| Pixels with ΔE00 ≥ 3 | 15,637,869 | 15,094,307 |
| Pixels with ΔE00 ≥ 10 | 180,155 | 171,387 |
| Linear Y SSIM | 0.999474 | 0.999489 |

| Untouched Adobe Color import | Before | After |
| --- | ---: | ---: |
| Mean ΔE00 | 0.712297 | 0.709192 |
| Mean frame p95 ΔE00 | 1.984044 | 1.973797 |
| Pixels with ΔE00 ≥ 3 | 18,504,651 | 18,147,806 |
| Pixels with ΔE00 ≥ 10 | 132,254 | 127,406 |
| Linear Y SSIM | 0.998066 | 0.998106 |

All 17 controlled Color renders passed the frame checks
before and after the change. Mean and p95 improved on all 16
changed Color frames. The count at ΔE00 ≥ 3 fell by 543,562.
There were more such errors in the highlights of B, F and Q8.

We also tested the same change on Adobe Monochrome in `17e4773`.
The controlled render and the calibrated replay disagreed at
the black or white endpoints on frame C. We kept the earlier
reconstruction for both. All 17 frames passed the image metrics
in both versions.

| Controlled Adobe Monochrome | Current | Trial |
| --- | ---: | ---: |
| Mean ΔE00 | 0.448519 | 0.447961 |
| Mean frame p95 ΔE00 | 1.457618 | 1.456074 |
| Pixels with ΔE00 ≥ 3 | 5,981,044 | 5,963,753 |
| Pixels with ΔE00 ≥ 10 | 1,864 | 1,850 |
| Linear Y SSIM | 0.997339 | 0.997353 |

Monochrome mean and p95 improved on 15 photos in the trial
and rose slightly on Q7. Q7 and Q8 gained 102 and 32
pixels at ΔE00 ≥ 3. Three other photos gained one pixel each at
ΔE00 ≥ 10. Luminance gradient RMS error fell on all 16 changed
Monochrome renders.

For Adobe Color, the same 15 untouched imports passed both times. D still exceeded
both the mean and p95 limits at 1.00727 and 3.23775. Q4 still
exceeded the mean limit at 1.12674. Reversed luminance gradients
fell by 358,790. Missed chroma gradients rose from 3,611,857 to
3,618,568, with increases on twelve photos. The two additional
reference batches for Q2 and Q4 are excluded from these totals.

#### Share interpolation directions on the Q3

At red and blue sites, neighbouring pixels can disagree about
whether fine detail runs along a row or a column. These abrupt
changes in direction can leave false colour after the renderer
fills in the missing channels. The low-ISO Q3 Adobe Color paths
now average each site's horizontal weight with the mean of the
four diagonal weights, twice. The two candidate green values still
come from that site's own row and column.

The combined weights over the Bayer lattice sum to 64. The centre
gets 20, the four immediate diagonals get 8 each, the four axial
sites two pixels away get 2 each and the four outer corners get
1 each. Each worker keeps five rows of weights and green estimates
for a strip of 512 columns. The four-pixel border and saturated
centres keep their earlier green estimates. The one-pass comparison
needs a three-pixel border. The sensor measurements
stay fixed.

We compared the preceding revision `a5683fb`, one pass and two
passes against repeated Lightroom Classic 16.1 exports at 0 EV
with process 15.4. We chose D and Q4 because their untouched imports
failed, C for orientation 8, E for fine detail, and Q5 and X2
because earlier changes had regressed on them. These are development
photos. Each comparison covers 361,912,320 pixels and 723,729,504
horizontal and vertical pixel pairs. All 54 required registration
tiles aligned per render mode.

| Adobe Color, sharpening 0 and colour noise reduction 0 | Before | One pass | Two passes |
| --- | ---: | ---: | ---: |
| Mean ΔE00 | 0.692169 | 0.629584 | 0.612928 |
| Mean frame p95 ΔE00 | 1.991932 | 1.776297 | 1.721720 |
| Pixels with ΔE00 ≥ 3 | 7,580,184 | 5,190,224 | 4,646,231 |
| Pixels with ΔE00 ≥ 10 | 126,665 | 64,758 | 56,118 |
| Reversed luminance gradients | 1,996,587 | 1,347,291 | 1,195,442 |
| Missed chroma gradients | 505,202 | 377,587 | 347,853 |

| Untouched import, sharpening 40 and colour noise reduction 25 | Before | One pass | Two passes |
| --- | ---: | ---: | ---: |
| Mean ΔE00 | 0.809133 | 0.782369 | 0.776137 |
| Mean frame p95 ΔE00 | 2.198442 | 2.102617 | 2.080681 |
| Pixels with ΔE00 ≥ 3 | 9,545,201 | 8,227,013 | 7,933,489 |
| Pixels with ΔE00 ≥ 10 | 99,428 | 65,540 | 60,347 |
| Reversed luminance gradients | 7,827,598 | 6,885,657 | 6,673,997 |
| Missed chroma gradients | 1,311,697 | 1,275,091 | 1,269,528 |

All six controlled renders passed before and after. Five untouched
imports now pass, up from four. On D, mean ΔE00 fell from 1.00727
to 0.94241 and p95 from 3.23775 to 2.96592. Q4 still missed the
mean limit of 1 at 1.06905. At a near-white threshold of 65,520
in RGB16, the imports missed seven more channels and marked three
more in error. At 65,535, both counts stayed the same. X2 had
more missed chroma gradients.

With Adobe Standard v2 at ISO 100 to 500, both import pair modes,
controlled neutral and Adobe Color share the green interpolation.
Monochrome and its `--mono-neutral` replay input keep the original local
directions. High ISO is unchanged. Regenerate paired inputs together.

### Test a combined Adobe Color table on the Q3

Keep the separate tables for now. A combined table reduced the average
error on every controlled Adobe Color render we measured, but reversed
more chroma changes when exposure rose by one stop.

At `8f7046c` the DCP LookTable runs before SDR clipping and black
adjustment. The enhanced Adobe Color table runs after both. In this
experiment we replaced both lookups with one after black adjustment,
before the base tone response. The Adobe Color curve and detail pass
stayed in place. This tests the table and its placement together.

We sampled the 36 × 16 × 16 Adobe Color table on the 36 × 8 × 16 DCP
grid. For each zero-based hue, saturation and value index `(h, s, v)`
with `s > 0`, take the DCP hue shift in degrees and saturation and value
gains `(d, a, b)`. Use trilinear interpolation at
`((10h + d) mod 360°, min(1, a s / 7), min(1, b v / 15))` in the
shared value encoding. Wrap hue, add the shifts and multiply the
corresponding gains. For `s = 0`, copy the combined entry at `s = 1`
except at `v = 0`, where we used the original Adobe Color black entry
for that hue. Set the value gain to 1 along this neutral axis. This
extension is empirical.

We compared ProPhoto RGB16 with Lightroom Classic 16.1, process 15.4,
As Shot, on nine public Q3 development photos. Q1, Q2, Q3, Q5, Q7,
Q8, X2 and X3 have controlled 0 EV and Develop +1 EV exports. F has
0 EV only. Repeat reference pixels matched and all nine registration
tiles aligned for each comparison. On both axes sample every 13 pixels
from zero-based coordinate 5, excluding the final coordinate. On X2
sample every 17 from 8 through the end.

| Adobe Color across 5,765,020 samples | Separate | Combined |
| --- | ---: | ---: |
| Mean ΔE00 | 0.469401 | 0.415038 |
| ΔE00 ≥ 3 | 27,542 | 22,213 |
| ΔE00 ≥ 10 | 107 | 111 |

Mean, p95 and the count at or above 3 fell on all 17 renders. On Q8
at 0 EV, 52,937 samples had Classic Adobe Color `L*` from 5 to below 25
and `C*ab` below 3. Switching from Adobe Standard to Adobe Color raised
mean `a*` there by 0.804 in Classic, 0.115 with separate tables and
0.835 with the combined table. Across all 60,318,720 Q8 pixels at
0 EV, the count at or above 3 fell from 261,174 to 39,080, but the
count at or above 10 rose from 105 to 107.

| +1 EV minus 0 EV across 2,704,268 paired samples | Separate | Combined |
| --- | ---: | ---: |
| RMS error in signed Lab change | 0.507724 | 0.453889 |
| Lab change error ≥ 3 | 2,120 | 1,875 |
| Reversed chroma changes | 169 | 237 |
| Missed chroma changes | 98 | 126 |
| Spurious chroma changes | 124 | 66 |

As in `Scripts/exposure_response.py`, for a Classic `a*b*` change longer
than 1, a negative dot product counts as reversed and a rendered length
below 0.25 counts as missed. A rendered length above 1 when Classic
moves less than 0.25 counts as spurious. A change can count as both
reversed and missed. Untouched import and Monochrome were outside
this test. A new shoot is needed to check transfer.

### Check the dark neutral corner before sharing a table with Monochrome

Keep the separate Monochrome lookup. On the same dim Q3 pixels, combining
the tables reduced Adobe Color `a*` error and made Monochrome lightness
less accurate. Most of the difference came from the weight of the entries
at zero saturation and zero value.

We replayed two public Q3 frames (E and F) at 0 EV, Classic 16.1, process
15.4, Adobe Standard v2, As Shot. Compare Adobe Color with the ordinary
export. For Adobe Monochrome, cancel the profile’s +8 Clarity with −8.
The sampled grays matched the export with profile Clarity removed,
including repeats. Use the Q8 sampling and dim neutral selection above
for both Looks. Invert the base tone curve on the measured Standard RGB,
then solve for the input to the DCP table. All 80,793 samples reproduced
Standard exactly at RGB16. Skip the separate black adjustment and detail
pass. Apply each Look’s own table and curve. For Monochrome, project
mapped RGB to gray before tone with [`chartGray`](../Zig/dcp_map.zig).

| RMS error on 80,793 samples | Separate | Combined | Combined with narrower corner |
| --- | ---: | ---: | ---: |
| Adobe Color `a*` | 0.72136 | 0.07378 | 0.65073 |
| Adobe Monochrome `L*` | 0.01043 | 0.14148 | 0.04351 |

The first saturation interval ends at 1/7 on the combined grid and 1/15
on the separate enhanced grid. Using linear ProPhoto RGB to calculate HSV
saturation and value on [0, 1], the combined corner has weight `max(0, 1
− 7S) × max(0, 1 − 15V)` before the DCP lookup. The separate Look uses
`max(0, 1 − 15S) × max(0, 1 − 15V)` after that lookup. To isolate the
corner, subtract the combined hue shift and saturation gain at value
index 1 from those at index 0, both at saturation zero. Interpolate this
difference at the pre-DCP hue, wrapping at 360°. Multiply it by the
separate weight minus the combined weight, then add the result to the
combined adjustments. Leave the value gain unchanged.

Pooling all samples, this removed 91% of the increase in Monochrome mean
squared error and lost 81% of the Color improvement by the same measure.
Changing only the interval to 1/15 while keeping the pre-DCP coordinates
also reduced Monochrome RMS error to 0.03925. Keeping 1/7 and changing
only the coordinates increased the error to 0.15916.

On four public EOS R6 Mark III files at 0 and +1 EV, using both changes
removed 83% of the Monochrome increase in mean squared error. Across
58,426 samples with pre-DCP `S < 1/7` and `V < 1/15` at any hue, `L*` RMS
error was 0.00949 separate, 0.15500 combined and 0.06510 with the
narrower corner. Sample every 17 pixels from zero-based column 4 and row
2, excluding clipped channels and endpoints. Score each exposure
independently. This isolates the profile response using reference inputs.
It does not measure a native RAW render or untouched import.

### Measure the Q3 import response offline

[This diagnostic](../Scripts/q3_response.py) measures how much of the
remaining error can be predicted from two current Silvergrain renders.
The Python script fits in memory and prints one JSON record per
evaluation. It saves neither fitted weights nor a corrected TIFF.
The app stays unchanged.

Use public 60 MP Leica Q3 DNGs at ISO 100 to 500, the local Adobe
Standard v2 DCP and the Adobe Color Look. Use As Shot white balance
and 0 EV. RenderPairs can produce both Silvergrain inputs from one
decode. Set `raw`, `dcp` and `color_xmp` to the local files. Choose a
new folder for each exposure.

```sh
mkdir -p .build/q3
dir=.build/q3/D
Scripts/zig.sh render -- --q3-response-pair "$raw" "$dcp" "$dir" "$color_xmp"
```

This writes `color.tif` and `import.tif`. The controlled output applies
colour detail to the unsharpened Look. The import follows the normal
noise reduction and sharpening path. The older `--q3-import-pair`
command exports different intermediate images for replay.

Add the two independent Lightroom exports to the same folder. All
four files must be upright ProPhoto RGB16 TIFFs. The table gives
the separate commands for checking the two Silvergrain outputs.

| File | Producer |
| --- | --- |
| `color.tif` | [Silvergrain controlled Color](#render-a-q3-sdr-comparison) with `--q3-sdr` |
| `import.tif` | [Silvergrain untouched import](#compare-a-q3-untouched-import) with `--q3-import` |
| `imported.tif` | Lightroom Classic untouched Adobe Color import |
| `repeat.tif` | Second independent Lightroom export of that import |

Check the source DNG, profile and settings when preparing the files.
The tool checks size, registration and exact repeat pixels. It cannot
identify a camera or an export's producer from the TIFF alone.
Keep the originals, exports and profiles local.

Use the two public Photography Blog files in this order. The first
column uses the labels in the [Q3 detail comparison](#compare-native-q3-import-detail).

| Frame | Original DNG SHA-256 |
| --- | --- |
| D | `615aa02c1c06b2c176f3f06dc52cbdc656fc8fc502a4078ff5e8a6227a765950` |
| E | `ae4003939ea3db2ae03451b42715a1a8db7452f9deb285cb8ea8c2a8202006cd` |

```sh
py=.build/metrics-env/bin/python
set --
for name in D E Q4 Q5; do
  dir=".build/q3/$name"
  case "$name" in
    D|E) mode=--fit ;;
    *) mode=--evaluate ;;
  esac
  set -- "$@" "$mode" "$dir/color.tif" "$dir/import.tif" "$dir/imported.tif" "$dir/repeat.tif"
done
VECLIB_MAXIMUM_THREADS=1 "$py" -m Scripts.q3_response "$@"
```

We used NumPy 2.0.2. Each record includes the ordered SHA-256 hashes of the
native import pixels used for fitting and the hash of the evaluated
import. A different pixel hash alone cannot establish a new exposure.

The model trains on 273 blocks from each calibration frame. It reads
the central colour, local contrast and derivatives of the import and
the difference between the import and controlled Color. It predicts
a D50 Lab change. Prediction reads only Silvergrain pixels. The two
Lightroom exports provide a checked training target or evaluation pair.

A 3×3 lightness variance of `v` in controlled Color scales the change
by `v / (8 + v)`. A separable `[1 2 1] / 4` blur smooths the chroma
change. Each lightness correction is bounded by the largest absolute
lightness difference between the two renders in the 3×3 neighbourhood.
Chroma uses the largest length of the corresponding `a*` and `b*` difference
vector. The bounds kept synthetic grey steps neutral. The output retains
the original pixel if any channel of the native or predicted RGB16
pixel reaches either endpoint.

The experiment used the low-ISO reconstruction in `8f7046c` and
Lightroom Classic 16.1 build 202612111216, process 15.4, Adobe Color,
sharpening 40 and colour noise reduction 25. We checked sampled regions
on 17 known public photos, including [X1 through X3](#check-three-more-q3-imports).
D and E supplied the training pixels. Q4 and X2 informed the variance
weight and all 17 informed the review before adding the magnitude bounds.
The table covers two full-size development frames from the example command,
60,318,720 pixels and nine aligned tiles per comparison. These photos
cannot establish transfer to a fresh shoot.

| Measure | Q4 native | Q4 corrected | Q5 native | Q5 corrected |
| --- | ---: | ---: | ---: | ---: |
| Mean ΔE00 | 1.069050 | 0.988999 | 0.551626 | 0.545149 |
| p95 ΔE00 | 2.724575 | 2.470964 | 1.241978 | 1.223737 |
| Linear Y SSIM | 0.997375 | 0.998140 | 0.997486 | 0.997545 |
| Pixels at ΔE00 ≥ 3 | 2,266,381 | 1,651,100 | 26,470 | 22,201 |

Only Q4 missed the native mean threshold. Both corrected frames passed
all three thresholds. We repeated the evaluation using the same native renders and a second
repeatable Classic import pair. Mean ΔE00 fell from 1.069348 to 0.989328.
The SHA-256 prefixes of the two reference pixel buffers in little-endian
RGB16 order were `d8ea939ad8f5c8b9` and `447d5c6e55ae576b`.
Both pairs describe the same exposure.

We also ran the prototype on all 17 photos at full size. All 34
Silvergrain input renders matched `8f7046c` pixel for pixel. For each
photo the Lightroom import matched its repeat and all nine registration
tiles aligned. The prototype converted even unchanged Lab pixels back to
RGB16. The script preserves those original RGB16 pixels to avoid one-code
rounding changes. We checked the command against the prototype on Q4
and Q5. Every corrected score and gradient count matched.

| Measure | Native | Offline prototype |
| --- | ---: | ---: |
| Passes out of 17 | 16 | 17 |
| Mean frame ΔE00 | 0.682408 | 0.642979 |
| Mean frame p95 ΔE00 | 1.879960 | 1.742385 |
| Mean linear Y SSIM | 0.998271 | 0.998510 |
| Pixels at ΔE00 ≥ 3 out of 1,025,418,240 | 15,015,056 | 11,243,538 |

On the 15 photos outside the fit, mean ΔE00 fell from 0.652973
to 0.618789. Frame C added 7,190 spurious colour edges despite
lower mean error. Across all 2,050,566,928 adjacent pairs, the
spurious colour edge count fell from 2,605,485 to 2,546,958.

Keep this correction experimental. It needs two renders and a
per-pixel model. On the second Q4 reference, 72,800,459 adjacent
pairs with brighter reference endpoint Y at least 0.125 had 5,459
additional missed luminance edges and 1,751 more spurious colour edges.
The [display gradient report](#check-display-gradients-near-clipping)
shows where the Q5 correction regressed. Across 120,621,584 adjacent
pairs, `ge8` fell from 72,239 to 69,753. Among the 325,198 pairs
touching a reference red code of zero, it rose from 727 to 1,223.
At four pixels the red-zero count rose from 3,193 to 4,152 errors
across 341,530 pairs.

### Replay Q3 detail residuals

This offline experiment keeps the normal low-ISO correction as a starting
point. For a full-size Leica Q3 DNG at ISO 100 to 500, add `--with-detail`
to the pair command. A single decode produces three ProPhoto RGB16 TIFFs.
Adding this option leaves `native.tif` and `plain.tif` unchanged. The additional
`detail.tif` matches `--q3-import` with Adobe Standard v2 and Adobe Color.
Use a new folder for each exposure. Regenerate all three files together
when the import renderer changes. Models trained on earlier detail files
need a new comparison before their results apply to this input.

```sh
Scripts/zig.sh render -- --q3-import-pair "$raw" "$dcp" "$dir" "$color_xmp" --with-detail
```

Use the [local MLX environment](#calibrate-an-offline-q3-import-replay).
For training, repeat `--example` for each distinct original with its own
folder and two matching untouched Lightroom exports. Keep originals,
renders, profiles and weights local. Use different shoots for evaluation.

```sh
"$py" -m Scripts.q3_residual train "$weights" \
  --example "$first" "$first_import" "$first_repeat" \
  --example "$second" "$second_import" "$second_repeat"
"$py" -m Scripts.q3_residual apply "$weights" "$dir" "$output"
```

With RenderPairs built and the same residual weights, use `raw` to
start directly from a DNG. Supply an unused output filename. Allow
about 1 GiB for three temporary TIFFs plus 345 MiB for the output.
The command decodes once and removes its intermediate files on exit.
Omit `--symmetric` for the single-view replay.

```sh
renderer="$(swift build -c release --show-bin-path)/RenderPairs"
"$py" -m Scripts.q3_residual raw "$weights" "$raw" "$dcp" "$color_xmp" "$output" \
  --renderer "$renderer" --symmetric
```

The model estimates a D50 Lab correction using all three renders and
the two pixel phases. A local high-pass filter turns the correction off
in flat fields. Four alternating sweeps over adjacent pixels limit
contrast loss. Each sweep can change earlier pairs, so test edge counts
as well as average colour.

We compared 17 public originals with exact repeat pairs from Lightroom
Classic 16.1, process 15.4. A model fitted to A, B, C, E, G, Q1, Q2, Q3,
Q5 and Q8 brought both earlier misses under the full-frame thresholds.
Those two validation scenes influenced model selection. Neither is a
new shoot. Each image has 60,318,720 pixels and 120,621,584 adjacent pairs.

| Scene | Mean ΔE00 before | Mean after | p95 before | p95 after | Y SSIM after | Extra spurious Y transitions |
|---|---:|---:|---:|---:|---:|---:|
| D | 1.017803 | 0.908786 | 3.280510 | 2.863481 | 0.998415 | 3,881 |
| Q4 | 1.135950 | 0.973926 | 2.921332 | 2.450579 | 0.997810 | 7,278 |

The alternate Q4 batch passed separately. At 4× and 8× reduction by
linear RGB block means, D, Q7 and X1 all had lower mean and p95 ΔE00,
but more missed and spurious luminance transitions. On D at 8×,
Y SSIM fell from 0.999846 to 0.999650.

We also refitted on each shoot and evaluated only the other shoot.
The two groups contained 12 and five originals. This diagnostic used
4,096 sampled 8×8 patches per frame for both fitting and evaluation,
twice the usual training sample count. The patches can overlap.
Across the 17 held-out frame comparisons, mean ΔE00 fell on 16,
averaging 0.711789 before and 0.663455 after. D regressed from
1.00436 to 1.03451. Keep this replay separate from ordinary import.

For a slower replay with the same weights, add `--symmetric` to
`q3_residual apply` or `q3_residual raw`. Each strip runs through the model eight times.
Reflections carry the phase values with the pixels. Transposing the
image also swaps the two phase channels. After undoing each transform,
average the Lab corrections. Scale the a* and b* correction by the
squared length of the mean chroma correction divided by the mean of
the squared lengths. This reduces colour shifts when views disagree.

With the same two fits, the eight-view replay lowered sampled mean
ΔE00 on all 17 frames and p95 on 15 compared with a single view.
The 4,456,448 sampled pixels included 7,798,784 adjacent pairs
within patches. Counts below are totals across both groups.

| Replay | Average frame mean ΔE00 | Average frame p95 ΔE00 | Pixels at ΔE00 ≥ 3 | Reversed colour transitions |
|---|---:|---:|---:|---:|
| Ordinary import | 0.711789 | 1.981848 | 79,322 | 14,081 |
| One view | 0.663455 | 1.817791 | 70,776 | 14,740 |
| Eight views | 0.645177 | 1.765330 | 64,548 | 13,125 |

The two difficult frames still missed the full-size targets when
trained only on the five originals from the other shoot. Clipping
counts matched ordinary import. The last column compares spurious
luminance transitions against ordinary import over 120,621,584 pairs
per frame. Desktop export and ordinary import stay unchanged.

| Frame | Eight-view mean ΔE00 | Eight-view p95 ΔE00 | Y SSIM | Change in spurious Y |
|---|---:|---:|---:|---:|
| D | 1.010548 | 3.172743 | 0.998050 | +10,428 |
| Q4 | 1.081786 | 2.750597 | 0.997458 | +17,055 |

The ten-original fit above includes examples from both shoots. With
those weights, the eight-view replay passed all seven remaining
full-size frames. Each Lightroom pair repeated exactly and all 63
registration tiles aligned. Clipping counts matched ordinary import.
These are known validation scenes. A third shoot is still needed.

| Seven validation frames | Ordinary import | Eight-view replay |
|---|---:|---:|
| Frames passing all targets | 5 | 7 |
| Average frame mean ΔE00 | 0.663562 | 0.561774 |
| Average frame p95 ΔE00 | 1.864666 | 1.531558 |
| Average Y SSIM | 0.998178 | 0.998800 |
| Pixels at ΔE00 ≥ 3 out of 422,231,040 | 8,028,146 | 4,919,817 |

Across 844,351,088 adjacent pairs, missed, reversed and spurious
transitions fell in both luminance and colour. Q4 still had 4,748
extra missed luminance transitions and Q7 had 9,459 extra missed
colour transitions. At 4× reduction, D and Q4 had 5,156 and 2,775
extra missed luminance transitions respectively.

### Calibrate an offline Q3 import replay

This local experiment estimates how much detail the two Silvergrain
renders can recover together. It fits a small convolutional model on
paired exports. The app and `--q3-import` stay unchanged. Keep originals,
exports, profiles and fitted weights local. The weights depend on the
training images. Use only public fixtures for the comparison below.

For a 60 MP Leica Q3 DNG at ISO 100 to 500, create both inputs in one
native pass. Supply the same local Adobe Standard v2 DCP and Adobe Color
XMP used for the [native import](#compare-a-q3-untouched-import). Choose a
new folder for each exposure.

```sh
Scripts/zig.sh render -- --q3-import-pair "$raw" "$dcp" "$dir" "$color_xmp"
```

The two full-size ProPhoto RGB16 TIFFs share sensor reconstruction,
lens correction, black estimation and the fitted tone response.
`native.tif` is the sharpened import before the final detail pass.
Use this file as the first replay input. The red-site green change
affects both inputs. Regenerate pairs together and recheck previously
fitted weights before using them with the new reconstruction.
Use revision `a1ab61a` to reproduce the preceding low-ISO pair.
`plain.tif` applies the Look before
colour noise reduction and skips sharpening. The controlled SDR command
has a separate colour detail pass and cannot replace the plain input.
The command expects a new directory. If writing fails, discard any
partial pair before retrying.

For calibration, supply each pair with the matching untouched Lightroom
import and repeat. The script checks dimensions, nine registration tiles
and repeat pixels. Use a separate Apple Silicon environment. The run
used Python 3.14, MLX 0.33.0, NumPy 2.5.5, Pillow 13.0.0 and tifffile
2026.12.12. Keep each frame in its own folder A through G with the
filenames below. Run these commands from the repository root.

```sh
python3.14 -m venv .build/q3-env
py=.build/q3-env/bin/python
"$py" -m pip install mlx==0.33.0 numpy==2.5.5 Pillow==13.0.0 tifffile==2026.12.12
weights=.build/q3.safetensors
set --
for name in A B E F G; do
  dir=".build/q3/$name"
  set -- "$@" --example "$dir/native.tif" "$dir/plain.tif" "$dir/imported.tif" "$dir/repeat.tif"
done
"$py" -m Scripts.q3_replay train "$weights" "$@"
```

Once RenderPairs is built and the weights are available, replay
directly from a supported DNG. The command reads orientation from the
original and removes its temporary TIFFs after use. Allow room for about
690 MiB of temporary data plus the new output.

```sh
renderer="$(swift build -c release --show-bin-path)/RenderPairs"
"$py" -m Scripts.q3_replay raw "$weights" "$raw" "$dcp" "$color_xmp" "$output" --renderer "$renderer"
```

Apply the same weights to all seven pairs. Specify the original DNG
orientation, 1 for landscape or 8 for the rotated frame C. The replay
reads only the two Silvergrain renders and the weights. Score the result
separately against both Lightroom exports.

```sh
for name in A B C D E F G; do
  dir=".build/q3/$name"
  orientation=1
  if [ "$name" = C ]; then orientation=8; fi
  "$py" -m Scripts.q3_replay apply "$weights" "$dir/native.tif" "$dir/plain.tif" \
    "$dir/replay.tif" --orientation "$orientation"
  "$py" Scripts/reference_score.py "$dir/replay.tif" "$dir/imported.tif" "$dir/repeat.tif" --gradients
done
```

Calibration samples 1,152 patches of 52×52 pixels per frame from A, B,
E, F and G. Patches may overlap. The model groups the four pixel
alignments before estimating a correction in D50 Lab. It first fits
colour and gradient errors, then gives extra weight to smooth regions.
Replay averages both axis orders and protects deep shadow, bright
highlights and channel endpoints.

C and D supplied no training pixels. Their scores informed development,
so the seven known scenes cannot establish performance on new subjects.
Keep this calibrated experiment separate from the 51/52 offline
comparison and from desktop output.

The table compares full frames against Lightroom Classic 16.1,
process 15.4, at the untouched Adobe Color import settings. Each
column covers 422,231,040 pixels. Each row uses 60,318,720 pixels.

| Q3 | Native mean ΔE00 | Replay mean ΔE00 | Native p95 ΔE00 | Replay p95 ΔE00 | Native Y SSIM | Replay Y SSIM |
|---|---:|---:|---:|---:|---:|---:|
| A | 0.787128 | 0.691730 | 2.358942 | 2.088636 | 0.997545 | 0.998831 |
| B | 0.938724 | 0.825635 | 2.384609 | 2.109052 | 0.997588 | 0.998899 |
| C | 0.931403 | 0.820576 | 2.117567 | 1.898801 | 0.995587 | 0.998162 |
| D | 1.050740 | 0.943223 | 3.420945 | 2.995815 | 0.997305 | 0.998567 |
| E | 0.945402 | 0.854807 | 2.869768 | 2.576983 | 0.997120 | 0.998129 |
| F | 0.571435 | 0.482897 | 1.245672 | 1.123568 | 0.998321 | 0.999102 |
| G | 0.746386 | 0.635451 | 2.015989 | 1.748018 | 0.996992 | 0.998876 |

All seven replays passed. D cleared the p95 limit by just 0.004185.
Changing the first training crop from 36×36 to 32×32 pushed its p95
to 3.003318. Both runs used the same 32×32 crop in the second pass.
All 63 required tiles and all 538 reliable dense tiles aligned at zero
shift. One further dense tile on E remained ambiguous.

Across 844,351,088 adjacent pixel pairs, every frame reduced missed,
reversed and spurious edges and mean absolute gradient error in both
luminance and colour. Channel clipping masks and gradient scores in the
darkest band stayed unchanged. Splitting the eight gradient measures
into six luminance bands revealed 18 regressions in 336 comparisons.
For example, C added 3,452 spurious colour transitions in the brightest
band. Check a new shoot with frozen weights before drawing conclusions
about other Q3 images.

As a sensitivity check, we repeated training with E, F and G to score
A and B, then with A and B to score E, F and G. Together with the
original results for C and D, this gives one score per image with that
image excluded from training. All seven still passed. The three fits
used the same settings. Six images improved on all eight whole-frame
gradient measures. On F, mean absolute colour gradient error rose from
0.155675 to 0.157419 over 120,621,584 adjacent pairs. The five-image
fit in the table above scored 0.155421 on F, one of its training images.

Frame D is sensitive to which pixels enter the score. Divide its full
render into 12 rows and 17 columns of equal blocks. Omitting a single
block raised the fraction at ΔE00 3 or higher from 4.984% to at least
5% in 104 of the 204 trials. This check reused the same rendered pixels.

### Test the frozen Q3 replay on eight new frames

The native and calibrated imports both passed 6/8. Neither passed Q4
or Q6. Keep these frames separate from A through G and from the earlier
six-camera totals. We froze the five-image MLX fit before capture.
No new frame supplied training or model selection pixels. Q6 then
exposed a decoding failure, so both paths needed the same repair.

Q1 through Q4 are frames from the same shoot as A through G in the
[Photography Blog review](https://www.photographyblog.com/reviews/leica_q3_review)
(DNG numbers 07, 13, 19 and 25). Q5 through Q8 are
from a different [Fotopolis shoot](https://www.fotopolis.pl/testy/aparaty/36832-leica-q3-pierwsze-wrazenia-i-zdjecia-przykladowe-raw),
DNG suffixes 0108, 0183, 0246 and 0291. Use orientation 8 for Q7 and
1 for the others. All eight originals had distinct hashes from the
earlier seven. Each path passed 3/4 in each group. The
[zero marker repair](#render-a-q3-from-the-sensor-mosaic) left the
other seven native imports pixel-identical.

Lightroom Classic 16.1 build 202612111216, process 15.4, imported all
eight with Adobe Standard v2, Adobe Color, As Shot white balance,
sharpening 40 and colour noise reduction 25. Every repeat matched.
Each comparison covers 60,318,720 pixels with all nine required tiles
aligned. Both imports aligned on all 614 reliable additional tiles.
Two on Q5 were ambiguous. Passing requires mean ΔE00 below 1, p95
below 3 and Y SSIM above 0.99.

| Q3 | ISO | Native mean ΔE00 | Replay mean ΔE00 | Native p95 ΔE00 | Replay p95 ΔE00 | Native Y SSIM | Replay Y SSIM |
|---|---:|---:|---:|---:|---:|---:|---:|
| Q1 | 100 | 0.806744 | 0.722477 | 2.383088 | 2.095424 | 0.996246 | 0.998622 |
| Q2 | 100 | 0.499890 | 0.446013 | 1.403140 | 1.228434 | 0.995902 | 0.998834 |
| Q3 | 100 | 0.901031 | 0.788451 | 2.621795 | 2.321530 | 0.996462 | 0.998311 |
| Q4 | 250 | 1.196052 | 1.013404 | 3.084163 | 2.530776 | 0.995538 | 0.998066 |
| Q5 | 200 | 0.570727 | 0.491430 | 1.265686 | 1.076511 | 0.995460 | 0.998021 |
| Q6 | 8000 | 7.142532 | 7.150439 | 16.701672 | 16.781927 | 0.975029 | 0.976866 |
| Q7 | 100 | 0.432133 | 0.383389 | 1.317017 | 1.121419 | 0.998283 | 0.999314 |
| Q8 | 100 | 0.626809 | 0.584387 | 1.989203 | 1.815039 | 0.998245 | 0.999339 |

Replay reduced mean and p95 ΔE00 on seven frames. Both errors grew
at ISO 8000. Each frame contributed 120,621,584 adjacent pairs. Six
improved on all eight whole-frame gradient measures. Q5 improved in
luminance but added 23,809 missed, 473 reversed and 18,001 spurious
colour transitions. Q6 added 2,017 spurious luminance transitions and
212 missed colour transitions. Mean absolute colour gradient error
increased on both frames. Clipped channel counts were unchanged.

The original zero-detail native comparisons passed 7/8 for neutral,
7/8 for Adobe Color and 7/8 for Adobe Monochrome without the profile’s
+8 Clarity. Every control missed only Q6. The three respective mean
ΔE00 scores on Q6 were 3.312, 3.175 and 0.774. Monochrome met both
colour limits but missed Y SSIM at 0.98277. All 24 controlled pairs
had identical repeats and aligned on all nine required tiles. Each
treatment had one ambiguous additional tile on Q5. All +1 EV checks
brightened the neutral reference. Those checks do not score Develop.
The [later Monochrome adjustment](reference-rendering.md#reconstruct-green-for-high-iso-q3-monochrome)
raised Q6 above the SSIM threshold for a total of 8/8 controlled
Monochrome passes on these exposures. The [updated Adobe Color
comparison](reference-rendering.md#reconstruct-high-iso-q3-adobe-color)
also cleared SSIM on Q6, but both colour limits still failed. The
controlled Adobe Color count remains 7/8.

### Refine low-ISO Q3 import detail offline

Use the [base calibration](#calibrate-an-offline-q3-import-replay) and
the same five public frames in the same order. Immediately after the
training command, with the example arguments still set, run

```sh
refined=.build/q3-refined.safetensors
"$py" -m Scripts.q3_replay train "$refined" --refine "$weights" "$@"
```

Pass `"$refined"` as the weights argument to `raw` or `apply` for full-size
Q3 imports at ISO 100 to 500. Prefer `raw` to verify camera and ISO.
TIFF dimensions alone cannot establish either. Keep both weight files
local and use the base model for GR III. This experiment leaves the
desktop renderer and native command unchanged.

Two extra convolutions see more of the neighbourhood. Training reflects
57×57 patches around a centre pixel before cropping to 56×56. This
preserves row and column parity on the rendered grid. The two loss
windows are 32×32 and 28×28. In shadows the replay keeps broad colour
corrections while limiting changes to fine detail. A second fit reproduced all
12 tensors exactly.

We compared untouched Adobe Color imports against Lightroom Classic
16.1, process 15.4. Only A, B, E, F and G supplied training pixels.
Both sets informed development, so a fresh shoot is still needed.
The ISO 8000 frame Q6 is outside this calibration. Keep these counts
separate from controlled renders and Develop adjustments.

Each set covers 422,231,040 pixels. The table gives pass counts and
the average of the seven full-frame mean ΔE00 scores per set.

| Q3 frames | Native passes | Base passes | Refined passes | Native mean ΔE00 | Base mean ΔE00 | Refined mean ΔE00 |
|---|---:|---:|---:|---:|---:|---:|
| A through G | 6/7 | 7/7 | 7/7 | 0.853031 | 0.750617 | 0.721621 |
| Q1 through Q5, Q7, Q8 | 6/7 | 6/7 | 7/7 | 0.719055 | 0.632793 | 0.594664 |

Q4 crossed the mean limit, from 1.013404 to 0.979111. Its p95 fell
from 2.530776 to 2.455951 and Y SSIM rose from 0.998066 to 0.998145.
D had the largest refined p95, down from 2.995815 to 2.950267. Even
if all 2,903,212 pixels at ΔE00 ≥ 3 remained after dropping one of
the 204 equal blocks on D, their share would be at most 4.837%.

All primary references repeated exactly. All 126 required tiles and
1,075 of 1,078 dense tiles aligned at zero shift. The other three
were ambiguous. Two subsequent batches gave a second distinct,
repeatable import each for Q2 and Q4. Against these alternate targets,
mean ΔE00 fell from 0.446492 to 0.421202 on Q2 and from 1.013721 to
0.979407 on Q4. Neither target adds an independent exposure.

Every refined frame improved mean and p95 ΔE00, Y SSIM, Y RMSE and
mean absolute luminance and colour gradient error over both baselines.
Fewer pixels reached ΔE00 3 than in the base replay on every frame.
Channel clipping masks matched native. Each frame improved all eight
whole-frame gradient measures over native across 120,621,584 adjacent
pairs. Splitting by six luminance bands exposed 50 regressions in
672 comparisons against native. The darkest band was unchanged.

Keep the refinement optional. Against the base replay, A through G
added 30,746 spurious colour transitions in total. The second set
removed 84,357 overall, though Q2 added 60. F and Q7 added missed
and reversed colour transitions. Q8 added 5,953 spurious luminance
transitions. Additional shadow smoothing left Q5 with 3,894 more
missed colour transitions than native, so we discarded it.

We also repeated both training stages with A and B to score E, F and G,
then with E, F and G to score A and B. C and D kept the five-image
fit. All seven passed with the scored frame excluded from training.
The average frame mean ΔE00 fell from 0.774397 to 0.757600 against
the matching base fits. All five newly trained base renders reproduced
the archived split pixels exactly. On F, mean absolute colour gradient
error fell from 0.157419 to 0.151423, below native at 0.155675. Against
native, B added 11,469 spurious colour transitions and F missed 12
more. These smaller fits also had fewer training updates.

### Isolate the Q3 high ISO colour noise estimate

We kept Q6 and added five 60 MP DNGs from the same Fotopolis set.
H1 through H5 have suffixes 0148, 0162, 0164, 0172 and 0178. H2 and
H3 belong to the same ISO sequence. These six frames are a stress test,
not six independent shoots. All Lightroom import pairs repeated exactly
under the same settings as Q6. All nine required tiles aligned in each
comparison. On each run 461 of 462 additional tiles aligned and one on
H5 was ambiguous.

In [the scene filter](../Zig/import_chroma.zig), change only
`noiseVariance` for the untouched import. Compare the existing ISO 500
ceiling with using the recorded ISO, then with positive infinite noise
variance. The last case removes the attenuation of the wider filters.
Keep the guided correction, endpoint protection and sharpening fixed.
All values below are full-frame ΔE00.

| Frame | ISO | Capped mean | Recorded mean | Limit mean | Capped p95 | Recorded p95 | Limit p95 |
|---|---:|---:|---:|---:|---:|---:|---:|
| Q6 | 8000 | 7.1425 | 5.8614 | 5.5938 | 16.7017 | 15.7598 | 15.8590 |
| H1 | 8000 | 8.4037 | 6.4133 | 6.0065 | 17.1966 | 16.5207 | 16.7508 |
| H2 | 3200 | 3.3931 | 2.7221 | 2.5059 | 8.3198 | 6.6428 | 6.1075 |
| H3 | 6400 | 5.4802 | 4.3405 | 4.1099 | 13.2247 | 11.4695 | 11.3845 |
| H4 | 12500 | 8.7537 | 7.4095 | 7.2020 | 20.0460 | 19.4375 | 19.4942 |
| H5 | 5000 | 6.0174 | 4.5201 | 4.1338 | 13.1711 | 11.0475 | 10.8522 |

Across 723,729,504 adjacent pairs, using the recorded ISO reduced
spurious colour transitions from 278,190,024 to 200,265,594 but
increased missed colour transitions from 704,743 to 1,368,621.
Both effects occurred on all six frames. At the smoothing limit the
number missed reached 1,868,994. Channel clipping counts stayed fixed.
No version passed any of the six frames. Y SSIM stayed below 0.98103.

The six native neutral controls also missed without the import filter.
On H4, 27.35% of Lightroom pixels had at least one zero channel,
compared with 0.15% in the native neutral render. Check black subtraction
and the timing of clipping before changing the noise estimate.

### Filter high ISO Q3 imports in camera space

Run [the untouched import command](#compare-a-q3-untouched-import)
on the same six public exposures as above. The control is `3e14d1c`.
Use Lightroom Classic 16.1, process 15.4, Adobe Standard v2 and
Adobe Color. All six exposures informed the work. H2 and H3 are
related frames. These are offline calibration results from one shoot.

The import now uses the [controlled colour interpolation](reference-rendering.md#reconstruct-high-iso-q3-adobe-color).
On H3 that change alone reduced mean ΔE00 from 5.48015 to 5.11095.
After the lens warp and black estimate, fit each camera channel to
brightness in a 33×33 window. Use the [regularised slope](#test-the-q3-brightness-estimate)
with 2:5:1 weights on white-balanced RGB. Use the fit at the centre
only. Keep the original samples in a rolling buffer for later rows.

To protect thin coloured lines, compare the centre with pixels two
steps away along each axis and both diagonals. For a difference
`d` in camera codes, measure the squared length of `d − neutral × dG`.
Sum this measure for the two neighbours in each direction. Limit
the blend fraction to the smallest sum divided by one plus the
same measure of the proposed change. A flat direction keeps the
original colour, including on some repeating noise patterns. Fade
the correction to zero over the last 4096 codes before clipping.
Both interpolation and filtering ramp linearly from ISO 800 to 3200.

| Frame | ISO | Before mean ΔE00 | After mean ΔE00 | Before p95 ΔE00 | After p95 ΔE00 | Before Y SSIM | After Y SSIM |
|---|---:|---:|---:|---:|---:|---:|---:|
| Q6 | 8000 | 7.14253 | 2.56363 | 16.70167 | 6.03836 | 0.975029 | 0.991242 |
| H1 | 8000 | 8.40367 | 2.57254 | 17.19664 | 5.64066 | 0.963232 | 0.987231 |
| H2 | 3200 | 3.39313 | 1.21745 | 8.31984 | 2.89775 | 0.981024 | 0.993411 |
| H3 | 6400 | 5.48015 | 1.76542 | 13.22467 | 4.06822 | 0.978168 | 0.992816 |
| H4 | 12500 | 8.75372 | 3.27841 | 20.04600 | 7.88854 | 0.968740 | 0.988756 |
| H5 | 5000 | 6.01742 | 1.93450 | 13.17105 | 4.23026 | 0.954353 | 0.987282 |

All three scores improved on every frame. None passed all three
limits. Across 361,912,320 pixels, the [colour edge check](#check-coherent-colour-edges)
found 1,922,333 coherent changes and 35,866,412 flat pairs of
adjacent 4×4 blocks in the reference. At pixel scale the
corresponding counts were 27,236,366 and 354,967,050. For endpoints,
compare whether any channel reaches the limit in each pixel.

| Count | Before | After |
|---|---:|---:|
| Pixels at ΔE00 ≥ 3 | 266,231,561 | 79,475,409 |
| Pixels disagreeing at zero | 18,791,555 | 18,931,800 |
| Pixels disagreeing at 65,535 | 99,696 | 99,696 |
| Missed pixel changes | 83,408 | 1,047,559 |
| Reversed pixel changes | 4,901,081 | 1,264,348 |
| Spurious pixel changes | 278,096,018 | 32,475,916 |
| Missed 4×4 changes | 8,893 | 23,086 |
| Reversed 4×4 changes | 193,960 | 14,939 |
| Spurious 4×4 changes | 24,171,796 | 1,366,119 |

The filter removed many false colour changes but missed more real
ones on every frame. The number of pixels with at least one zero
channel fell from 141,886 to 1,305 against 18,933,105 in Lightroom.
Check clipping before the camera filter and thin coloured detail on
an independent shoot.

For each frame, both the candidate and Lightroom repeated exactly.
All 54 required tiles and 461 of 462 additional tiles aligned before
and after. The same H5 tile remained ambiguous.
Seven imports at ISO 100 to 250 stayed pixel-identical, including a
rotated DNG. The desktop renderer is unchanged.

Correcting only clipped output pixels cannot close the import gap.
On H2 and H3, set ΔE00 to zero wherever either RGB16 image has a
channel at zero or 65,535. Keep all 60,318,720 pixels per frame in
the denominator. The mean would still be 1.18583 on H2 and 1.70502
on H3. Earlier clipping in the camera pipeline can also change
nearby pixels that never reach an output endpoint.

### Compare high ISO Q3 import detail

Use the same full-size Q3 DNG, local Adobe Standard v2 DCP and Adobe
Color XMP as [the import comparison](#compare-a-q3-untouched-import).
Choose a new TIFF.

```sh
Scripts/zig.sh render -- --q3-import-detail "$raw" "$dcp" "$out" "$color_xmp"
```

At ISO 3200 to 12500 this diagnostic starts with the camera-space
filter above and the usual import sharpening. The [low-ISO
pass](#compare-native-q3-import-detail) still covers ISO 100 to 500.
The command rejects the gap between those ranges. The paired export
remains limited to the lower range. The [high-ISO replay](#calibrate-high-iso-q3-imports-offline)
uses two separate renders.

We measured the difference from Lightroom in D50 Lab. A local
correction combines axial and diagonal differences with differences
two pixels away. Its shadow adjustment uses lightness variance, ISO
and the blue white balance gain. The first version introduced colour
on a synthetic grey step and missed more 4×4 colour transitions on
H2, H3 and H5. The revised filter leaves pixels alone if colour is
constant along the horizontal or vertical axis. Diagonal coloured
edges can still shift. It restores weak colour differences between adjacent
pixels and between smoothed samples three pixels apart. It retains the
original pixel if a channel starts or finishes at either endpoint.

Each comparison below uses all 60,318,720 pixels of an untouched
Lightroom Classic 16.1 import, build 202612111216, process 15.4.
All six used As Shot white balance, sharpening 40 and colour noise
reduction 25. Every reference repeated exactly, including across
a second capture of H1 through H5. All 54 required tiles and 461 of
462 additional tiles aligned at zero shift. The same H5 tile remained
ambiguous. All six public exposures from one shoot informed the work.

| Frame | ISO | Import mean ΔE00 | Detail mean ΔE00 | Import p95 ΔE00 | Detail p95 ΔE00 | Import Y SSIM | Detail Y SSIM |
|---|---:|---:|---:|---:|---:|---:|---:|
| Q6 | 8000 | 2.56363 | 1.99061 | 6.03836 | 4.93560 | 0.991242 | 0.993180 |
| H1 | 8000 | 2.57254 | 2.27511 | 5.64066 | 5.06534 | 0.987231 | 0.990410 |
| H2 | 3200 | 1.21745 | 1.14760 | 2.89775 | 2.78647 | 0.993411 | 0.995261 |
| H3 | 6400 | 1.76542 | 1.58828 | 4.06822 | 3.75592 | 0.992816 | 0.994774 |
| H4 | 12500 | 3.27841 | 2.72056 | 7.88854 | 6.62682 | 0.988756 | 0.990850 |
| H5 | 5000 | 1.93450 | 1.77359 | 4.23026 | 3.93489 | 0.987282 | 0.990259 |

All six now pass Y SSIM. Only H2 passes p95 and all six still miss
mean ΔE00. Across 361,912,320 pixels the count at ΔE00 ≥ 3 dropped
from 79,475,409 to 58,267,168. Each exposure improved in linear Y
RMSE and in all eight whole-frame gradient checks. Missed coherent
colour changes fell from 1,047,559 to 613,614 at pixel scale and
from 23,086 to 21,428 at 4×4 scale. Both counts improved on every
exposure. Fewer changes reversed or appeared on flat areas.

The correction weakens colour contrast. Mean projected gain across
the six exposures fell from 0.840 to 0.734 at pixel scale and from
0.906 to 0.883 at 4×4 scale. Splitting the gradient checks into six
brightness ranges revealed 16 regressions in 288 comparisons. On Q6,
the range from linear Y 1/64 up to 1/32 gained 35,246 spurious colour
transitions. H2 colour gradient MAE rose in every range at linear
Y of 0.01 and above. H4 missed 8,417 more luminance changes below
0.01. The black endpoint mismatch above remains. Keep this
comparison separate from the default import, controlled profile tests
and desktop renderer.

### Calibrate high ISO Q3 imports offline

This experiment uses two full-size Silvergrain renders of an upright
60 MP Leica Q3 DNG at ISO 3200 to 12500. It estimates the **untouched
Adobe Color import**. It leaves the desktop renderer and the native
detail command unchanged. Keep the originals, profiles, captures and
weights local.

Use the [MLX environment](#calibrate-an-offline-q3-import-replay),
Adobe Standard v2 DCP and Adobe Color XMP above. The preceding
[`Scripts/zig.sh render` command](#compare-high-iso-q3-import-detail)
builds RenderPairs in release mode. Set `base` and `high` to the
complete capture directories for Q6 and H1 through H5 respectively.
Supply the matching DNG with each directory, in the order shown.
Validation checks the file digest, Lightroom build, process version,
import settings, repeat pixels and registration. Keep the neutral
and Develop controls for validation. Training uses only the untouched
import as its target.

```sh
renderer="$(swift build -c release --show-bin-path)/RenderPairs"
weights=.build/q3-high.safetensors
"$py" -m Scripts.q3_high_replay train "$weights" \
  --renderer "$renderer" --dcp "$dcp" --color "$color_xmp" \
  --example "$q6" "$base" --example "$h1" "$high" \
  --example "$h4" "$high" --example "$h5" "$high" \
  --example "$h2" "$high" --example "$h3" "$high"
```

Apply those weights to one DNG without a Lightroom export. Choose a
new output TIFF and allow about 690 MiB for temporary files in addition
to the output. The low-ISO weights use different inputs and cannot be
substituted. Only the optional scoring command needs the two
matching untouched Lightroom exports.

```sh
"$py" -m Scripts.q3_high_replay apply "$weights" "$raw" "$replayed" \
  --renderer "$renderer" --dcp "$dcp" --color "$color_xmp"
"$py" Scripts/reference_score.py "$replayed" "$imported" "$imported_repeat" --gradients
```

The inputs are the regular `--q3-import` and controlled `--q3-sdr`
Adobe Color renders. Training starts with 512 windows per DNG and
a perceptual loss. A second pass penalises short or reversed colour
transitions at pixel and 4×4 scales. A final pass puts more weight on
the strength of these transitions. Replay averages eight reflected and
transposed predictions, then increases weak colour differences
between adjacent pixels. It protects exact black and white channel
endpoints. The shadow curve can lift near-black values even with zero
predicted change. The mismatch in clipped blacks remains.

All six public Fotopolis exposures contributed to this fit. The table
compares the native `--q3-import-detail` command with replay against
the same Lightroom imports as above.

| Frame | ISO | Detail mean ΔE00 | Replay mean ΔE00 | Detail p95 ΔE00 | Replay p95 ΔE00 | Detail Y SSIM | Replay Y SSIM |
|---|---:|---:|---:|---:|---:|---:|---:|
| Q6 | 8000 | 1.99061 | 1.11545 | 4.93560 | 2.86555 | 0.993180 | 0.995311 |
| H1 | 8000 | 2.27511 | 1.31864 | 5.06534 | 2.74046 | 0.990410 | 0.993620 |
| H2 | 3200 | 1.14760 | 0.79504 | 2.78647 | 2.06283 | 0.995261 | 0.996847 |
| H3 | 6400 | 1.58828 | 0.99933 | 3.75592 | 2.51378 | 0.994774 | 0.996250 |
| H4 | 12500 | 2.72056 | 1.40222 | 6.62682 | 3.58927 | 0.990850 | 0.993880 |
| H5 | 5000 | 1.77359 | 1.22556 | 3.93489 | 2.69767 | 0.990259 | 0.993011 |

Across the six full frames, mean ΔE00 fell from 1.91596 to 1.14271.
The count at ΔE00 ≥ 3 fell from 58,267,168 to 14,549,046 out of
361,912,320 pixels. Each frame improved on mean and p95 ΔE00,
Y SSIM, linear Y RMSE, the count at ΔE00 ≥ 3 and all eight
whole-frame luminance and colour gradient measures.

H2 and H3 passed all three targets. Only H4 missed the p95 target.
All 54 required tiles and all 461 reliable dense tiles aligned at
zero displacement. A direct replay from H3’s DNG reproduced the
scored RGB16 pixels and ProPhoto profile.

The fit loses some colour detail. At pixel scale, missed colour
transitions supported by neighbouring pixels fell from 613,614 to
413,407 out of 27,236,366. H5 alone missed 5,377 more. At 4×4 scale,
misses rose on every frame, from 21,428 to 39,327 in total out of
1,922,333. False changes on flat areas fell from 1,053,144 to 23,874
out of 35,866,412 block pairs. Mean projected colour gain fell from
0.734 to 0.697 at pixel scale and from 0.883 to 0.766 at 4×4 scale.
H5’s mean 4×4 colour gradient error also rose. Six of 288 gradient
comparisons by brightness got worse. Each frame gained false
luminance changes at reference Y of 1/8 and above.

When we repeated training without the last two examples, the two
excluded frames scored as follows. Both informed development and
come from the same ISO sequence. Testing on another shoot remains open.

| Excluded frame | Mean ΔE00 | p95 ΔE00 | Y SSIM |
|---|---:|---:|---:|
| H2 | 1.00814 | 2.43608 | 0.996391 |
| H3 | 1.14748 | 2.81343 | 0.995841 |

Both excluded frames improved on the same 13 whole-frame measures
but missed the mean ΔE00 target. Across 949,297 reference colour
transitions between 4×4 blocks, misses rose from 8,949 with native
detail to 34,359 with the four-frame fit. Keep this comparison
separate from the default import and from controlled Develop tests.
