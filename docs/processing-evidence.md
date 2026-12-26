# Evidence for Lightroom comparisons

Measure the reset render and each control’s effect separately. These sources suggest tests for [the comparison workflow](lightroom-rendering.md). They do not establish Lightroom’s internal processing order.

## What Adobe documents

[Adobe’s camera team](https://blog.adobe.com/en/publish/2024/10/14/the-adobe-adaptive-profile) describes Point and Parametric Curves as global. Highlights and Shadows in the Light panel respond to edges over a broader area than Clarity. The article’s grid of tone curves and subject-specific colour tables describes Adobe Adaptive. It gives no such recipe for Adobe Color.

[Sylvain Paris](https://people.csail.mit.edu/sparis/) credits [local Laplacian filters](https://people.csail.mit.edu/sparis/publi/2011/siggraph/Paris_11_Local_Laplacian_Filters_lowres.pdf) as inspiration for Lightroom 4’s Highlights, Shadows and Clarity. The paper offers an edge-aware model to test. Current slider coefficients remain unknown.

[Camera Raw](https://helpx.adobe.com/camera-raw/desktop/using/make-color-tonal-adjustments-camera.html) uses a Kelvin scale for RAW white balance and approximates colour temperature on rendered TIFFs and JPEGs. [Adobe’s Creative profiles](https://blog.adobe.com/en/publish/2018/04/03/april-lightroom-adobe-camera-raw-releases-new-profiles) work on both input classes and can include a 3D LUT and an Amount control. Record the base DCP camera profile and the enhanced XMP profile separately.

## What the DNG SDK sample renderer does

The [white point selection](https://android.googlesource.com/platform/external/dng_sdk/%2B/de700ad461e35af50b28b861943a0b0753b10929/source/dng_render.cpp#882) prefers an explicit white, then camera neutral, then camera white chromaticity, with D55 as fallback. It selects the profile’s hue and saturation map for that white and loads the optional DCP look table separately. The [three-channel conversion](https://android.googlesource.com/platform/external/dng_sdk/%2B/de700ad461e35af50b28b861943a0b0753b10929/source/dng_reference.cpp#1389) caps each camera channel at its camera white value before matrix multiplication. Test saturated colours as well as neutrals.

[Effective exposure](https://android.googlesource.com/platform/external/dng_sdk/%2B/de700ad461e35af50b28b861943a0b0753b10929/source/dng_render.cpp#977) adds the user setting and total baseline exposure, then subtracts log₂ of the stage-three gain. Positive values lower the ramp’s white point to `2^(-E)` for effective exposure E. For negative E the [exposure tone function](https://android.googlesource.com/platform/external/dng_sdk/%2B/de700ad461e35af50b28b861943a0b0753b10929/source/dng_render.cpp#112) multiplies inputs up to 0.25 by `2^E`, then uses a quadratic that keeps white at one.

We built `dng_validate` from [Adobe’s DNG SDK 1.7.1 build 2835](https://helpx.adobe.com/camera-raw/desktop/dng-and-file-formats/digital-negative.html). In `dng_render.cpp` (1035–1074, 1936–2055, 2198–2261) the SDR sample renderer applies the HueSat map, optional profile gain map, exposure ramp, DCP LookTable, then tone. It defaults to Shadows 5 and an ACR3 curve unless overridden. The [matched chart measurements](raw-profiles.md#compare-baseline-exposure) show why the sample renderer alone cannot predict Lightroom highlights.

The [Profiles SDK](https://download.adobe.com/pub/adobe/lightroom/profile-sdk/ACR_and_Lightroom_Profile_SDK.zip) describes an enhanced profile that can augment a base DCP with an early HSV table and a later RGB LUT (Enhanced Profiles, pp. 2–3 and 18–19). Test these separately. The guide does not establish the exact processing order relative to DCP tone or supply an XMP binary decoder.

## Independent observations

A [LightCraft #146 contributor](https://github.com/storytold/lightcraft/issues/146#issuecomment-6083631037) reports two repeatable export states on one camera. [LightCraft #523](https://github.com/storytold/lightcraft/issues/523) reports different brightness errors by process version and a contributor’s ramp fit using simple exposure gain. [RapidRAW #2061](https://github.com/CyberTimon/RapidRAW/issues/2061) compares each renderer’s change from reset on three cameras and a synthetic ramp. Whites and Blacks diverged strongly at the extremes. These measurements describe specific builds and inputs.

[Deep Preset, WACV 2021](https://minhmanho.github.io/deep_preset/) crossed 1,200 images with 500 presets to train a style transfer model. That design tests repeated edits across scenes. Visual similarity alone cannot identify the underlying operations.

### PhotoCraft and LightCraft

[PhotoCraft’s RAW developer](https://github.com/storytold/photocraft/blob/27daf5bb780c61197d7b8896650b0762cba1c742/crates/raw/src/look.rs#L1-L42) credits [LightCraft’s camera preview method](https://github.com/storytold/lightcraft/blob/a26951f6d52a7d648611b7ff11acde72ff354c54/docs/camera-preview-colour.md) and implements its own fit to the embedded camera JPEG. [PhotoCraft reserves one in three grid cells](https://github.com/storytold/photocraft/blob/27daf5bb780c61197d7b8896650b0762cba1c742/crates/raw/src/look.rs#L533-L591) and rejects a colour matrix and tone curve if their mean CIE76 error on those cells exceeds 85% of the fallback error.

For Silvergrain, compare a curve alone against a matrix plus curve using Lightroom reset TIFFs as the target. Reserve whole scenes for validation. Report neutral drift and clipped channels separately so a lower average error cannot hide either regression.

## Next tests

1. Lock process version, profile, white balance, sharpening and geometry. Repeat the reset export before and after each full-size 16-bit sRGB TIFF batch. Reject batches with different reset pixels.
2. Hold baseline exposure and stage-three gain fixed. Sweep ±1 and ±2 EV on a linear ramp. Compare simple gain and the SDK model against held-out near-white steps using absolute linear luminance error. Count clipped channels separately.
3. Keep the histogram fixed while rearranging dark and bright surrounds around identical patches. Measure the change from reset across each edge for Shadows, Highlights and a Point Curve control. A repeatable dependence on surroundings rules out a purely global curve.
