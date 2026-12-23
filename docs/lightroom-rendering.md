# Measuring Lightroom rendering

Start with two separate questions. Do reset RAWs have the same colour and brightness? Given each engine’s own reset render, does one slider change the picture by the same amount? A difference in the camera profile can otherwise look like a failure in every preset.

[The local comparison tool](../README.md#compare-with-lightroom-locally) measures decoded JPEGs and [lossless tone controls](#lossless-tone-controls). See [processing evidence](processing-evidence.md) for the papers, SDK code and independent experiments behind the tests. Keep all source files, external presets, photos, paths and measured camera parameters local.

See the [camera profile probe, lens checks and synthetic RAW measurements](raw-profiles.md).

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

Use the [comparison environment](../README.md#compare-with-lightroom-locally) and a new directory. Generate these files with the same Python environment you will use to compare them. The runner checks their bytes and renders freshly generated copies.

```sh
mkdir -p .build/tone/refs
python=.build/metrics-env/bin/python
"$python" Scripts/synthetic_dng.py .build/tone/Chart.dng
"$python" Scripts/synthetic_dng.py .build/tone/Left.dng --surround left-dark
"$python" Scripts/synthetic_dng.py .build/tone/Right.dng --surround right-dark
```

Use a disposable Lightroom catalogue with automatic XMP writing off. Set process version 15.4, Embedded profile, no creative look and As Shot WB. Reset the six tone controls to zero. Turn off sharpening, noise reduction, automatic chromatic aberration and lens correction. Keep the original framing and all other adjustments fixed. Record the settings read back from Lightroom separately. The comparison cannot verify slider positions from stripped TIFFs.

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

The separate `exposure_order` trial repeats the Chart reset, ±1 EV and final reset using Core Image’s RAW exposure instead of the later exposure step. It requires identical reset pixels and compares both methods on the same usable pixels of the 1,916,928-pixel chart. A macOS 27.3 run measured the following mean absolute errors in the change from reset.

| Exposure | Current (stops) | Decoder trial (stops) | Common pixels |
| --- | ---: | ---: | ---: |
| +1 EV | 0.300 | 0.075 | 286,733 |
| −1 EV | 0.422 | 0.100 | 650,989 |

Clipping still differed. At −1 EV both Silvergrain variants had zero channels at the white rail while Lightroom retained clipped whites. The editor and batch exporter keep their existing behaviour pending real-camera validation.

Left and Right have identical RAW histograms. At the 5% patch, both Lightroom reset renders had linear luminance 0.0722. Shadows +50 gave 0.3747 on black and 0.2256 on white. Silvergrain went from 0.0644 to 0.0926 in both cases. A global curve alone cannot reproduce this difference. See [processing evidence](processing-evidence.md) and [the validation issue](https://github.com/paulbalaji/silvergrain/issues/40).
