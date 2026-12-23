// Offline Nikon ZR diagnostic. No JPEG preview, auto-brightening or camera metadata in the TIFF.
#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>
#include <libraw/libraw.h>
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <memory>

static bool writeTIFF(const libraw_processed_image_t &rgb, NSString *path) {
    // LibRaw packs native-endian, orientation-corrected RGB16 pixels.
    auto provider = CGDataProviderCreateWithData(nullptr, rgb.data, rgb.data_size, nullptr);
    auto space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    auto image = CGImageCreate(rgb.width, rgb.height, 16, 48, rgb.width * 6, space,
                               kCGBitmapByteOrder16Host, provider, nullptr, false, kCGRenderingIntentDefault);
    CGColorSpaceRelease(space);
    CGDataProviderRelease(provider);
    if (!image) return false;
    NSMutableData *buffer = [NSMutableData data];
    auto dest = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)buffer, CFSTR("public.tiff"), 1, nullptr);
    if (dest) CGImageDestinationAddImage(dest, image, nullptr);
    const bool encoded = dest && CGImageDestinationFinalize(dest);
    if (dest) CFRelease(dest);
    CGImageRelease(image);
    return encoded && [buffer writeToFile:path options:NSDataWritingWithoutOverwriting error:nil];
}

static int probe(const char *source, NSString *destination) {
    if (std::strcmp(LibRaw::version(), "0.23.0-Snapshot202611") ||
        std::strcmp(LibRaw::version(), LIBRAW_VERSION_STR)) return 3;
    LibRaw raw(LIBRAW_OPTIONS_NO_DATAERR_CALLBACK);
    auto &d = raw.imgdata;
    auto &p = d.params;
    p.use_camera_wb = 1;
    p.use_auto_wb = 0;
    p.no_auto_bright = 1;
    p.adjust_maximum_thr = 0;
    p.output_color = 1; // sRGB primaries and sRGB transfer, not LibRaw's default BT.709 curve.
    p.output_bps = 16;
    p.gamm[0] = 1.0 / 2.4;
    p.gamm[1] = 12.92;

    if (raw.open_file(source)) return 4;
    const auto &id = d.idata;
    if (id.maker_index != LIBRAW_CAMERAMAKER_Nikon || std::strcmp(id.model, "ZR") || id.dng_version ||
        id.raw_count != 1 || !id.filters || id.colors != 3 || std::strcmp(id.cdesc, "RGBG") ||
        d.color.raw_bps != 14) return 3;
    const int compression = d.makernotes.nikon.NEFCompression;
    // The TIFF payload selects the decoder independently of the Nikon compression tag.
    const char *decoder = raw.unpack_function_name();
    if (!decoder) return 3;
    const bool lossless = compression == 3 && !std::strcmp(decoder, "nikon_load_raw()");
    const bool heStar = compression == 14 && !std::strcmp(decoder, "nikon_he_load_raw()");
    if (!lossless && !heStar) return 3;
    const auto sensor = d.sizes;
    if (raw.unpack() || raw.error_count() || !d.rawdata.raw_image) return 4;
    // raw_color bypasses the camera-to-output transform, which would mislabel camera RGB as sRGB.
    if (d.rawdata.ioparams.raw_color) return 3;
    // Use the camera's default inset, ignoring any additional user crop.
    if (!raw.adjust_to_raw_inset_crop(1)) return 3;
    const auto sizes = d.sizes;
    const auto &color = d.color;
    const unsigned black = color.black, white = color.maximum;
    if (black >= white || white > 65535 || color.as_shot_wb_applied || color.cblack[4] || color.cblack[5]) return 3;
    for (int i = 0; i < 4; ++i)
        if (color.cblack[i] || !std::isfinite(color.cam_mul[i]) || color.cam_mul[i] <= 0) return 3;
    // The pinned native Bayer decoders allocate at least the pre-unpack sensor rectangle.
    // Require packed rows starting at the allocation base. Never use padding as image data.
    if (d.rawdata.raw_image != d.rawdata.raw_alloc || sizes.raw_width != sensor.raw_width ||
        sizes.raw_height != sensor.raw_height || sizes.raw_pitch != sizeof(uint16_t) * sensor.raw_width ||
        !sizes.width || !sizes.height || sizes.left_margin + sizes.width > sensor.raw_width ||
        sizes.top_margin + sizes.height > sensor.raw_height) return 4;

    unsigned low = 65535, high = 0, inRange = 0;
    for (unsigned y = 0; y < sizes.height; ++y) {
        const auto *row = d.rawdata.raw_image + size_t(y + sizes.top_margin) * sensor.raw_width + sizes.left_margin;
        for (unsigned x = 0; x < sizes.width; ++x) {
            const unsigned value = row[x];
            low = std::min(low, value);
            high = std::max(high, value);
            inRange += value > black && value < white;
        }
    }
    if (low == high || !inRange || raw.dcraw_process() || raw.error_count() || d.process_warnings) return 4;
    // LibRaw can fall back to another illuminant. Check the applied gains up to a common scale.
    for (int i = 0; i < 3; ++i) {
        const float ratio = color.pre_mul[i] / color.pre_mul[1];
        if (!std::isfinite(ratio) || std::abs(ratio - color.cam_mul[i] / color.cam_mul[1]) > 1e-5) return 4;
    }

    int error = 0;
    std::unique_ptr<libraw_processed_image_t, decltype(&LibRaw::dcraw_clear_mem)> rgb(
        raw.dcraw_make_mem_image(&error), LibRaw::dcraw_clear_mem);
    const bool rotated = sizes.flip & 4;
    if (error || !rgb || rgb->type != LIBRAW_IMAGE_BITMAP || rgb->colors != 3 || rgb->bits != 16 ||
        rgb->width != (rotated ? sizes.height : sizes.width) || rgb->height != (rotated ? sizes.width : sizes.height) ||
        rgb->data_size != size_t(rgb->width) * rgb->height * 6) return 4;
    if (!writeTIFF(*rgb, destination)) return 5;
    std::printf("{\"compression\":%d,\"decoder\":\"%s\",\"raw\":[%u,%u],\"crop\":[%u,%u,%u,%u],"
                "\"flip\":%d,\"black\":%u,\"white\":%u,\"observed\":[%u,%u],\"betweenLevels\":%u,"
                "\"cameraWB\":[%.9g,%.9g,%.9g],\"output\":[%u,%u]}\n",
                compression, decoder, sizes.raw_width, sizes.raw_height, sizes.left_margin,
                sizes.top_margin, sizes.width, sizes.height, sizes.flip, black, white, low, high, inRange,
                color.cam_mul[0], color.cam_mul[1], color.cam_mul[2], rgb->width, rgb->height);
    return 0;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc != 3) return 4;
        return probe(argv[1], [NSString stringWithUTF8String:argv[2]]);
    }
}
