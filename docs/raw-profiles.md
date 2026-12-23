# RAW profiles and lens corrections

Silvergrain uses Core Image for RAW development. A preset can describe several distinct operations. Treating them as one switch loses information.

| Stage | What Silvergrain does |
| --- | --- |
| Camera colour | The app uses the system decoder. A separate Zig probe evaluates local DCP forward matrices, HueSat maps and the DCP LookTable on camera RGB. |
| White balance | As Shot resets relative temperature and tint to the decoder default. A preset that omits white balance preserves existing adjustments. Custom temperature and tint are still approximations. |
| Creative look | The importer reports unsupported CameraProfile and Look fields. Adobe Color and Adobe Monochrome can be separate looks over a base profile. A monochrome treatment alone does not reproduce the look. |
| Required lens geometry | On import, inspect a DNG’s full-resolution directory for a mandatory, non-identity WarpRectilinear operation. When an imported preset disables the optional profile, keep Apple correction enabled where supported and report the conflict. The manual switch remains available. |
| Optional lens profile | Where available, map LensProfileEnable to Apple’s vendor correction. A named LCP, its strength controls and independent automatic lateral CA are still unsupported. |
| Framing | Apply manual distortion and lens falloff around the original centre before an imported crop. Keep post-crop effects relative to the cropped image. |

The comparison report counts requests, available Apple switches, mapped switches, required warps, applied profiles and verified pixel effects separately. A decoder capability flag cannot establish which coefficients ran. The DNG reader inspects classic TIFF IFD0 and immediate SubIFDs. It recognises the original version 1.3 rectilinear opcode. It does not resample an already corrected image. Older catalogue entries are checked when applying a lens-disable preset to an available original. If an older DNG is offline and its warp status is unknown, that preset leaves its lens switch alone. No existing edits are rewritten in bulk.

## Run the camera-space probe

Use a local RAW and a matching, lawfully available standalone DCP. Nothing is installed in the app. The optional C++ adapter reads the [LibRaw](https://www.libraw.org/docs/API-datastruct-eng.html) buffer before colour conversion. Build the [tested revision](https://github.com/LibRaw/LibRaw/blob/2dba47617082c23ac149d4840457c468f0f5e632/Changelog.txt) on Apple Silicon with the repository’s Zig toolchain and Xcode command-line tools.

```sh
git clone https://github.com/LibRaw/LibRaw.git .build/LibRaw
git -C .build/LibRaw checkout --detach 2dba47617082c23ac149d4840457c468f0f5e632
make -C .build/LibRaw -f Makefile.dist library CXX=clang++
LIBRAW_ROOT="$PWD/.build/LibRaw" Scripts/profile-probe.sh Frame.dng Camera.dcp 5000
```

Supply the illuminant temperature in kelvin. It only weights the two calibrations in reciprocal temperature. The as-shot camera multipliers still determine neutral. The probe samples up to 65,536 positions and emits counts for each table changing a channel by more than 1e-7, plus the mean absolute channel change from matrix-only RGB on a 0–1 scale. This measures table activity. It gives no accuracy score against another renderer.

Exit codes distinguish unreadable or unrecognised profiles (1), wrong camera (2), unsupported pipeline (3) and input or decode errors (4). The supported path assumes a three-colour SDR mosaic, unity analog balance, identity camera calibration and matching forward matrices. It omits baseline exposure, custom tone curves, separate XMP looks and lens processing. Never apply a camera-space matrix to Core Image’s developed RGB. The [reference renderer task](https://github.com/paulbalaji/silvergrain/issues/107) tracks the missing stages.

The Zig reader accepts SDR profiles that reach white before the final input, consistent with the DNG SDK curve validator. Of 4,451 local DCP files, 4,413 parsed after this change (4,312 previously). The same 30 dynamic range and 8 matrix cases remain unsupported. Parsing a profile establishes neither camera compatibility nor a match to a rendered look.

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
