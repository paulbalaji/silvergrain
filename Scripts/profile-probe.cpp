// Optional local lab probe. Link the Zig probe object with LibRaw's libraw_r.a and -lz.
// Usage: probe FILE.RAW PROFILE.dcp KELVIN|auto [--output NEW_DIRECTORY [--zr-directional|--zr-relative|--gr3-directional|--a7iv-directional|--dht|--dht-aahd|--dht-aahd-green|--dht-dcb [--canon-levels]]]
#include <libraw/libraw.h>
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <iomanip>
#include <memory>
#include <string>
#include <sys/stat.h>
#include <unistd.h>
#include <vector>

extern "C" int sg_dcp_probe(const uint8_t *bytes, size_t len, const char *model, double kelvin,
                            const double *neutral, const uint16_t *rgbx, size_t pixels, double *stats);

extern "C" bool sg_a7iv_directional(const uint16_t *raw, uint16_t *rgbx, const double *neutral);
extern "C" bool sg_gr3_directional(const uint16_t *raw, uint16_t *rgbx, const double *neutral);
extern "C" bool sg_zr_directional(const uint16_t *raw, uint16_t *rgbx, const double *neutral);
extern "C" bool sg_zr_relative(const uint16_t *raw, uint16_t *rgbx, const double *neutral);
extern "C" void sg_blend_dht(uint16_t *dht, const uint16_t *secondary, size_t pixels, bool green);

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

// The R6 lossless conversion keeps the entire CR3 raster. DHT and DCB
// need the same real neighbours just outside its narrower ActiveArea.
static bool prepareR6Dng(LibRaw &raw, const std::string &model, double *neutral) {
    auto &data = raw.imgdata;
    auto &sensor = data.rawdata;
    auto &s = sensor.sizes;
    const auto &crop = s.raw_inset_crops[0];
    const auto &color = sensor.color;
    if (model != "Canon EOS R6 Mark III" || !sensor.iparams.dng_version || data.other.iso_speed != 100 ||
        !raw.unpack_function_name() || std::strcmp(raw.unpack_function_name(), "lossless_dng_load_raw()") ||
        sensor.iparams.raw_count != 1 || sensor.iparams.filters != 0xb4b4b4b4 ||
        !sensor.raw_image || s.raw_pitch != 7144 * sizeof(uint16_t) ||
        s.raw_width != 7144 || s.raw_height != 4760 || s.flip ||
        s.left_margin != 162 || s.top_margin != 98 || s.width != 6982 || s.height != 4662 ||
        crop.cleft != 172 || crop.ctop != 108 || crop.cwidth != 6960 || crop.cheight != 4640 ||
        color.black || color.maximum != 13995 || color.cblack[4] != 2 || color.cblack[5] != 2)
        return false;
    for (int c = 0; c < 4; ++c)
        if (color.cblack[c] || color.cblack[6 + c] != 512) return false;

    // Canon records integer red and blue gains relative to green = 1024.
    // The converted AsShotNeutral has six decimal places. Only recover
    // gains whose reciprocals agree at that precision.
    if (neutral[1] != 1) return false;
    for (int c : {0, 2}) {
        const double gain = std::round(1024 / neutral[c]);
        if (gain < 1024 || gain > 16383 || std::abs(1024 / gain - neutral[c]) > 6e-7) return false;
        neutral[c] = 1024 / gain;
    }

    s.left_margin = 158;
    s.top_margin = 96;
    s.iwidth = s.width = 6986;
    s.iheight = s.height = 4664;
    data.sizes = s;
    return true;
}

// Compare the Canon MakerNote levels with lossless mosaic DNG exports.
// LibRaw applies user_sat after subtracting black (dcraw_process.cpp).
static bool useCanonLevels(LibRaw &raw, const std::string &model) {
    auto &data = raw.imgdata;
    const auto &notes = data.makernotes.canon;
    const auto &color = data.rawdata.color;
    const int black = notes.AverageBlackLevel, white = notes.SpecularWhiteLevel;
    if (model != "Canon EOS R6 Mark III" || !raw.unpack_function_name() ||
        std::strcmp(raw.unpack_function_name(), "crxLoadRaw()") || data.idata.raw_count != 1 ||
        black <= 0 || white <= black || unsigned(white) > color.maximum ||
        color.cblack[4] || color.cblack[5]) return false;
    // LibRaw can estimate 511 plus one code on an individual channel.
    // Override both parts together when the recorded levels are uniform.
    const unsigned maxOffset = data.other.iso_speed == 100 && black == 512 && white == 13995 && color.black == 511 ? 1 : 0;
    for (int i = 0; i < 4; ++i)
        if (notes.ChannelBlackLevel[i] != black || color.linear_max[i] != unsigned(white) ||
            color.cblack[i] > maxOffset) return false;
    for (int &value : data.params.user_cblack) value = 0;
    data.params.user_black = black;
    data.params.user_sat = white - black;
    return true;
}

