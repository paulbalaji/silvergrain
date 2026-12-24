# RAW profiles and lens corrections

Silvergrain uses Core Image for RAW development. A preset can describe several distinct operations. Treating them as one switch loses information.

| Stage | What Silvergrain does |
| --- | --- |
| Camera colour | The app uses the system decoder. A separate Zig probe evaluates local DCP forward matrices, HueSat maps and the DCP LookTable on camera RGB. |
| White balance | As Shot resets relative temperature and tint to the decoder default. A preset that omits white balance preserves existing adjustments. Custom temperature and tint are still approximations. |
| Creative look | The importer reports unsupported CameraProfile and Look fields. Adobe Color and Adobe Monochrome can be separate looks over a base profile. A monochrome treatment alone does not reproduce the look. |
| Required lens geometry | Inspect full-resolution metadata for a mandatory, non-identity DNG WarpRectilinear operation or required Nikon ZR distortion correction. When an imported preset disables the optional profile, keep Apple correction enabled where supported and report the conflict. The manual switch remains available. |
| Optional lens profile | Where available, map LensProfileEnable to Apple’s vendor correction. A named LCP, its strength controls and independent automatic lateral CA are still unsupported. |
| Framing | Apply manual distortion and lens falloff around the original centre before an imported crop. Keep post-crop effects relative to the cropped image. |

The comparison report counts requests, available Apple switches, mapped switches, required warps, applied profiles and verified pixel effects separately. A decoder capability flag cannot establish which coefficients ran. The DNG reader inspects classic TIFF IFD0 and immediate SubIFDs. It recognises the original version 1.3 rectilinear opcode. It does not resample an already corrected image.

