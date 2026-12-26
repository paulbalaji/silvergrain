# Lightroom baseline audit and rendering specification

[Rendering parity milestone](https://github.com/paulbalaji/silvergrain/milestone/1) · Audited against Silvergrain `616a201`, Lightroom Classic 16.1 build 202612111216, process 15.4. This document separates measured behaviour from proposed engine changes.

**First match the RAW import.** Use two independent comparisons. Import shows what the photographer sees with the actual defaults. Neutral isolates the requested camera profile and a recorded subset of controls. A neutral match can still miss the creative Look, sharpening, noise reduction and optional lens corrections present on import. Keep Develop feature expansion and slider fitting behind the baseline work.

## Verify the required RAW cameras

Use the [seven-camera list](../README.md#required-raw-cameras) for new fixtures and sign-off. Pause other model-specific investigations. Historical captures remain useful controls. Keep all originals, generated scripts, catalogues and reports private.

Run this from the repository root with the comparison environment. Supply original files in the order you want reported. Include each available compression and capture mode separately. Use a naturally exposed scene with midtones for the exposure check.

```sh
.build/metrics-env/bin/python Scripts/camera_check.py \
  "$q3" "$r6iii" "$zr" "$eos5div" "$a7iv" "$gr3" "$iphone18pro"
```

The command identifies the body and file format with macOS `sips`, imports each original through RenderPairs, applies Exposure at 0 and +1 EV and checks normal JPEG delivery. It requires unchanged source bytes, full dimensions allowing for rotation, non-flat pixels and a brighter +1 EV image. The report uses one-based input indices. A partial set is useful for diagnosis. The command exits nonzero if any supplied frame fails or any required camera lacks a pass. Use an original from the exact iPhone model. The report records the layout of the main RAW image in each DNG, skipping JPEG previews and masks. Include mosaic and linear RGB DNGs separately. Linear RGB identifies the image layout alone. Check the capture mode before attributing a look to [Apple ProRAW](https://developer.apple.com/videos/play/wwdc2021/10160/).

For full verification, record firmware, macOS, capture mode, lens and orientation. Inspect the preview and exported detail at native size. Capture untouched and controlled Lightroom pairs separately, then check Develop edits and delivery. Require repeatable, registered exports before scoring. Test independent shoots before claiming model-wide support.

### Camera checks on macOS 27.3

All seven bodies passed the delivery check on at least one sample. The iPhone 18 Pro passed with both mosaic and linear RGB DNGs. Its full-size RGB16 diagnostic TIFFs also responded to exposure. The [three desktop linear DNG comparisons](#compare-iphone-18-pro-linear-dngs) below missed the Lightroom targets. Mosaic colour and tone remain unverified.

In a separate exposure test, RenderPairs exported full-size 16-bit sRGB TIFFs at 0, −1, +1 and 0 EV in that order. Sixteen originals covering all seven bodies and two [rescue DNGs](raw-profiles.md#recover-an-unsupported-mosaic) passed. This includes Dual Pixel, mRAW and sRAW on the 5D Mark IV. For each input, mean encoded luma sampled every 31 pixels on both axes increased from −1 through 0 to +1 EV. All 18 repeats at 0 EV matched pixel for pixel. On the initial 11 inputs, applying a 0 EV preset also matched untouched Silvergrain output pixel for pixel in both JPEG and TIFF. Every input retained its original bytes. This checks the direction and repeatability of the edit. Comparing the amount of the change to Lightroom requires separate Develop exports.

Lightroom Classic 16.1 build 202612111216, process 15.4, macOS 27.3. Each row uses one original and the app renderer at full size. Neutral uses Adobe Standard in Lightroom with As Shot white balance. Silvergrain uses the Apple camera profile and applies the supported controls, including zero decoder sharpening, luminance noise reduction and colour noise reduction. [Public samples](https://raw.pixls.us/) 983, 3115 and 6932 are the standard 5D IV CR2, GR III DNG and α7 IV ARW respectively. The ZR lossless NEF came from [dkamera](https://www.dkamera.de/testbericht/nikon-zr/beispielaufnahmen.html).

| Camera | Pixels | Import mean ΔE00 | Neutral mean ΔE00 | Result |
|---|---:|---:|---:|---|
| EOS 5D Mark IV | 6720 × 4480 | 2.873 | 2.868 | Miss |
| GR III | 6000 × 4000 | 3.610 | 3.631 | Miss |
| α7 IV | 7008 × 4672 | 3.934 | 3.428 | Miss |
| ZR (first frame) | 6048 × 4032 | 3.021 | 2.915 | Miss |

### Results by camera

On macOS 27.3, at least one original from each model passed full-size JPEG export at both 0 and +1 EV. Results apply only to the samples tested. No model has cleared the full Lightroom comparison yet.

On 18 public scenes from six bodies, the [offline camera pipelines](raw-profiles.md#protect-shadows-on-lossless-zr-imports) passed 51 of 52 comparisons with Lightroom Classic. That covers 18/18 controlled neutral, 18/18 controlled Adobe Color and 15/16 untouched imports. Separate [calibrated Adobe Monochrome replays](#controlled-monochrome-measurements) passed 18/18. Highlight clipping and Clarity still differ.

The app uses macOS RAW decoding. On [six public frames](#test-both-sdr-looks-from-app-neutral), the app passed 0/11 eligible import and neutral comparisons. Offline profile replays from that neutral output passed 0/12. The app’s own Monochrome treatment passed [0/18](#can-a-brightness-curve-fix-monochrome) on an expanded set. These tests lack an iPhone 18 Pro reference.

| Camera | Required original | Sample results |
|---|---|---|
| Leica Q3 | DNG | Passed. [Profile TIFF export](../README.md#required-raw-cameras) supports Adobe Color and Adobe Monochrome at ISO 100–500. The [offline sensor path](raw-profiles.md#test-relative-interpolation-on-the-q3) passed 7/7 neutral and 7/7 Adobe Color. [Untouched Adobe Color imports](raw-profiles.md#compare-native-q3-import-detail) passed 12/14 development frames and 3/3 new exposures in RenderPairs. |
| Canon EOS R6 Mark III | CR3 | Passed. Desktop [profile TIFFs](../README.md#required-raw-cameras) accept supported upright ISO 100 CR3s and lossless DNG conversions. All [15 original and converted pairs](raw-profiles.md#compare-an-original-r6-mark-iii-cr3) matched at every sensor site. Offline, [eight RF45mm and RF50mm frames](raw-profiles.md#check-r6-bayer-detail-on-controlled-renders) and [four RF20mm frames](raw-profiles.md#check-r6-detail-on-the-rf20mm-lens) at ISO 100 passed neutral and Adobe Color with optional Bayer detail, and Adobe Monochrome without it. At [+1 EV](raw-profiles.md#limit-r6-monochrome-clipping-at-1-ev), eleven of twelve frames passed both Adobe profiles. One failed alignment. [RenderPairs lens correction](raw-profiles.md#correct-r6-lens-distortion-and-shading-from-the-cr3) passed neutral and Adobe Color on six original CR3s across all three lenses with automatic lateral CA off. A separate [offline MLX test](raw-profiles.md#calibrate-r6-detail-after-lens-correction) combined those two renders to improve Adobe Color detail at 0 EV on eleven development scenes. None of the twelve files repeated exactly on untouched import. |
| Nikon ZR | NEF | Six upright lossless NEFs passed [lens alignment](#nikon-zr-lens-alignment) with one zoom lens. The Apple RAW path missed the colour targets. The [profile TIFF export](../README.md#required-raw-cameras) uses the same controlled 0 EV renderer as RenderPairs. The [combined offline decoder](raw-profiles.md#compare-relative-reconstruction-on-lossless-nikon-zr-files) passed 6/6 neutral and 6/6 Adobe Color comparisons. At [+1 EV](raw-profiles.md#compare-nikon-zr-at-1-ev), all six passed Adobe Color and Adobe Monochrome. Five matched across Lightroom runs. With [experimental `--zr-detail`](raw-profiles.md#protect-shadows-on-lossless-zr-imports), it passed 6/6 untouched imports. High Efficiency★ failed in the app. The [LibRaw diagnostic](raw-profiles.md#nikon-zr-decode-check) is separate. |
| Canon EOS 5D Mark IV | CR2 | Standard RAW, Dual Pixel RAW, mRAW and sRAW passed. A multiple-exposure CR2 failed. [Profile TIFF export](../README.md#required-raw-cameras) supports upright standard and Dual Pixel RAW at ISO 100. The [offline Dual Pixel primary image](raw-profiles.md#check-the-5d-mark-iv-dual-pixel-primary-image) passed all four comparisons using the standard RAW exposure estimate from the same shoot. The [Zig CR2 probe](raw-profiles.md#decode-a-5d-mark-iv-cr2-in-zig) passed all eight comparisons on two full-size controls from one shoot. On [six more files](raw-profiles.md#compare-the-5d-mark-iv-recipes-on-six-new-files), the native `RenderPairs` comparison passed 2/6 neutral, [3/6 Adobe Color](raw-profiles.md#recover-5d-mark-iv-adobe-color-highlights-at-iso-100), [6/6 Adobe Monochrome](raw-profiles.md#preserve-5d-mark-iv-monochrome-endpoints-at-high-iso) and 1/6 untouched import comparisons. [Seven additional ISO 100 files](raw-profiles.md#check-seven-more-5d-mark-iv-files-at-iso-100) passed both controlled Adobe profiles. |
| Sony α7 IV (ILCE-7M4) | ARW | Passed. [Profile TIFF export](../README.md#required-raw-cameras) supports upright compressed ISO 250 and lossless ISO 100 originals. The [offline Zig ARW2 probe](raw-profiles.md#decode-the-compressed-sony-mosaic-in-zig) passed neutral, Adobe Color, Adobe Monochrome and [untouched import](raw-profiles.md#combine-scene-colour-and-dng-sharpening) on one upright compressed frame. On [six lossless frames](raw-profiles.md#decode-lossless-sony-tiles-and-check-both-adobe-profiles), the directional probe passed neutral, both Adobe profiles and [untouched zoom import](raw-profiles.md#correct-sony-zoom-geometry-on-import) at ISO 100 (5/5 each) and missed at ISO 12,800 (0/1 each). [Experimental Monochrome](raw-profiles.md#test-lossless-sony-monochrome-at-iso-12800) passed the single ISO 12,800 frame. [Filtered neutral and Adobe Color](raw-profiles.md#compare-sony-neutral-and-adobe-color-at-iso-12800) improved on that frame but still missed both colour targets. |
| Ricoh GR III | DNG | Passed. Native RenderPairs passed [34/34 untouched imports](raw-profiles.md#check-clockwise-gr-iii-portraits). Neutral, Adobe Color and Adobe Monochrome each passed 34/34 at both 0 and +1 EV. Both [desktop TIFF profiles](../README.md#required-raw-cameras) matched the corresponding 0 EV RenderPairs pixels on all 34 files. Only two scenes were at ISO 500. |
| iPhone 18 Pro | DNG | Mosaic and linear RGB DNG passed. The default Apple RAW path missed the [Lightroom targets](#compare-iphone-18-pro-linear-dngs) on three linear DNGs, one per rear camera. The [offline linear DNG comparison](raw-profiles.md#render-an-iphone-18-pro-sdr-comparison) passed neutral, Adobe Color, Adobe Monochrome and [neutral at +1 EV](raw-profiles.md#check-iphone-neutral-at-1-ev) on all three. [Unedited ProRAW TIFF export](../README.md#export-an-unedited-tiff) passed the untouched import targets on the same three files. [Profile TIFF export](../README.md#required-raw-cameras) supports Adobe Color and Adobe Monochrome on these three rear cameras. |

The [offline DNG rescue tool](raw-profiles.md#recover-an-unsupported-mosaic) can make editable copies of two tested variants that macOS failed to open directly. Keep the originals. The [camera test procedure](#verify-the-required-raw-cameras) tracks decoding and delivery separately from colour, lens correction and detail.

### Check imported crop geometry

Classic 16.1 exported four off-centre crops per input at 0°, +3.5° and two different aspect ratios at -4.25°. The six inputs were three public GR III frames, a copy with its orientation tag set to 3, a Q3 and an iPhone 18 Pro. This covers EXIF rotations 1, 3, 6 and 8. The converter uses the original file’s EXIF rotation. It skips mirrored orientations and rotations or flips saved only in Classic.

Measure the straightened diagonal in sensor pixels, then rotate the bounds into display coordinates. Rounding each edge independently predicted 7/24 export sizes. Rounding the long edge first and scaling the short edge to preserve the aspect ratio predicted 24/24, including both -4.25° crops on every input. The converter retained 24/24 crops and 18/18 straightening angles, up from 8/24 and 6/18. These are geometry checks only. Score RAW colour and tone separately.

For a zero-angle crop, round the left and top sensor coordinates and each length independently before applying EXIF rotation. Rotate that integer rectangle, then resize it to the final export dimensions if needed. Keep the fractional rectangle for straightened crops. Projects imported before this change lack the sensor rotation hint and retain their previous framing.

To isolate pixel placement, add two fractional zero-angle crops per input. With the original six zero-angle cases, 16/18 Lightroom exports matched the integer extracts of their full-frame ProPhoto RGB16 references exactly. The two exceptions required a one-pixel change to the short edge. Test both size and registration. In particular, check all nine tiles because opposite corners can disagree even when the centre aligns.

After the rotation and size fixes, snapping the sensor origin raised the number of crops with nine reliable zero-offset tiles from 25/36 to 36/36 when cropping the matching full-frame Lightroom TIFF. With the original RAWs through the app decoder the same count went from 22/36 to 33/36. Of 324 RAW tiles, 320 aligned and four on the Q3 were weak or ambiguous. The number with a measured shift fell from 63 to zero. All 18 straightened RAW crops kept identical output pixels.

Each of the 54 reference exports matched its immediate repeat in RGB16. Only 5/12 full-frame exports from the two later batches matched the first batch exactly despite identical settings readback. Use each batch’s own full-frame reference. These displacement tests compare edges in sRGB at native dimensions and do not measure colour accuracy.

### Compare iPhone 18 Pro linear DNGs

We used the three [public DNGs from Prophotos](https://www.prophotos.ru/reviews/25128-test-iphone-18-pro-zachem-ayfonu-diafragma)
in rear camera order, main, ultra wide and telephoto. Each has a 10-bit
linear RGB image, a linearization table and orientation 6. The upright
exports measure 6048 × 8064 pixels.

Lightroom Classic 16.1 build 202612111216, process 15.4, imported each
file with Apple Embedded Color Profile, the Apple ProRaw Look,
sharpening 50 and colour noise reduction 25. For the [paired SDR
profiles](#check-adobe-color-and-adobe-monochrome-together) we requested
Adobe Standard and supplied both `--color` and `--monochrome`. Two
27-export runs matched exactly in RGB16. The 15 common exports also
matched an earlier run without the two controlled Looks. These are
three exposures from one review.

Silvergrain `004670c` used Apple RAW. For the neutral request,
RenderPairs reported CameraProfile, ProcessVersion, LensProfileEnable
and AutoLateralCA as unsupported. The Monochrome request used the
app’s native treatment. All nine app outputs repeated exactly and
aligned on all 81 required and 693 supplementary tiles. None passed
the numerical thresholds. The table measures the app against untouched
import, Adobe Standard and Adobe Monochrome respectively. The app has
no direct Adobe Color treatment.

| Rear camera | App request | Mean ΔE00 | p95 ΔE00 | Linear Y SSIM |
| --- | --- | ---: | ---: | ---: |
| Main | Untouched | 1.74554 | 3.30584 | 0.98709 |
| Main | Neutral request | 14.49626 | 22.20720 | 0.76417 |
| Main | Monochrome | 11.22085 | 21.51719 | 0.78900 |
| Ultra Wide | Untouched | 1.91247 | 3.00712 | 0.99151 |
| Ultra Wide | Neutral request | 3.86098 | 5.88965 | 0.99198 |
| Ultra Wide | Monochrome | 2.81660 | 5.04316 | 0.96733 |
| Telephoto | Untouched | 1.03140 | 2.56512 | 0.98942 |
| Telephoto | Neutral request | 5.13673 | 9.70390 | 0.96721 |
| Telephoto | Monochrome | 4.70182 | 9.29481 | 0.92549 |

The separate [offline iPhone comparison](raw-profiles.md#render-an-iphone-18-pro-sdr-comparison)
passed all nine controlled tests from the original DNGs. It uses a
local Adobe Standard profile for each rear camera. A separate
[embedded profile comparison](raw-profiles.md#compare-an-untouched-iphone-18-pro-import) passed
all three untouched Apple ProRaw imports. The desktop [unedited TIFF
export](../README.md#export-an-unedited-tiff) matched those RGB16
pixels on each original, including after a crop, +2 EV and Monochrome.
The ordinary Develop and JPEG paths still use Apple RAW.

### Explicit zero sharpening in the app

On RAW photos, the app used to apply zero finishing sharpening but leave decoder sharpening active. Compare the neutral recipe above at `28e55bc` with the same XMP after mapping explicit `Sharpness=0` to zero in supported Apple RAW decoders. Other controls and output settings stay fixed. Omitted sharpening and old catalogue records keep their previous behaviour. This is independent of the offline DCP experiments.

| Neutral frame | Mean ΔE00 before | Mean ΔE00 after | p95 ΔE00 before | p95 ΔE00 after | Y SSIM before | Y SSIM after |
|---|---:|---:|---:|---:|---:|---:|
| EOS 5D Mark IV | 3.013 | 2.985 | 5.416 | 5.288 | 0.98331 | 0.98832 |
| GR III | 3.993 | 3.777 | 8.902 | 7.752 | 0.93831 | 0.98096 |
| α7 IV | 3.920 | 3.541 | 8.890 | 7.281 | 0.96592 | 0.99394 |
| EOS R6 Mark III A | 3.409 | 3.380 | 6.628 | 6.461 | 0.97626 | 0.98379 |
| EOS R6 Mark III B | 2.614 | 2.393 | 6.158 | 5.302 | 0.97998 | 0.99419 |

All five scored frames improved on all three measures. None passed. Each Lightroom neutral repeated exactly and all 9 registration and 77 dense tiles aligned. White endpoint disagreements on the 5D IV rose from 0.00100% to 0.00125%. The four Q3 frames and lossless ZR failed registration in both treatments. The 5D IV, GR III and α7 IV untouched import metrics were unchanged. Sony aligned in 76 of 77 dense import tiles. Both R6 Mark III import repeats drifted. Applying zero decoder sharpening to untouched imports made all three scored means worse.

### Explicit zero colour noise reduction in the app

The same neutral recipe also asks for `ColorNoiseReduction=0`. At `a1ed55c` the decoder still applied its default amount of 0.5 on all five registered frames. Keep sharpening off and apply the colour noise setting to the decoder independently.

| Neutral frame | Mean ΔE00 before | Mean ΔE00 after | p95 ΔE00 before | p95 ΔE00 after | Y SSIM before | Y SSIM after |
|---|---:|---:|---:|---:|---:|---:|
| EOS 5D Mark IV | 2.985 | 2.868 | 5.288 | 5.086 | 0.98832 | 0.98862 |
| GR III | 3.777 | 3.631 | 7.752 | 7.671 | 0.98096 | 0.98110 |
| α7 IV | 3.541 | 3.429 | 7.281 | 7.260 | 0.99394 | 0.99422 |
| EOS R6 Mark III A | 3.380 | 3.333 | 6.461 | 6.417 | 0.98379 | 0.98384 |
| EOS R6 Mark III B | 2.393 | 2.251 | 5.302 | 5.177 | 0.99419 | 0.99446 |

All five improved again and still missed. The GR III linear Y RMSE rose from 0.018285 to 0.018292. Sony white endpoint disagreements rose from 0.06615% to 0.06749%. Black disagreements rose slightly on the 5D IV, GR III and R6 Mark III A. At this stage all four Q3 frames and the ZR were excluded. Q3 B fell from six to five aligned registration tiles out of nine. The three scored untouched imports kept their previous results.

### Explicit zero luminance noise reduction in the app

At `e9bcd22`, `LuminanceSmoothing=0` disabled the finishing filter but left the RAW decoder at its default. On the ten neutral controls, only the α7 IV had a nonzero default (0.37676). The new preset mapping sets that amount to zero independently of sharpening and colour noise reduction. Older edits and omitted controls preserve the previous choice.

| α7 IV neutral | Before | After |
|---|---:|---:|
| Mean ΔE00 | 3.42862 | 3.42835 |
| p95 ΔE00 | 7.25957 | 7.25956 |
| Y SSIM | 0.99422 | 0.99431 |
| Linear Y RMSE | 0.011240 | 0.011231 |

All 77 dense tiles registered on the Sony frame. Endpoint disagreement counts stayed identical. The other nine neutral and all eight untouched comparisons retained their full-size scores. No additional frame passed.

### Test both SDR Looks from app neutral

The [paired replay](#check-adobe-color-and-adobe-monochrome-together)
also accepts neutral ProPhoto RGB16 exports from RenderPairs. Supply
one `--neutral` per input in capture order. This tests whether applying
a local Look alone can bridge the gap between Apple's base colour and
Lightroom. The last two columns use offline replay, including the
measured response and omitting +8 Clarity on Monochrome. The app still
uses Apple's camera profile.

Each row uses one public original with the renderer at `6e0a722` and
Lightroom Classic 16.1, process 15.4. All values are full-frame mean
ΔE00 against the corresponding treatment. Import and neutral use
direct app output. All 12 app outputs repeated exactly in RGB16.
The R6 Mark III Lightroom import repeat changed, excluding that pair.

| Camera | Import | Neutral | Adobe Color replay | Adobe Monochrome replay |
|---|---:|---:|---:|---:|
| GR III | 3.6122 | 3.6325 | 3.8778 | 1.9363 |
| Nikon ZR | 3.4364 | 2.9759 | 3.1048 | 1.0376 |
| Q3 | 4.6879 | 4.9825 | 5.0988 | 1.7703 |
| 5D Mark IV | 2.8734 | 2.8678 | 3.0360 | 2.0803 |
| α7 IV | 3.9337 | 3.4283 | 3.6649 | 0.9525 |
| R6 Mark III | Excluded | 3.3330 | 3.3871 | 1.6128 |

All 23 eligible pairs aligned on nine required tiles. None passed all
three numerical thresholds. The α7 IV Monochrome replay reached 2.27555
p95 ΔE00 but only 0.98856 linear Y SSIM. Even substituting Lightroom's
exact L* in each app neutral while retaining its a* and b* left every
frame above both colour thresholds. Keep these results separate from
the calibrated camera-space comparisons.

### Compare the app’s Monochrome treatment

Use the same six originals and neutral XMP settings as above, adding
`ConvertToGrayscale="True"`. Check that RenderPairs reports the native
Monochrome treatment and leaves the Adobe camera profile unapplied.
Compare each full-size ProPhoto RGB16 TIFF directly with the two
Lightroom Adobe Monochrome exports. The app uses Core Image desaturation.

| Camera | Mean ΔE00 | p95 ΔE00 | Linear Y SSIM |
|---|---:|---:|---:|
| GR III | 2.71811 | 4.39547 | 0.95696 |
| Nikon ZR | 1.91646 | 3.62196 | 0.96054 |
| Q3 | 1.66108 | 5.51722 | 0.96829 |
| 5D Mark IV | 2.94516 | 5.53944 | 0.95758 |
| α7 IV | 2.26404 | 4.75176 | 0.96750 |
| R6 Mark III | 2.18408 | 5.10149 | 0.96710 |

All six app repeats matched exactly. All 54 required and 462 dense tiles
aligned. No frame passed. Applying the offline Look to app neutral
instead reduced mean ΔE00 on five cameras, with a regression on Q3.
On the GR III and R6 Mark III, p95 also increased despite the lower mean.

In 14,921 of 203,845,632 app pixels the green channel differed from red
and blue by up to 32 codes out of 65,535. Lightroom had equal channels
throughout. Replacing green with red changed each frame’s mean ΔE00 by
less than 0.000003 and worsened three frames. Leave the export unchanged.

#### Can a brightness curve fix Monochrome?

We repeated the app test at `cc97cfd` on the same six originals and
12 more public frames from the calibrated replay study. We used fresh
Lightroom controls for the first six. These are app exports with the
manual B&W Mix at zero. The [offline replay](#controlled-monochrome-measurements)
uses a different pipeline.

| Additional frame | Mean ΔE00 | p95 ΔE00 | Linear Y SSIM |
| --- | ---: | ---: | ---: |
| ZR 2 | 1.82021 | 4.64310 | 0.96574 |
| Q3 D | 1.62295 | 5.96863 | 0.97251 |
| Q3 E | 1.63003 | 6.20256 | 0.96845 |
| R6 Mark III B | 1.92935 | 3.85832 | 0.96840 |
| ZR 0 | 1.52777 | 3.98217 | 0.97486 |
| Q3 A | 1.97183 | 5.57834 | 0.97013 |
| ZR 1 | 1.28602 | 3.64542 | 0.97654 |
| Q3 C | 2.47644 | 7.37967 | 0.95595 |
| ZR 3 | 1.24346 | 3.46794 | 0.97711 |
| Q3 F | 1.07511 | 3.77687 | 0.98959 |
| ZR 4 | 1.72877 | 4.68295 | 0.97189 |
| Q3 G | 2.11978 | 4.31251 | 0.97117 |

All 12 additional Monochrome frames repeated exactly in both renderers.
All 108 required tiles aligned. Of 924 supplementary tiles, 922 aligned.
One on Q3 E was ambiguous and one on Q3 F was weak. None of the 18
frames met the absolute gate. These 18 frames exclude the iPhone 18 Pro.

We tested the best possible error for **one shared curve applied after
export**. This test allows any output grey for every distinct grey RGB16
code, even if the mapping is discontinuous or reverses tone order.
It gives pixels with unequal app channels zero error. It cannot rule
out using the original colour, higher precision, surrounding pixels
or a camera profile before conversion.

Run [mono_tone.py](../Scripts/mono_tone.py) with one `--pair` per
frame, supplying the app TIFF, Lightroom TIFF and its Lightroom repeat
in that order. The script requires the same dimensions, identical
reference pixels and nine reliable tiles with no displacement.

For equal-channel pixels the ΔE00 lightness term is
`abs(L1 - L2) / (1 + 0.015 d² / sqrt(20 + d²))`, where
`d = abs((L1 + L2) / 2 - 50)`. Group Lightroom L* and possible output
L* into intervals of width 0.1. Subtract 0.1 from the distance between
bin centres, flooring at zero, and increase d by 0.05. This bounds the
error from below for any two values in the bins. For every exact app
code, minimise the weighted error over all output bins. Separately
minimize the weight of pixels whose lower bound is at least 3.
Each frame has equal weight. These are optimistic limits, rounded down.

| Native controls | Frames | Minimum possible mean ΔE00, lower bound | Pixels at ΔE00 ≥ 3, lower bound |
| --- | ---: | ---: | ---: |
| Original six | 6 | 1.4960 | 12.94% |
| Additional frames | 12 | 1.0728 | 6.36% |
| All frames | 18 | 1.3226 | 11.24% |
| Q3 only | 7 | 0.9339 | 5.74% |

A common curve cannot get every frame below mean ΔE00 1 and p95
ΔE00 3. Even a separate curve for Q3 C alone has a mean lower bound
of 1.1904. Matching a gray level exactly in one region can leave a
different target for the same gray elsewhere.

On those same 18 app exports, we also allowed a different
[linear luminance adjustment in each 8×8 window](#test-local-brightness-and-contrast-on-direct-monochrome-renders).
Three frames could not reach 0.99 SSIM even with the reference guiding
each adjustment. The upper bounds rounded up to 0.984381 on Q3 C,
0.988932 on ZR 5 and 0.989250 on ZR 2. An upper bound above 0.99 on
the other frames does not establish a match.

We also tested a colour-dependent gain before desaturation. A sampled
simulation improved mean and p95 ΔE00, linear Y RMSE and SSIM on all 18
frames. The full native test increased mean ΔE00 on Q3 E by 0.00062
and p95 on ZR 3 by 0.00073. Missed edges increased on 14 frames.
We rejected the adjustment. All 18 frames informed the experiment.

#### Check global colour sliders in Monochrome

On fresh copies of the GR III and α7 IV controls, we applied Adobe
Monochrome, then requested Vibrance +100, Vibrance −100 and Saturation
+100 separately. We set the other slider to zero each time, then
restored both to zero. Lightroom Classic 16.1 returned neither control
in the Monochrome readback. The profile, gray mix and other settings
stayed fixed. All 16 trial and repeat exports matched the corresponding
Monochrome baseline exactly.

For Silvergrain, apply the same settings with `ConvertToGrayscale="True"`
and compare each full-size RGB16 TIFF with the app’s zero-slider output.
Count a pixel once if any channel changes. Every output repeated exactly.

| Camera | Setting | Pixels tested | Changed before | Changed after |
| --- | --- | ---: | ---: | ---: |
| GR III | Vibrance +100 | 24,000,000 | 23,865,812 | 0 |
| GR III | Vibrance −100 | 24,000,000 | 23,782,299 | 0 |
| GR III | Saturation +100 | 24,000,000 | 591 | 0 |
| α7 IV | Vibrance +100 | 32,741,376 | 32,145,503 | 0 |
| α7 IV | Vibrance −100 | 32,741,376 | 32,113,635 | 0 |
| α7 IV | Saturation +100 | 32,741,376 | 1,093 | 0 |

The app now skips these global colour adjustments in Monochrome while
preserving their stored values and applying contrast. Reset Presence
preserves both hidden settings on each Monochrome photo in Auto Sync.
In colour, the zero-slider render and the render with both sliders at
+100 stayed pixel-identical to their previous versions. The six zero-slider Monochrome results above
remain unchanged.

Against the fresh Lightroom exports, the app still misses on both cameras.
Vibrance +100 previously reduced the GR III mean ΔE00 from 2.71589 to
2.38289 while increasing its p95 from 4.39500 to 4.95632. At −100 the α7 IV p95 was 9.70055. With the
fix it stays at 4.75176 at Vibrance −100, 0 and +100.

#### Check manual B&W Mix in Monochrome

On fresh copies of the six public controls, apply Adobe Monochrome.
Turn off automatic mixing. Set all eight GrayMixer fields to zero and
export the baseline. Test three combinations independently, clearing
the other six bands each time.

| Edit | First band | Second band |
| --- | --- | --- |
| Sky | Blue −55 | Aqua −20 |
| Warm tones | Orange +45 | Red +25 |
| Foliage | Green −50 | Yellow +25 |

Repeat each export, check the settings readback and restore the zero
mix. Run RenderPairs with the matching numeric XMP fields and
`ConvertToGrayscale="True"`. Compare full-size ProPhoto RGB16 pixels.
Reject unequal repeats, changed resets and missing registration tiles.

For each pixel, subtract each renderer’s own baseline L* from its
edited L*. The response error is the absolute difference between
these changes. Ignoring the controls gives a predicted change of
zero. This isolates the effect of a slider from the existing difference
in Monochrome rendering. Report whole-image ΔE00 separately.

In a 384-patch synthetic chart, we tested each band at −50 and +50
and two combinations. The mean response error across the 18 edits
fell from 1.004 to 0.413 L*. We used this chart to tune the mix.

For the public RAWs, each row averages the eligible edits on one
frame. We excluded the 5D Mark IV sky edit because one tile in the
comparison with the old renderer had weak registration.

| Camera | Edits | Mean response error before (L*) | Mean response error after (L*) |
| --- | ---: | ---: | ---: |
| GR III | 3 | 2.185 | 1.051 |
| α7 IV | 3 | 1.905 | 1.153 |
| 5D Mark IV | 2 | 0.410 | 0.253 |
| Nikon ZR | 3 | 1.039 | 0.796 |
| Q3 | 3 | 1.047 | 0.636 |
| R6 Mark III | 3 | 1.767 | 0.752 |
| All eligible edits | 17 | 1.450 | 0.804 |

Mean absolute, RMS and 95th percentile response errors fell on all
17 eligible edits. Whole-image mean ΔE00 fell from 2.949 to 2.540 across the edits,
but increased on 6 of them. The largest increase was 0.434 on GR III warm tones.
No edited frame met the absolute colour gate. The native Monochrome baseline
still differs from Adobe Monochrome.

Across 581,431,296 edited pixel comparisons, the mix brought 2,825
additional pixels to black and 1,179 to white. While a slider was
active, the synthetic neutral patch medians changed by less than
0.039 L*.

Resetting the mix returned the exact original Monochrome pixels on
all six frames and the chart. The same inputs in colour with Blue −100
also matched the previous colour output exactly.

#### Can one linear greyscale mix improve all six cameras?

We tested a simple model on the six app neutrals above. Convert each
linear ProPhoto pixel through D50 XYZ to linear sRGB with Bradford
adaptation. Use the matrices and reference whites from
[prophoto.py](../Scripts/prophoto.py) and [metrics.py](../Scripts/metrics.py).
Exclude ProPhoto endpoints and keep all three linear sRGB
values between 0.001 and 0.999. Use the matching Lightroom Monochrome Y
as the target. This isolates the projection from clipping and further
tone adjustments.

For this model a single change in weights cannot reduce linear Y RMSE
on every camera. Write the projection as
`G + r(R − G) + b(B − G)` to keep gray fixed. Start with
`r = 0.2125` and `b = 0.0721`, the app’s approximate coefficients from
a linear primary test. Each frame’s mean squared error is a convex
quadratic in r and b. For error `e = predicted Y − reference Y`, the two
gradient components are `2 mean(e × (R − G))` and `2 mean(e × (B − G))`.

| Frame | Pixels retained | Gradient in r | Gradient in b |
| --- | ---: | ---: | ---: |
| GR III | 23,691,522 | −0.00090407 | +0.00162895 |
| ZR 5 | 23,075,956 | +0.00121061 | −0.00072941 |
| Q3 B | 53,045,524 | −0.00034668 | −0.00023511 |

The three gradients balance at positive weights of approximately
0.20458, 0.29584 and 0.49958 respectively. A change that lowered all three
errors would also lower their weighted sum, which is already at its
minimum. This result applies only to the linear model on those pixels.
The native decoder, nonlinear curves and spatial processing can still
change the result.

### Embedded lens correction in the app

With lens correction enabled, the [Zig reader](../Zig/dng_warp.zig) checks the file layout, crop, orientation and per-channel mappings. A [Core Image kernel](../Sources/Grain/EmbeddedWarp.swift) samples the Apple RAW frame once with Apple lens correction off. Both maps use active-area pixel indices and account for the default crop. This operates on decoded RGB. It does not load an Adobe profile or reproduce camera-space sampling.

The controls cover four 60 MP Q3 DNGs with a 9520 × 6336 default crop, orientations 1 and 8, and six upright 14-bit lossless ZR NEFs with a 6048 × 4032 crop. Unsupported layouts, parameters or kernel creation fall back to Apple. Lens off bypasses both corrections. Existing lens-on previews for those camera and format pairs regenerate on request. A disconnected catalogue can show its previous preview until the source returns.

Compare the app at `42c3ae5` with the initial embedded mapping at `c34a11a` on the same full-size exports. Both Lightroom repeats matched for each treatment. Each registration count is the number of reliable zero-offset tiles out of nine. The old geometry excluded all ten pairs from colour scoring.

| Frame | Import before | Import after | Neutral before | Neutral after | Import mean ΔE00 | Neutral mean ΔE00 |
|---|---:|---:|---:|---:|---:|---:|
| Q3 A | 6 | 9 | 6 | 9 | 5.607 | 5.769 |
| Q3 B | 6 | 9 | 5 | 9 | 4.688 | 4.983 |
| Q3 C | 6 | 9 | 7 | 9 | 5.847 | 6.173 |
| Q3 D | 7 | 9 | 6 | 9 | 5.256 | 5.476 |
| ZR | 3 | 9 | 3 | 9 | 3.092 | 2.959 |

The denser grid matched 768 of 770 tiles. Two tiles on Q3 B neutral had weak correlations. No reliable tile moved. At that checkpoint 10 neutral and 8 untouched app exports qualified for scoring. None pass the colour and detail thresholds. The R6 Mark III untouched repeats still disagree. That set excluded the iPhone 18 Pro. The separate [linear DNG comparisons](#compare-iphone-18-pro-linear-dngs) cover import and controlled profiles. A matched Develop series remains open.

### Nikon ZR lens alignment

The [Zig conversion](../Zig/zr_lens.zig) derives separate red, green and blue maps from the original NEF. It fits radial displacement on 20 equally spaced radii, including zero. It then evaluates the lateral colour correction at the green source radius and projects the combined displacement on 33 radii. The shift is measured between pixel centres. The coefficients use the active and cropped diagonals, while sampling uses the distance to the farthest active corner. These conventions reproduce the measured conversions. They have not been verified for other lenses.

The first frame informed the calculation. We froze it before converting five more [public NEFs](https://www.dkamera.de/testbericht/nikon-zr/beispielaufnahmen.html) in Lightroom Classic 16.1, process 15.4. All six used the same 24–105 mm zoom. All 72 projected coefficients matched the DNG WarpRectilinear values at float32 precision. No DNG or external lens profile is needed at runtime. The reader checks the scale, radial derivative and edge displacement on all three planes before disabling Apple correction. The sampler extends the last complete pixel at the crop boundary, excluding the partial row on a 2048 px preview.

Each treatment used 24,385,536 pixels per frame. On the initial frame both versions registered. The five additional frames previously fell back to Apple correction and failed registration, so they have no eligible before scores.

| First frame | Mean ΔE00 before | Mean ΔE00 after | p95 ΔE00 before | p95 ΔE00 after | Y SSIM before | Y SSIM after |
|---|---:|---:|---:|---:|---:|---:|
| Neutral | 2.959 | 2.915 | 7.101 | 6.921 | 0.98389 | 0.98779 |
| Untouched | 3.092 | 3.021 | 7.623 | 7.325 | 0.97734 | 0.98327 |

| Other five frames | Eligible before | Eligible after | Mean ΔE00 after | Mean p95 ΔE00 after | Mean Y SSIM after |
|---|---:|---:|---:|---:|---:|
| Neutral | 0/5 | 5/5 | 2.930 | 7.141 | 0.98854 |
| Untouched | 0/5 | 5/5 | 3.228 | 7.562 | 0.97912 |

All 12 Lightroom pairs and repeated app outputs matched exactly within each renderer. All 108 coarse and 924 dense tiles aligned in the new app. None of the 12 comparisons met both colour targets. The High Efficiency★ sample has a different correction mode and still requires conversion.

### Contrast in Develop

We predicted how Adobe Monochrome responded to Contrast on two EOS R6 Mark III frames held out for this test, Photography Blog ISO 100 CR3s 04 and 16. The test needed three Adobe Color exports of **each frame** and its Monochrome reset. The app still lacks an independent pivot estimate.

We first tested Contrast ±50 and ±100 at 0 EV on one public RAW per required camera. After undoing each Look’s point curve, the Color and Monochrome pivots estimated from ±100 agreed within 0.000019 in encoded units. We froze the model before testing new frames and settings.

Use Lightroom Classic 16.1 build 202612111216, process 15.4, SDR, Adobe Standard, As Shot and controlled settings at 0 EV. Export full-size upright ProPhoto RGB16 TIFFs for both Looks at Contrast 0, −75, −25, +25, +75 and 0 again. Insert −100 and +100 after the first Color reset for calibration only. Check hashes and readbacks. All four resets repeated exactly. All 20 edits aligned on nine tiles each. Each nonzero edit ran once.

Sample both dimensions with `[6::13,4::13]` (zero based), flatten pixels in row order and take `[::32][:9600]`. Decode normalized RGB with exponent 461/256. Let `E` and `D` encode and decode the sRGB transfer. For each Look, interpolate its XMP point pairs divided by 255 with a natural cubic on 65,537 equally spaced points. Interpolate this table linearly in either direction. Call the forward curves `C` and `M`.

For Color, transform each pixel’s minimum and maximum separately with `C⁻¹(E(value))`. Keep reset spans below 0.04. For each extremum let `x` be reset and `d` the +100 value minus −100. Require `0.25 < x < 0.70`, `abs(d) < 0.01` and at least three qualifying extrema. Start from Monochrome reset linear D50 luminance `Y`.

```text
p = D(median(x − d/1.25))
s = Contrast2012/100
γ = log(0.5)/log(p)
t = D(M⁻¹(E(Y)))^γ
w = 1 − abs(2 × t − 1)
g = 1 + 0.76 × s × w               if s ≥ 0
g = 1/(1 + (2^(−s) − 1) × w)          if s < 0
v = clamp(0.5 + (t − 0.5) × g, 0, 1)^(1/γ)
Y′ = D(M(E(v)))
```

Compare predicted and exported D50 L\* before rounding the prediction. The eight edits averaged 0.00352 L\* RMS error with equal weight per edit. Pivots 0.303051 and 0.341616 gave frame means of 0.00379 and 0.00326 L\*, both below the predeclared 0.05. Maximum absolute error reached 0.20441 L\* across 47,840 samples. None of 41,867 changes over 1 L\* reversed. With a fixed pivot at sRGB 0.45 the same power curve averaged 3.524 L\* RMS error.

We also estimated the pivot from the spread of reset luminance. All six variants lost to leaving Contrast at zero on every Monochrome edit. For Color, mapping only the point curves on RGB extrema and adjusting Contrast per channel beat mapping extrema throughout on L\* RMS (0.02289 vs 0.05674), but lost on a\*b\* RMS (0.16055 vs 0.15947).

A separate trial replaced the app’s linear Contrast adjustment with an sRGB cubic that kept black, 0.45 and white fixed. We rejected it. On the same two RAWs in Standard and Monochrome, 12 of 16 edits aligned across both builds and against Lightroom. All four +75 edits failed registration in the old build. On the full stride-13 grid, holding reset beat the cubic on L\* response RMS for all 12. Counting Lightroom changes over 1 L\*, reversals rose from 75,089 to 1,206,271 of 1,939,634 samples. The app already started 12.7 to 14.8 L\* too bright. Check the pivot on matching resets separately from the final RAW result.

#### Estimating the Contrast pivot from RAW

On those two R6 files we could replace all three Color exports with one statistic from the RAW. This offline test still starts the edit from Lightroom’s Monochrome reset. We knew the reference pivots before this test. We selected the statistic on the original seven photos and five synthetic charts, then fixed it before measuring the two additional mosaics.

Use the 6960 × 4640 crop starting at (172, 108) in each 7144 × 4760 RGGB mosaic. We assumed frame 04 shared frame 16’s crop. Average the 32 green samples in each nonoverlapping 8 × 8 box. Subtract 512, floor the result at one code and take its negative base-two logarithm. Call these values `e`. Use linear interpolation for percentiles. For a nonzero range, compute

```text
h = percentile(e, 0.01)
d = percentile(e, 99.99)
q = −log₂(0.18) − 2 + 4 × (mean(e) − h)/(d − h)
p = 2^(−q)
```

This predicts q of 1.71986 and 1.58886 EV against 1.72237 and 1.54955 EV from Color. With the same Monochrome calculation and samples above, mean per-edit RMS fell from 3.525 L\* at fixed sRGB 0.45 to 0.086 L\*. All eight edits improved. None of the 41,867 strong changes reversed. The maximum absolute error was 0.441 L\*.

The estimate has limits. On the original seven photos, using each camera’s own crop and black level, the largest pivot error was 0.334 EV on the α7 IV. On the two additional R6s, we simulated the power curve on archived app resets. We applied it to Standard in linear sRGB and added the resulting luminance change to the Monochrome reset. This beat holding zero on signed response RMS for all 12 registered edits. The +75 edits still failed the old build’s registration check. Across 2,296,224 sites, pooled RMS fell from 4.146 to 2.859 L\*, but mean output ΔE00 rose from 11.009 to 11.288. The app reset was already 13.7 L\* too bright. Check absolute output alongside the signed change.

#### Measuring the iPhone Contrast pivot without edited exports

For each [48 MP rear camera control](#compare-iphone-18-pro-linear-dngs),
set `raw` to the DNG and `dcp` to its matching installed Adobe Standard
profile. This offline probe prints one estimate of q in EV for both Looks.

```sh
.build/toolchain/bin/python-zig run Zig/iphone_contrast_probe.zig -Osafe -- "$raw" "$dcp"
```

Use the [as-shot camera transform](raw-profiles.md#render-an-iphone-18-pro-sdr-comparison)
before clipping, exposure compensation, profile tables and tone curves.
Normalize each linear ProPhoto component to its value at camera white,
keeping green in 16-bit camera units. Form a brightness estimate B with
weights 0.299, 0.587 and 0.114. In each of 47,628 disjoint 32 × 32 tiles,
average √(B + 0.004 × 65535), square the mean and subtract the same
offset. Floor at one code before taking the negative base-two logarithm.
Use the EV percentiles and mean above. The probe rejects saturated green
and coincident percentile endpoints.

| Rear camera | 8 × 8 green q (EV) | Probe q (EV) | Color crossing (EV) | Monochrome crossing (EV) |
| --- | ---: | ---: | ---: | ---: |
| Main | 2.938943 | 2.948512 | 2.962701 | 2.962558 |
| Ultra wide | 2.659655 | 2.693823 | 2.702755 | 2.702654 |
| Telephoto | 2.588736 | 2.511373 | 2.497209 | 2.497100 |

For the crossings, use the controlled settings and sample grid in
[Contrast in Develop](#contrast-in-develop). At 0 EV export both Looks at
Contrast 0, −100 and +100. Apply the Color crossing calculation to each
Look separately. For the grayscale TIFFs use one channel and the inverse
Monochrome point curve. Report −log₂(p). For ultra wide and telephoto,
we exported the untouched import twice before applying settings. Both
edits repeated exactly and the 0 EV resets matched previous independent
exports. The main camera used an earlier sweep with repeated resets.

All three originals came from one shoot and had been studied before.
Across six crossings the mean absolute error fell from 0.0528 to
0.0124 EV. The largest remaining error was 0.0143 EV. Linear
interpolation between adjacent EV ranks is an approximation. Using
the fifth tile from each end instead lowered the mean error to 0.0089 EV
but raised the worst error to 0.0173 EV on the ultra wide.

Check the edited image separately. Use the Monochrome equation above
on each full-size reset at Contrast −100 and +100. Encode to ProPhoto
RGB16 and compare each change in L* from its own reset with Lightroom’s
change. Across 292,626,432 pixel edits, switching from green to the probe
lowered motion RMS from 0.3814 to 0.0805 L* with Lightroom resets and
from 0.4918 to 0.2926 L* with native resets. With the native main camera
reset alone, motion RMS rose from 0.3324 to 0.3584 L*. At +100, main
camera pixels with ΔE00 ≥ 3 rose from 2,089 to 4,294 and ultra wide
from 1,954 to 2,655. The app’s Contrast control is unchanged.

#### Does image size change the Contrast pivot?

We saw a change between 2016 and 2048 pixels per side on synthetic
Leica Q3 mosaics. To reproduce it, use a Q3 DNG for camera identity
and the two calibration matrices and illuminants. The generator reads
no source pixels, serial number or presets. Choose a new output directory.

```sh
.build/metrics-env/bin/python Scripts/contrast_scale.py "$q3" .build/contrast-scale
```

Import each of the four six-file batches separately into SilvergrainReference in
filename order. Use Adobe Standard v2, As Shot (5450, +14), SDR at 0 EV.
Export Adobe Color at zero, Adobe Monochrome at zero and Monochrome at
Contrast −100 twice each. Use full-size ProPhoto RGB16. In Classic 16.1
build 202612111216, process 15.4, all 72 repeat pairs matched exactly.

Estimate q from the Monochrome equation above using each file’s own
reset. Minimize RMS error in D50 L\* over the 196 neutral patch centers.
For a crop of width w and height h these are x = (i + 1.5)w/16 and
y = (j + 1.5)h/16 for i and j from 0 through 13. Keep the Color repeats
separate. The dark squares are 16 × 16 sensor sites on a 64-site lattice
in the upper margin. Coordinates start at zero in the default crop.

| Phase batch | q at (16, 16) | q at (20, 20) | q at (24, 24) |
| --- | ---: | ---: | ---: |
| 1024 × 1024, one row | 1.06709 | 0.88033 | 1.06710 |
| 2048 × 2048, two rows | 1.08973 | 2.08636 | 2.54418 |

Both sizes devote 1/256 of the crop to black squares. Moving the
whole lattice eight sites on both axes changed q by less than 0.00002 EV
on the smaller chart and by 1.45445 EV on the larger one. The response
therefore depends on more than position within an eight-site period.

The other three batches use a single row starting at (24, 24).
In the steps batch q stayed between 1.054 and 1.065 EV at 1280, 1536,
1792, 1920 and 2016 pixels per side. It reached 2.52910 EV at 2176.

The five registered rectangles all fell between 2.532 and 2.545 EV,
including both orientations of 2048 × 1024 and 2304 × 1920, plus
3072 × 1280. This supports a change with the longer edge. The 2048 × 1024 pair
has fewer pixels than the 2016 × 2016 square and the same short
edge as the 1024 × 1024 square. Exclude 4096 × 1024 because seven of
its 18 registration tiles failed. On the other 17 files in phase,
steps and rectangles, all 306 within-file tiles passed. The phase
batch also passed all 72 cross-file tiles at matching dimensions.

The longside batch repeated the test on either side of two boundaries.
All 108 registration tiles passed. The change also appears in portrait
orientation. The last pair changes height by 64 sites, the others
change width by 32. The fraction of black sites also varies. The
first two pairs go from 31 to 32 squares and from 63 to 64 squares.
The portrait pair keeps all 26 squares in place.

| Default crop | q (EV) | Larger crop | q (EV) | Change (EV) |
| --- | ---: | --- | ---: | ---: |
| 2016 × 1280 | 1.06329 | 2048 × 1280 | 2.54218 | +1.47889 |
| 4064 × 1664 | 2.52255 | 4096 × 1664 | 2.82780 | +0.30524 |
| 1664 × 4064 | 2.51863 | 1664 × 4128 | 2.81662 | +0.29800 |

This result does not establish a sampling rule for photographs.
On seven public files we compared RAW estimates against q from Adobe
Color. We used complete boxes starting at the default crop origin.
Switching the green average from 8 × 8 to 16 × 16 increased mean
absolute q error from 0.0499 to 0.0539 EV.
Both estimates substituted the highest white-balanced channel mean
when the green mean reached sensor white. On four additional R6 files
the error fell from 0.0312 to 0.0185 EV.

#### Does moving the same highlights change Contrast?

Yes. On a synthetic Q3 mosaic, splitting a bright stripe into isolated
cells lowered the estimated Monochrome pivot by 0.565 EV. The arrays
have identical histograms in each of the four Bayer planes. Mirroring a
diagonal pair also changed the pivot, even inside the same 2 × 2 cells.

Use a Q3 DNG for camera identity and calibration only. From the repository
root, generate the three batches in a new directory.

```sh
.build/metrics-env/bin/python Scripts/contrast_neighbors.py "$raw" neighbors
```

Import each of `shapes`, `adjacent` and `shifted` in a–f order using
the [scale chart settings](#does-image-size-change-the-contrast-pivot).
Use a separate catalogue photo for each arm. Fit q from the 196 patch
centres at x and y = 96 + 64i, i = 0 through 13, using Monochrome
Contrast −100 and the matching reset. Each chart has 30 bright 8 × 8
cells in the upper margin of the 1024 × 1024 default crop. Coordinates
below count cells from the top left of the crop, starting at zero.

| Arm | Shapes | q (EV) | Adjacent | q (EV) | Shift from adjacent | q (EV) |
| --- | --- | ---: | --- | ---: | --- | ---: |
| a | 1 × 30 | 3.37566 | Horizontal | 3.37554 | a left one | 3.37554 |
| b | 2 × 15 | 3.37716 | Vertical | 3.37553 | b down one | 3.37553 |
| c | 5 × 6 | 3.37608 | Down right | 3.37390 | c left one | 3.37390 |
| d | 30 singles | 2.81074 | Down left | 2.81075 | d left one | 2.81073 |
| e | 3 × 10 | 3.37724 | Horizontal, one-cell gap | 2.81072 | c left one and down one | 3.37391 |
| f | 15 horizontal pairs | 3.37551 | Vertical, one-cell gap | 2.81074 | d left one and down one | 2.81076 |

All 54 repeat pairs matched pixel for pixel. The 540 registration tiles
passed. The three comparisons below rule out any fixed additive weighting
of the bright cells followed by a monotone response in a common direction.

Let R₂, R₃ and R₄ be the sums of the weights in rows 2, 3 and 4 at
columns 6 + 8i for i = 0 through 14. Choose the sign so greater scores
mean greater q. In `adjacent`, a above d requires R₂ > R₃ and b above f
requires R₃ > R₄. In `shifted`, e above d requires R₄ > R₂. The other
bright cells cancel in each comparison. These inequalities cannot all
hold. A spatial operation before metering could explain the result.
The experiment does not establish its form or spatial extent.

#### How do repeated highlights and shadows affect Contrast?

On isolated 8 × 8 cells, a duplicate highlight and a duplicate shadow
have different effects. With 16,384 cells the bright endpoint followed
the second **distinct** level. At the dark end two equal cells counted
twice. Adjacent cells can behave differently as shown above.

Generate seven batches with the same Q3 metadata source.

```sh
.build/metrics-env/bin/python Scripts/contrast_ranks.py "$raw" ranks
```

Use the [scale chart settings](#does-image-size-change-the-contrast-pivot)
and measure each chart against its own reset. The 14 × 14 ruler starts
at half the remaining width and height, rounded down to a multiple of
eight pixels in the default crop. In `first` and `firstdark` keep the top
at 56 pixels. In `near` the ruler repeats into the side margins to give
the registration checks enough detail. Sample the centre of each patch.

| Batch | Cells per frame | Patch side (px) | Observed rank |
| --- | ---: | ---: | --- |
| `first`, `firstdark` | 14,336 / 14,976 / 15,104 | 56 | Second on both ends |
| `stairs`, `bottom` | 16,384 | 64 | Second on both ends |
| `near` | 24,992 / 25,000 / 25,004 | 64 | Third on both ends |
| `heights` | 39,999 / 40,000 / 40,001 | 96 | Fourth brightest |
| `ladder` | 50,000 | 96 | Fifth brightest |

For a check, average the green samples above black within each cell,
then take the mean m of their log₂ levels. With log₂ levels h and d at
the bright and dark ends, compare the measured q with
−log₂(0.18) − 2 + 4(h − m)/(h − d). Count distinct bright levels and
retain dark duplicates. In `ladder` a–d, use the ruler maximum as a
proxy once the three injected levels run out. Dividing the cell count
by 10,000 then rounding to the nearest integer fails at 24,992.
Rounding up fails at 40,001. The exact transition is unresolved.

On Classic 16.1, process 15.4, all 126 RGB16 repeat pairs matched and
1,170 registration tiles aligned. In `stairs` a–c, green levels
11,000, 11,000 and 8,000 predicted Monochrome q within 0.005 EV.
In `bottom` a–c, 256, 128 and 256 predicted it within 0.010 EV.
A separate Adobe Color Contrast −100 run on these six frames reproduced
all six Color resets exactly. The estimates for the two Looks differed
by less than 0.0002 EV. Repeating the green patterns on synthetic GR III
charts gave the same rank choices for Monochrome within 0.009 EV.
These bounds apply to the pivot on these neutral charts only.

#### Which columns count at the right edge?

Use a new directory and the same Q3 calibration source, catalogue, export
settings and three repeat pairs per file as in the size test above.

```sh
.build/metrics-env/bin/python Scripts/contrast_boundary.py "$q3" .build/contrast-boundary
```

Run the six-file batches `edge`, `half`, `border` and `tree` separately.
Call frames 001 through 006 A through F. Measure the Monochrome Contrast
pivot q on the same 196 centres in every file, including the wider charts.
In zero-based crop coordinates use x = 192 + 128i and y = 96 + 64j for
i and j from 0 through 13. In Classic 16.1 build 202612111216, process 15.4,
all 72 repeat pairs matched and all 432 registration tiles aligned.

The first three batches vary a narrow dark stripe in the final columns
after a fixed 2048-pixel ruler. With 16-pixel blocks the last six columns
had little effect, but eight counted. Neither reflecting the entire edge
nor rounding to eight pixels and extending the last column explained
both stripe placements in `border`. Moving two dark columns outwards
raised q by 0.36409 EV with ten columns left (B minus A), but only
0.00340 EV with twelve left (D minus C).

One rule fit all 24 differences in those batches within 0.009 EV.
At each halving step j, round the original width divided by 2^j to the
nearest integer, rounding ties up. Average adjacent pairs. Drop the last
input column or duplicate it if needed to reach that output width.

For the forecasts we subtracted black (512), applied As Shot gains and
used directional green interpolation, averaging tied directions. We
interpolated red and blue as differences from green, then floored each
channel at zero. Project these camera channels with weights
(0.19285729, 0.65454230, 0.15260137) to get signal S. Apply the pairing
rule in both dimensions to √(S + c), where c = 0.004 × 15871. Square each
block mean and subtract c. Use the negative log₂ of this result for e
in the percentile formula above. Use 16 × 16 blocks for the first three
batches and 32 × 32 for the last.

We then tested the rule at 32 pixels on `tree`, with the ruler repeated
across a 4096-pixel base. For 26 remaining columns this rule uses the
first 24 and counts the last eight of those twice. Moving the stripe from
columns 16 and 17 to 24 and 25 should raise q. Reflecting the remainder
to 32 columns predicts a fall.

| Tree difference | Remaining columns | Predicted Δq (EV) | Classic Δq (EV) |
| --- | ---: | ---: | ---: |
| B minus A | 22 | +0.37248 | +0.36580 |
| D minus C | 26 | +0.19158 | +0.18867 |
| F minus E | 28 | 0.00000 | +0.00167 |

Of nine boundary rules only this one passed the 0.025 EV limit on all
ten preselected differences (BA, CA, DA, DC, EA, FA, FE, EC, FD, ED,
first letter minus second). The largest miss was 0.00668 EV.
These charts constrain effective sample weights at one edge. Other
algorithms can give the same weights. They do not establish parity on
photographs, where lens geometry and highlight recovery also affect q.

#### Moving a dark strip through the crop

The green average misses two effects on a synthetic GR III mosaic. Position within an eight-pixel period matters on both axes. The two green positions in an RGGB cell also give different results.

```sh
.build/metrics-env/bin/python Scripts/black_strips.py .build/black-strips
```

Use a new directory. Import each group separately into SilvergrainReference in filename order. Keep the matching controls as separate catalogue photos. In Classic 16.1 build 202612111216, process 15.4, we used Adobe Standard, As Shot 5000/+13 and zero controls including sharpening and noise reduction. For each chart export full-size SDR ProPhoto RGB16 TIFFs in this order. Export Adobe Color twice at zero, then export Adobe Monochrome at zero, twice at Contrast −100, and again at zero. All 60 repeat pairs matched exactly. Check the nine registration tiles for each Monochrome edit. Compare within each group. A separate import of the same unshifted chart in an earlier experiment changed 1,885,460 Color pixels despite matching recorded settings.

Fit one q per chart by minimizing the Monochrome equation’s RMS error in D50 L\* at Contrast −100 over 0.75 to 5 EV. Use that chart’s zero as input. Sample the 252 patch centers at x = 520 + 48i and y = 568 + 48j, for i = 0…20 and j = 0…11, counting from zero in the 2000 × 1664 crop. For Color, count pixels with any changed channel in the 1008 × 576 rectangle starting at (496, 544).

| Shift in raw pixels | Vertical q (EV) | Horizontal q (EV) |
| ---: | ---: | ---: |
| 0 | 1.8021 | 1.8021 |
| 2 | 2.2358 | 2.2359 |
| 4 | 2.4502 | 2.4503 |
| 6 | 2.2439 | 2.2429 |
| 8 | 1.8020 | 1.8021 |

The first five files move the 8 × 48 black strip in a gray margin without changing any CFA histogram. File f shifts it down four and right four in the vertical group and down four only in the horizontal group. Both shared inputs between groups produced identical exports. Moving right four changed 553,112 of 580,608 central Color pixels. Moving right eight changed none. Among crop-aligned square means of side 2, 4, 8 and 16, only side 8 predicts both four-pixel jumps at the 0.01st percentile. Sort boxes from dark to light and take zero-based index floor(0.0001 × box count), the sixth of 52,000 for side 8. This tests spatial support. It does not establish an exact percentile or black correction.

In the channel group, files a through h set all sites, none, both greens, red and blue, red, blue, upper green and lower green respectively to black inside the unshifted strip. Changing only blue from the unmodified margin moved q from 2.7342 to 2.6809 EV while leaving all central Color pixels unchanged. The upper and lower greens gave 2.6318 and 2.5764 EV. An equal-weight average of the two greens would give equal values in both comparisons. These are controlled Develop measurements on synthetic inputs. Keep natural photos as an independent check.

#### Does the area outside the dark box matter?

Keep the test box fixed and move a brighter strip past its top or bottom edge.
This separates the effect of nearby pixels from the position of the box in the crop.

Use new directories for the charts and the [capture](#reuse-the-silvergrain-catalogue).
In Bash, set `lab` to the original reference run and prepare the 36 files in this order.

```bash
py=.build/metrics-env/bin/python
charts=.build/black-surround
next="$HOME/Pictures/SilvergrainTests/black-surround"
"$py" Scripts/black_strips.py --surround "$charts"
frames=()
for group in flat below0 above0 below2 above2 below4 above4 below8 above8; do
  for file in "$charts/$group"/{a,b,c,d}.dng; do
    frames+=(--frame "$file" 'Adobe Standard')
  done
done
"$py" Scripts/reference_capture.py "$next" --reuse-catalogue "$lab" \
  --lightroom 16.1 --process 15.4 "${frames[@]}"
```

The 36 mosaics share a neutral ramp and five black 8 × 8 boxes in the margin.
The test box begins at crop column 768, row 24. In each folder, `a` leaves it
unchanged, `b` sets it to black, and `c` and `d` set only the upper and lower
green sites respectively to black. The `flat` folder has no bright strip.
Compare `above0` with `below0`, then repeat for gaps of 2, 4 and 8 raw pixels.
Each pair moves the same 40 × 16 strip without changing any colour plane’s
histogram. At a gap of 8 the upper strip touches the crop boundary.

Run the generated script in SilvergrainReference. Compare the registered
Adobe Standard `neutral` exports at zero EV after checking that the `repeat`
exports match exactly. Keep the untouched imports separate.
Sample the 252 patch centres at crop coordinates (520 + 48i, 568 + 48j)
for i = 0…20 and j = 0…11. Count a centre once if any RGB16 channel differs
between matching files above and below. Check the two controls `a` and `b`
before interpreting a difference between the green sites. A mismatch in
either control can indicate a change in the global tone response.

In Classic 16.1 build 202612111216, process 15.4, the two-pixel gap
changed 219 of 252 centres for the lower green sites, by at most 23 RGB16
codes. Both controls and the upper green sites matched at all 252 centres.
All four pairs matched at both four and eight pixels. With no gap the unchanged
box control differed at 117 centres, so that comparison cannot isolate the
effect of the strip. A statistic confined to the test box cannot explain
the two-pixel result. The processing stage and the extent of the effect
on photographs remain open questions.

#### Testing the starting brightness on the R6

A separate experiment reduced both reset and Contrast errors on the
RF45mm F1.2 STM at f/1.2. It uses a linear Core Image render and the
lens’s illumination curve. The app does not apply this treatment.

Use [Photography Blog](https://www.photographyblog.com/reviews/canon_eos_r6_mark_iii_review)
ISO 100 files 03 and 06. We had studied their resets. We fixed the
prediction before capturing the edits. For each Look, export Contrast
0, −100, −50, +50, +100 and 0 in that order with the settings above.
The four Lightroom resets repeated exactly. Use the same batch throughout. An
older 03 Color reset differed at 5,303,524 pixels even with the same
numerical white balance.

1. On macOS 27.3, use the full upright 6960 × 4640 output of
   `CIRAWFilter` decoder 8 at 0 EV. Set boost, shadow bias, sharpness,
   noise reductions and local tone mapping to zero where supported.
   Disable gamut mapping and optional lens correction. Render Float32
   in extended linear sRGB.
2. Compute the radius from the pixel centre to (3480, 2320), divided
   by the crop half-diagonal. Multiply all channels by the interpolated
   lens illumination at this radius and by
   `(15871 / 13483) × 2^(0.26 − 0.50)`. The exposure constants are
   specific to this test. Use all 23 shading knots, including the
   running minimum correction in [the CR3 reader](../Zig/r6_lens.zig).
   This grid has no geometric warp. The reciprocal correction on a
   warped image uses a smaller range of source radii.
3. For Color convert to linear ProPhoto RGB with D50 adaptation.
   For Monochrome use linear sRGB luminance with weights
   (0.2126, 0.7152, 0.0722). Apply the
   [fitted Standard response](../Zig/profile_render.zig) by channel,
   then the power adjustment above with RAW estimates q = 2.03613 and
   1.74157 respectively. Apply the corresponding XMP point curve in
   sRGB transfer coordinates and encode ProPhoto RGB16. This
   approximation omits the Look tables.

Use every site on the stride-13 grid, without the final subsampling. All 16 Lightroom edits
aligned with their resets. The linear render also aligned with all
20 distinct exports. At `ac9e6bc`, RenderPairs used Standard and
Monochrome. It reported CameraProfile, ProcessVersion and AutoLateralCA
as unsupported. Require nine aligned tiles against the app reset
and Lightroom endpoint too. Both app modes failed at +100 on both files
and at +50 on 06. The ten remaining edits cover 1,913,520 sites.
Measure each change relative to its own reset.

| Matched edits | App | Experiment |
| --- | ---: | ---: |
| Mean output ΔE00 | 17.160 | 1.331 |
| Signed change RMS (L\*) | 11.667 | 0.351 |
| Output ΔE00 ≥10 (sites) | 1,397,305 | 19 |
| Reversals among 1,770,300 changes over 1 L\* | 82,296 | 353 |

Both frames came from one shoot. On frame 05 the same treatment
introduced five new reversals on Monochrome −100 and increased missed
changes from 688 to 1,483. Count a miss when Lightroom moves more
than 1 L\* and the prediction moves less than 0.25 L\*.

### Exposure through zero in Develop

At `a7474c2`, moving from −0.01 to 0 to +0.01 EV briefly replaced the RAW preview with a JPEG. The 512 px ZR Navigator also changed height from 342 to 341 pixels and back. Keep the 2048 px decoder active at zero, including for Before. A cold preview can take longer because it checks the digest and decodes the RAW. Grid and filmstrip keep the JPEG. Offline fallback frames retry the original on reconnect.

The table counts pixels that darkened by more than 2 encoded luminance levels out of 255 on either increasing step. Each denominator is the full 2048 px long-edge preview. This checks continuity inside Silvergrain. It does not measure Lightroom exposure agreement.

| Frame | Reversals before | Reversals after | Mean ΔE00 from −0.01 to 0 EV before | Mean ΔE00 from −0.01 to 0 EV after |
|---|---:|---:|---:|---:|
| Q3 A | 7.629% | 0.000% | 2.182 | 0.319 |
| Q3 B | 7.153% | 0.000% | 1.745 | 0.343 |
| ZR | 5.061% | 0.000% | 1.302 | 0.422 |

Compare sRGB previews with D65 Lab. Both nonzero previews were unchanged on each frame. These measurements use a different colour space and scale from the full-size ProPhoto comparisons.

### Check the preview border

A 3:2 RAW decoded with a 2048 px long edge covers 1365⅓ rows. In a 1366-row image the final sample centre lies beyond the source. Some Apple RAW decoders darken that partial row even when they report opaque alpha. Silvergrain extends the last complete row across the padding after orientation. This applies to the scaled RAW preview before caching. The embedded lens kernel samples inward at the boundary and returns its own result. Full-size decoding and exports are unchanged.

Compare the first sensor row against a full decode resized to 2048 px using the export path. Each value averages absolute differences across 2048 pixels and three RGB8 channels. The three public originals were also checked with all eight decoder orientation overrides. Only the affected edge changed in each of the 24 cases.

| Camera | Mean error before (levels) | Mean error after (levels) |
|---|---:|---:|
| EOS 5D Mark IV | 72.84 | 1.35 |
| GR III | 72.64 | 0.76 |
| α7 IV | 60.36 | 16.95 |

This fills the rounded edge with adjacent pixels. The α7 IV shows the remaining difference from full-resolution resampling. A separate 2049 px decode and resize reduced its edge error further but raised error across the rest of the image. To include reduced 5D Mark IV coverage, point `SILVERGRAIN_TEST_REDUCED_CR2` at a directory containing the 982 mRAW sample as `medium.CR2` and the 981 sRAW sample as `small.CR2` when running `Scripts/zig.sh test`. The check compares both previews with a full decode at the same output size.

### Check grain in cropped previews

Silvergrain anchors grain to the finished crop. A reduced decode uses the
ratio of decoded to native long edges as the minimum grain scale. The full
export keeps its original scale. The preview reduces the strength of grain
finer than a pixel to approximate the averaging that happens during export.

For each required camera, crop one public RAW to a centred square. Request a
2048 px Develop preview and export the original at the resulting square’s
width. Encode both with the same JPEG settings. Repeat with Grain Amount
at 0 and 50. Subtract the zero-grain green channel from the grain-on green
channel in each pair, then compare those differences at every pixel.
Report the mean of the seven frame RMSEs in 8-bit levels.

| Size | Roughness | Before | After |
|---:|---:|---:|---:|
| 25 | 50 | 6.37 | 2.57 |
| 0 | 0 | 10.21 | 5.62 |

This checks consistency between Silvergrain previews and exports. Lightroom
grain and Adobe profile accuracy need separate reference tests.

### Additional capture modes

For the 5D IV, the JPEG check also passed on [public archive](https://raw.pixls.us/) samples 980 (Dual Pixel RAW), 981 (sRAW) and 982 (mRAW). Sample 986 (multiple exposure) and the ZR High Efficiency★ sample failed. On both files `CIRAWFilter` reported zero native dimensions and returned no output. The standard 5D IV and lossless ZR controls returned full-size images. Recheck those two variants on each decoder change.

On macOS 27.3 the 5D IV mRAW and sRAW decoders offered no switches
for sharpening, luminance noise reduction or colour noise reduction.
Setting all three XMP amounts to zero produced exactly the same RGB16
pixels as omitting them on both files. Dual Pixel RAW offered all
three switches and its pixels changed. RenderPairs and the project
mirror report unavailable RAW overrides under `unsupported`. Positive
amounts still use the app's finishing filters. A supported switch
can already be at zero, so its availability alone cannot establish
a pixel change.

The [offline lens experiment](raw-profiles.md#compare-the-additional-cameras) registered the lossless ZR frame in all 77 regions. Keep that result separate from the app and from [DNG rescue](raw-profiles.md#recover-an-unsupported-mosaic) for the two rejected variants. The [demosaicing experiment](raw-profiles.md#compare-two-demosaicing-methods) compares two estimates of missing colour channels. The [untouched import experiment](raw-profiles.md#compare-untouched-import-detail) compares offline colour noise reduction and sharpening with the defaults. The [Q3 and R6 Mark III controls](raw-profiles.md#check-clipped-edges-and-automatic-black) track neutral and Adobe Color separately.

### Compare 5D Mark IV capture modes

We captured 27 full-size exports in Lightroom Classic 16.1, build
202612111216, process 15.4. Samples 980, 982 and 981 are different
exposures from one shoot. We used Silvergrain `cc97cfd` and kept
untouched import, Adobe Standard with controls at zero and Monochrome
with B&W Mix at zero separate. Every pair of app renders and each
corresponding Lightroom repeat matched in RGB16. All nine required
registration tiles aligned in every comparison.

| Mode | Native output | Mean ΔE00 | p95 ΔE00 | Linear Y SSIM |
| --- | --- | ---: | ---: | ---: |
| Dual Pixel | Untouched | 2.93070 | 4.92039 | 0.962811 |
| Dual Pixel | Neutral request | 2.79792 | 4.95829 | 0.988587 |
| Dual Pixel | Monochrome | 2.93055 | 5.04224 | 0.956060 |
| mRAW | Untouched | 1.57419 | 3.03845 | 0.989115 |
| mRAW | Neutral request | 1.21097 | 2.13000 | 0.998565 |
| mRAW | Monochrome | 1.84211 | 3.50813 | 0.977965 |
| sRAW | Untouched | 1.62839 | 3.25883 | 0.985656 |
| sRAW | Neutral request | 1.12932 | 1.94086 | 0.998830 |
| sRAW | Monochrome | 1.81441 | 3.69732 | 0.979099 |

On mRAW and sRAW the neutral requests and untouched exports were
identical within Silvergrain. Lightroom changed pixels between those
stages. Setting Saturation to −8 in Silvergrain reduced the neutral
mean to 1.03847 and 0.91602 respectively, but raised p95 against
both untouched references. We rejected the adjustment.

#### Reduced CR2 colour before profile replay

We tested a linear colour adjustment offline on the two reduced
neutral exports. We fitted on sampled mRAW neutral pixels and rounded
the coefficients. We already knew the sRAW results of an earlier
matrix trial. Both files are development controls. Use the following
rows on a column of linear ProPhoto RGB, then quantize once with
`prophoto.encode`. The rows preserve gray and stay within the RGB cube.

```text
0.92  0.04  0.04
0.04  0.92  0.04
0.03  0.00  0.97
```

For the two Looks, run [look_replay.py](../Scripts/look_replay.py)
on the original and adjusted TIFFs with the same measured response,
local profile and reference batch. Use `--monochrome` for Monochrome.
The replay omits +8 Clarity. Each row scores every pixel against
the repeated Lightroom target. For each Look the replay remains
fixed. Only the input colour differs.

| Mode | Target | Mean ΔE00 before | Mean ΔE00 after | p95 ΔE00 before | p95 ΔE00 after | Y SSIM before | Y SSIM after |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| mRAW | Neutral | 1.210969 | 0.898271 | 2.130005 | 1.782135 | 0.998565 | 0.998875 |
| mRAW | Adobe Color | 1.362340 | 0.984131 | 2.490670 | 2.110254 | 0.998738 | 0.999082 |
| mRAW | Adobe Monochrome | 0.820047 | 0.621641 | 2.256989 | 1.423799 | 0.996873 | 0.998033 |
| sRAW | Neutral | 1.129324 | 0.778050 | 1.940858 | 1.433954 | 0.998830 | 0.999010 |
| sRAW | Adobe Color | 1.304903 | 0.898882 | 2.143456 | 1.710255 | 0.998841 | 0.999040 |
| sRAW | Adobe Monochrome | 0.930500 | 0.703488 | 2.412823 | 1.450038 | 0.996811 | 0.997965 |

Two of six passed before adjustment and six of six after. The sRAW
neutral linear Y RMSE rose from 0.010553 to 0.010580. Both Adobe
Color comparisons lost chromatic edges. Misses rose from 86,511 to
104,242 of 1,844,000 strong target transitions on mRAW and from
2,641 to 3,469 of 2,056,930 on sRAW. For neutral pixels with app
C* ≥ 20 and hue from 60° up to 75°, mean ΔE00 rose from 1.681 to
2.470 on mRAW and from 2.119 to 2.969 on sRAW. We rejected the
change for app use. These results concern controlled replay only.

## Capture two baselines

Use the [comparison environment](lightroom-rendering.md#compare-with-lightroom-locally) and local Lightroom Classic on macOS. Choose a new directory. Set aside independent shoots before tuning. Include daylight, artificial and mixed light, skin tones, deep shadows, saturated highlights, straight edges and fine texture. Record the camera firmware, lens, profile file hash, OS build, GPU setting and shoot split locally. Keep the same source and rendering settings throughout each comparison. Exclude previously edited originals and inspect embedded settings, including DNG crops, masks, curves and HSL. The script verifies the listed controls only.

```sh
lab="$HOME/Pictures/SilvergrainTests/batch-01"
.build/metrics-env/bin/python Scripts/reference_capture.py "$lab" \
  --lightroom 16.1 --process 15.4 \
  --frame /path/to/q3.dng 'Adobe Standard v2' \
  --frame /path/to/canon.CR3 'Adobe Standard'
```

1. The command makes verified copies, a local manifest and a Lua script bound to one empty catalogue. Profiles above worked on the samples tested. Specify the actual profile available for each frame. For a synthetic check use the [Identity0 chart](raw-profiles.md#compare-baseline-exposure) and profile `SG Identity0`.
2. Put the generated `SilvergrainReference.lua` in `~/Library/Application Support/Adobe/Lightroom/Scripts/` without replacing other scripts. Use File → New Catalog and create **SilvergrainReference** inside the new run directory. After relaunch the expected path is `$lab/SilvergrainReference/SilvergrainReference.lrcat`. Keep XMP auto-write off, sync off, and record the Lightroom RAW defaults. Use Scripts → SilvergrainReference once. This is a developer script using [Lightroom Classic’s Lua SDK](https://developer.adobe.com/lightroom-classic/).
3. Wait for `complete`. Inspect `readback.tsv`, especially the profile, Look, process, WB and lens state. The script refuses other catalogues, existing captures and unexpected settings. On failure keep the partial evidence and use a fresh run. Keep the test catalogue open for the next batch. Keep references, logs and recipes private.
4. Run the scorer from the repository root. It generates separate XMP recipes in temporary storage, invokes RenderPairs on the copies and discards the candidates after scoring.

```sh
.build/metrics-env/bin/python Scripts/reference_run.py "$lab" > "$lab/report.json"
```

| Lightroom folder | Treatment | Validation |
| --- | --- | --- |
| imported, imported_repeat | Fresh import without applying settings | Same readback and identical pixels. Compare with Silvergrain's unedited import. |
| neutral | Specified camera profile, no named Look, As Shot WB, zeroed controls below | Compare with Silvergrain after importing the equivalent XMP. Report unsupported fields. |
| perturbed | Same controls with +1 EV | Require increased linear luminance over the common midrange. This tests the capture sequence. |
| repeat | Back to neutral | Require unchanged readback and exact neutral pixels. |
| look, look_repeat (optional) | Neutral controls retaining the imported Look or applying explicit Adobe Color with `--color` | Require matching controls, distinct output from neutral and two exact repeats. See [isolated Look replay](raw-profiles.md#isolate-an-enhanced-look). |
| mono, mono_repeat (optional) | Adobe Monochrome on the same base and As Shot WB | Require identical repeats, equal RGB channels and a change from neutral. See [paired SDR profiles](#check-adobe-color-and-adobe-monochrome-together). |

Controlled settings include exposure, contrast, highlights, shadows, whites, blacks, texture, clarity, dehaze, vibrance, saturation, sharpening amount, luminance and colour noise reduction, optional lens profile and auto lateral CA. Mandatory lens corrections can remain active. An unchanged unsupported setting is a gap even if the image score passes.

When reusing a reference, match the RAW digest, numeric Temperature and
Tint, and reset RGB16 pixels across runs. Two exports of the same edit
can match exactly even when a fresh import of the same file changes
the result.

In Lightroom Classic 16.1 build 202612111216, we imported fresh copies
of three public iPhone 18 Pro DNGs in four blocks. Blocks 1 and 4 went
straight to controlled Adobe Color. Blocks 2 and 3 exported the
untouched pair first. All 18 export pairs repeated exactly. Yet between
blocks 1 and 4, As Shot changed from 6050 K / +15 to 5350 K / +7 on Main
and from 5600 K / +15 to 5150 K / +7 on Ultra Wide. Mean ΔE00 reached
4.32 and 3.12 respectively over 48,771,072 pixels per image. Telephoto
matched across all four blocks. Both import-first blocks matched block 4
on all three files. Capture order alone did not predict the change.

For a saved full-size candidate from another renderer, check one pair independently.

```sh
.build/metrics-env/bin/python Scripts/reference_score.py candidate.tif \
  "$lab/neutral/Frame001.tif" "$lab/repeat/Frame001.tif"
```

### Score what the app exports

`Scripts/app_score.py` gives one fixed score for the app itself. It reads
a private manifest, renders each original through the app and compares
the result with its Lightroom pair. Use a TSV with this header, or a JSON
list with the same keys. Keep the manifest outside the repository.

| Column | Value |
| --- | --- |
| original | RAW file. Paths can be relative to the manifest. |
| reference, repeat | Lightroom TIFF and its second export |
| treatment | `import`, `neutral`, `color` or `mono`. These match the capture folders `imported`, `neutral`, `look` and `mono`. |
| camera | A model name from [camera_check.py](../Scripts/camera_check.py), such as `LEICA Q3` |

```sh
.build/metrics-env/bin/python Scripts/app_score.py "$lab/scores.tsv"
.build/metrics-env/bin/python Scripts/app_score.py "$lab/scores.tsv" --path matched
```

The default `--path apple` is what Develop and normal JPEG export use today.
That path has no Adobe Color, so `color` scores the neutral edit. `mono`
uses the app's own Monochrome. `--path matched` uses the profile TIFF export
from the File menu. It never falls back to Apple RAW. Originals it cannot
render are excluded, and so are neutral rows.

The report groups frames by camera and treatment. Each group's mean and p95
average the per-frame values. Exclusions are counted with a reason and never
count as passes. Frames appear by manifest row, starting at 1, with no file
names or paths. Exit codes match the scorer below.

Each original must be a RAW file whose own metadata names the listed camera.
A damaged file or a renderer crash excludes that row and scoring continues.
Renderer messages are hidden because they can contain paths. If every row
reports a renderer failure, run `Scripts/camera_check.py` on a public file
to see the build output.

On 26 December 2026 the [six public frames](#test-both-sdr-looks-from-app-neutral)
still passed 0/11 import and neutral comparisons at `61e2bdb`. All 11 scores
matched the values recorded in that section. The R6 Mark III import was
excluded again because its two Lightroom exports differ.

### Eligibility and targets

Use one uncompressed upright RGB16 ProPhoto TIFF per render with its original dimensions, embedded matrix profile and single gamma 461/256. Opaque alpha is allowed. Reject the ISO ROMM toe variant, embedded Camera Raw settings and any resizing, output sharpening or watermark. Capture settings enforce export options. File checks alone cannot prove whether a render was sharpened. The comparison renderer uses the reference ICC for the final conversion without an 8-bit or encoded sRGB intermediate.

- Compare nine unshifted tiles at full resolution. Every tile must be reliable with integer offset (0, 0). Report failures and check dense tiles separately for radial warps. A good tile score cannot certify subpixel alignment. Never shift a candidate to improve its colour score.
- For eligible pairs, score every pixel. Proposed per-frame gates are **mean ΔE00 < 1**, **p95 ΔE00 < 3** in D50 Lab and **linear Y SSIM > 0.99**. SSIM uses non-overlapping 8 × 8 windows, population moments and pixel-weighted partial edges. This differs from the historical sRGB JPEG metric. Exact p95 uses eight bytes of temporary storage per pixel.
- Also inspect linear Y RMSE, any-channel black and white endpoints, their disagreement rates and detail at 100%. A metric pass alone cannot establish profile support or recover clipped texture.
- `metrics.delta_e_00_ge_3` counts pixels with ΔE00 ≥ 3. Check whether the weighted lightness term or the combined chroma and hue error reaches 3 on its own. Include the rotation term in the colour error. The four counts are mutually exclusive. `lightness_only` and `colour_only` mean just that component reaches 3, `both` means each does, and `combined_only` means neither does. These counts help locate large errors. The exact percentile still determines the p95 result.
- For eligible frames, `endpoint_channels.low` and `endpoint_channels.high` count pixels in 4×4 tables. Rows give the number of candidate channels at the endpoint from 0 to 3. Columns give the reference count. For example, `high[1][3]` counts single-channel clips where Lightroom rendered pure white. These count as agreement in the any-channel rate.
- In `metrics.low` and `metrics.high`, `candidate_only_rgb` and `reference_only_rgb` count unmatched channels in red, green, blue order. If only red clips to white in the candidate and only blue clips in Lightroom, `high[1][1]` records a pixel with matching counts. The new arrays record one extra red clip and one missing blue clip. Neither affects the pass thresholds.
- Exit 0 means all measured rows meet the numerical targets, 1 indicates a miss, 2 indicates an invalid capture, failed render or ineligible comparison. Keep every exclusion in the denominator. A changed repeat invalidates that row. Reject whole runs with incorrect input hashes, settings or incomplete capture. Repeat across restarts and report instability before using results for optimisation.

## Reuse the Silvergrain catalogue

Keep the dedicated test catalogue open between batches. Keep its original run directory, generated script, manifest, completion marker and input copies. Store long-lived runs outside build cleanup directories. For the next batch choose a **new** output directory and pass the **original** run as `--reuse-catalogue`. Use the same Lightroom and process versions.

```sh
next="$HOME/Pictures/SilvergrainTests/batch-02"
.build/metrics-env/bin/python Scripts/reference_capture.py "$next" \
  --reuse-catalogue "$lab" --lightroom 16.1 --process 15.4 \
  --frame /path/to/another.dng 'Adobe Standard v2'
```

After the prior batch completes, replace only the previous test script in Lightroom’s Scripts folder with the new run’s copy. Leave the original script inside each run intact. Choose Scripts → SilvergrainReference again. The script checks the active catalogue path, imports fresh input copies and verifies their paths before applying settings. It refuses an existing input path. Run `reference_run.py` on the new folder. Keep all referenced inputs in place. A reused catalogue is a warm session. Test fresh catalogues and restarts separately.

## Check Adobe Color and Adobe Monochrome together

Use SDR exports and a locally installed Adobe Monochrome XMP. Set `base` to the original reference run, `pair` to a new directory, `raw` to an approved input and `ramp` to the [measured response](raw-profiles.md#isolate-an-enhanced-look) from the same Lightroom build. Use Adobe Standard v2 for the tested Q3 or Adobe Standard for the other tested bodies.

```sh
py=.build/metrics-env/bin/python
"$py" Scripts/reference_capture.py "$pair" --reuse-catalogue "$base" \
  --lightroom 16.1 --process 15.4 --frame "$raw" 'Adobe Standard' \
  --look-pair 'Adobe Color' --monochrome "$mono_xmp"
```

When the imported Look differs, add `--color "$color_xmp"` to the
command above. Use the installed Adobe Color XMP. The script exports
the untouched pair first, then sets the local profile for the controlled
colour pair. It checks the UUID, table, curve and colour treatment on
both exports. Replay requires the same XMP digest.

Run the generated script once as above. By default it retains Adobe Color for the first controlled pair, applies the local Monochrome parameters to the same copy, then clears the Look and treatment before the neutral exposure sequence. A name and UUID alone produced unchanged colour pixels on the GR III. The script checks the nested table identifier, all curve coordinates, both grayscale flags, Clarity +8 inside the Look and zero outside, and eight zero mixer values. Lightroom omits Vibrance and Saturation in monochrome. The validator expects those two controls to read back as `nil`. Keep the XMP, generated script, references and reports local.

For the [iPhone](raw-profiles.md#compare-both-iphone-profiles-at-1-ev),
[GR III](raw-profiles.md#compare-the-gr-iii-at-1-ev),
[Leica Q3](raw-profiles.md#compare-the-q3-at-1-ev),
[Nikon ZR](raw-profiles.md#compare-nikon-zr-at-1-ev),
[Sony α7 IV](raw-profiles.md#compare-sony-at-1-ev) or
[R6 Mark III](raw-profiles.md#check-both-r6-adobe-profiles-at-1-ev) +1 EV comparison,
create a separate run with `--look-plus-one`, `--look-pair 'Adobe Color'`,
`--color` and `--monochrome`. This changes only the two profile pairs.
The script resets Exposure before capturing the neutral sequence.
Validate this run with `reference_run.py --look-plus-one`. It checks
the four readbacks against the +1 EV neutral and verifies their repeat
pixels. Scoring still covers import and zero-exposure neutral. Keep
the following replay commands for zero-exposure captures.

After `complete`, measure the two profiles separately. The normal `reference_run.py` report still scores import and neutral only.

```sh
"$py" Scripts/look_replay.py "$pair" "$colour_xmp" "$ramp"
"$py" Scripts/look_replay.py "$pair" "$mono_xmp" "$ramp" --monochrome
"$py" Scripts/look_replay.py "$pair" "$mono_xmp" "$ramp" --monochrome --neutral "$sg_neutral"
```

The first two commands take Lightroom neutral pixels to isolate the Look. The third takes a separately rendered neutral ProPhoto RGB16 TIFF. Repeat `--neutral` once per frame in capture order. Replay rejects reused files and links to exports from the wrong frame or stage. Verify source, profile and geometry independently, including for copied files. The scorer checks the local Monochrome profile digest against the capture. It compares plain linear ProPhoto Y with Y after the HSV table, measured base tone and composite curve. Each output is quantised once at RGB16. This offline approximation omits the profile’s local Clarity adjustment. It does not enable these profiles in the app.

### Measure the change from neutral

A small absolute error can hide a missing Look. For example, on the
three [public iPhone frames](#compare-iphone-18-pro-linear-dngs),
Lightroom neutral itself passed all three Adobe Color comparisons.
Keep the absolute scores and measure how each renderer changed its
own neutral image.

Set `neutral`, `color` and `mono` to the candidate ProPhoto RGB16 exports
for the same controlled exposure. These examples use 0 EV. Use separate files for both runs of
each Lightroom reference. The three comparisons used for registration
are neutral against neutral, Look against Look and the two Lightroom
states against each other. Each needs nine reliable tiles at zero offset.

```sh
f=Frame001.tif
"$py" Scripts/look_effect.py \
  --neutral "$neutral" "$pair/neutral/$f" "$pair/repeat/$f" \
  --look "$color" "$pair/look/$f" "$pair/look_repeat/$f"
"$py" Scripts/look_effect.py --monochrome \
  --neutral "$neutral" "$pair/neutral/$f" "$pair/repeat/$f" \
  --look "$mono" "$pair/mono/$f" "$pair/mono_repeat/$f"
```

For a validated `--look-plus-one` capture, both candidates must also
use +1 EV. Use the `perturbed` neutral export from two separate captures
of the same frame. The ordinary `repeat` is at zero. The tool rejects
mixed exposures in the reference capture layout. With standalone TIFFs,
verify the settings yourself before comparing.

```sh
"$py" Scripts/look_effect.py --monochrome \
  --neutral "$neutral_plus" "$plus/perturbed/$f" "$pair/perturbed/$f" \
  --look "$mono_plus" "$plus/mono/$f" "$plus/mono_repeat/$f"
```

For Color, subtract the neutral D50 Lab vector from the rendered
vector at each pixel. For Monochrome, compare only L* changes and
require equal RGB channels in both Look outputs. The RMS error of
doing nothing is `unchanged_rms`. Compare it with `residual_rms`, the
RMS length of the difference between candidate and reference changes.
These are diagnostics in Lab or L* units. Run `reference_score.py`
separately for the absolute ΔE00 and SSIM thresholds.

The projection of the candidate change onto the reference, divided
by the squared reference length, gives `gain`. The cosine measures
direction across the full frame. Both use all pixels and return null
when their denominator is zero. For reference changes larger than
one unit, count negative dot products as reversed and candidate
changes below 0.25 units as missed. These counts can overlap.

| Rear camera | Color unchanged RMS | Color rendered RMS | Mono unchanged RMS | Mono rendered RMS |
| --- | ---: | ---: | ---: | ---: |
| Main | 1.8155 | 0.1789 | 3.3206 | 1.0586 |
| Ultra wide | 1.8025 | 0.2280 | 4.2759 | 0.7124 |
| Telephoto | 1.6809 | 0.1905 | 4.3386 | 0.9142 |

These are the [offline linear DNG renders](raw-profiles.md#render-an-iphone-18-pro-sdr-comparison)
at zero exposure adjustment. Each comparison used 48,771,072 pixels.
With the neutral fixed, the dark-colour adjustment removed all 4,231
reversals across 109,198,859 strong Adobe Color changes. Neither
version missed a strong change. These are the three calibration frames.
On Main, 609,171 of 38,367,485 strong Monochrome changes reversed
direction. The renderer omits the profile's +8 Clarity. Adding local
contrast with a 33 × 33 mean lowered RMS on all three frames, but
36 of 72 luminance gradient checks worsened. The renderer keeps
the original treatment.

### Compare the change from 0 to +1 EV

A correction can improve both finished images and still make the exposure
step less accurate. Compare two versions of the renderer against the same
repeated Lightroom exports. Use controlled As Shot SDR renders with the
same Look throughout. Keep untouched import and edited Develop tests separate.

To capture both exposures from the same catalogue photo, use a fresh
directory and the [reused test catalogue](#reuse-the-silvergrain-catalogue).
Use `Adobe Standard v2` for the tested Q3.

```sh
"$py" Scripts/reference_capture.py "$pair" --reuse-catalogue "$base" \
  --lightroom 16.1 --process 15.4 --frame "$raw" 'Adobe Standard' \
  --look-pair 'Adobe Color' --color "$color_xmp" --monochrome "$mono_xmp" --paired-look
```

Run `$pair/SilvergrainReference.lua` once. The script imports only the
`ev0` input copy. Each run retains its own verified copy of the RAW.
Both untouched import pairs precede all edits. Lightroom then exports
the two profiles at 0 EV and again at +1 EV, with a separate neutral
sequence for each. Wait for both `ev0/complete` and `ev1/complete`.
Validate `$pair/ev0` normally and `$pair/ev1` with `--look-plus-one`.
Use these directories as the two captures below. Score import repeats
separately. Add `--isolate-clarity` to capture Monochrome with Develop
Clarity at −8 twice at each exposure (`off` and `off_repeat`). Paired
runs exclude lens sweeps and the 0 EV-only hue chart.

To measure colour noise reduction, add `--isolate-color-noise` to a
capture with `--color`. Compare `look` (0) with `colour` (25) at the
same exposure. Both use Adobe Color with sharpening and luminance
noise reduction at zero. Validation checks `colour.tsv` against the
recorded controls and requires an exact `colour_repeat`. A flat field
can stay unchanged. Measure the effect separately from untouched
import, which can also include sharpening.

To separate sharpening from colour noise reduction, use
`--detail-grid` with `--look-pair 'Adobe Color'` and `--color`.
This includes the colour noise pair above. At each exposure the
script exports every combination twice and checks any reported
sharpening radius, detail, masking and colour noise detail and
smoothness settings for changes within the grid.

| Adobe Color export | Sharpening | Colour noise reduction |
| --- | ---: | ---: |
| `look` | 0 | 0 |
| `colour` | 0 | 25 |
| `sharp` | 40 | 0 |
| `both` | 40 | 25 |

Validate the readbacks and repeats before comparing aligned pixels.
Subtract `look` from `sharp` to measure sharpening alone. Subtract
`colour` from `both` to measure sharpening with noise reduction.
The difference between those two effects measures their interaction
in the chosen colour space. Keep `imported` separate even when its
two recorded amounts match `both`.

On Photography Blog R6 Mark III sample 32 in Classic 16.1 build
202612111216, process 15.4, all eight controlled repeat pairs matched.
Both untouched import repeats differed, at 136 and 152 pixels respectively.
Exclude them from the import comparison. At each pixel, subtract the
0 EV L\* from the +1 EV L\* separately for normal and cancelled
Monochrome. The two changes differed by 0.245311 L\* RMS across
32,294,400 pixels. Only one pixel differed by at least 3 L\*.
This measures the effect of cancelling Clarity on this frame.

Separate normal and `--look-plus-one` captures also work. Both
must record the selected XMP digest. For Adobe Color, supply `--color`
when preparing **both** captures. A zero-exposure run that records
only the Look name cannot establish that the profile versions match.

Each batch contains neutral exports at both exposures. For the selected
original the two `neutral` TIFFs must agree pixel for pixel across batches,
as must the two `perturbed` TIFFs. A mismatch exits with status 2 even
when the Looks repeat within each batch. Recapture the affected original
and recheck both exposures before comparing the renderers.

Supply the capture directories and one-based frame numbers. Here the
same original is frame 4 at zero and frame 5 at +1 EV. Give each
renderer’s two standalone ProPhoto RGB16 TIFFs in exposure order.
Verify the candidate settings and source yourself. The TIFFs alone
do not identify the RAW or exposure.

```sh
"$py" Scripts/exposure_response.py --monochrome \
  --zero "$pair" 4 --plus "$plus" 5 \
  --before "$old_zero" "$old_plus" \
  --after "$new_zero" "$new_plus"
```

For Adobe Color use `--color` instead of `--monochrome`. The command
validates both captures, checks the original, Lightroom version,
process, profile and white balance, and requires all nine registration
tiles to align in each comparison. Use separate files for the four
renders and keep them outside the capture directories.

To find usable references before rendering, give the matcher only the
completed private batches for the selected profile. Use `--color` for
Adobe Color. Each list can contain one or more directories.

```sh
"$py" Scripts/exposure_pairs.py --monochrome \
  --zero "$pair" "$older_zero" --plus "$plus" "$older_plus"
```

To test the gray projection before the profile’s local contrast, add
`--without-clarity` alongside `--monochrome` in **both** commands. Every
batch must include `--isolate-clarity` controls. The reports identify this
comparison with `"target": "off"`. Registration, same-exposure comparisons
and scoring use the repeated Monochrome exports with Develop Clarity at
−8. The ordinary Monochrome exports still have to pass capture validation.
When supplying native neutral renders, the measured profile effect also
uses the cancelled target. Recheck ordinary Monochrome separately before
drawing conclusions about the finished image.

Each `zero` and `plus` entry gives the one-based batch number within that
list and the one-based frame number. The report includes all combinations
for the same original. A match requires identical settings and profile,
identical neutral pixels across batches at **both** exposures, a brighter
Look at +1 EV and 36 aligned tiles across the two Look renders, the two
neutrals and each Look against its own neutral. Unmatched combinations
include a reason. Exit 1 means no match qualified. Invalid captures or
reused exports stop the check with exit 2.

Check `repeats.zero` and `repeats.plus` before choosing a pair. Each entry
compares two eligible renders of the selected Look at the **same** exposure
with matching RAW, profile, white balance, Lightroom build and process.
`first` and `second` use the same batch and frame numbering as the matches.
An empty list means there was no such comparison. `identical` requires
equal RGB16 pixels across the entire image.

Two captures can match both neutrals and agree on Adobe Color while
Adobe Monochrome differs. Check each Look separately. A difference does
not invalidate the individual captures or change the exit status. Keep
each import’s exposure pair together and report whether the result
holds for the alternate capture. Choose references before scoring and
count each original once. The response command rechecks the chosen pair
and the candidate renders. Untouched imports require their own repeat check.

For every pixel subtract the 0 EV L* from the +1 EV L* within each
pair. Compare each renderer’s change with Lightroom’s. The JSON reports
RMS and mean absolute error in L*, plus the counts of absolute errors
at least 3 L* (`ge3`) and at least 10 L* (`ge10`). A lower `ge3` can
hide more extreme errors, so an increase in either count fails the
comparison. Where the reference changes by more than 1 L* in either
direction, count opposite signs as reversed and changes smaller than
0.25 L* in magnitude as missed. Where Lightroom changes by less than
0.25 L* in magnitude (`flat`), count renderer changes larger than 1 L*
in magnitude as `spurious`. An increase in any count fails the comparison.
The counts can overlap.

Check `transitions` even when the totals tie. For each of `ge3`, `ge10`,
`reversed`, `missed` and `spurious`, `repaired` counts pixels that failed only before,
`introduced` counts pixels that failed only after and `persistent` counts
pixels that failed in both renders. Each test is counted separately.
The exit status still follows the aggregate metrics in `worse`.

To trace a new failure to an exposure, check `introduced_by`. For each
pixel that passes before and fails after, keep the Lightroom pair fixed
and change just one renderer output at a time. Test both combinations
against the same threshold.

| Field | Which single change reproduces the failure |
| --- | --- |
| `reset_only` | Replacing only the 0 EV render |
| `plus_only` | Replacing only the +1 EV render |
| `either` | Either replacement on its own |
| `both_required` | Neither replacement on its own |

The four counts sum to the `introduced` count under `transitions` for
that test. This breakdown covers the direct L* and chroma response,
including `neutral` when comparing two neutral pairs. It leaves the exit
status unchanged. The combinations locate a change in the output. They
cannot identify which processing step caused it.

In the [Q3 combined Adobe Color table experiment](raw-profiles.md#test-a-combined-adobe-color-table-on-the-q3),
85 new chroma reversals appeared across 2,704,268 paired samples from
eight photos. In `chroma.introduced_by.reversed`, `plus_only` accounted
for 80, `reset_only` for three and `both_required` for two. The `either`
count was zero. On Q8, start with the +1 EV render. Changing that
render alone reproduced 30 of the 31 new reversals.

Add `--gradients` to `exposure_response.py` to check how the selected
Look’s lightness response varies between neighbours. For each pixel,
subtract Lightroom’s signed L* change from the renderer’s signed change.
Take the difference of those errors across every horizontal and vertical
edge, counting each once. A uniform error cancels here, so keep the
pixel scores alongside the edge scores.

`gradients.edges` gives the denominator. `gradients.before` and
`gradients.after` report RMS in L* and the number of absolute differences
of at least 1 L* (`ge1`). `gradients.transitions.ge1` counts repaired,
introduced and persistent edges. A higher RMS or count adds
`gradients.rms` or `gradients.ge1` to `worse` and gives exit 1. The check
covers both Adobe Color and Adobe Monochrome. Chroma, neutral and
profile effect scores stay unchanged.

Use `--reset-gradients 8` to compare the Look at 0 EV independently of
the +1 EV render. A detail error present at both exposures can cancel in
the response. This check takes the difference of signed renderer minus
Lightroom L* errors between pixels eight places apart, without averaging.
Supply any positive integer lag smaller than both image dimensions.
For width W, height H and lag D the denominator is (W − D)H + W(H − D).
The `reset_gradients` report includes `lag` in pixels, RMS and transition
counts at 1 and 2 L* (`ge1`, `ge2`). A higher RMS or either higher count
gives exit 1. Combine with `--gradients` to check the adjacent response
in the same run.

A full-frame improvement can hide local detail loss. In `reset_gradients`,
`worst_ge2_tile` identifies the 128 × 128 tile with the largest positive
increase in `ge2` count. It gives the zero-based top-left pixel (`x`, `y`),
the number of pairs (`edges`) and the counts `before` and `after`. Assign
each pair to its left or top pixel even when it crosses a tile boundary.
Include partial tiles at the right and bottom. Ties use the first tile in
row order. The field is `null` if no tile worsens. Only full-frame scores
affect the exit status.

On one public GR III Adobe Monochrome pair, the change from `8af6697`
to `d124891` reduced `ge3` from 136,337 to 9,312 of 24 million pixels.
It repaired both errors of at least 10 L* but introduced 25 others.
Only `ge10` failed the direct exposure comparison at `6de2dd8`. On a
second pair, `ge3` fell from 11,808 to 6,436 and the same single error of at least
10 L* remained.

For Adobe Color, `chroma` separately compares the signed changes in
D50 a* and b*. Subtract Lightroom’s change vector from the renderer’s
before taking the Euclidean length. Use the same thresholds in a*b*
units. A negative dot product marks a reversal. Equal-channel RGB
has zero a* and b*. A blue cast can grow as L* error falls,
so a regression such as `chroma.ge3` fails the comparison on its own.

On a public Leica Q3 Adobe Color pair, extending the measured colour
slope past the green samples reduced chroma response errors of at least
10 units from 437 to 302 across 60,318,720 pixels. Of the 64,783 pixels
where Lightroom barely changed L*, two spurious responses persisted
and one appeared. At that pixel Lightroom changed by 0.0004 L* and the
renderer’s change rose from 0.9903 to 1.0548 L*. Only `spurious` failed.
We kept the original interpolation.

Append `--neutral "$neutral_zero" "$neutral_plus"` to compare both
Looks with one unchanged pair of native neutral renders. If the renderer
also changes neutral, pass the old pair to `--neutral` and the new pair to
`--after-neutral`.

```sh
"$py" Scripts/exposure_response.py --color \
  --zero "$pair" 4 --plus "$plus" 5 \
  --before "$old_zero" "$old_plus" --after "$new_zero" "$new_plus" \
  --neutral "$old_neutral_zero" "$old_neutral_plus" \
  --after-neutral "$new_neutral_zero" "$new_neutral_plus"
```

Use separate ProPhoto RGB16 files for every argument, even when the two
versions give identical pixels at 0 EV. Match the RAW, white balance and
camera profile, including Adobe Standard v2 on the Q3. Each neutral pair
must brighten at +1 EV and align with Lightroom and its corresponding
Look. With two pairs, `neutral` reports the change in L* and
`neutral.chroma` the change in a*b* from 0 to +1 EV against Lightroom’s
neutral change. A regression such as `neutral.chroma.reversed`
fails the comparison even if the Look improves. Repeat with `--monochrome`
and the two Monochrome pairs. A changed neutral can affect both profile
scores even when only one Look changed.

With `--neutral`, `effects.zero` and `effects.plus` also compare the
Look minus neutral at the corresponding exposure. For each renderer, `effects.response`
subtracts the 0 EV effect from the +1 EV effect, then compares the
result with Lightroom’s. This isolates changes in the profile from
errors already present in neutral. Monochrome uses signed L*. Adobe
Color uses Lab vectors, taking lengths after subtraction and counting
a negative dot product as a reversal. The thresholds above apply to
the magnitudes of these changes. For Adobe Color each effect also
reports signed L* under `lightness` and the a*b* vector under `chroma`.
Both are checked independently. For example, a smaller lightness error
can lower the combined Lab error while the colour shift reverses.
In that case `effects.response.chroma.reversed` in the top-level
`worse` array fails the comparison.

Exit 0 means no measure worsened, 1 lists regressions in `worse` and
2 excludes invalid or unregistered comparisons. Use the separate
[profile comparison](#measure-the-change-from-neutral) and absolute
frame scores as well. A shared bias can cancel in this test, and L*
alone does not measure colour accuracy.

### Seven-camera SDR exposure response

All 28 controlled exports passed the absolute checks at `97973da`.
Mean ΔE00 was below 1, p95 below 3 and linear Y SSIM above 0.99.
The signed response still differs from Lightroom. For example, on the
GR III Monochrome frame, 324,077 of 24 million pixels differed by
at least 3 L* in their change from 0 to +1 EV. Of those, 324,029
changed less than in Lightroom.

We used one public original per camera, full-resolution ProPhoto RGB16,
As Shot white balance, Adobe Standard (v2 on the Q3) and the two
named Adobe Looks. We recorded the same Look digest at both exposures.
Lightroom Classic 16.1 build 202612111216, process 15.4, repeated each
Look exactly within its batch. RenderPairs repeated each export exactly
and `196c1bf` reproduced all 28 outputs pixel for pixel. Each row
passed four nine-tile registration checks at zero displacement. Neutral
anchors at both exposures matched across the two selected batches.

The last two columns measure the error in the change in L* over all
pixels in each row. They have no separate pass threshold.

| Camera | Adobe profile | Pixels | Mean ΔE00 at 0 | Mean ΔE00 at +1 | p95 ΔE00 at 0 | p95 ΔE00 at +1 | Y SSIM at 0 | Y SSIM at +1 | Response RMS (L*) | Absolute response error ≥3 L* (pixels) |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Ricoh GR III | Color | 24,000,000 | 0.335429 | 0.448087 | 1.048710 | 1.433325 | 0.999534 | 0.999027 | 0.311307 | 144 |
| Ricoh GR III | Monochrome | 24,000,000 | 0.258283 | 0.359446 | 1.205727 | 1.455358 | 0.998387 | 0.996603 | 0.620265 | 324,077 |
| Canon EOS 5D Mark IV | Color | 30,105,600 | 0.541092 | 0.926276 | 1.385873 | 1.860691 | 0.998331 | 0.996083 | 0.910852 | 42 |
| Canon EOS 5D Mark IV | Monochrome | 30,105,600 | 0.640097 | 0.847999 | 1.772973 | 1.879750 | 0.995948 | 0.993943 | 0.870912 | 63,856 |
| Nikon ZR | Color | 24,385,536 | 0.704693 | 0.764447 | 2.309532 | 2.485189 | 0.999092 | 0.998730 | 0.194387 | 170 |
| Nikon ZR | Monochrome | 24,385,536 | 0.288089 | 0.364972 | 0.948513 | 1.125189 | 0.998269 | 0.997618 | 0.401899 | 1,693 |
| Sony α7 IV | Color | 32,741,376 | 0.815233 | 0.813778 | 2.098254 | 2.218219 | 0.998639 | 0.997825 | 0.333684 | 3,998 |
| Sony α7 IV | Monochrome | 32,741,376 | 0.519990 | 0.583767 | 1.247489 | 1.559451 | 0.996460 | 0.995223 | 0.354319 | 10,794 |
| iPhone 18 Pro | Color | 48,771,072 | 0.452338 | 0.624610 | 0.888457 | 1.186950 | 0.999437 | 0.999094 | 0.515384 | 0 |
| iPhone 18 Pro | Monochrome | 48,771,072 | 0.707399 | 0.733763 | 1.729422 | 1.488896 | 0.997728 | 0.996773 | 1.123415 | 1,682 |
| Leica Q3 | Color | 60,318,720 | 0.669822 | 0.691639 | 1.986696 | 2.156635 | 0.999591 | 0.999524 | 0.323704 | 276 |
| Leica Q3 | Monochrome | 60,318,720 | 0.442305 | 0.425953 | 1.369499 | 1.385248 | 0.997740 | 0.998014 | 0.527751 | 12,409 |
| Canon EOS R6 Mark III | Color | 32,294,400 | 0.739731 | 0.526356 | 1.348413 | 1.342239 | 0.997086 | 0.999116 | 0.576240 | 0 |
| Canon EOS R6 Mark III | Monochrome | 32,294,400 | 0.454286 | 0.354240 | 0.936198 | 0.895073 | 0.996830 | 0.997085 | 0.412742 | 6,775 |

Photography Blog samples were GR III 41, Q3 07 and EOS R6 Mark III 05
(original CR3). The EOS 5D Mark IV and Sony α7 IV used raw.pixls.us
983 and 6932 respectively. The Nikon ZR used dkamera 01 and the iPhone
18 Pro used Prophotos 226571 (main camera, linear DNG).

In the first pair of batches the GR III neutral anchors differed on
17,212,798 pixels at 0 EV and 16,738,709 at +1 EV. We repeated that
original alone in reverse exposure order. The new anchors matched.
The retry changed 16,594,434 Color and 12,226,101 Monochrome pixels
at 0 EV. Both +1 EV Looks stayed identical. The table uses the retry.

The R6 Mark III untouched import differed between repeats on 404 pixels
in one batch and 357 in the other. An older Sony +1 EV capture differed
on 4,936,567 Color and 1,855,583 Monochrome pixels. We excluded the
untouched imports and the older Sony capture. The comparison covers
controlled SDR profile exports only.

#### Separate the exposure change from the profile effect

We reran the same seven originals with `94e0d02`, including the GR III
retry. We rendered neutral, Adobe Color and Adobe Monochrome at both
exposures. All 28 Look renders matched the previous checkpoint pixel
for pixel. The [exposure test](#compare-the-change-from-0-to-1-ev) at
`b10ff22` used identical copies of each Look pair to check that a tie
stays a tie. All 17 registration comparisons per profile aligned on
nine tiles. This checks the scoring code on one original per camera.

The first two error columns compare the change in the finished image
with Lightroom’s change. The last two subtract each renderer’s own
neutral at both exposures first. Each column counts pixels across the
whole frame. Adobe Color uses Euclidean Lab distance for the profile
effect, so changes in hue and saturation count even at constant L*.

| Camera | Pixels per profile | Color ≥3 L* | Mono ≥3 L* | Color effect ≥3 ΔE76 | Mono effect ≥3 L* |
|---|---:|---:|---:|---:|---:|
| Canon EOS 5D Mark IV | 30,105,600 | 42 | 60,483 | 194,958 | 59,905 |
| Canon EOS R6 Mark III | 32,294,400 | 0 | 6,775 | 15,612 | 1,725 |
| iPhone 18 Pro | 48,771,072 | 0 | 1,682 | 489 | 1,077 |
| Leica Q3 | 60,318,720 | 276 | 12,409 | 1,822 | 4,000 |
| Nikon ZR | 24,385,536 | 170 | 1,693 | 2,461 | 249 |
| Ricoh GR III | 24,000,000 | 144 | 74,818 | 891 | 2,276 |
| Sony α7 IV | 32,741,376 | 3,998 | 10,794 | 1,577 | 3,565 |

To separate lightness errors, we also compared the L* component alone
for both profiles. At each pixel, the finished exposure error equals
the signed neutral error plus the signed error in the profile effect.
Of 4,630 Adobe Color pixels with at least 3 L* of exposure error, the
neutral term was larger in magnitude at 4,626. For Monochrome it was
larger at only 5,663 of 168,654. On this sample, check neutral first
for Color lightness and the profile conversion first for Monochrome.
The two terms can offset each other. These counts do not establish
the cause of either error or predict results on other scenes.

### Controlled Monochrome measurements

On 18 public exposures from six required bodies, plain luminance passed 0/18 and Monochrome replay passed 18/18. These are offline profile measurements. Keep them separate from app, import and Adobe Color scores. No public iPhone 18 Pro pair was available.

Lightroom Classic 16.1 build 202612111216, process 15.4. We compared grayscale placement on the GR III, ZR 5 and Q3 B, then kept it fixed for the other 15 frames. We regenerated the Silvergrain neutral TIFFs with `f292fb4` and matched the 18 earlier [profile experiment](raw-profiles.md) RGB16 pixel digests. We used those neutral renders for both methods with the replay from `e847afe`. The renderer used a measured Lightroom chart response and the reference ICC profile. The EOS 5D Mark IV retains its same-frame +0.35 EV estimate. These are calibrated comparisons. Each Monochrome pair repeated exactly within its batch. Every comparison passed all nine registration checks. The table covers 719,980,032 pixels per method, with one score per exposure.

| Frame | Pixels | Plain Y mean ΔE00 | Replay mean ΔE00 | Replay p95 ΔE00 | Replay Y SSIM | Result |
| --- | ---: | ---: | ---: | ---: | ---: | --- |
| GR III | 24,000,000 | 2.020 | 0.406 | 1.110 | 0.996357 | Pass |
| ZR 5 | 24,385,536 | 1.790 | 0.686 | 2.022 | 0.993187 | Pass |
| Q3 B | 60,318,720 | 1.511 | 0.597 | 2.113 | 0.995026 | Pass |
| EOS 5D Mark IV | 30,105,600 | 2.093 | 0.648 | 1.789 | 0.994961 | Pass |
| α7 IV | 32,741,376 | 1.955 | 0.555 | 1.345 | 0.996047 | Pass |
| EOS R6 Mark III A | 32,294,400 | 1.181 | 0.405 | 1.455 | 0.997371 | Pass |
| ZR 2 | 24,385,536 | 1.504 | 0.733 | 2.422 | 0.995025 | Pass |
| Q3 D | 60,318,720 | 1.366 | 0.580 | 2.188 | 0.995253 | Pass |
| Q3 E | 60,318,720 | 1.165 | 0.742 | 2.491 | 0.993269 | Pass |
| EOS R6 Mark III B | 32,294,400 | 2.078 | 0.710 | 1.390 | 0.994870 | Pass |
| ZR 0 | 24,385,536 | 1.805 | 0.540 | 1.575 | 0.995981 | Pass |
| Q3 A | 60,318,720 | 1.308 | 0.483 | 1.964 | 0.995643 | Pass |
| ZR 1 | 24,385,536 | 1.370 | 0.444 | 1.431 | 0.996659 | Pass |
| Q3 C | 60,318,720 | 1.560 | 0.508 | 1.643 | 0.996537 | Pass |
| ZR 3 | 24,385,536 | 1.271 | 0.666 | 2.009 | 0.994597 | Pass |
| Q3 F | 60,318,720 | 1.805 | 0.479 | 1.566 | 0.998166 | Pass |
| ZR 4 | 24,385,536 | 1.618 | 0.807 | 2.165 | 0.992919 | Pass |
| Q3 G | 60,318,720 | 1.530 | 0.447 | 1.111 | 0.997221 | Pass |

**Repeatability.** All 54 neutral, Adobe Color and Monochrome repeats matched exactly within the three scored batches. Comparing with earlier captures of the same RAWs, 15 of 18 neutral and 12 of 14 available Adobe Color exports matched pixel for pixel. The controlled differences affected the GR III, ZR 1 and ZR 2 despite unchanged recorded settings and zero displacement.

Across two batches the GR III changed at 4,436,313 of 24,000,000 Monochrome pixels by up to 36 RGB16 codes despite matching recorded controls and ICC bytes. Mean ΔE00 moved from 0.404 to 0.406. ZR 5 and Q3 B Monochrome exports matched across those batches. Only the untouched R6 Mark III imports failed their repeats in the three scored batches. They changed at 244 and 136 pixels respectively and remain excluded from import scoring.

**Clipping and detail.** Q3 E passed the numerical thresholds, yet Lightroom clipped 1,782,609 pixels to white (2.96%) and the replay clipped none. On 1,779,978 of those pixels Silvergrain neutral clipped exactly one channel. Lightroom neutral clipped all three channels on 1,683,401 of the target whites. Sampling every eighth target-white pixel, the same replay on Lightroom neutral reached white on 95.25% of the sample. This points to a difference in the upstream neutral render. In a separate native patch check, the Q3 D replay increased strong gradient reversals from 5,838 to 6,025 of 585,655 strong reference pairs compared with plain luminance. The numerical pass leaves clipping and local detail unresolved.

**Local contrast.** We screened a 4% lightness boost relative to a 48-pixel radius box mean on 409,600 native pixels per frame in the first six scenes. It improved mean ΔE00 but increased 5D Mark IV p95 from 1.634 to 1.665. Tapering the adjustment at endpoints and strong edges still increased that frame’s mean absolute gradient error by 1.06%. We rejected all three variants. The replay still omits Clarity +8.

### Check Q3 detail before Monochrome replay

Use the [colour detail filter](raw-profiles.md#check-colour-detail-on-controlled-q3-renders) once on each unsharpened Silvergrain Q3 neutral. Keep the original TIFF. For a single-frame capture, compare these two reports with the same installed profile and measured response.

```sh
"$py" Scripts/colour_detail.py "$sg_neutral" "$filtered"
"$py" Scripts/look_replay.py "$pair" "$mono_xmp" "$ramp" --monochrome --gradients --neutral "$sg_neutral"
"$py" Scripts/look_replay.py "$pair" "$mono_xmp" "$ramp" --monochrome --gradients --neutral "$filtered"
```

Compare `after` across reports. Within each report `before` is plain luminance. The optional `--gradients` flag adds [signed edge errors](raw-profiles.md#check-shadow-detail) to both scores for Adobe Color or Monochrome. The pass criteria stay the same.

On the seven Q3 exposures above, filtering the neutral with `ce5121d` improved every measure below on each frame. Both treatments passed all seven comparisons. Frame averages weight each exposure equally. The edge counts cover 844,351,088 horizontal and vertical pairs across 422,231,040 pixels per treatment.

| Measure | Original neutral | Filtered neutral |
| --- | ---: | ---: |
| Mean ΔE00 | 0.547857 | 0.545464 |
| Average frame p95 ΔE00 | 1.868182 | 1.859248 |
| Mean Y SSIM | 0.995873 | 0.995934 |
| Mean signed gradient MAE in linear Y | 0.00236528 | 0.00234227 |
| Reversed edges of 589,723,562 strong pairs | 5,490,440 | 5,433,657 |
| Missed edges of 589,723,562 strong pairs | 4,009,178 | 3,984,912 |
| Spurious edges of 88,412,394 flat pairs | 3,590,522 | 3,574,556 |

The black and white masks remained identical. Both replays missed all 1,784,813 reference whites. Gradient MAE improved in all 42 frame and luminance band combinations. In Q3 F, reversals rose from 104 to 105 of 12,102,397 strong pairs in the band from 1/64 to below 1/32 linear Y. The same filter increased mean ΔE00 on the 5D Mark IV and one R6 Mark III frame. We kept it optional.

A separate contrast trial used a 3×3 Gaussian against the 48-pixel radius mean with a taper for local variance and a correction for fine detail. Across the original 18 frames, mean ΔE00 fell from 0.5798 to 0.5261. Strong gradient reversals increased on six frames and a synthetic step from L\* 40 to 60 showed halos on both sides. We rejected that adjustment.

### Isolate the Clarity built into Adobe Monochrome

On two public RAWs, the profile’s +8 and the Develop slider’s +8 were interchangeable. In a separate Lightroom Classic 16.1 batch (build 202612111216, process 15.4), we changed only the Clarity values on fresh reference copies. The installed profile stayed unchanged. We checked both values in the Develop readback, kept the other Monochrome parameters and gray mixers fixed, exported each combination twice, then restored and repeated the normal profile. All within-run repeats and restorations matched pixel for pixel.

| Profile Clarity | Develop Clarity | RGB16 result on ZR 5 and α7 IV |
| ---: | ---: | --- |
| +8 | 0 | Normal Adobe Monochrome |
| 0 | +8 | Exact match to normal |
| 0 | 0 | Control without Clarity |
| +8 | −8 | Exact match to the control |

To isolate replay error, use the Lightroom neutral from the **same batch** and score the unchanged replay against both targets. Each comparison retained all nine registration tiles at zero displacement. The lower errors with Clarity cancelled measure how closely the table, curve and grayscale projection alone reproduce the control.

| Input | Pixels | Mean ΔE00 normal | Mean ΔE00 cancelled | p95 ΔE00 normal | p95 ΔE00 cancelled | Y SSIM normal | Y SSIM cancelled |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ZR 5 | 24,385,536 | 0.43933 | 0.08125 | 1.19502 | 0.28264 | 0.998084 | 0.999737 |
| α7 IV | 32,741,376 | 0.47694 | 0.20370 | 1.07079 | 0.60486 | 0.998135 | 0.999555 |

These are two additional captures of existing exposures. They do not change the 18-frame result. Relative to the earlier batch, the ZR 5 normal Monochrome export changed at 2,805,600 pixels by up to 36 RGB16 codes despite matching recorded controls, ICC and alignment. Its neutral and Adobe Color exports also changed. Its untouched import and all four α7 IV exports matched across batches.

A separate synthetic Develop check used linear DNGs with an identity tone curve at 2,048 and 4,096 pixels square. Each +8 export repeated exactly and returning the slider to zero restored the neutral pixels. At the 40 to 60 L\* step, the nearest samples shifted by −1.35 and +0.17 L\* at the smaller size and −1.33 and +0.20 L\* at the larger size. The response was asymmetric. On sine waves centred at L\* 50 with amplitude 4, +8 increased the standard deviation of lightness by 8.60% to 8.80% across periods of 4 to 256 pixels. These checks constrain the spatial response independently of the camera renders.

#### Measure Clarity separately from the profile

Add `--isolate-clarity` to the [paired capture](#check-adobe-color-and-adobe-monochrome-together)
with `--monochrome`. After the normal pair the script keeps the profile’s
+8, sets Develop Clarity to −8 and exports `off` and `off_repeat`. The
validator checks the slider, other recorded controls, grayscale channels,
matching repeats and a change from the normal pair. It rejects a flat
control if the adjustment changes no pixels. The following comparison
uses a validated capture at 0 EV and two offline renders of the same RAW.

```sh
f=Frame001.tif
"$py" Scripts/look_effect.py --monochrome \
  --neutral "$neutral" "$pair/neutral/$f" "$pair/repeat/$f" \
  --look "$mono" "$pair/mono/$f" "$pair/mono_repeat/$f" \
  --without-clarity "$pair/off/$f" "$pair/off_repeat/$f"
```

For +1 EV also pass `--look-plus-one` during capture and validation.
Use the two [matched +1 EV neutral references](#measure-the-change-from-neutral)
and both Monochrome pairs from the +1 EV run. Check the settings of
standalone TIFFs manually.

Compare each renderer’s Monochrome change from its own neutral in L\*.
Let E be Silvergrain’s change minus Lightroom’s cancelled change, and D
be Lightroom’s normal minus cancelled lightness. The normal error is
E − D. The `clarity` fields satisfy
`residual_rms² = base_rms² + change_rms² + cross_term`, where
`cross_term` is the mean of −2ED. Negative values indicate cancellation.
`reversed_with_reference_change` counts reversals after adding D to
Silvergrain’s change on the original strong reference mask. This uses
Lightroom pixels for diagnosis only.

On three public iPhone 18 Pro linear DNGs, each row covers 48,771,072
pixels. Lightroom Classic 16.1 build 202612111216, process 15.4.
At both exposures, moving +8 to Develop, cancelling it with −8 and
restoring the profile all matched their respective controls exactly.

| Rear camera | EV | Normal error RMS (L\*) | Cancelled error RMS (L\*) | Clarity RMS (L\*) | Cross term (L\*²) | Reversed pixels | Reversed with reference change |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Main | 0 | 1.0586 | 1.0320 | 0.9124 | -0.7769 | 609,171 | 68,797 |
| Main | +1 | 1.0270 | 1.3564 | 0.9893 | -1.7639 | 742,291 | 181,517 |
| Ultra wide | 0 | 0.7124 | 0.6946 | 0.6568 | -0.4062 | 85,251 | 10,595 |
| Ultra wide | +1 | 1.0069 | 1.2100 | 0.7912 | -1.0763 | 352,108 | 55,032 |
| Telephoto | 0 | 0.9142 | 0.6943 | 0.6101 | -0.0185 | 112,031 | 56,110 |
| Telephoto | +1 | 1.1180 | 0.6450 | 0.8047 | 0.1863 | 32,680 | 15,839 |

Both exposures use the [gain-dependent neutral shoulder](raw-profiles.md#render-an-iphone-18-pro-sdr-comparison)
and unchanged Monochrome renders. Adding the exact reference change
would reduce reversals in every row but raise RMS error on Main and
Ultra wide at +1 EV. Compared with the old neutral, this diagnostic
increased +1 EV telephoto reversals after adding the reference change from
15,716 to 15,839. The desktop renderer does not use this correction.

#### Check the spatial reach of Monochrome Clarity

A local filter using only a 207 × 207 window of the cancelled image
cannot reproduce the normal result on these four synthetic GR III charts.
Lightroom Classic 16.1 build 202612111216, process 15.4, rendered them at
0 EV with Adobe Standard, As Shot 6150 K and tint +10. At zero-based
(x, y) = (1507, 1560), the entire centred window matched across all four
charts in the cropped mosaic, neutral, +1 EV neutral, Adobe Color and
cancelled Monochrome. Normal Monochrome differed. All repeats matched.

| Surround left of the falling step | Surround right | Cancelled RGB16 code | Normal RGB16 code |
| --- | --- | ---: | ---: |
| Bright | Dark | 8936 | 8617 |
| Dark | Bright | 8936 | 8583 |
| Bright | Bright | 8936 | 8455 |
| Dark | Dark | 8936 | 8634 |

Each code is one channel of a grayscale ProPhoto TIFF. The comparison
requires a wider neighbourhood or information from elsewhere in the
image. It does not establish a filter radius or identify the algorithm.

A single tone curve for the whole image also misses a difference within
one frame. In the third chart, the 185 × 185 windows centred at (404, 1560)
and (1596, 1560) matched in the mosaic, neutral, Adobe Color and cancelled
Monochrome. Both cancelled centres read 8936. Normal Monochrome gave
8653 and 8452. Swapping the surrounds in the fourth chart swapped the
two results exactly.

To repeat the layout, use a 2000 × 1664 visible RGGB mosaic with black
64 and white 16312. Divide it into eight horizontal bands of 208 rows
and two equal columns. Centre a rising step in the left column and a
falling step in the right. Use RGB sensor codes (491, 1364, 922) for
bright, (91, 145, 118) for dark in the top four bands and (304, 795, 546)
for dark in the bottom four. Keep 32, 48, 96 and 192 pixels on each side
of the step in successive bands, repeating the sequence in the lower half.
Fill the rest of each right cell as above and swap bright and dark in
the left cell’s surround. Set the first and last 48 pixels of each cell
to black. This preserves each row’s histogram across the four charts.
Without the black strips the neutral levels differed, invalidating that
comparison. Check the cancelled pixels before attributing a difference
to Clarity.

#### Compare identical neighbourhoods at two exposures

On two full-size synthetic GR III charts, a 559 × 559 window matched
between charts in the cropped mosaic and in Adobe Standard, Adobe Color
and cancelled Monochrome at both 0 and +1 EV. Normal Monochrome differed
at the centre at both exposures. At reset alone, the matching window
extended to 1993 × 1993 at another location. A renderer that uses only
these local inputs cannot reproduce both outputs. A global adjustment
could also explain a difference, so these sizes do not measure a filter
radius.

Lightroom Classic 16.1 build 202612111216, process 15.4, used As Shot
5350 K and tint +10. For the controlled SDR comparison, set Clarity
to 0 for normal Adobe Monochrome and −8 for cancelled Monochrome.
All 20 repeats matched exactly. The 12 registration comparisons per
chart each gave nine reliable zero shifts. Coordinates
are zero-based in the 6000 × 4000 export. Codes are one ProPhoto RGB16
channel of the grayscale output.

| Window | Centre (x, y) | EV | Cancelled A and B | Normal A | Normal B |
| --- | --- | ---: | ---: | ---: | ---: |
| 559 × 559 | (385, 3720) | 0 | 12954 | 12962 | 12972 |
| 559 × 559 | (385, 3720) | +1 | 25176 | 25187 | 25203 |
| 319 × 319 | (2287, 1999) | 0 | 12954 | 12972 | 12929 |
| 319 × 319 | (2287, 1999) | +1 | 25176 | 25203 | 25130 |
| 1993 × 1993 | (4000, 2849) | 0 | 12954 | 12958 | 12950 |

The 559-pixel square touches the bottom edge. The 319-pixel square
checks the same result in the interior. The 1993-pixel square fails
the +1 EV Standard comparison. Check every channel throughout each
window before comparing centre codes.

To repeat the layout, use ISO 320, AsShotNeutral (256/721, 1, 256/424)
and BaselineExposure 31981/65536 EV. Use a 6112 × 4064 RGGB mosaic
with black 128, white 16249 and crop origin (68, 40). Fill the active
area of 6020 × 4024 pixels at (58, 28) with (332, 703, 475) and leave the margins black. Centre
1792 × 1280 rectangles at crop x = 1000, 3000, 5000 and y = 1200, 2800.
Fill each with (638, 1565, 996). Number them 1 through 6 in row order.
In chart A, paint the right half of 1 and the left halves of 3 and 5
with (2005, 5415, 3320). In chart B, paint the right halves of 2 and 6
and the left half of 4 with those codes. Each Bayer position retains its histogram.

For registration, centre marks at each combination of x = 900, 3000,
5100 and y = 496, 2000, 3504. Read the SHA-256 digest of the ASCII
string `sg202-{x}-{y}` with decimal coordinates as eight rows of 32 bits,
most significant bit first within each byte. Paint each set bit as an
8 × 12 block of the high codes. Leave the other bits at the surround
level.

#### Change distant stripe widths at a fixed histogram

On synthetic Leica Q3 mosaics, changing the width of distant stripes
changed the strength of Monochrome Clarity across a fixed dark patch.
The closest changed row was 457 pixels from the patch. The sample
histogram of each Bayer plane stayed identical. A local filter with
a radius of 456 pixels and those four histograms would receive the same
inputs for all three patches.

Use a Q3 DNG for camera identity and calibration and a new output directory.
The generator reads no source pixels.

```sh
.build/metrics-env/bin/python Scripts/mono_surround.py "$q3" .build/mono-surround
```

Run a [paired capture](#check-adobe-color-and-adobe-monochrome-together)
with `--isolate-clarity` on `q8.dng`, `q16.dng` and `q128.dng` in that order.
Use Adobe Standard v2, As Shot (5450 K, tint +14), SDR at 0 EV.
In Lightroom Classic 16.1 build 202612111216, process 15.4, all 15 repeat
pairs matched exactly. In the 1024 × 1024 default crop, take columns
128 through 895 and rows 160 through 223, counting from zero. Across
the three inputs, every RGB16 pixel in this region matched for each of
Standard, Standard at +1 EV, Adobe Color and cancelled Monochrome.
Normal Monochrome changed at all 49,152 pixels in each comparison to q8.

For each Monochrome export convert ProPhoto RGB16 to D50 L\* and average
the 64 rows. The patch contains 12 cycles of a 64-pixel wave. Divide
the complex Fourier coefficient at bin 12 of the normal row by that of
its own cancelled row and take the real part. The mean shift is the
average normal minus cancelled L\* over the patch.

| Distant dark stripe width (px) | Wave gain | Mean shift (L\*) |
| ---: | ---: | ---: |
| 8 | 1.007338 | −0.003969 |
| 16 | 1.603215 | −0.754560 |
| 128 | 1.219647 | −0.542842 |

The strongest response occurred at the intermediate width. This rules
out a monotone dependence on the number of distant edges for this test.
It does not identify the filter or predict the size of the effect in a photograph.

#### Check the placement of a distant highlight

In this synthetic test, an 8 × 8 highlight changed normal Adobe Monochrome more than 600 pixels
away. Use the third chart above with both surrounds bright on the right.
Replace the visible square starting at (1204, 204) with sensor codes
(3268, 9813, 6496). Compare fresh copies with and without the highlight
in both orders. In rows 832 to 1663, the untouched import, neutral, +1 EV
neutral, Adobe Color and cancelled Monochrome matched exactly within the
batch. Normal Monochrome changed at 1,504,244 of 1,664,000 pixels, with
0.2723 L\* RMS difference. Each repeated copy within the batch agreed.
Do not combine separate imports without checking the controls again.

In another batch, move that square right by 0 to 16 pixels in steps
of two or down by 4 and 8 pixels. All five controls still matched across
the lower half. Horizontal shifts preserved every raw row histogram.
The six horizontal pairs separated by 8 or 16 pixels had 0.000355 to
0.001734 L\* RMS difference. All other 30 horizontal pairs had at least
0.003945. From the starting position, shifts of four pixels right and
down gave 0.1447 and 0.1448 respectively. No difference reached 1 L\*.

Preserve the full frame and sampling origin when testing a spatial
model. The horizontal response repeated approximately every eight pixels
here. We checked capture order in a separate batch with horizontal
offsets 8, 20, 6, 2, 14, 18, 16, 4, 10, 22, 12 and 0. Export only normal
and cancelled Monochrome twice per position. All 24 repeats matched.
The cancelled lower halves were identical. The 12 pairs separated by
8 or 16 pixels differed by at most 0.002173 L\* RMS in normal Monochrome.
All 54 other pairs differed by at least 0.003958. Grouping by every
fourth export position gave overlapping ranges. This test does not
identify the kernel or establish behaviour at other sizes.

#### Test whether cancelled Monochrome contains enough information

Two synthetic GR III LinearRaw inputs gave the same cancelled Monochrome
at all 3,328,000 pixels. Ordinary Adobe Monochrome differed at 1,983,973
pixels, with an RMS difference of 28.727 and a peak of 426 in 16-bit
ProPhoto codes. None of the differences reached 1 L\*. A deterministic
filter reading only the exported cancelled image cannot reproduce both
results. Internal precision and other inputs remain open questions.

Use a new input directory and a separate capture directory. Keep these
charts together in the specified order at 0 EV.

```sh
"$py" Scripts/mono_twins.py "$twins"
"$py" Scripts/reference_capture.py "$capture" --reuse-catalogue "$base" \
  --lightroom 16.1 --process 15.4 \
  --frame "$twins/edge.dng" 'Adobe Standard' \
  --frame "$twins/twin.dng" 'Adobe Standard' \
  --frame "$twins/positive.dng" 'Adobe Standard' \
  --look-pair 'Adobe Color' --color "$color_xmp" --monochrome "$mono_xmp" --isolate-clarity
```

Run the script in the dedicated catalogue and [check the Clarity
controls](#measure-clarity-separately-from-the-profile). Classic 16.1
build 202612111216 reported As Shot at 6150 K and tint +10. All 15
immediate repeat pairs matched. Compare the full RGB16 arrays in each
stage. Use zero-based positions in the 2000 × 1664 export.

The twin exchanges two 116 × 192 panels of different colours, preserving
every RGB triplet count. Exactly those 44,544 pixels changed in Adobe
Color. At (1918, 640), outside the panels, both cancelled exports read
24636. Ordinary Monochrome changed from 24650 to 25017. The positive
control brightens two panels of the twin by 10% above black. Compared
with the twin, all 44,544 brightened pixels changed in cancelled
Monochrome. Recheck cancelled equality whenever the layout changes.
Filling most of the chart with stripes of the same colours broke the
match.

### Measure Monochrome by hue before tone

The optional offline replay converts mapped RGB to gray before both tone
curves. The default computes linear Y after both curves. Neither method
adds Clarity. Use this comparison to separate errors in the grayscale
conversion from the missing local contrast.

Use the [paired capture setup](#check-adobe-color-and-adobe-monochrome-together).
Choose a new private DNG path and a separate capture folder for the
chart. Keep the chart at 0 EV even when the subject is at +1 EV.

```sh
"$py" Scripts/mono_response.py "$chart_dng"
"$py" Scripts/reference_capture.py "$chart" --reuse-catalogue "$base" \
  --lightroom 16.1 --process 15.4 --frame "$chart_dng" 'Silvergrain Linear Hue' \
  --look-pair 'Adobe Color' --color "$color_xmp" --monochrome "$mono_xmp" --isolate-clarity
```

Run the generated script in the dedicated catalogue. Capture the subject
separately with `--isolate-clarity`. Replay checks the chart DNG digest,
profile, Lightroom build, process and repeat controls. It uses only the
first band of the synthetic neutral and Clarity-cancelled images to fit
72 weights spaced five degrees apart. For each mapped pixel it interpolates
the weight by hue and applies it to the range between the lowest and
highest channel. Equal channels stay equal. Keep the profiles and captures
local. The report omits the weights.

```sh
"$py" Scripts/look_replay.py "$pair" "$mono_xmp" "$ramp" --monochrome \
  --gradients --without-clarity --hue-chart "$chart"
```

Omit `--hue-chart` for the existing projection and `--without-clarity` to
score against normal Monochrome. In each report `before` is plain neutral
Y. Compare `after` across runs. For a +1 EV subject capture add
`--look-plus-one` to replay as well. It reads the single +1 EV neutral
(`perturbed`) and the repeated +1 EV profile exports. Check the exposure
of any separately supplied neutral TIFFs.

We replayed the same Lightroom neutrals at 0 and +1 EV from the three
public iPhone 18 Pro scenes above. The scenes informed the experiment.
All nine registration tiles aligned for each comparison. Each target
covers 292,626,432 pixels and 585,168,192 horizontal and vertical pairs.
Mean ΔE00 weights the six renders equally. A reversal requires opposite
directions and absolute linear Y changes above 0.001 on both sides.

| Target | Mean ΔE00 after tone | Mean ΔE00 before tone | Strong reference pairs | Reversals after tone | Reversals before tone |
| --- | ---: | ---: | ---: | ---: | ---: |
| Clarity cancelled | 0.58522 | 0.12468 | 330,309,224 | 286,893 | 86 |
| Normal +8 | 0.60945 | 0.60395 | 332,466,212 | 290,344 | 2,473 |

The normal mean improved only on Telephoto. Main and Ultra Wide worsened
at both exposures. Saturated dark blues also remain a weakness on synthetic
controls. These results measure the Look on known neutral inputs. They
add no app, untouched import or camera passes.

#### Compare hue and detail against normal Monochrome

Add `--hue-detail` to the hue chart replay to test fine detail and broad
brightness separately. This mode requires the normal Lightroom +8 target.
It rejects `--without-clarity`. It changes the comparison baseline to
the ordinary Monochrome replay, including the table and point curve.

```sh
"$py" Scripts/look_replay.py "$pair" "$mono_xmp" "$ramp" --monochrome \
  --hue-chart "$chart" --hue-detail --gradients
```

Both candidates start from the same neutral. The trial applies the
[replay detail filter](#limit-fine-detail-on-monochrome-replays) to
the hue projection. In L\* it adds half the difference between ordinary
and hue replay after smoothing the difference twice with a 33 × 33 mean.
This retains fine detail from the hue projection and averages the two
brightness estimates over broader areas. The adjustment fades within
2,048 RGB16 levels of black or white and keeps the ordinary replay’s
endpoint masks. A hard cutoff produced false edges near clipped Q3
highlights. The filter approximates local contrast. It does not implement
Lightroom’s Clarity slider.

Use one `--neutral` per subject in capture order for Silvergrain inputs.
For +1 EV add `--look-plus-one` and supply matching +1 EV neutrals.
These are offline SDR comparisons on previously studied scenes. The
iPhone rows use six fixed-shoulder Silvergrain neutrals from three public
linear DNGs. See [the iPhone calibration input](#check-the-native-iphone-monochrome-baseline).
The other nine use Lightroom neutrals from the Q3, GR III, ZR, α7 IV,
EOS R6 Mark III and EOS 5D Mark IV. All nine registration tiles aligned
on each comparison. Each mean weights its frames equally.

| Neutral source | Frames | Mean ΔE00 before | Mean ΔE00 after | Strong Y pairs | Reversals before | Reversals after |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Silvergrain iPhone at 0 and +1 EV | 6 | 0.78330 | 0.54014 | 332,466,212 | 260,175 | 2,507 |
| Lightroom on six other bodies at 0 EV | 9 | 0.47556 | 0.35006 | 425,935,306 | 655,803 | 14,300 |

Mean and p95 ΔE00 fell on every frame, with fewer missed, spurious and
reversed Y gradients. Black and white endpoint masks stayed identical to
the baseline. Y SSIM improved on 14 frames. The exception was iPhone
Ultra Wide at 0 EV, down from 0.998256 to 0.998150. These frames helped
select the filter. Check independent scenes before considering a default
change.

#### Use native Monochrome as the replay baseline

To preserve the native render’s endpoint masks, supply a matching
`--mono-baseline` for each `--neutral`. Use the same source, crop and
exposure for both. Supply both lists in capture order. The native
Monochrome render replaces the ordinary replay in the broad brightness
adjustment and in the before score. The projected hue and fine detail
still come from the neutral. For a single +1 EV capture, run

```sh
"$py" Scripts/look_replay.py "$pair" "$mono_xmp" "$ramp" --monochrome \
  --hue-chart "$chart" --hue-detail --look-plus-one --gradients \
  --neutral "$native_neutral" --mono-baseline "$native_mono"
```

Use separate Silvergrain renders. The comparison rejects linked files
from the reference set and recognised Lightroom capture paths. Detached
copies carry no reliable exposure or provenance information. Verify
their sources independently.

We used the [native Q3 SDR comparison](raw-profiles.md#compare-the-q3-at-1-ev) at +1 EV and
the normal Adobe Monochrome target. Five low-ISO originals matched
across both Lightroom captures. Each had 60,318,720 pixels. Means give
each frame equal weight. The p95 row averages five frame percentiles.

| Measure on the five repeatable Q3 frames | Native Monochrome | Hue and detail replay |
|---|---:|---:|
| Mean ΔE00 | 0.52060 | 0.37267 |
| Mean frame p95 ΔE00 | 1.62961 | 1.13580 |
| Mean Y SSIM | 0.996742 | 0.998257 |
| Pixels at ΔE00 ≥ 3 of 301,593,600 | 2,832,169 | 403,526 |
| Black mask disagreements (pixels) | 22,937 | 22,937 |
| White mask disagreements (pixels) | 54,377 | 54,377 |
| Reversed Look changes of 189,149,227 strong L\* changes | 4,157,346 | 1,566,872 |
| Reversed Y gradients of 460,588,912 strong pairs | 3,755,046 | 2,273,846 |

Mean and p95 ΔE00 fell and Y SSIM rose on all five frames. Each also
had fewer spurious, missed and reversed Y gradients. The other two
originals differed between Lightroom runs. Both improved on these
measures against each version separately. Keep them out of the table.
This offline test uses two Silvergrain renders, a measured neutral ramp
and a separate synthetic hue calibration. It omits the profile’s +8
Clarity and leaves the native renderer and desktop app unchanged.

#### Check the native iPhone Monochrome baseline

For the iPhone hue and detail replay, use the fixed-shoulder neutral
that matches the Monochrome calibration. `Scripts/mono_render.py`
selects it automatically. To supply the input to `look_replay.py`
directly, use this command. For 0 EV omit only `--perturbed`.

```sh
Scripts/zig.sh render -- --iphone-sdr "$raw" "$dcp" mono-neutral.tif --mono-neutral --perturbed
```

At +1 EV, using the new Color control raised main-camera p95 ΔE00
from 1.234 to 1.256 and the count at ΔE00 ≥ 3 from 491 to 853.
For the [profile effect](#measure-the-change-from-neutral), keep using
the regular neutral at the matching exposure.

The [native iPhone Monochrome export](raw-profiles.md#check-iphone-monochrome-contrast)
now includes local contrast. For the calibrated replay, use the earlier
Monochrome projection below. Omit `--perturbed` at 0 EV.
`Scripts/mono_render.py` requests this input automatically and applies
its own detail pass once.

```sh
Scripts/zig.sh render -- --iphone-sdr "$raw" "$dcp" mono-source.tif "$mono_xmp" --replay-source --perturbed
```

Repeat the paired replay with `--iphone-sdr` neutral and Monochrome
renders from three public iPhone 18 Pro linear DNGs. Each rear camera
contributed one photo at 0 and +1 EV. All three photos came from the
same shoot. The twelve native input renders matched the earlier RGB16
controls exactly. Each of the six comparisons had 48,771,072 pixels.

| Measure across six comparisons | Native Monochrome | Hue and detail replay |
|---|---:|---:|
| Mean ΔE00 | 0.78315 | 0.54020 |
| Mean frame p95 ΔE00 | 1.75901 | 1.18176 |
| Pixels at ΔE00 ≥ 3 of 292,626,432 | 634,956 | 582 |
| Reversed Y gradients of 332,466,212 strong pairs | 261,365 | 2,508 |
| Mean Y SSIM | 0.996759 | 0.998035 |

Each comparison had lower mean and p95 ΔE00, fewer missed, spurious
and reversed Y gradients, and identical black and white masks.
Y SSIM improved on five. Ultra Wide at 0 EV fell from 0.998255 to
0.998150. A separate trial reduced shadow lightness by up to 0.5 L\*.
It recovered the Ultra Wide score but introduced 287 extra spurious
Y gradients on Main at 0 EV and three more reversals at +1 EV.
We rejected the shadow change. Keep the replay experimental.

#### Render a Monochrome TIFF from one RAW file

Use this offline SDR experiment with the [hue chart](#measure-monochrome-by-hue-before-tone)
and measured tone ramp from the same Lightroom release, process and build.
The subject needs no Lightroom export. Supply a matching local Adobe
Standard DCP for the GR III, EOS R6 Mark III, EOS 5D Mark IV, Nikon ZR, Sony ILCE-7M4
or iPhone rear module. Use
Adobe Standard v2 for the Q3. Use the calibration’s Adobe Monochrome XMP
and choose a new TIFF path.

Use a supported Q3, GR III or iPhone 18 Pro DNG, an upright lossless
Nikon ZR NEF at ISO 100, an upright full-size EOS 5D Mark IV CR2 at ISO 100
or an upright full-size Sony α7 IV ARW. For Sony
the script accepts lossless ISO 100 and compressed ARW2 at ISO 250. The [ISO 12800 calibration](raw-profiles.md#calibrate-an-offline-sony-monochrome-replay)
is a separate experiment.

For the [EOS R6 Mark III](#compare-monochrome-on-r6-mark-iii-files),
use a supported upright ISO 100 RAW CR3 or its lossless DNG conversion.

To build RenderPairs, run the neutral command for the
[EOS R6 Mark III](raw-profiles.md#export-a-controlled-r6-mark-iii-tiff),
[Q3](raw-profiles.md#render-a-q3-sdr-comparison),
[GR III](raw-profiles.md#render-a-gr-iii-sdr-comparison),
[EOS 5D Mark IV](raw-profiles.md#render-a-5d-mark-iv-sdr-comparison),
[Nikon ZR](raw-profiles.md#render-a-nikon-zr-sdr-comparison),
[α7 IV](raw-profiles.md#render-a-sony-sdr-comparison) or
[iPhone](raw-profiles.md#render-an-iphone-18-pro-sdr-comparison).
Choose a fresh destination for that neutral TIFF. The script below
renders its own inputs and needs a separate output path.

```sh
"$py" Scripts/mono_render.py "$raw" "$dcp" "$mono_xmp" "$output" \
  --renderer .build/release/RenderPairs --measured-tone "$ramp" --hue-chart "$chart"
```

Add `--perturbed` for +1 EV. Both native renders use that exposure.
The script keeps intermediate TIFFs in a temporary directory and writes
a grayscale ProPhoto RGB16 TIFF. The Q3, GR III, R6 Mark III and α7 IV use the
paired replay above. The iPhone 18 Pro linear DNG path also adjusts smooth
shadows. The [Nikon ZR](#compare-fine-detail-on-the-nikon-zr) keeps
its native contrast and adjusts fine detail. The [5D Mark IV](#compare-monochrome-on-eos-5d-mark-iv-files)
keeps native fine detail and adjusts broader tones. All seven approximate
the profile’s +8 Clarity. The app and import paths are unchanged.

On iPhone, the extra correction applies where the smoothed hue projection
exceeds native Monochrome by more than 0.5 L\*. Move halfway toward the
native estimate for the excess only. Use the same triangular filter for
local moments. Fade the correction from full at mean L\* 20 to zero at 40.
Also fade from full to zero as the square root of the summed variances
of hue lightness and the projection difference rises from 1 to 2 L\*.
This protects edges present in only one render.

We used the same three public photos to develop and measure the correction.
Each row compares 48,771,072 pixels against normal Lightroom Monochrome.
The before column uses paired replay without the extra shadow correction.

| Rear camera | EV | Mean ΔE00 before | Mean ΔE00 after | Y SSIM before | Y SSIM after |
|---|---:|---:|---:|---:|---:|
| Main | 0 | 0.600888 | 0.599948 | 0.998276 | 0.998282 |
| Main | +1 | 0.396096 | 0.396096 | 0.997998 | 0.997998 |
| Ultra Wide | 0 | 0.565823 | 0.534772 | 0.998150 | 0.998388 |
| Ultra Wide | +1 | 0.601353 | 0.601353 | 0.998469 | 0.998469 |
| Telephoto | 0 | 0.442189 | 0.442184 | 0.998349 | 0.998349 |
| Telephoto | +1 | 0.634842 | 0.634614 | 0.996970 | 0.996972 |

Mean frame p95 ΔE00 fell from 1.18176 to 1.16627. All six now beat
native Monochrome on mean, p95 and Y SSIM. Each retained the black and
white masks and pixel count at ΔE00 ≥ 3 of the paired replay. All
585,168,192 adjacent pairs kept their spurious, missed and reversed
gradient classifications. Extending the adjustment to L\* 45 reduced
mean error further but introduced one missed gradient and removed
another on Main. We kept the more conservative cutoff. A second public
shoot is still needed to test transfer.

For the Q3, `Scripts/mono_render.py` passes `--replay-source`
only to the [Monochrome command](raw-profiles.md#render-a-q3-sdr-comparison).
This keeps the native input used for calibration and the comparison
below. At +1 EV the switch precedes `--perturbed`. Both exposures
use the original input without the native local contrast pass.

For [R6 Mark III CR3s and converted DNGs](raw-profiles.md#export-a-controlled-r6-mark-iii-tiff),
the script also passes `--replay-source` for Monochrome at both exposures.
This bypasses native local contrast to avoid applying it twice.

For the [GR III](raw-profiles.md#render-a-gr-iii-sdr-comparison),
the script requests `--replay-source` for Monochrome at both exposures.
At +1 EV, put it before `--perturbed`. This keeps the native local
contrast pass out of the calibrated replay at ISO 320 to 500.

The Q3 check at 0 EV used seven public originals from two shoots at
ISO 100 to 250. All seven Lightroom pairs repeated exactly within one
run. Each covered 60,318,720 pixels. Keep these results separate from
the five cross-run matches at +1 EV above.

| Measure at 0 EV | Native Q3 Monochrome | Paired replay |
|---|---:|---:|
| Mean ΔE00 | 0.49797 | 0.34181 |
| Mean frame p95 ΔE00 | 1.53426 | 1.07756 |
| Mean Y SSIM | 0.997215 | 0.998556 |
| Pixels at ΔE00 ≥ 3 of 422,231,040 | 2,974,940 | 178,975 |
| Reversed Y gradients of 616,381,435 strong pairs | 3,587,172 | 2,187,165 |

Each frame improved on all five measures and retained its native black
and white masks. One photo accounted for 2,400,629 of the 2,795,965
fewer pixels at ΔE00 ≥ 3. The seven +1 EV outputs matched the earlier
paired replay pixel for pixel, including the two with drifting targets.

#### Compare the paired replay on the Ricoh GR III

We used the [34 public GR III files](raw-profiles.md#check-clockwise-gr-iii-portraits)
at ISO 100 to 500, including development files and similar scenes. The
replay used the Q3 method without fitting any new parameters. Both inputs
came from `--gr3-sdr`. Each comparison used 24 million pixels against
normal Adobe Monochrome in Lightroom Classic 16.1, process 15.4.
We compared the profile change from neutral at the same exposure.

| Measure across 34 files | Native 0 EV | Replay 0 EV | Native +1 EV | Replay +1 EV |
|---|---:|---:|---:|---:|
| Mean ΔE00 | 0.42698 | 0.31633 | 0.53170 | 0.39756 |
| Mean frame p95 ΔE00 | 1.40662 | 1.01976 | 1.59423 | 1.14043 |
| Mean Y SSIM | 0.996614 | 0.998103 | 0.995178 | 0.997182 |
| Pixels at ΔE00 ≥ 3 of 816,000,000 | 3,114,179 | 968,010 | 4,697,703 | 1,439,995 |
| Mean profile change error, RMS L\* | 0.77072 | 0.53645 | 0.87746 | 0.60029 |

All 68 comparisons improved on all five measures, with fewer missed,
spurious and reversed Y gradients and identical black and white masks.
At each exposure, five files had more pixels where the replay missed
a strong profile change. We counted a miss when Lightroom changed
lightness by more than 1 L\* and the replay changed it by less than
0.25 L\*. Keep this an offline option.

We required matching repeats for each Lightroom target and neutral.
All nine registration tiles aligned on every comparison. Where Lightroom
produced different Monochrome exports across runs, the table counts
one repeated version per file and exposure. Three additional Monochrome
versions also showed lower mean and p95 ΔE00 and higher Y SSIM. We
excluded them from the table so each file has equal weight.

#### Compare the paired replay on the Sony α7 IV

Use the same hue chart and tone ramp as the Q3 and GR III. The script
runs `--a7iv-sdr` twice with the same exposure, first for neutral and
then with the Adobe Monochrome Look and `--replay-source` before any
`--perturbed` flag. This keeps the original input at both exposures.
The native columns below use the original D50 result from that second
render. Replay input bypasses both the lossless hue blend and the
[compressed contrast pass](raw-profiles.md#render-a-sony-sdr-comparison). We compared both methods with controlled Lightroom
Classic 16.1 exports, build 202612111216, process 15.4. Neither method
uses a Lightroom export of the subject as input.

| ARW | Exposure | Frames | Mean ΔE00 native | Mean ΔE00 replay | Mean frame p95 native | Mean frame p95 replay | Y SSIM native | Y SSIM replay |
|---|---|---:|---:|---:|---:|---:|---:|---:|
| Lossless ISO 100 | 0 EV | 5 | 0.47516 | 0.36166 | 1.49499 | 1.15322 | 0.996506 | 0.997842 |
| Lossless ISO 100 | +1 EV | 4 | 0.51243 | 0.36809 | 1.46667 | 1.08739 | 0.996291 | 0.997786 |
| Compressed ISO 250 | 0 EV | 1 | 0.55331 | 0.38534 | 1.33550 | 1.03291 | 0.996091 | 0.997352 |
| Compressed ISO 250 | +1 EV | 1 | 0.61928 | 0.43477 | 1.65279 | 1.03060 | 0.994921 | 0.996151 |

Each frame contains 32,741,376 pixels. All 11 eligible comparisons improved
on the three measures above and on the RMS error in the profile's change
from neutral. Both methods already met the three full-frame thresholds
on this set. Pixels at ΔE00 ≥ 3 fell from 616,422 to 286,405 of 196,448,256
at 0 EV and from 634,809 to 269,232 of 163,706,880 at +1 EV.

Each comparison had fewer missed, reversed and spurious Y gradients overall,
with unchanged black and white masks. The compressed frame had 81 more
misses at 0 EV and 106 more at +1 EV in shadows below reference Y of
1/64. Across six brightness bands at pixel and 4×4 scales, 464 of 528
gradient checks improved, 49 tied and 15 worsened. In an 8×8 grid per
frame, mean ΔE00 increased in 100 of 704 regions. All 704 replay regions
stayed below 1, compared with 683 native regions.

We required matching repeats and zero displacement on all nine registration
tiles. One lossless +1 EV pair had an ambiguous tile and is excluded.
The compressed frame's neutral exports varied slightly across batches.
We measured each profile change against neutral from its own batch.
The Monochrome repeats matched exactly. These results cover six originals
and do not establish performance at other sensitivities.

#### Compare Monochrome on EOS 5D Mark IV files

Use the command above with a full-size, upright ISO 100 CR2. It reads the
primary image of a standard or Dual Pixel RAW. Both inputs use
`--5d4-sdr` at the requested exposure. Reduced RAW and high ISO files
are outside this comparison.

The ordinary paired replay softened detail and sometimes raised highlight
error. On dkamera 04 at 0 EV, Y RMSE rose from 0.00851 to 0.01521.
Instead, smooth the difference in L\* between the paired replay and native
Monochrome with a separable [1, 2, 1] / 4 filter. Reflect at the frame
edges. Add that difference to native L\*, fading to zero from 56 to 96
to preserve highlight detail. Also fade to zero from native grey code
2048 to black. Retain the native black and white masks. Y RMSE on that
frame fell to 0.00833.

We tested raw.pixls.us 983 and 980 and dkamera 01 to 05 at both exposures.
At +1 EV, Lightroom changed 4,488,807 pixels on dkamera 03 between batches,
so we excluded that comparison. We kept the settings fixed for
[seven further photographs](raw-profiles.md#check-seven-more-5d-mark-iv-files-at-iso-100)
at 0 EV. Each comparison covers 6,720 × 4,480 pixels. All 20 had exact
Monochrome repeats, passed all nine registration checks and met the
frame targets before and after. We averaged the scores within each set.

| Controlled SDR | Frames | Mean ΔE00 native | Replay | p95 ΔE00 native | Replay | Y SSIM native | Replay |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Initial 0 EV | 7 | 0.66807 | 0.51945 | 1.68963 | 1.34946 | 0.994764 | 0.996332 |
| Initial +1 EV | 6 | 0.77915 | 0.58513 | 2.00217 | 1.43608 | 0.993549 | 0.995572 |
| Additional 0 EV | 7 | 0.47773 | 0.38731 | 1.55065 | 1.26672 | 0.996358 | 0.997557 |

Every frame improved on all three scores, Y RMSE and the number of pixels
with ΔE00 ≥ 3. That count fell from 2,990,109 to 1,183,060 of 602,112,000.
Mean absolute Y gradient error and missed, reversed and spurious edges
fell on every frame at both native size and 4 × 4 pooling. Local losses
remain. Below Y 0.01, missed single-pixel transitions rose from 25,188
to 26,980 of 16,298,843 strong pairs. Holding shadows fixed through L\* 16
removed this increase but raised pooled gradient error on dkamera 05.

Only 17 comparisons also had a repeatable, aligned neutral reference.
Mean RMS error in the profile change fell from 0.951 to 0.767 L\*.
On Photography Blog 42, changes below 0.25 L\* in magnitude rose from
146,876 to 179,414 of 9,545,083 changes stronger than 1 L\* in Lightroom.
On that frame 160,432 pixels gained a change of at least 0.25 L\* in
the right direction and 3,116 lost one.

##### Share the 5D Mark IV neutral correction at +1 EV

For the [directional ISO 100 comparison](raw-profiles.md#compare-iso-100-5d-mark-iv-color-and-neutral-at-1-ev),
supply the CR2 probe executable as well as RenderPairs. Both read the same
original. The probe must report black levels of 512, 511, 511 and 512 in
RGGB order. Keep the local Adobe Standard DCP, Adobe Monochrome XMP,
synthetic tone ramp and hue chart from the paired replay.

```sh
.build/toolchain/bin/python-zig build-exe Zig/cr2_render.zig -OReleaseSafe -femit-bin=.build/cr2_render
"$py" Scripts/mono_render.py "$raw" "$dcp" "$mono_xmp" "$output" \
  --renderer .build/release/RenderPairs --measured-tone "$ramp" --hue-chart "$chart" \
  --perturbed --cr2-probe .build/cr2_render
```

The hue replay still uses native neutral. After detail recovery, add 75%
of the difference in L\* between corrected and native neutral. Limit the
change to six units and half the original lightness. Fade it to zero
between L\* 70 and 80. This keeps the transfer monotone for a fixed
neutral difference and preserves the replay’s black and white masks.
Omit `--cr2-probe` for the previous replay.

For both columns use the same corrected neutral when measuring the
[change from neutral](#measure-the-change-from-neutral). The six repeatable
+1 EV files above informed the fit. Of five further public CR2s already used
at 0 EV, only two repeated exactly in both +1 EV export orders. Only
one of those neutrals also matched an older export. All eight passed
the frame targets with either replay. All 72 required tiles aligned.
Five of 616 additional tiles were ambiguous.

| +1 EV Monochrome | Frames | Mean ΔE00 before | After | Mean p95 before | After | Mean profile RMS before (L\*) | After (L\*) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Initial | 6 | 0.58513 | 0.44287 | 1.43608 | 1.18704 | 0.97994 | 0.70127 |
| Additional | 2 | 0.53248 | 0.48846 | 1.98538 | 1.83402 | 1.06742 | 1.00984 |

Across 240,844,800 pixels, ΔE00 ≥ 3 fell from 1,162,525 to 845,915.
Of 154,626,879 strong Lightroom changes, reversals fell from 4,589,804
to 2,072,300 and suppressed changes from 3,762,141 to 1,782,174.
Whole-frame gradient errors improved on every file at both scales.
Below linear Y of 1/64, missed single-pixel edges rose from 70,305
to 71,491 of 17,966,139 strong pairs. The replay still has 2,715,131
extra whites. This offline experiment leaves import and the app unchanged.


#### Compare Monochrome on R6 Mark III files

Use the [same command](#render-a-monochrome-tiff-from-one-raw-file) for
a [supported original CR3](raw-profiles.md#compare-an-original-r6-mark-iii-cr3)
or its lossless Lightroom Classic DNG conversion. Both inputs now require
`--renderer`. The offline comparison no longer needs a separate LibRaw build.
RenderPairs produces neutral and Monochrome TIFFs with the same relative
interpolation and lens correction. Only neutral gets the extra Bayer detail
correction. The replay combines these two renders with the measured chart
response. It does not need a Lightroom TIFF of the subject.

On the 12 original controls at 0 EV, mean ΔE00 against Lightroom fell
from 0.33059 with the earlier DNG replay to 0.31994 with the native
inputs. Mean frame p95 fell from 0.90559 to 0.87680. Pixels at ΔE00 ≥ 3
fell from 261,603 to 216,409 across 387,532,800 pixels. Three frames
had more such pixels. The separate File menu export skips this replay.

#### Earlier R6 Mark III DNG experiment

The following measurements used the previous LibRaw conversion workflow.

On one 0 EV frame the usual paired replay darkened smooth shadows too
much. Mean ΔE00 rose from 0.541 to 0.583. We kept a quarter of the local
contrast darkening below hue L\* 20 and increased it linearly to full
strength at 40. Brightening, the broad brightness correction and the fade
near clipping are unchanged. Mean ΔE00 on that frame fell to 0.531.
The shadow error remained visible in the measurements. In smooth 8×8
blocks with Lightroom mean L\* below 40 and standard deviation below 1,
mean ΔE00 was 0.570 on native, 0.672 with the ordinary replay and 0.607
after the adjustment.

We used twelve public ISO 100 photographs for development and evaluation.
Each comparison covers 32,294,400 pixels at the original crop size.
At +1 EV one scene had an ambiguous registration tile and two different
Lightroom results across batches. We excluded it. Each included comparison
had identical repeated Lightroom pixels and passed all nine alignment
checks. The table averages the frame scores at each exposure.

| EV | Eligible | Mean ΔE00 native | Replay | Mean frame p95 native | Replay | Y SSIM native | Replay |
|---|---:|---:|---:|---:|---:|---:|---:|
| 0 | 12/12 | 0.42875 | 0.33059 | 1.17269 | 0.90559 | 0.996658 | 0.997937 |
| +1 | 11/12 | 0.50911 | 0.36712 | 1.44891 | 0.99669 | 0.994960 | 0.997310 |

All 23 passed before and after. Each improved on those three measures,
linear Y RMSE and RMS error in the change from neutral. Pixels at ΔE00
of 3 or more fell from 1,772,850 to 528,735 across 742,771,200 pixels.
The native black and white masks stayed unchanged.

Mean error rose in 59 of 1,472 regions on an 8×8 grid per frame.
One 0 EV frame missed 8,693 more strong changes from neutral, while
reversing 97,242 fewer. Whole-frame gradient error, misses, reversals
and false edges fell on every frame at pixel and 4×4 scales. Across
populated brightness bands, 952 of 1,056 checks improved, 98 tied and
six worsened. These results apply to controlled Develop comparisons.
Untouched imports and desktop rendering remain separate.

#### Compare fine detail on the Nikon ZR

The [native ZR Monochrome render](raw-profiles.md#check-local-contrast-on-zr-monochrome)
already applies local contrast at ISO 100. Applying the Q3 replay to
the ZR increased mean ΔE00 on 10 of 12 comparisons. Instead, subtract native
lightness from the hue projection of the neutral. Blur the difference
twice with a separable 1:2:1 kernel and transfer half of the remaining
fine detail. The replay also restores up to 5% of the native edge contrast,
with less gain in flat areas. Both corrections taper at strong edges
and where the two projections disagree. Only the native render sets the black and white
masks.

We used six public 24 MP NEFs from one lens at 0 and +1 EV, compared
with normal Adobe Monochrome in Lightroom Classic 16.1, process 15.4.
All six informed the settings. Each row averages six frame scores.

| EV | Render | Mean ΔE00 | Mean frame p95 ΔE00 | Y SSIM | Linear Y RMSE |
|---:|---|---:|---:|---:|---:|
| 0 | Native | 0.398113 | 1.206975 | 0.997577 | 0.006711 |
| 0 | Replay | 0.397166 | 1.204856 | 0.997633 | 0.006689 |
| +1 | Native | 0.384182 | 1.243039 | 0.997660 | 0.008505 |
| +1 | Replay | 0.383160 | 1.240553 | 0.997745 | 0.008472 |

All twelve passed before and after. The clearest gains were in fine
detail. Each frame had fewer missed, spurious and reversed Y gradients.
Across 427,279,386 strong pairs, misses fell from 2,371,276 to 2,198,589
and reversals from 4,554,930 to 4,403,135. Among 56,711,241 flat pairs,
spurious gradients fell from 2,314,576 to 2,191,235. On an 8 × 8 grid,
mean ΔE00 rose in 51 of 768 regions, by at most 0.00102.

All nine required and 77 supplementary tiles aligned per comparison.
The table counts the first batch once for the +1 EV frame that varied
across Lightroom runs. The other repeated version also improved on
all four measures. Across the five stable +1 EV frames, pooled RMS
error in the change from neutral fell from 0.586589 to 0.584394 L\*.
Test an independent shoot before considering a default change.

### Measure the isolated Monochrome detail response

We repeated the Clarity comparison on seven more public exposures from the GR III, EOS 5D Mark IV, EOS R6 Mark III, ZR and Q3. On all nine frames, moving +8 from the profile to Develop gave identical pixels. Cancelling it in Develop matched setting both values to zero. Both EOS R6 Mark III untouched imports changed between repeats, so we excluded those import pairs. The controlled exports repeated exactly.

Use a full-size grayscale ProPhoto RGB16 TIFF from the same run with both Clarity values at zero. Supply a new output path. Compare both TIFFs with the normal Adobe Monochrome export and its repeat.

```sh
"$py" Scripts/mono_detail.py "$off" "$trial"
"$py" Scripts/reference_score.py "$off" "$normal" "$repeat" --gradients
"$py" Scripts/reference_score.py "$trial" "$normal" "$repeat" --gradients
```

The offline experiment adjusts two fine bands in L\* and uses a local Laplacian pyramid for broader detail. It limits brightening on the broad bands and tapers the gain in highlights. The broadest scale depends on the short side. Cropping before the trial changes the result.

We chose the settings on six frames and froze them before testing ZR 2, Q3 E and EOS R6 Mark III B. Each column weights frames equally, including the average of individual frame percentiles.

| Measure | Six exploratory before | Six exploratory after | Three held out before | Three held out after |
| --- | ---: | ---: | ---: | ---: |
| Mean ΔE00 | 0.38040 | 0.29662 | 0.56656 | 0.47452 |
| Frame p95 ΔE00 | 1.10348 | 0.84465 | 1.81652 | 1.49461 |
| Y SSIM | 0.998695 | 0.999206 | 0.996927 | 0.997741 |
| Y RMSE | 0.006064 | 0.005579 | 0.010601 | 0.010016 |
| Signed gradient MAE in linear Y | 0.00060537 | 0.00049852 | 0.00136291 | 0.00124495 |

All five scores improved on every frame. Both versions already passed the score thresholds. All 81 registration tiles stayed at zero displacement and endpoint masks were unchanged across 320,844,288 pixels. Of 425,935,306 strong reference pairs, reversals fell from 11,664 to 10,333 and misses from 55,643 to 48,499. Of 79,309,716 flat pairs, spurious edges fell from 48,709 to 43,220. Some luminance bands regressed. Gradient MAE rose in 10 of 54 bands, all below Y = 1/32. Reversals rose in one band and spurious edges in two.

Keep this experiment separate from profile replay. Applying it after replay from the corresponding Lightroom neutrals increased reversals in eight of nine frames. After replay from six unsharpened Silvergrain neutrals, mean ΔE00 fell from 0.52975 to 0.44722 but reversals rose on every frame. The same trial increased reversals on Q3 E and F with the newer relative reconstruction, with and without the colour detail filter. It also raised mean ΔE00 on Q3 E. Only the standalone diagnostic applies this adjustment. These repeated exposures add no new camera passes.

#### Why the replay trial failed

We measured each horizontal and vertical neighbour pair once, taking the linear Y difference from left to right or top to bottom. The six unsharpened inputs were the GR III, EOS 5D Mark IV, EOS R6 Mark III A, α7 IV, ZR 5 and Q3 F neutrals from the [18-frame replay](#controlled-monochrome-measurements), before relative reconstruction or colour detail filtering. We held the normal Lightroom export fixed for each pair.

Of 266,843,924 strong reference edges, 3,899,990 were reversed before the trial and 3,938,534 after it. The trial removed 9,101 reversals and added 47,645. **Every added reversal already had the wrong sign.** Its magnitude crossed the 0.001 threshold during the adjustment. A check that only counts sign changes between the two candidate images would miss these errors.

To test whether the measured spatial response could help, we added the exact per-pixel Lightroom L\* difference between normal and cancelled Clarity to each original replay. We retained original pixels at existing or proposed RGB16 endpoints. Reversals fell to 3,664,274, with fewer on every frame. This diagnostic requires both reference exports. It cannot render a new exposure or qualify as a parity result.

#### Limit fine detail on Monochrome replays

Use `--replay` on a full-size, unsharpened [Silvergrain Monochrome replay](#controlled-monochrome-measurements) before adding Clarity. For each exposure use the normal Lightroom Monochrome export and repeat from the same Clarity comparison. Renders of the same original from another capture can differ even when the recorded settings match.

```sh
"$py" Scripts/mono_detail.py "$replay" "$trial" --replay
"$py" Scripts/reference_score.py "$replay" "$normal" "$repeat" --gradients
"$py" Scripts/reference_score.py "$trial" "$normal" "$repeat" --gradients
```

The replay variant reduces isolated lightness differences between adjacent pixels. It restores contrast at the next scale where the surrounding area shows texture. The filter estimates texture from two successive 3×3 binomial blurs of L\*. It limits each difference before blending so strong edges receive less smoothing. The original isolated Clarity experiment is unchanged.

We chose the settings on the six replays above and then tested EOS R6 Mark III B, Q3 E and ZR 2. The six frames cover 203,845,632 pixels and 407,620,848 neighbouring pairs. The other three cover 116,998,656 pixels and 233,959,776 pairs. Each frame has equal weight in the averages. The edge rows count pairs across each group.

| Measure | Six before | Six with replay filter | Three before | Three with replay filter |
| --- | ---: | ---: | ---: | ---: |
| Mean ΔE00 | 0.52975 | 0.44340 | 0.72796 | 0.65001 |
| Average frame p95 ΔE00 | 1.54830 | 1.29922 | 2.10102 | 1.85411 |
| Mean linear Y SSIM | 0.996013 | 0.996862 | 0.994393 | 0.995320 |
| Reversed edges | 3,899,990 | 3,833,650 | 2,571,454 | 2,547,060 |
| Spurious edges | 3,199,634 | 3,136,004 | 1,410,934 | 1,382,060 |
| Missed edges | 3,446,619 | 3,424,736 | 1,449,263 | 1,446,564 |

Reversed and spurious edges fell on all nine frames. Q3 E mean ΔE00 rose from 0.74204 to 0.76379 and ZR 2 missed 389 more edges. The isolated filter applied to those same six development replays missed fewer edges (3,373,811) but reversed more (3,938,534). Neither filter runs automatically.

On the seven public Q3 Monochrome outputs from the native RenderPairs diagnostic at `6b0578e`, the replay filter lowered average frame mean ΔE00 from 0.53478 to 0.48389. Spurious edges increased on five frames, from 3,138,492 to 3,149,702 in total. These repeated exposures add no camera passes. This trial changes neither the app nor the baseline scores.

#### Test local brightness and contrast on direct Monochrome renders

These tests use the earlier reconstruction, before the
[high ISO Monochrome change](#reconstruct-green-for-high-iso-q3-monochrome).
The ISO 8000 exposure Q6 from the [eight additional Q3 frames](raw-profiles.md#test-the-frozen-q3-replay-on-eight-new-frames)
passed both ΔE00 limits but missed the linear Y SSIM threshold of 0.99.
Even with a different brightness and contrast adjustment for every 8×8
window, its best possible SSIM was **0.985251**. This rules out one
nonnegative gain and a free offset per window as a complete fix. A nonlinear
curve, spatial filter or different sensor reconstruction can change
which details are present within a window.

Use the direct, unsharpened SDR Adobe Monochrome render that omits the
Look’s +8 Clarity. Compare it with the matching controlled Monochrome
export and repeat from Lightroom Classic 16.1, process 15.4.

```sh
"$py" Scripts/reference_score.py "$direct" "$normal" "$repeat" --gradients
"$py" Scripts/mono_tone.py --pair "$direct" "$normal" "$repeat"
```

The per-frame `local_affine_ssim_y_upper` field allows the output mean
to match Lightroom exactly. For source variance p, target variance q,
covariance z and C = 0.03², maximize
`(2gz + C) / (g²p + q + C)` over gains g ≥ 0. At positive covariance
the maximizing gain satisfies `g × p × SSIM = z`. Otherwise use zero
gain. Ignore clipping and rounding. Average these bounds by pixel count,
including partial windows. The result uses reference pixels and cannot
serve as a render score. It is independent of the common gray curve
bounds reported by the same tool.

Q6 contained 942,480 windows. Its original SSIM was 0.982768. Matching
each window mean alone raised it to 0.984173. The other seven frames
all passed without correction. Their upper bounds exceeded 0.9986.

We also tested a local contrast filter on 21 public exposures across
six required bodies. These included the seven earlier Q3 frames, GR III,
standard and Dual Pixel EOS 5D Mark IV, α7 IV, EOS R6 Mark III, lossless
ZR and the eight additional Q3 frames. Both 5D IV controls used the
+0.35 EV estimate. We froze the filter before testing the last eight.
Each comparison covered the same 1,078,413,312 pixels. All 189 required
tiles aligned. One of the 1,617 supplementary tiles was ambiguous.

| Measure | Direct | Filtered trial |
|---|---:|---:|
| Passing exposures | 20/21 | 20/21 |
| Mean frame ΔE00 | 0.532188 | 0.467755 |
| Mean frame p95 ΔE00 | 1.656003 | 1.446582 |
| Mean frame linear Y SSIM | 0.995782 | 0.996418 |
| Q6 p95 ΔE00 | 2.545312 | 2.553641 |
| Q6 linear Y SSIM | 0.982768 | 0.982692 |

The trial attenuated the contrast pyramid in shadows and adjusted
fine texture using four neighbouring lightness differences. To check
flat areas, select interior pixels whose 3×3 Lightroom neighbourhood
spans less than 0.00025 in linear Y. Compare the signed differences
to the right and below against the reference. Across 5,982,224 such
pairs, mean absolute gradient error rose from 0.00002080 to 0.00002161.
Every exposure worsened on this check. We rejected the filter.

#### Compare high ISO Q3 detail across the two Looks

We added controlled Adobe Color and Adobe Monochrome pairs for
[H1 through H5](raw-profiles.md#isolate-the-q3-high-iso-colour-noise-estimate)
and repeated the analysis for Q6. These are six exposures from one collection.
H2 and H3 are part of the same ISO sequence. Each score covers 60,318,720
pixels. Use the [direct SDR renderer](raw-profiles.md#render-a-q3-sdr-comparison)
with Adobe Standard v2 and the corresponding local Look. Keep sharpening
and noise reduction at zero. The Monochrome renderer omits +8 Clarity.

The following measurements use the reconstruction in `68a9fd2`.
See the later [Monochrome](#reconstruct-green-for-high-iso-q3-monochrome)
and [Adobe Color](#reconstruct-high-iso-q3-adobe-color) results below.
All twelve controlled Lightroom exports repeated exactly. All 108
required tiles aligned. For each Look, 461 of 462 additional tiles
aligned and one on H5 was ambiguous. All five new neutral exports matched
the earlier neutral references pixel for pixel.

| Frame | ISO | Color mean ΔE00 | Mono mean ΔE00 | Color p95 ΔE00 | Mono p95 ΔE00 | Color SSIM | Mono SSIM | Mono SSIM upper bound |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| Q6 | 8000 | 3.174566 | 0.774210 | 7.604633 | 2.545312 | 0.988985 | 0.982768 | 0.985251 |
| H1 | 8000 | 3.645968 | 1.062335 | 8.303463 | 2.802360 | 0.983999 | 0.975870 | 0.980711 |
| H2 | 3200 | 2.298923 | 0.663734 | 5.575887 | 2.061851 | 0.991744 | 0.986893 | 0.989399 |
| H3 | 6400 | 2.732942 | 0.720295 | 6.491199 | 2.260031 | 0.991168 | 0.986264 | 0.988686 |
| H4 | 12500 | 3.719475 | 0.856879 | 9.154452 | 2.681750 | 0.988927 | 0.984641 | 0.988559 |
| H5 | 5000 | 3.514389 | 0.988844 | 7.914697 | 2.632349 | 0.979010 | 0.963697 | 0.968140 |

Neither Look passed on any of the six frames. Every Adobe Color
comparison missed both ΔE00 limits. Five Monochrome comparisons met
both ΔE00 limits, but all six missed SSIM. Even matching the local
mean and optimising the gain independently in each 8×8 window
would leave all six below 0.99.

To check for shared detail errors, subtract the Silvergrain linear Y
from Lightroom linear Y for each Look. Subtract each error map’s own
mean within each 8×8 window. Cosine similarity between the two
centred maps ranged from 0.79748 to 0.91326 over all six exposures.
On Q6 it was 0.86124. Adding the centred Adobe Color error to
Silvergrain Monochrome and clipping to [0, 1] raised SSIM from 0.982768
to 0.994254. This calculation needs a Lightroom export of the same
exposure. It cannot count as a passing render.
Keeping the Silvergrain Monochrome mean and substituting the centred
Silvergrain Color detail in each window reduced SSIM to 0.979985.

To locate the errors, use the renderer’s green-channel lens correction
to map each output pixel to sensor coordinates. In each 8×8 window, divide
each squared centred error by the sum of the two window variances
plus 0.03². Then keep locations less than 1/8 pixel from a sample
along both axes. Compare the mean of this quantity for each of
the four Bayer positions within the same 112×96 output region. Keep
regions with at least 32 pixels for each position.

The sites nearest blue had the largest mean in **29,057 of 31,222**
regions for Monochrome and **27,696 of 31,222** for Color. This groups
errors by the nearest site. Bicubic resampling mixes neighbouring
samples, so the grouping alone cannot identify the cause.

We tested a different shadow offset in the [Bayer interpolation](../Zig/bayer.zig).
For the centre and the two same-colour neighbours used to estimate
green along each axis, replace the 192-code offset with 192 times
the channel’s as-shot neutral. Keep the green offset at 192. Over
the six high ISO frames, mean Monochrome ΔE00 fell from 0.844382
to 0.790371 and mean SSIM rose from 0.980022 to 0.982610. All six
still failed. On H1 the number of missed colour edges in Adobe Color
rose from 80,007 to 81,012 across the six gradient bands. On the ISO
100 control Q1, Monochrome black endpoint disagreements rose from
10,285 to 10,392 pixels. We rejected this change.

#### Reconstruct green for high ISO Q3 Monochrome

This change applies only to the direct `RenderPairs --q3-sdr` Adobe
Monochrome comparison. It leaves the measured sensor sites in place.
At red and blue sites, match the colour pedestal to the as-shot neutral
and move the directional green estimate seven eighths of the way toward
the mean of the two axes. For each axis let S be the geometric mean
of the two lifted green samples minus their 192-code pedestal. Move
the exponent on the colour ratio from half the channel neutral toward
1/2 by a fraction `(1 + 2w) / 3`, where `w = S² / (S² + (ISO/4)²)`.

After the Look, reduce the near-black lift by multiplying linear Y by
`1 − (3/16) × (1 − Y) / (1 + 256Y)` inside (0, 1). Black and white stay
fixed. We rejected a hard cutoff because it increased false clipping.

These are the full corrections at ISO 3200 and above. Fade them in
linearly with ISO from 800 to 3200. Missing or unsupported EXIF ISO
leaves the output unchanged. The six full-size frames below come from
one public collection and informed the fit. Treat them as calibration
results. Each covers 60,318,720 pixels with the same controlled
Lightroom pair and scoring thresholds as above.

| Frame | ISO | Mean ΔE00 | p95 ΔE00 | Linear Y SSIM | Pass |
|---|---:|---:|---:|---:|---|
| Q6 | 8000 | 0.506484 | 1.590765 | 0.993730 | Yes |
| H1 | 8000 | 0.691806 | 1.780783 | 0.990780 | Yes |
| H2 | 3200 | 0.466142 | 1.567437 | 0.995718 | Yes |
| H3 | 6400 | 0.500674 | 1.596135 | 0.994992 | Yes |
| H4 | 12500 | 0.678799 | 2.079044 | 0.991540 | Yes |
| H5 | 5000 | 0.614081 | 1.557578 | 0.990419 | Yes |

All 54 required and 462 supplementary tiles aligned. Across the six
frames, mean frame ΔE00 fell from 0.844382 to 0.576331, mean frame
p95 from 2.497276 to 1.695290 and mean linear Y SSIM rose from
0.980022 to 0.992863. Of 361,912,320 pixels, 2,451,997 still had
ΔE00 ≥ 3, down from 10,294,437.

Mean absolute gradient error, misses, reversals and spurious edges
were no worse on any frame in any of the six luminance bands. On
421,638 adjacent pairs in the flat interiors defined above, absolute
and squared error both fell on every frame. Splitting by direction
and row and column parity, mean absolute error fell in all 48 groups.
Mean squared error rose in five groups by at most 1.1%.

Some shadow errors remain. Among dim reference pairs with one black
pixel and both Y below 0.01, H2 had 18 reversed edges, up from 16.
Across all six frames, false black pixels rose from 4,422 to 4,438
while total black endpoint disagreements fell from 4,652,987 to
4,639,451. Adobe Color still misses both colour limits on all six.
The desktop app, untouched import and Develop scores are unchanged.

#### Reconstruct high ISO Q3 Adobe Color

Use the same controlled Lightroom pairs and `RenderPairs --q3-sdr`
with Adobe Standard v2 and Adobe Color. This offline comparison leaves
untouched import, neutral, Monochrome and the desktop renderer unchanged.
The six exposures informed the fit and come from one public collection.

At ISO 3200 and above, start with the Monochrome green interpolation
above and use seven eighths of its curvature exponent. When a red or
blue neighbour falls below black, keep its negative contribution until
the missing channel has been interpolated. Leave measured sites alone.
Average the two diagonal estimates equally so a large green difference
caused by noise cannot select one diagonal. Fade these changes in from
ISO 800 to 3200. Missing or unsupported ISO retains the original path.

| Frame | ISO | Mean ΔE00 | p95 ΔE00 | Linear Y SSIM |
|---|---:|---:|---:|---:|
| Q6 | 8000 | 2.167864 | 5.196003 | 0.995049 |
| H1 | 8000 | 2.392101 | 5.544857 | 0.992516 |
| H2 | 3200 | 1.636843 | 3.766591 | 0.996198 |
| H3 | 6400 | 1.831516 | 4.225436 | 0.996085 |
| H4 | 12500 | 2.549796 | 6.529179 | 0.993607 |
| H5 | 5000 | 2.205975 | 4.962607 | 0.992875 |

All six reached SSIM above 0.99. None met either colour threshold.
Relative to `9a0e3ab`, mean frame ΔE00 fell from 3.181044 to 2.130682,
mean frame p95 from 7.507388 to 5.037445 and mean frame linear Y SSIM
rose from 0.987305 to 0.994388. All 54 required and 462 additional
tiles aligned. Of 361,912,320 pixels, 71,309,979 still had ΔE00 ≥ 3,
down from 152,796,550.

On each exposure, absolute gradient error and counts of missed,
reversed and spurious transitions fell for both luminance and colour.
Of 723,729,504 adjacent pairs, Lightroom had 686,331,805 colour
changes above the threshold. Silvergrain missed 1,074,268, down
from 1,163,298. Ten of the 36 brightness bands had more misses,
adding 2,847 in those bands.

The [coherent edge check](raw-profiles.md#check-coherent-colour-edges)
requires support from three of four parallel neighbours. Of
300,765,902 such edges, misses fell from 195,309 to 157,530.
Grouping these edges by the brighter reference pixel showed fewer
misses in all 36 bands. On the separate 4×4 block test, misses fell
from 35,634 to 13,410 across 35,097,379 reference edges.

Shadow clipping remains a large error. Silvergrain missed 45,771,244
pixels with at least one zero channel in Lightroom, down from
45,981,757. False detections rose from 37 to 102. In a separate
patch test using the Monochrome curvature exponent, we warped the
below-black deficits separately and subtracted them from clipped
camera RGB. This reduced clipping disagreement on H4 but increased
mean ΔE00 on H1 and H5. We kept measured samples clipped.

Correcting clipped pixels alone cannot bring any of these six frames
within either colour limit. On the renders from `001de7a`, set the
error to zero wherever either image has an RGB16 channel at 0 or
65,535. Keep the full pixel count as the denominator. Even with that
assumption, mean ΔE00 ranges from 1.523 to 2.275 and 10.46% to 22.80%
of each frame still has ΔE00 ≥ 3. Across the six frames, 63,360,445
of the 71,309,979 pixels at or above 3 have no clipped channel
in either image.

##### Separate block colour from fine detail

On the six controlled Adobe Color renders from `001de7a`, replacing
only `L*` with Lightroom lightness leaves mean ΔE00 between 1.560
and 2.456. Replacing only `a*` and `b*` with Lightroom colour brings
all six below both ΔE00 limits. These substitutions isolate sources
of error in Lab. They do not measure the SSIM of a rendered image.

To locate the remaining error by scale, divide each registered image
into non-overlapping 2×2 blocks from the top left. In D50 Lab, write
each pixel as the block mean plus its deviation from that mean. Swap
either the mean or the deviation with Lightroom's value, across all
three components. Recompute ΔE00 per pixel before taking each frame's
mean and p95. Each column covers all 60,318,720 pixels per frame.

| Frame | Mean ΔE00 with block means | p95 ΔE00 with block means | Mean ΔE00 with detail | p95 ΔE00 with detail |
|---|---:|---:|---:|---:|
| Q6 | 1.626 | 3.822 | 1.580 | 3.785 |
| H1 | 1.755 | 4.057 | 1.706 | 3.957 |
| H2 | 1.217 | 2.836 | 1.143 | 2.553 |
| H3 | 1.394 | 3.200 | 1.286 | 2.942 |
| H4 | 1.846 | 4.527 | 1.924 | 5.030 |
| H5 | 1.680 | 3.842 | 1.481 | 3.274 |

Neither substitution reaches mean ΔE00 below 1 on any frame. With
Lightroom block means, 35,644,430 pixels still have ΔE00 ≥ 3.
With Lightroom detail, 29,709,881 do. These are separate
experiments on the same 361,912,320 pixels.
The split uses output coordinates after lens correction. It cannot
identify the original sensor sites or establish a limit for a
different interpolation algorithm.

##### Isolate the Q3 reconstruction change when measuring a Look

The controlled neutral and Adobe Color paths use different Bayer
interpolation above ISO 800. On the six frames above, switching to
Adobe Color therefore changes the reconstructed image as well as
the profile. Measure both effects before attributing the residual
to the Look table.

To reproduce the diagnostic at `f520c1d`, render the neutral and
both Looks with `RenderPairs --q3-sdr` at zero EV. In a separate
build, change only `controlled_colour` in `Zig/sdr_profile.zig`
to `treatment == .prophoto`. Render a second neutral with that
build. This gives neutral the Adobe Color interpolation, including
the effect of the new samples on automatic black. Leave the camera
noise filter off. Keep the Look outputs fixed. Each matched
Adobe Color and Monochrome render retained its original RGB16 hash.

Run `Scripts/look_effect.py` twice per Look, changing the first
path in `--neutral` between the two runs. Use the corresponding
neutral and Look reference pairs from the same capture. Pass
`--monochrome` for Adobe Monochrome. All 54 required tiles aligned
between the neutral and Adobe Color references. One of 462 extra
tiles was ambiguous on H5. Each column below covers 361,912,320
pixels. RMS values average six frame scores.

| Measure | Original neutral | Matched neutral |
| --- | ---: | ---: |
| Neutral mean ΔE00 | 3.23657 | 2.18535 |
| Neutral mean frame p95 ΔE00 | 7.37366 | 5.05197 |
| Neutral mean linear Y SSIM | 0.987056 | 0.994165 |
| Adobe Color change error (Lab RMS) | 3.33472 | 0.91833 |
| Adobe Color reversals out of 296,146,222 strong changes | 28,698,004 | 744,845 |
| Adobe Monochrome change error (L* RMS) | 1.19944 | 0.89168 |
| Adobe Monochrome reversals out of 233,376,699 strong changes | 8,532,015 | 4,840,990 |

Matching the neutral reduced the change error for both Looks on
every frame. It left the absolute Look errors unchanged. The new
neutral still missed both ΔE00 thresholds on every frame.

Keep the original neutral for now. On the [coherent colour edge
check](raw-profiles.md#check-coherent-colour-edges), missed pixel
transitions fell in all 36 brightness bands, from 184,283 to
151,243 of 311,888,287 across the set. But H4 gained 1,701 misses
when counting individual transitions without neighbour support.
On 4×4 block means, H2 gained 185 reversals and H5 gained 393.
All six exposures came from the same public collection. Check these
two scales separately on independent shoots before adopting a new
neutral reconstruction.

## Diagnose lens repeatability

Add `--lens-sweep` to the capture command for a dedicated diagnostic. Budget 29 full-size TIFFs per frame. After the untouched pair and again after the neutral reset, the script cycles the two switches in order 10, 00, 01, 11. The first digit is lens profile correction and the second is automatic lateral chromatic aberration removal. Each combination gets three exports without intervening edits. Check `lens.tsv` against `readback.tsv`.

```sh
.build/metrics-env/bin/python Scripts/lens_sweep.py "$lab" > "$lab/lens.json"
```

A successful report means the capture is readable. Check all three pairs per combination for differing pixel counts and maximum absolute RGB16 code differences. Confirm that other recorded controls stayed constant. Keep these runs separate from stock captures because the extra edits change history. Never substitute a stable combination for a failed untouched import.

Run a second capture with `--reverse-lens-sweep` in place of
`--lens-sweep` to check for an order effect. The reverse sequence
is 11, 01, 00, 10. Keep the generated `SilvergrainReference.lua`
in each run. The same scoring command checks both readback sequences
against the switch order in that script. Leave each triplicate in
a, b, c order.

### Check both R6 Mark III reference states

On two public CR3s, [raw.pixls.us](https://raw.pixls.us/) 8961 (A)
and Photography Blog sample 01 (B), none of 13 retained untouched
pairs matched exactly. The input hashes and recorded controls matched
within each scene. Every pair differed in 112 to 398 of 32,294,400
pixels. The largest channel difference was 101 RGB16 codes.
Keep both scenes excluded from untouched scores.

A wider check covered 45 untouched pairs from 12 public ISO 100
CR3s, including A and B. All 17 batches used Lightroom Classic 16.1,
process 15.4. We grouped by original file hash, checked recorded
settings within each group and compared the decoded RGB16 pixels.
None of the 90 exports repeated exactly. In 44 pairs, 68 to 583 of
32,294,400 pixels differed. On Photography Blog sample 40 one pair
differed at 17,005,288 pixels, by at most 48 codes per channel.

Comparing every pair of exports of the same original across and
within batches showed two scales of variation. In 318 comparisons,
31 to 694 pixels differed. In the other 103, differences covered
11,699,828 to 19,551,504 pixels. Four originals showed both patterns.
These comparisons share exports. Keep all 12 files out of untouched
scores and check controlled settings separately.

Converting the original to a lossless DNG did not restore repeatability.
We ran A, B and Photography Blog 40 as alternating CR3 and verified
conversion pairs in one batch with matching readbacks. Untouched repeats
differed at 258, 259 and 109 pixels on the originals and 333, 184 and
120 pixels on the conversions, respectively, out of 32,294,400 per frame.
Peak change was 101 RGB16 codes. All six neutral pairs repeated exactly.
Neutral also matched across file formats on all three scenes. Keep the
[edited lens comparison](raw-profiles.md#correct-r6-lens-distortion-and-shading-from-the-cr3) separate.

In the forward and reverse sweeps on these two scenes, all 48
pairwise comparisons with automatic lateral CA off were exact.
All 48 with it on differed. Each count covers two orders, two
scenes, two profile switch settings, two recipes and three
comparisons per triplicate. Comparisons sharing an export are
correlated. Even with CA off, the exports changed between sweeps.
Score each candidate against both runs separately.

Use the [Canon levels and matched DNG](raw-profiles.md#test-sensor-levels-and-highlight-compression)
with `--dht-dcb --canon-levels`. Render the measured SDR Adobe Color
Look with camera warp, bicubic sampling, automatic black, both
shoulder options, green recovery, cross chroma and green detail.
For each run compare to `I00a` and `I00b` after verifying the
triplicate. Both lens switches are off. Sharpening 40 and colour noise
reduction 25 are active. These are edited controls.

* After Look uses `Scripts/import_detail.py --stage both`.
* Before Look uses `Scripts/profile_render.py --import-iso 100`.
  Follow with `Scripts/import_detail.py --stage sharpen` for the
  unit baseline. For the recorded DNG baseline of 1.25, include
  `--import-detail` in the profile render and skip the separate pass.

| Frame | Order | Colour filter | Baseline | Mean ΔE00 | p95 ΔE00 | Y SSIM |
|---|---|---|---:|---:|---:|---:|
| A | Forward | After Look | 1 | 0.65229 | 1.49644 | 0.997245 |
| A | Forward | Before Look | 1 | 0.62518 | 1.46641 | 0.997245 |
| A | Forward | Before Look | 1.25 | 0.60610 | 1.39639 | 0.997608 |
| A | Reverse | After Look | 1 | 0.65618 | 1.50365 | 0.997246 |
| A | Reverse | Before Look | 1 | 0.62830 | 1.47291 | 0.997246 |
| A | Reverse | Before Look | 1.25 | 0.60917 | 1.40270 | 0.997609 |
| B | Forward | After Look | 1 | 0.87614 | 2.45488 | 0.992388 |
| B | Forward | Before Look | 1 | 0.85713 | 2.45284 | 0.992389 |
| B | Forward | Before Look | 1.25 | 0.81297 | 2.32494 | 0.993944 |
| B | Reverse | After Look | 1 | 0.87655 | 2.45551 | 0.992384 |
| B | Reverse | Before Look | 1 | 0.85756 | 2.45368 | 0.992384 |
| B | Reverse | Before Look | 1.25 | 0.81337 | 2.32557 | 0.993939 |

All 12 comparisons passed. Each had nine primary and 77 dense tiles
aligned at zero. The three renders per frame used identical candidate
pixels across the two orders. Channel endpoint counts stayed fixed
across treatments within each order. The last treatment reduced all
six full-frame missed, reversed and spurious luminance and colour
counts on both forward controls. It still left more A pixels at
ΔE00 ≥ 3 than the after-Look treatment, rising from 112,436 to
120,079 in the forward run and 112,539 to 120,123 in reverse.
The higher baseline also changes the kernel and restores chroma.
On B the forward run had 38,249 reversed luminance transitions
in the 1/64 to 1/32 band, up from 27,958 with the unit baseline
and the same colour filter. These measurements add no exposures
to the baseline.

## Test DNG geometry

Run on macOS with Metal, Swift and the repository Zig toolchain. Set `f` to the frame under test. The output TIFF must be new.

```sh
f=Frame001
.build/metrics-env/bin/python Scripts/warp_probe.py "$lab/inputs/$f.dng" \
  "$lab/neutral/$f.tif" "$lab/$f-warp.tif" > "$lab/$f-grid.json"
.build/metrics-env/bin/python Scripts/reference_score.py "$lab/$f-warp.tif" \
  "$lab/neutral/$f.tif" "$lab/repeat/$f.tif"
```

The [probe](../Scripts/warp_probe.py) accepts a narrow DNG subset with orientations 1 or 8, a unit-scale integral crop and one mandatory three-plane radial WarpRectilinear. It disables Apple lens correction and uses the reference ICC and dimensions to produce upright linear ProPhoto Float32. The [Zig kernel](../Zig/warp_probe.zig) uses the distance from the optical centre to the farthest active corner as radius, subtracts the default crop origin from the optical centre and rotates integer sample indices before mapping each RGB channel independently. Bilinear sampling retains extended values until TIFF encoding. Out-of-frame samples fail the run.

Only after rendering does the command use reference pixels to report 77 displacement checks on 320-pixel squares. Keep unreliable tiles in the denominator. Test `--no-sharpening` separately with a different output filename to isolate Apple RAW sharpness. Compare grid quality as well as colour. This experiment warps already rendered colour channels. The [camera-space probe](raw-profiles.md#check-green-recovery-and-dark-surrounds) tests bilinear and cubic correction before colour mixing, with access to active pixels outside the final crop. Subpixel accuracy and preview/export equivalence remain open under [#113](https://github.com/paulbalaji/silvergrain/issues/113).

## Differences to resolve in order

| Stage | Observed path and reference evidence | Next test and decision |
| --- | --- | --- |
| Sensor and geometry | [Imaging.swift](../Sources/Grain/Imaging.swift) obtains rendered colour from CIRAWFilter. The [camera-space probe](raw-profiles.md) starts with LibRaw. The SDK applies required plane warps before the colour stages. | Compare native active area, black and white levels, orientation, crop and warp centres. Use patterned edges with independent red, green and blue displacement. Check Q3 first, then the R6 Mark III with optional lens and CA switches varied independently. [#113](https://github.com/paulbalaji/silvergrain/issues/113) |
| WB and camera colour | The offline [Zig profile renderer](../Zig/profile_render.zig) supports a subset of illuminant interpolation, forward matrices, HueSatMap, LookTable and profile tone. The app reports unsupported CameraProfile and Look requests. | Use identical camera samples, compare daylight and tungsten, then isolate WB, profile matrix, each map and each enhanced Look. Never apply a second camera transform to already rendered RGB. Use local profiles only. [#85](https://github.com/paulbalaji/silvergrain/issues/85) |
| Tone and clipping | [Zig tone interpolation](../Zig/dcp_curve.zig) already preserves the relative middle channel. Missing curves default to identity in the offline path. The measured chart response includes black treatment. SDK-style SDR clipping can destroy blue detail before exposure compensation. | Isolate black handling and tone separately. Carry floating-point headroom through candidate stages. Track endpoints before and after each operation. Compare colour gradients and near-white texture with the matched ramp and a second negative-baseline shoot. [#112](https://github.com/paulbalaji/silvergrain/issues/112) |
| Preview and export | Develop and Before use the available RAW at all exposures. The grid, filmstrip and offline previews use a JPEG proxy. The histogram is sampled. Export reopens the original. [Curves](../Sources/Grain/Curves.swift) and [colour](../Sources/Grain/Colour.swift) use bounded lookup tables. | Compare −0.01, 0 and +0.01 EV across preview, reconnect and export. Separate display ICC, diagnostic ProPhoto and final JPEG. Inspect highlights before restricting working values to an output gamut. [#115](https://github.com/paulbalaji/silvergrain/issues/115) |
| Persistence | [Catalogue.swift](../Sources/Grain/Catalogue.swift) stores edits and their [rendering version](zig.md#rendering-versions). Preview names include the version and macOS build. They have a place for the profile, which stays empty until a renderer uses one. macOS updates can still change Apple RAW output, which a version cannot reproduce. | Give the Zig pipeline the next version before it becomes the default. [#116](https://github.com/paulbalaji/silvergrain/issues/116) |

## References for every rendering loop

Start each loop with one failing stage and one prediction. Keep an unchanged control, record the relevant reference version and vary one factor. Repeat on a second frame before changing a default. Post the counts, exclusions and next decision on the [milestone](https://github.com/paulbalaji/silvergrain/milestone/1) issue. Lightroom exports set the target. Use these projects to design independent checks and review licences before reusing implementation code.

| Reference | What to check |
| --- | --- |
| [Adobe DNG SDK](https://helpx.adobe.com/camera-raw/desktop/dng-and-file-formats/digital-negative.html) | Check opcode order, active area and crop coordinates before comparing colour stages. |
| [Lightcraft at 5b3b1fd](https://github.com/storytold/lightcraft/tree/5b3b1fd555b6d19429f33a0da88c37340df22b6f) | Check the [table envelope](https://github.com/storytold/lightcraft/blob/5b3b1fd555b6d19429f33a0da88c37340df22b6f/crates/pipeline/src/color_table/decode.rs), [extended profile values](https://github.com/storytold/lightcraft/blob/5b3b1fd555b6d19429f33a0da88c37340df22b6f/crates/raw/src/profile.rs) and [tone controls](https://github.com/storytold/lightcraft/blob/5b3b1fd555b6d19429f33a0da88c37340df22b6f/docs/default-tone.md). Remeasure on our process version and cameras. |
| [RawTherapee](https://github.com/RawTherapee/RawTherapee) | Pin the decoder and PP3 switches. Separate profile exposure, tone fallback and demosaicing. |
| [ART](https://artraweditor.github.io/Reference.html) | Compare DCP table selection and tone placement on the same camera samples. |
| [darktable](https://github.com/darktable-org/darktable) | Compare edges on different surrounds to distinguish spatial processing from a global curve. |
| [LibRaw](https://www.libraw.org/docs) | Verify black levels, CFA plane order, visible margins and sensor white before development. |
| [DCamProf](https://rawtherapee.com/mirror/dcamprof/dcamprof.html) | Design neutral and constant-hue patches under each calibration illuminant. |
| [dcptool](https://dcptool.sourceforge.net/DCP%20FIles.html) | Inspect a local profile’s matrices, table dimensions, exposure offset and curve presence. |
| [Colour Science](https://colour.readthedocs.io/en/latest/) | Cross-check D50 adaptation, Lab conversion and ΔE00 on fixed colour pairs. |
| [Lightroom Classic SDK](https://developer.adobe.com/lightroom-classic/) | Check the Lua capture and export options. Confirm the actual settings in readback and compare repeat pixels. |

### Pinned comparisons

[Adobe's DNG SDK](https://helpx.adobe.com/camera-raw/desktop/dng-and-file-formats/digital-negative.html) is a comparator. Check camera white and matrices in `dng_color_spec.cpp` and `dng_temperature.cpp`, exposure terms in `dng_negative.cpp`, table construction in `dng_camera_profile.cpp` and `dng_hue_sat_map.cpp`, and the actual ramp, clipping and tone order in `dng_render.cpp`, `dng_1d_function.cpp` and `dng_reference.cpp`. The [measured ±1 EV result](raw-profiles.md#compare-baseline-exposure) rules out using the sample renderer as the Lightroom target.

RawTherapee at `19241791` [clears baseline exposure for non-floating RAWs](https://github.com/RawTherapee/RawTherapee/blob/1924179107995b01b73cdc7f4fe91e44fc8227a7/rtengine/rawimage.cc#L1024-L1026). Its [fallback curve](https://github.com/RawTherapee/RawTherapee/blob/1924179107995b01b73cdc7f4fe91e44fc8227a7/rtengine/dcp.cc#L1290-L1335) checks profile copyright text. Its [later profile stage](https://github.com/RawTherapee/RawTherapee/blob/1924179107995b01b73cdc7f4fe91e44fc8227a7/rtengine/dcp.cc#L1519-L1649) can apply a separate profile offset. Pin every PP3 switch before comparing. Test the same ±1 EV on the DNG, profile and slider independently. Use [DCamProf](https://rawtherapee.com/mirror/dcamprof/dcamprof.html) to design hue and saturation controls. Keep these implementations external.

## After the baselines pass

Freeze the chosen rendering version and test single controls against each renderer's own reset, keeping the absolute error too. Sweep exposure from −3 to +3 EV by one stop. Test ±50 and ±100 for contrast, whites, blacks, highlights, shadows, vibrance, saturation, clarity, texture and dehaze. Add finer steps only where the response is nonlinear. Compare a linear ramp, hue patches and identical edges on different surrounds before fitting spatial processing. Test exposure +1, highlights −50 and shadows +50 together, then real presets and delivered JPEGs. Use the existing [stage and holdout protocol](lightroom-rendering.md#matched-stage-exports). Validate a deterministic Zig reference against the captures before matching Metal to Zig.