enum class Demosaic { Default, Dht, Blend, Green, Dcb, Zr, ZrRelative, Gr3, A7iv };

static auto directional(Demosaic method) -> decltype(&sg_zr_directional) {
    switch (method) {
        case Demosaic::Zr: return sg_zr_directional;
        case Demosaic::ZrRelative: return sg_zr_relative;
        case Demosaic::Gr3: return sg_gr3_directional;
        case Demosaic::A7iv: return sg_a7iv_directional;
        default: return nullptr;
    }
}

// The optional export supports rectangular Bayer mosaics with a single
// post-black scale. Read the unpacked metadata, which dcraw_process
// copies and then changes (notably the flip, black and maximum fields).
static int exportFrame(const char *folder, LibRaw &raw, const std::string &model,
                       const double *neutral, bool canonLevels, Demosaic method) {
    const auto &data = raw.imgdata;
    const auto &sensor = data.rawdata;
    const auto &s = sensor.sizes;
    const auto &color = sensor.color;
    const auto filters = sensor.iparams.filters;
    const auto progress = directional(method) ? LIBRAW_PROGRESS_PRE_INTERPOLATE : LIBRAW_PROGRESS_INTERPOLATE;
    if (!sensor.raw_image || sensor.raw_image != sensor.raw_alloc || !raw.unpack_function_name() ||
        raw.is_fuji_rotated() || raw.is_floating_point() ||
        filters <= 1000 || filters != (filters & 255u) * 0x01010101u ||
        s.flip < 0 || s.flip > 7 || s.pixel_aspect != 1 || !s.width || !s.height ||
        s.left_margin + s.width > s.raw_width || s.top_margin + s.height > s.raw_height ||
        s.raw_pitch != sizeof(uint16_t) * s.raw_width ||
        data.sizes.width != s.width || data.sizes.height != s.height ||
        !(data.progress_flags & progress)) return 3;
    for (unsigned char c : model) if (c < 32 || c > 126) return 3;

    unsigned white = color.maximum;
    const auto *levels = color.cblack;
    const bool perChannel = model == "Canon EOS 5D Mark IV" && !sensor.iparams.dng_version &&
        sensor.iparams.maker_index == LIBRAW_CAMERAMAKER_Canon &&
        !std::strcmp(raw.unpack_function_name(), "lossless_jpeg_load_raw()") &&
        !data.makernotes.canon.multishot[1] && !levels[4] && !levels[5];
    // LibRaw counts two RAW images for Dual Pixel CR2. Only the primary
    // mosaic of the validated 5D IV layout can use the single-frame path.
    const bool dual = sensor.iparams.raw_count == 2 && perChannel && data.rawparams.shot_select == 0 &&
        s.raw_width == 6880 && s.raw_height == 4544 && s.left_margin == 136 && s.top_margin == 42 &&
        s.width == 6744 && s.height == 4502 && filters == 0xb4b4b4b4 && white == 16383;
    if (sensor.iparams.raw_count != 1 && !dual) return 3;
    uint64_t black[4];
    for (int i = 0; i < 4; ++i) {
        if ((!perChannel && !canonLevels && levels[i] != levels[0]) || data.color.pre_mul[i] != 1) return 3;
        black[i] = uint64_t(color.black) + levels[i];
        const auto level = color.dng_levels.dng_whitelevel[i];
        if (sensor.iparams.dng_version && level && level != white) return 3;
    }
    if (levels[4] || levels[5]) {
        if (!levels[4] || !levels[5] || levels[4] > 2 || levels[5] > 2) return 3;
        for (unsigned i = 1; i < levels[4] * levels[5]; ++i)
            if (levels[6 + i] != levels[6]) return 3;
        for (auto &level : black) level += levels[6];
    }
    const auto nativeBlack = color.black;
    if (canonLevels) {
        for (auto &level : black) level = data.params.user_black;
        white = black[0] + data.params.user_sat;
    }
    // LibRaw adjusts maximum by the common minimum, but subtracts each
    // photosite's own RGBG level before merging the two green planes.
    const auto common = *std::min_element(black, black + 4);
    if (*std::max_element(black, black + 4) >= white || white > 65535 ||
        data.color.maximum != white - common) return 3;
    auto crop = s.raw_inset_crops[0];
    if (dual && (crop.cleft != 148 || crop.ctop != 54 || crop.cwidth != 6720 || crop.cheight != 4480))
        return 3;
    if (!crop.cwidth && !crop.cheight) crop = {s.left_margin, s.top_margin, s.width, s.height};
    if (!crop.cwidth || !crop.cheight || crop.cleft < s.left_margin || crop.ctop < s.top_margin ||
        crop.cleft + crop.cwidth > s.left_margin + s.width ||
        crop.ctop + crop.cheight > s.top_margin + s.height) return 3;

    // Only the validated unrotated, lossless 14-bit NEF. Require a contiguous
    // RGGB active area with no margins before passing the native buffer to Zig.
    const bool zr = method == Demosaic::Zr || method == Demosaic::ZrRelative;
    if (zr && (model != "Nikon ZR" || sensor.iparams.dng_version ||
        sensor.iparams.maker_index != LIBRAW_CAMERAMAKER_Nikon || data.makernotes.nikon.NEFCompression != 3 ||
        std::strcmp(raw.unpack_function_name(), "nikon_load_raw()") ||
        s.width != 6064 || s.height != 4040 || s.raw_width != s.width || s.raw_height != s.height ||
        s.flip != 0 || filters != 0xb4b4b4b4 || common != 1008 || white != 16383 ||
        crop.cleft != 8 || crop.ctop != 4 || crop.cwidth != 6048 || crop.cheight != 4032)) return 3;

    if (method == Demosaic::Gr3 && (model != "RICOH GR III" || !sensor.iparams.dng_version ||
        sensor.iparams.maker_index != LIBRAW_CAMERAMAKER_Ricoh ||
        std::strcmp(raw.unpack_function_name(), "lossless_dng_load_raw()") ||
        s.width != 6020 || s.height != 4024 || s.raw_width != 6112 || s.raw_height != 4064 ||
        s.left_margin != 58 || s.top_margin != 28 || s.flip != 0 || filters != 0xb4b4b4b4 ||
        common != 64 || white != 16314 || crop.cleft != 68 || crop.ctop != 40 ||
        crop.cwidth != 6000 || crop.cheight != 4000)) return 3;

    // ARW2 has twelve padding columns after the upright RGGB active area.
    if (method == Demosaic::A7iv && (model != "Sony ILCE-7M4" || sensor.iparams.dng_version ||
        sensor.iparams.maker_index != LIBRAW_CAMERAMAKER_Sony ||
        std::strcmp(raw.unpack_function_name(), "sony_arw2_load_raw()") ||
        s.width != 7028 || s.height != 4688 || s.raw_width != 7040 || s.raw_height != 4688 ||
        s.left_margin || s.top_margin || s.flip != 0 || filters != 0xb4b4b4b4 ||
        common != 512 || white != 16383 || crop.cleft != 12 || crop.ctop != 8 ||
        crop.cwidth != 7008 || crop.cheight != 4672)) return 3;

    // A measured photosite must survive demosaicing in its own channel.
    // Check every site, including under-black and saturated input, against
    // LibRaw's single-precision scale and integer truncation.
    const float scale = 65535.f / (white - common);
    for (unsigned y = 0; y < s.height; ++y) {
        const auto *row = sensor.raw_image + size_t(y + s.top_margin) * (s.raw_pitch / 2) + s.left_margin;
        for (unsigned x = 0; x < s.width; ++x) {
            const unsigned c = (filters >> (4 * (y % 2) + 2 * (x % 2))) & 3;
            const unsigned value = row[x] > black[c] ? row[x] - black[c] : 0;
            const auto expected = std::min(65535u, unsigned(value * scale));
            if (data.image[size_t(y) * s.width + x][c == 3 ? 1 : c] != expected) return 3;
        }
    }

    if (!folder) return 0; // validate an intermediate demosaic without writing it

    const std::string pixels = std::string(folder) + "/camera.bin";
    const std::string metadata = std::string(folder) + "/meta.json";
    std::vector<uint8_t> row(size_t(s.width) * 6);
    if (mkdir(folder, 0700)) return 4;
    try {
        std::ofstream out;
        out.exceptions(std::ios::badbit | std::ios::failbit);
        out.open(pixels, std::ios::binary);
        size_t low[3] = {}, high[3] = {};
        for (unsigned y = 0; y < s.height; ++y) {
            auto *dest = row.data();
            for (unsigned x = 0; x < s.width; ++x) {
                const auto *rgb = data.image[size_t(y) * s.width + x];
                for (int c = 0; c < 3; ++c) {
                    low[c] += rgb[c] == 0;
                    high[c] += rgb[c] == 65535;
                    *dest++ = uint8_t(rgb[c]);
                    *dest++ = uint8_t(rgb[c] >> 8);
                }
            }
            out.write(reinterpret_cast<const char *>(row.data()), row.size());
        }
        out.close();
        const int orientation[] = {1, 2, 4, 3, 5, 8, 6, 7};
        const auto *linear = color.linear_max;
        out.open(metadata);
        out << std::setprecision(17)
            << "{\"width\":" << s.width << ",\"height\":" << s.height
            << ",\"model\":" << std::quoted(model)
            << ",\"neutral\":[" << neutral[0] << ',' << neutral[1] << ',' << neutral[2] << ']'
            << ",\"orientation\":" << orientation[s.flip] << ",\"flip\":" << s.flip
            << ",\"left\":" << s.left_margin << ",\"top\":" << s.top_margin
            << ",\"rawWidth\":" << s.raw_width << ",\"rawHeight\":" << s.raw_height
            << ",\"crop\":[" << crop.cleft - s.left_margin << ',' << crop.ctop - s.top_margin
            << ',' << crop.cwidth << ',' << crop.cheight << ']'
            << ",\"black\":[" << black[0] << ',' << black[1] << ',' << black[2] << ',' << black[3] << ']'
            << ",\"white\":" << white;
        if (dual) out << ",\"rawCount\":2,\"shotSelect\":0";
        if (method == Demosaic::Zr) out << ",\"demosaic\":\"zr-directional\"";
        if (method == Demosaic::ZrRelative) out << ",\"demosaic\":\"zr-relative\"";
        if (method == Demosaic::Gr3) out << ",\"demosaic\":\"gr3-directional\"";
        if (method == Demosaic::A7iv) out << ",\"demosaic\":\"a7iv-directional\"";
        if (method == Demosaic::Green) out << ",\"aahdWeightsRGB\":[0.125,0.375,0.125]";
        if (method == Demosaic::Dcb) out << ",\"dcbWeightsRGB\":[0.125,0.375,0.125]";
        if (method == Demosaic::Blend) out << ",\"aahdWeight\":0.125";
        if (canonLevels)
            out << ",\"canonLevels\":true,\"nativeBlack\":" << nativeBlack
                << ",\"nativeWhite\":" << color.maximum;
        if (canonLevels && (levels[0] || levels[1] || levels[2] || levels[3]))
            out << ",\"nativeBlackOffsets\":[" << levels[0] << ',' << levels[1] << ',' << levels[2] << ',' << levels[3] << ']';
        out << ",\"linearMax\":[" << linear[0] << ',' << linear[1] << ',' << linear[2] << ',' << linear[3] << ']'
            << ",\"requestedQuality\":" << data.params.user_qual
            << ",\"decoder\":" << std::quoted(raw.unpack_function_name())
            << ",\"libraw\":" << std::quoted(LibRaw::version())
            << ",\"lowRGB\":[" << low[0] << ',' << low[1] << ',' << low[2] << ']'
            << ",\"highRGB\":[" << high[0] << ',' << high[1] << ',' << high[2] << "]}\n";
        out.close();
    } catch (...) {
        std::remove(metadata.c_str());
        std::remove(pixels.c_str());
        rmdir(folder);
        return 4;
    }
    return 0;
}