For Nikon ZR, check the full-resolution NEF subdirectory for [NEFInfo distortion metadata](https://github.com/exiftool/exiftool/blob/master/lib/Image/ExifTool/Nikon.pm#L12378-L12418). Only version 0100 with the required flag (3) qualifies. An optional correction remains optional. This check cannot add decoding support for High Efficiency★ files. On older catalogue entries, applying a lens-disable preset checks the source digest before saving previously unknown warp metadata. If the original is offline or replaced, the preset keeps the previous lens choice and applies its other controls. No existing edits are rewritten in bulk.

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

The adapter writes demosaiced, unbalanced RGB16 little-endian triples to `camera.bin` and frame metadata to `meta.json`. It requires a rectangular Bayer mosaic with a common black level. It checks the measured channel of each sample against the unpacked mosaic. Allow six bytes per active pixel plus space for outputs.

The stages are cumulative. The [DNG SDK rendering sequence](https://android.googlesource.com/platform/external/dng_sdk/+/de700ad461e35af50b28b861943a0b0753b10929/source/dng_render.cpp) provides a reference for ordering. Use the same crop and calibration options for all stages in a comparison.

| Stage | Operation |
| --- | --- |
| `matrix` | Clip to camera white, balance the channels and transform through the forward matrix into linear ProPhoto RGB. |
| `map` | Interpolate and apply the illuminant-dependent profile HueSat maps. |
| `look` | Apply positive combined baseline and profile exposure gain, then the profile LookTable. |
| `tone` | Apply negative exposure compensation and the profile tone curve while preserving hue. Missing curves use identity. |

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

**Look alone.** The capture keeps the named Look already on import and zeroes the listed [neutral controls](reference-rendering.md#capture-two-baselines). It then clears the Look for the neutral export. Verify the local file separately. Lightroom readback matches by display name and the report records the local XMP digest. The same build and process must supply the calibration. The replay starts with Lightroom neutral pixels, approximately inverts the measured default response, applies the HSV table, restores that response and evaluates the XMP spline on the RGB extremes using the sRGB transfer function. Primaries remain ProPhoto. Clipping cannot be inverted. This is a tested hypothesis about the difference between two exports.

**From the RAW.** Use the local [LibRaw build](#run-the-camera-space-probe). Remove `--dht` for the default demosaic control. The adapter verifies the measured mosaic channel at every pixel. `--camera-warp` applies one supported three-plane radial warp in upright camera RGB before white balance and colour mixing. Use the exact DNG supplied to the probe.

```sh
raw=.build/paired/inputs/Frame001.dng
ref=.build/paired/look/Frame001.tif
LIBRAW_ROOT="$PWD/.build/LibRaw" Scripts/profile-probe.sh "$raw" "$dcp" auto --output .build/dht --dht
"$py" Scripts/profile_render.py .build/dht "$dcp" .build/colour.tif --reference-dng "$raw" \
  --camera-warp --measured-tone .build/ramp --enhanced-profile "$look" --prophoto-reference "$ref"
"$py" Scripts/reference_score.py .build/colour.tif "$ref" .build/paired/look_repeat/Frame001.tif
```

Compare without `--enhanced-profile` against both the same Look target and the neutral control. The Look experiment requires nonnegative total EV, a matching profile name (Adobe Standard also accepts Adobe Standard v2) and the measured response. Separately test `--preserve-highlights` with unit reference scale and nonnegative total EV. This carries signed and above-white values through the DCP tables, then compresses peaks above 0.5 before the enhanced table and measured tone. It cannot reconstruct missing sensor samples. Compare fine detail on the original clipped mask, since a shoulder alone can turn a clipped plateau into a darker plateau.

**Synthetic controls.** Run `Scripts/profile_ramps.py prepare .build/scales --lightroom 16.1 --process 15.4 --reuse-catalogue "$base"` with the same Python environment. After capture, run `Scripts/profile_ramps.py compare .build/scales`. Compare four constant-hue bands at three map strengths and two baseline exposures. The Zig control starts from the analytic signal, bypassing demosaic and mosaic quantisation. Check ceiling columns, distinct late codes and late slope alongside linear peak error. Keep negative baseline results separate from Develop exposure.

## Test sensor levels and highlight compression

These switches affect only the offline probe. Keep the isolated Adobe Color replay unchanged and score controlled neutral first. Use the same Lightroom build, process and ramp. Compare the combined Look separately. Neither test measures untouched import.

**Canon R6 Mark III.** Convert a copy of the same CR3 to a lossless mosaic DNG in the dedicated catalogue. Verify identical sensor samples and physical crop before pairing. Keep the native CR3 as the pixel source. The DNG provides the exposure offset and camera calibration. A matching model, crop and white balance alone cannot prove source identity.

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

## Check green recovery and dark surrounds

The following options are for the offline camera renderer. The baseline is the DHT render with `--patch-shoulder`. Keep the same RAW input, matching reference DNG, local profile, measured tone and ProPhoto ICC.

1. `--camera-warp` samples each channel before colour mixing. It uses the active margins around the crop, including the offset between the native and converted origins for the two Canon controls. Use `--canon-levels` during CR3 extraction. The DNG must describe the same sensor capture. A metadata match alone is insufficient.
2. Add `--bicubic` to compare the [measured cubic kernel](#measure-warp-phase) with bilinear interpolation. Planes with exact identity coefficients pass through unchanged. Other planes require the full 4 × 4 footprint in the active area. Cubic overshoot is bounded when writing camera RGB16, after both axes.
3. Add `--cross-chroma` after the warp. Four axial neighbours supply up to half the chroma. Differences in white-balanced brightness are removed before weighting colour differences. The filter fades out in the final 5% of camera range. Test the older 5 × 5 filter separately.
4. Add `--early-shoulder` to compress the exposed peak and minimum immediately after the matrix. Undo the exposure multiplier for HueSatMap, then reapply it before LookTable. The measured tone and optional enhanced profile keep their existing order.
5. Add `--recover-green` to estimate green before the matrix when its white balance gain is one. Add the positive excess of mean white-balanced red and blue above unity. Fade the estimate in from green 0.5 to 0.9. Fade it out as the weaker red or blue falls from two thirds to half of the stronger. This is a colour estimate. Fully clipped detail remains lost.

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

The optional offline probe uses the pinned LibRaw build above. Supply a ZR lossless or High Efficiency★ NEF and a new file for the full-size RGB16 sRGB TIFF. The JSON on stdout includes the decoder, crop, levels and camera white balance. The probe rejects unknown combinations. It does not install a decoder or apply lens profiles.

```sh
LIBRAW_ROOT="$PWD/.build/LibRaw" Scripts/zr-probe.sh Sample.NEF .build/Probe.tif
```

Two public NEFs produced 6048 × 4032 frames from 6064 × 4040 mosaics. The HE★ crop aligned with the lens-disabled Lightroom reference in all 25 checked tiles. The lossless file still showed position-dependent shifts. Colour differed on both files. The app continues to use Core Image. See [#108](https://github.com/paulbalaji/silvergrain/issues/108) for sample links and outstanding checks.
