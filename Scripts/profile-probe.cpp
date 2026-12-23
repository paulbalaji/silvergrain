// Optional local lab probe. Link the Zig probe object with LibRaw's libraw_r.a and -lz.
// Usage: probe FILE.RAW PROFILE.dcp KELVIN
#include <libraw/libraw.h>
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <string>
#include <vector>

extern "C" int sg_dcp_probe(const uint8_t *bytes, size_t len, const char *model, double kelvin,
                            const double *neutral, const uint16_t *rgbx, size_t pixels, double *stats);

// The matrix probe assumes identity CameraCalibration and unity AnalogBalance.
// LibRaw may copy matrices from a different IFD without copying its presence flags.
static bool compatible(const libraw_colordata_t &color) {
    for (int i = 0; i < 3; ++i)
        if (color.dng_levels.analogbalance[i] != 1) return false;
    for (const auto &illuminant : color.dng_color) {
        bool absent = !(illuminant.parsedfields & LIBRAW_DNGFM_CALIBRATION);
        bool identity = true;
        for (int i = 0; i < 3; ++i) {
            for (int j = 0; j < 3; ++j) {
                const float value = illuminant.calibration[i][j];
                absent &= value == 0;
                identity &= value == (i == j ? 1 : 0);
            }
        }
        if (!absent && !identity) return false;
    }
    return true;
}

static int probe(const char *source, const char *profile, const char *temperature, double *stats) {
    char *end = nullptr;
    const double kelvin = std::strtod(temperature, &end);
    if (*end || !std::isfinite(kelvin) || kelvin <= 0) return 4;

    std::ifstream file(profile, std::ios::binary | std::ios::ate);
    const std::streamoff length = file.tellg();
    if (length <= 0 || length > 64 * 1024 * 1024) return 1;
    std::vector<uint8_t> bytes(static_cast<size_t>(length));
    if (!file.seekg(0).read(reinterpret_cast<char *>(bytes.data()), length)) return 1;

    LibRaw raw(LIBRAW_OPTIONS_NO_DATAERR_CALLBACK);
    auto &data = raw.imgdata;
    auto &p = data.params;
    p.output_color = 0; // camera RGB
    p.output_bps = 16;
    p.gamm[0] = p.gamm[1] = 1;
    p.user_flip = 0;
    p.use_fuji_rotate = 0;
    p.use_auto_wb = p.use_camera_wb = 0;
    for (float &gain : p.user_mul) gain = 1;
    p.no_auto_bright = 1;
    p.adjust_maximum_thr = 0; // keep the sensor white level independent of scene content
    p.no_auto_scale = 0; // retain black subtraction and white-level scaling to 16 bits

    if (raw.open_file(source) || raw.unpack() || raw.error_count()) return 4;
    const auto &id = data.idata;
    const auto &color = data.color;
    if (!id.filters || id.colors != 3 || std::strncmp(id.cdesc, "RGB", 3) ||
        color.as_shot_wb_applied || (id.dng_version && !compatible(color))) return 3;
    if (color.maximum <= color.black || color.maximum > 65535 ||
        (data.process_warnings & LIBRAW_WARN_BAD_CAMERA_WB)) return 4;

    for (int i = 0; i < 4; ++i)
        if (color.cblack[i] >= color.maximum - color.black) return 4;

    const bool canon = id.maker_index == LIBRAW_CAMERAMAKER_Canon && !id.dng_version;
    // LibRaw substitutes four unity gains (1024) for Canon multishot WB.
    const auto &multi = data.makernotes.canon.multishot;
    if (canon && multi[0] && multi[1] && color.cam_mul[0] == 1024 && color.cam_mul[1] == 1024 &&
        color.cam_mul[2] == 1024 && color.cam_mul[3] == 1024) return 3;

    double neutral[3];
    for (int i = 0; i < 3; ++i) {
        const double gain = color.cam_mul[i];
        if (!std::isfinite(gain) || gain <= 0) return 4;
        neutral[i] = 1 / gain;
    }
    // Canon stores RGBG multipliers. Average the two neutral green responses
    // when both are present, since demosaicing produces one green plane.
    if (canon && color.cam_mul[3] > 0)
        neutral[1] = (neutral[1] + 1.0 / color.cam_mul[3]) / 2;
    const double peak = std::max({neutral[0], neutral[1], neutral[2]});
    for (double &value : neutral) value /= peak;

    // LibRaw removes a leading make from model during identification.
    std::string model = color.UniqueCameraModel;
    if (model.empty()) {
        if (!id.make[0] || !id.model[0]) return 4;
        model = std::string(id.make) + " " + id.model;
    }
    if (raw.dcraw_process() || raw.error_count() || !data.image || !color.maximum) return 4;
    if (id.colors != 3 || data.sizes.flip != 0) return 3;
    for (int i = 0; i < 3; ++i)
        if (color.pre_mul[i] != 1) return 3;

    // Read the native linear buffer directly, before any output gamma or rotation.
    const size_t pixels = size_t(data.sizes.width) * data.sizes.height;
    if (!pixels) return 4;
    // The synchronous probe reads RGB at a four-uint16 stride. LibRaw owns
    // the buffer through the call and releases it on destruction.
    return sg_dcp_probe(bytes.data(), bytes.size(), model.c_str(), kelvin, neutral, data.image[0], pixels, stats);
}

int main(int argc, char **argv) {
    int status = 4;
    double stats[4] = {};
    try {
        if (argc == 4) status = probe(argv[1], argv[2], argv[3], stats);
    } catch (...) {
        status = 4;
    }
    if (status) {
        std::printf("{\"error\":%d}\n", status);
        return status;
    }
    std::printf("{\"sampled\":%.0f,\"hueSatChanged\":%.0f,\"lookChanged\":%.0f,\"meanAbsChange\":%.17g}\n",
                stats[0], stats[1], stats[2], stats[3]);
    return 0;
}