static int probe(const char *source, const char *profile, const char *temperature,
                 const char *folder, Demosaic method, bool canonLevels, double *stats) {
    double kelvin = 0;
    if (std::strcmp(temperature, "auto")) {
        char *end = nullptr;
        kelvin = std::strtod(temperature, &end);
        if (*end || !std::isfinite(kelvin) || kelvin <= 0) return 4;
    }

    // A raw-only R6 export supplies no matrix statistics. The profile
    // renderer reads both calibration matrices from this same DNG.
    const bool r6Dng = !profile;
    std::vector<uint8_t> bytes;
    if (profile) {
        std::ifstream file(profile, std::ios::binary | std::ios::ate);
        const std::streamoff length = file.tellg();
        if (length <= 0 || length > 64 * 1024 * 1024) return 1;
        bytes.resize(static_cast<size_t>(length));
        if (!file.seekg(0).read(reinterpret_cast<char *>(bytes.data()), length)) return 1;
    }

    LibRaw raw(LIBRAW_OPTIONS_NO_DATAERR_CALLBACK);
    auto &data = raw.imgdata;
    auto &p = data.params;
    if (directional(method)) p.no_interpolation = 1;
    else if (method != Demosaic::Default) p.user_qual = 11; // LibRaw DHT on Bayer frames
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
        color.as_shot_wb_applied || (!r6Dng && id.dng_version && !compatible(color))) return 3;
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
    if (r6Dng && !prepareR6Dng(raw, model, neutral)) return 3;
    if (canonLevels && (!canon || !useCanonLevels(raw, model))) return 3;
    const bool blend = method == Demosaic::Blend || method == Demosaic::Green || method == Demosaic::Dcb;
    auto process = [&]() -> int {
        if (raw.dcraw_process() || raw.error_count() || !data.image || !color.maximum) return 4;
        if (id.colors != 3 || data.sizes.flip != 0 || data.sizes.iwidth != data.sizes.width ||
            data.sizes.iheight != data.sizes.height) return 3;
        for (int i = 0; i < 3; ++i)
            if (color.pre_mul[i] != 1) return 3;
        if (!blend) return 0;

        // LibRaw silently substitutes AHD outside these four merged Bayer layouts.
        const unsigned f = id.filters;
        if ((data.process_warnings & LIBRAW_WARN_FALLBACK_TO_AHD) ||
            (f != 0x16161616 && f != 0x61616161 && f != 0x49494949 && f != 0x94949494)) return 3;
        return exportFrame(nullptr, raw, model, neutral, canonLevels, method);
    };

    // Reuse the same unpacked mosaic. Processing changes parameters, including
    // the scale overrides, so restore the original DHT settings for pass two.
    std::unique_ptr<uint16_t[]> secondary;
    size_t count = 0;
    if (blend) {
        const auto params = p;
        p.user_qual = method == Demosaic::Dcb ? 4 : 12; // DCB or AAHD
        if (int error = process()) return error;
        count = size_t(data.sizes.width) * data.sizes.height;
        secondary.reset(new uint16_t[count * 4]);
        std::memcpy(secondary.get(), data.image, count * sizeof(*data.image));
        raw.free_image();
        p = params;
    }
    if (int error = process()) return error;
    const size_t pixels = size_t(data.sizes.width) * data.sizes.height;
    if (!pixels) return 4;
    if (blend) {
        if (pixels != count) return 3;
        sg_blend_dht(data.image[0], secondary.get(), pixels, method != Demosaic::Blend);
        secondary.reset();
    }
    if (auto interpolate = directional(method)) {
        if (int error = exportFrame(nullptr, raw, model, neutral, canonLevels, method)) return error;
        if (!interpolate(data.rawdata.raw_image, data.image[0], neutral)) return 3;
    }
    if (r6Dng) return exportFrame(folder, raw, model, neutral, false, method);
    // The synchronous probe reads RGB at a four-uint16 stride. LibRaw owns
    // the buffer through the call and releases it on destruction.
    const int status = sg_dcp_probe(bytes.data(), bytes.size(), model.c_str(), kelvin, neutral,
                                    data.image[0], pixels, stats);
    if (status || !folder) return status;
    return exportFrame(folder, raw, model, neutral, canonLevels, method);
}

