# Measuring Lightroom rendering

Start with two separate questions. Do reset RAWs have the same colour and brightness? Given each engine’s own reset render, does one slider change the picture by the same amount? A difference in the camera profile can otherwise look like a failure in every preset.

[The local comparison tool](#compare-with-lightroom-locally) measures decoded JPEGs and [lossless tone controls](#lossless-tone-controls). See [processing evidence](processing-evidence.md) for the papers, SDK code and independent experiments behind the tests. Keep all source files, external presets, photos, paths and measured camera parameters local.

See the [camera profile probe, lens checks and synthetic RAW measurements](raw-profiles.md).

Use the [baseline audit and capture protocol](reference-rendering.md) and [reference checklist](reference-rendering.md#references-for-every-rendering-loop) first. Keep ProPhoto D50 scores separate from the earlier sRGB diagnostics below.

## Compare with Lightroom locally

For a controlled run, use a single preset on reset RAWs and export uncropped full-size sRGB JPEGs with matching filename stems and an sRGB profile. Turn off output sharpening and watermarks. Keep the preset separate so JPEGs can omit Camera Raw metadata. Use unique stems across the RAW directory. The script cannot detect per-photo overrides in stripped JPEGs.

```sh
python3 -m venv .build/metrics-env
.build/metrics-env/bin/python -m pip install 'numpy>=2,<3' 'Pillow>=11.1,<13' 'tifffile>=2024.1'
.build/metrics-env/bin/python Scripts/compare.py RAW Lightroom --preset Preset.xmp
.build/metrics-env/bin/python Scripts/compare.py RAW Lightroom --sidecars Settings
.build/metrics-env/bin/python Scripts/compare.py RAW StagedJPEGs --sidecars StagedXMP --stages
```

For individual edits, mirror the JPEG folder tree in a separate XMP folder. Pair `Frame.jpg` with `Frame.xmp` and a unique RAW stem or an explicit `RawFileName`. For [six matched stages](#matched-stage-exports), supply both trees with `--stages`. The report distinguishes requested and applied profile fields from the built-in Silvergrain profile. Adobe camera and creative profiles remain unsupported.

Omit both `--preset` and `--sidecars` for existing Lightroom JPEGs containing the original RAW filename and Develop XMP. The script applies mapped settings to each RAW through the app’s export path at JPEG quality 92. A temporary catalogue, extracted packets and renders are deleted on normal exit. Keep the report local. It includes camera models and unmapped field names.

For the same embedded references, add `--neutral` to measure the default RAW rendering or `--project Projects/Shoot.silvergrain` to render saved edits directly. The project run uses the reference metadata for pairing. It checks the stored RAW digest at delivery, disambiguates colour and monochrome versions when possible, and skips ambiguous versions. One version per original enters the colour score. The report counts cropped dimensions separately, including one-pixel discrepancies. This tests output size only.

Full-size RGB agreement and mean absolute error use decoded pixels. At a 512 px long edge the script also measures D65 CIEDE2000 and block luminance SSIM. Each frame has equal weight. Check exclusions and alignment before interpreting results. Matching dimensions alone cannot rule out different lens corrections, and JPEG encoding can affect every score.

By default the last quarter of distinct uncropped sources per camera by capture time (path order for ties) is reported separately. To reserve an independent session and lighting condition, pass `--validation holdout.txt` with one unique RAW filename including extension per line. Keep this file private. When model metadata is absent, the report groups by RAW extension. No global colour correction is fitted or applied. Run synthetic checks with `.build/metrics-env/bin/python -m unittest discover -s Scripts`.

The [camera renderers](raw-profiles.md), [reference capture](reference-rendering.md) and [app scoreboard](reference-rendering.md#score-what-the-app-exports) have their own commands.

### Lens correction in the app

When an imported preset disables lens correction, Silvergrain keeps correction on where supported for mandatory DNG warps and Nikon ZR NEFs that explicitly require distortion correction. You can still override this manually. The saved switch stays unchanged. On [tested 60 MP Leica Q3 DNG and lossless Nikon ZR NEF layouts](reference-rendering.md#embedded-lens-correction-in-the-app), the app now reads the file’s distortion and colour-channel corrections and applies them once to the uncorrected Apple decode. Other layouts keep the system correction. An older preview stays available offline and refreshes from the original on reconnection. Manual lens distortion and falloff use the original image centre before an imported crop.

## Matched stage exports

Export the same uncropped RAW once per row. Keep orientation, lens settings, dimensions and output space fixed. Save the recipe separately at each step. For example, use `StagedJPEGs/profile/Frame.jpg` and `StagedXMP/profile/Frame.xmp`. Both trees need all six folders. Use full-size, tagged sRGB images with no Develop metadata.

| Folder | Add to the previous stage |
| --- | --- |
| `decode` | Reset rendering with fixed lens correction |
| `profile` | Camera or creative profile and treatment |
| `wb` | White balance and tint |
| `tone` | Exposure, tonal controls and curves |
| `colour` | Mixer, grading, calibration and saturation |
| `mapped` | Remaining mapped controls |

Use one version per RAW per stage. The tool compares earlier controls as text, so keep numeric formatting consistent. It reports exclusions and scores only the sources that pass all six stages. The alignment screen detects gross shifts and cannot rule out local warping. Check profiles first. An unsupported profile can leave the rendering unchanged even if a separate monochrome hint takes effect.

The `profile_vs_decode` count compares Silvergrain’s JPEG bytes directly for profile requests that pass the first two stages, even if a later stage fails. A change can come from treatment alone. Check the applied fields before attributing it to a profile.

Read per-camera full-size channel error and preview ΔE00 together. A negative change means the mismatch shrank relative to the preceding stage. Comparing every step to the same finished photograph cannot isolate which operation caused an error. Do not fit a global colour correction to these results. Reserve a separate session and a new light for independent validation.

### Reserve a validation shoot

Before comparing renders, put all RAW filenames for the held-out session and lighting condition into one UTF-8 file. Include extensions, omit directories and keep all views of each scene together across cameras. Run `Scripts/compare.py` with `--validation holdout.txt`. Every entry must identify a unique file with a matching baseline pair. Unlisted sources are assigned to the training group. The report gives the number reserved and the number scored after exclusions. A run with no surviving validation frames fails.

For each group and camera, `native_mae_rgb_8bit` gives mean absolute error in red, green and blue codes. `native_exact_rgb_fraction` counts pixels matching in all three channels. `native_highlight_fraction` measures the share with at least one channel at 255 in each delivered JPEG. It cannot establish sensor clipping. Each frame has equal weight.

## Test in this order

1. **Establish a repeatable reference.** Start with a neutral ramp, a colour target and a textured edge. Freeze the RAW, Lightroom build, process version, profile, white balance, output space, dimensions, sharpening, noise settings and lens geometry. Export the reset control twice, at the beginning and end of the batch. If they differ, quarantine the run. Save the recipe separately from the clean image. The [Swift/Metal developer’s report on LightCraft](https://github.com/storytold/lightcraft/issues/146#issuecomment-6083631037) describes repeatable state differences and 16-bit sRGB TIFF measurements on one Sony A7CR. Treat its results as hypotheses for other cameras.
2. **Separate profile and white balance.** Compare as-shot and fixed white balance before fitting tone. Use two illuminants and a midpoint in reciprocal temperature. Measure the neutral axis and saturated patches separately. [Adobe’s DNG and Profiles resources](https://helpx.adobe.com/camera-raw/desktop/dng-and-file-formats/digital-negative.html) and the [reference SDK’s colour transform](https://android.googlesource.com/platform/external/dng_sdk/+/e26fa7d/source/dng_color_spec.cpp#232) show why two-illuminant camera matrices matter. [RawTherapee’s profile guide](https://rawpedia.pixls.us/color_management/) distinguishes matrix corrections, HueSatMap, LookTable, baseline exposure and tone curve. Record what the platform decoder has already applied before adding any of these stages.
3. **Isolate exposure and tone.** Use a third-stop wedge as in [RawDigger’s controlled experiment](https://www.rawdigger.com/node/354). Sweep exposure by −2, −1, 0, +1 and +2 EV. Compare gain before and after the base curve. For each unclipped step measure the residual in stops on linear luminance and report black and white clipping separately. Follow with hue wedges. In the [SDK reference renderer](https://android.googlesource.com/platform/external/dng_sdk/+/e26fa7d/source/dng_render.cpp#1070) profile corrections, the exposure ramp, look and tone are distinct operations. Its [RGB tone operator](https://android.googlesource.com/platform/external/dng_sdk/+/e26fa7d/source/dng_reference.cpp#1728) preserves the middle channel’s relative position between the two extremes. Compare this behaviour with three independent curves, excluding neutral pixels where that ratio is undefined. This reference code predates current Lightroom and cannot establish its processing order.
4. **Distinguish global, scene-dependent and local adjustments.** Place the same bright patch in two different surrounds. First rearrange the same pixels while keeping the histogram identical. Then vary the fraction of the image in shadow. A change in the first test suggests a spatial effect. A change only in the second suggests dependence on image statistics. Measure the difference from reset for Highlights and Shadows separately. Repeat at full and quarter resolution. Report halo width, edge overshoot and texture contrast. [Paris, Hasinoff and Kautz](https://people.csail.mit.edu/sparis/publi/2011/siggraph/) describe multiscale edge-aware processing. [MIT’s Halide slides](https://people.csail.mit.edu/fredo/tmp/Halide-5min.pdf#page=18) describe a Camera Raw and Lightroom prototype. [darktable’s implementation notes](https://www.darktable.org/2017/11/local-laplacian-pyramids/) explain scale dependence and aliasing. None identifies the exact algorithm in a current slider.
5. **Separate sensor recovery from display compression.** Reproduce [RapidRAW’s synthetic clipped-sun test](https://www.getrapidraw.com/docs/technical/raw-processing) with one, two and three clipped channels. Compare hue and luminance against the known unclipped scene. Keep AI Denoise off for these runs. [Adobe’s Denoise article](https://blog.adobe.com/en/publish/2023/04/18/denoise-demystified) describes a joint demosaicing and denoising model, which deserves its own test.

## Implementation references

- [LightCraft](https://github.com/storytold/lightcraft) describes a scene-referred Rust pipeline and separate treatment of RAW and rendered input. Test the same neutral correction on both input classes.
- [Redlamp](https://github.com/pdcgomes/redlamp) describes an Apple GPU pipeline with LibRaw for unpacking. Before changing Silvergrain’s decoder, compare matched inputs for colour, detail, cold decode time and peak memory.
- [Bastian Bechtold’s GPU editor diary](https://discuss.pixls.us/t/a-port-of-darktable-to-the-gpu-a-dev-diary/48074) describes texture precision and readback. Compare the sampler, preview and export at the same source coordinates after accounting for crop and the display transform.
- [Michael Ahlén’s FocusRAW build diary](https://www.michaelahlen.com/writing/i-sold-my-adobe-shares-now-i-m-building-my-own-lightroom) covers verified offload. His [denoise follow-up](https://www.michaelahlen.com/writing/i-may-actually-replace-lightroom-so-now-i-m-building-my-own-ai-denoise) separates preparing a correction from adjusting its strength. Benchmark first use, warm changes and cancellation independently.

Use public implementations to design comparisons. These notes import no third-party code, profiles, models or images.

## Decide whether a change transfers

Measure decoded pixels at full resolution with a lossless path on each side. Saving an 8-bit buffer as a 16-bit TIFF cannot recover precision. Keep the existing JPEG path for delivery checks. Report sample count, exclusions, channel errors, clipping, neutral and skin patch colour differences, and edge behaviour per camera. Freeze a split by scene, body and lighting before fitting. Compare a new candidate with the unchanged renderer on the same inputs. Reject changes that improve only the fitted scene or hide a large regression on one camera.

## Lossless tone controls

Use the [comparison environment](#compare-with-lightroom-locally) and a new directory. Generate these files with the same Python environment you will use to compare them. The runner checks their bytes and renders freshly generated copies.

```sh
mkdir -p .build/tone/refs
python=.build/metrics-env/bin/python
"$python" Scripts/synthetic_dng.py .build/tone/Chart.dng
"$python" Scripts/synthetic_dng.py .build/tone/Left.dng --surround left-dark
"$python" Scripts/synthetic_dng.py .build/tone/Right.dng --surround right-dark
```

Use a disposable Lightroom catalogue with automatic XMP writing off. Set process version 15.4, Embedded profile, no creative profile and As Shot WB. Reset the six tone controls to zero. Turn off sharpening, noise reduction, automatic chromatic aberration and lens correction. Keep the original framing and all other adjustments fixed. Record the settings read back from Lightroom separately. The comparison cannot verify slider positions from stripped TIFFs.

For each row, start from that reset and export all three images to the named folder under `refs`. Use the original stems, for example `refs/start/Chart.tif`. Export uncompressed, full-size 16-bit sRGB TIFFs with the ICC profile, copyright only, no Develop XMP, output sharpening, watermark or post-processing.

| Folder | Single change |
| --- | --- |
| start | Reset |
| plus | Exposure +1 EV |
| minus | Exposure −1 EV |
| highlights | Highlights −50 |
| shadows | Shadows +50 |
| contrast | Contrast +50 |
| whites | Whites −50 |
| blacks | Blacks +50 |
| end | Reset again |

```sh
"$python" Scripts/compare.py .build/tone .build/tone/refs --tone-sweep > .build/tone/report.json
```

The runner generates separate XMP controls and compares 24 pairs, reserving three more for exact reset checks. It checks dimensions, chart identity, orientation, depth, colour space and gross translation. It rejects the batch if either renderer changes any reset pixel. Review `unsupported` before interpreting differences. The app still uses the system profile and processing defaults. The diagnostic TIFF path renders directly to RGBA16 and bypasses JPEG compression.

`native` measures log₂ luminance differences. `change` subtracts the same difference at reset. Stop metrics exclude any channel at either rail and linear luminance below 0.001 in the relevant images. The report includes counts, D65 Lab residuals, patch centres and a horizontal edge profile. `gain` tests two simple exposure models against each renderer’s own ramp.

### Exposure and local tone findings

The `exposure_order` trial compares the production RAW decoder (`decoder`) to the previous post-decode exposure step (`late`) on the Chart reset, ±1 EV and final reset. It requires identical reset pixels and compares both methods on the same usable pixels of the 1,916,928-pixel chart. A macOS 27.3 run measured the following mean absolute errors in the change from reset.

| Exposure | Late gain (stops) | Decoder (stops) | Common pixels |
| --- | ---: | ---: | ---: |
| +1 EV | 0.300 | 0.075 | 286,733 |
| −1 EV | 0.422 | 0.100 | 650,989 |

Clipping still differed. At −1 EV both Silvergrain variants had zero channels at the white rail while Lightroom retained clipped whites. The real-camera checks below determined which path to use in the editor and exporter.

Left and Right have identical RAW histograms. At the 5% patch, both Lightroom reset renders had linear luminance 0.0722. Shadows +50 gave 0.3747 on black and 0.2256 on white. Silvergrain went from 0.0644 to 0.0926 in both cases. A global curve alone cannot reproduce this difference. See [processing evidence](processing-evidence.md) and [the validation issue](https://github.com/paulbalaji/silvergrain/issues/40).

## Real-camera exposure

For each uniquely named RAW, export Lightroom references to `start`, `plus`, `minus`, `plus2`, `minus2` and `end` beneath a reference directory. Use the original stem with a lowercase `.tif`. The two resets bracket +1, −1, +2 and −2 EV. Use the lossless settings above except for Adobe Standard with Adobe Color, As Shot and lens profile correction enabled. Verify settings independently. The comparison lists unsupported fields, including camera and creative profiles. Keep separate camera or profile groups for incompatible controls.

```sh
.build/metrics-env/bin/python Scripts/exposure_sweep.py RAW Refs > .build/exposure.json
```

Each source uses a temporary catalogue and twelve full-resolution renders. The anonymous source index follows case-insensitive filename order. Check rejected rows before comparing scores. The script rejects changed resets, dimension differences and failed translation checks. It does not correct local lens distortion or prove exact registration. `change_mae_stops` uses the same unclipped pixels across both exposure paths and both resets. `all_change_mae_stops` also counts clipped and dark pixels, flooring linear Y at 0.001 before taking logarithms. Per-channel disagreement counts include both missing and additional clipped samples.

On macOS 27.3 four of eight public camera samples passed. The α7 IV and α7R V failed the Lightroom reset check twice. The α7 III at −2 EV and α7R VI at reset failed registration screening. The α7 V, α7R III, α7R IV and ZR lossless NEF passed, one scene each. All 16 accepted adjustments reduced both the common-mask error and the all-pixel error. These means give each image and exposure equal weight.

| Measure | Late gain | Decoder |
| --- | ---: | ---: |
| All-pixel change MAE (stops) | 0.5387 | 0.2755 |
| Common-mask change MAE (stops) | 0.677 | 0.320 |
| Mean absolute L* difference | 7.05 | 4.33 |
| Disagreeing black or white rail events per 100 RGB channel samples | 20.95 | 8.23 |

A separate colour check sampled every eighth pixel on both axes starting at (4, 4). Across 9,970,104 samples, mean ΔE00 fell from 6.72 to 4.55. On 1,957,536 reference neutrals (C* ≤ 5 and L* from 10 to 90), mean distance in the a*b* plane rose from 2.21 to 2.28. These means weight each sampled pixel equally. The change improves overall exposure response while leaving a measurable neutral colour error.

This tests exposure placement on individual scenes. Other cameras, lighting, mixed edits and full profile reproduction need separate checks. Re-export a sample before delivering a project developed with an earlier build. Exposure values in saved edits are unchanged.

## Local tone experiment

The Zig luminance prototype is offline. Compare a single adjustment with both resets using the original full-size registered sRGB16 files, followed by Highlights and Shadows in the range −100 to 100.

```sh
.build/metrics-env/bin/python Scripts/local_tone.py SG-reset.tif SG-edit.tif LR-reset.tif LR-edit.tif -50 0
```

On the same ZR scene, Shadows +50 reduced native mean absolute linear Y error from 0.03954 to 0.03314. Highlights −50 improved the change from reset but increased native error from 0.02825 to 0.03312. [Edge behaviour and colour validation](https://github.com/paulbalaji/silvergrain/issues/110) remain open.