int main(int argc, char **argv) {
    int status = 4;
    double stats[4] = {};
    try {
        if (argc == 4 && !std::strcmp(argv[1], "--r6-dng"))
            return probe(argv[2], nullptr, "auto", argv[3], Demosaic::Dcb, false, stats);
        const bool canonLevels = argc == 8 && std::strcmp(argv[7], "--canon-levels") == 0;
        Demosaic method = Demosaic::Default;
        if (argc == 7 || canonLevels) {
            if (!std::strcmp(argv[6], "--zr-directional")) method = Demosaic::Zr;
            if (!std::strcmp(argv[6], "--zr-relative")) method = Demosaic::ZrRelative;
            if (!std::strcmp(argv[6], "--gr3-directional")) method = Demosaic::Gr3;
            if (!std::strcmp(argv[6], "--a7iv-directional")) method = Demosaic::A7iv;
            if (!std::strcmp(argv[6], "--dht")) method = Demosaic::Dht;
            if (!std::strcmp(argv[6], "--dht-aahd")) method = Demosaic::Blend;
            if (!std::strcmp(argv[6], "--dht-aahd-green")) method = Demosaic::Green;
            if (!std::strcmp(argv[6], "--dht-dcb")) method = Demosaic::Dcb;
        }
        if (argc == 4 || ((argc == 6 || method != Demosaic::Default) &&
                          !std::strcmp(argv[4], "--output") && *argv[5]))
            status = probe(argv[1], argv[2], argv[3], argc >= 6 ? argv[5] : nullptr, method, canonLevels, stats);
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
