// Offline Canon EOS R6 Mark III CR3 unpacker for the pinned LibRaw build.
// stdout: SGR6RAW1, little-endian u16 red gain, blue gain, focal mm, then CTMD
// 0x4001 (7556 bytes), 0x4015 (1500 bytes), and 7144 x 4760 RGGB u16.
#include <libraw/libraw.h>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
#include <vector>

static_assert(__BYTE_ORDER__ == __ORDER_LITTLE_ENDIAN__);
static constexpr unsigned width = 7144, height = 4760;

static uint16_t u16(const unsigned char *p) {
    uint16_t v;
    std::memcpy(&v, p, sizeof v);
    return v;
}

static uint32_t u32(const unsigned char *p) {
    uint32_t v;
    std::memcpy(&v, p, sizeof v);
    return v;
}

struct Metadata {
    const std::vector<unsigned char> &file;
    const unsigned char *color = nullptr;
    const unsigned char *lens = nullptr;
    bool model = false;
    bool invalid = false;
};

// LibRaw passes the absolute base of each CTMD item's own TIFF header.
// Never follow a tag outside that item, or use a second copy to replace it.
static void capture(void *context, int tag, int type, int length, unsigned order, void *stream, INT64 base) {
    auto &m = *static_cast<Metadata *>(context);
    if (m.invalid) return;
    // LibRaw normalizes the model from Canon's numeric ID, so check the original IFD0 text too.
    if (tag == 0x100110) {
        constexpr char model[] = "Canon EOS R6 Mark III";
        char text[sizeof model];
        auto *input = static_cast<LibRaw_abstract_datastream *>(stream);
        m.invalid = m.model || type != 2 || length != sizeof model ||
                    input->read(text, 1, sizeof text) != sizeof text || std::memcmp(text, model, sizeof model);
        m.model = !m.invalid;
        return;
    }
    if (tag != 0x88927c && tag != 0x98927c) return;
    m.invalid = true;
    const bool color = tag == 0x88927c;
    auto &result = color ? m.color : m.lens;
    if (result || type != 7 || order != 0x4949 || length < 14 || length > (1 << 20) ||
        base < 0 || size_t(base) > m.file.size() || size_t(length) > m.file.size() - size_t(base)) return;
    const auto *p = m.file.data() + base;
    if (std::memcmp(p, "II*\0\x08\0\0\0", 8)) return;
    const unsigned n = u16(p + 8);
    // CTMD omits the usual TIFF next-IFD field. Payload starts after the last entry.
    const unsigned end = 10 + 12 * n;
    if (end > unsigned(length)) return;
    for (unsigned i = 0; i < n; ++i) {
        const auto *row = p + 10 + i * 12;
        if (u16(row) != (color ? 0x4001 : 0x4015)) continue;
        const auto offset = u32(row + 8);
        if (result || u16(row + 2) != (color ? 3 : 7) || u32(row + 4) != (color ? 3778 : 1500) ||
            offset < end || offset > unsigned(length) || (color ? 7556u : 1500u) > unsigned(length) - offset) return;
        result = p + offset;
    }
    m.invalid = !result;
}

static bool supported(LibRaw &raw, size_t length) {
    const auto &d = raw.imgdata;
    const auto &s = d.sizes;
    const auto &m = d.makernotes.canon;
    const auto &crop = s.raw_inset_crops[0];
    if (!raw.unpack_function_name() || std::strcmp(raw.unpack_function_name(), "crxLoadRaw()") ||
        d.idata.maker_index != LIBRAW_CAMERAMAKER_Canon || d.lens.makernotes.CamID != 0x80000518 ||
        d.idata.dng_version || d.idata.raw_count != 1 || d.idata.filters != 0xb4b4b4b4 ||
        d.other.iso_speed != 100 || m.multishot[1] || m.Quality != 4 || s.flip || s.pixel_aspect != 1 ||
        s.raw_width != width || s.raw_height != height || s.left_margin != 158 || s.top_margin != 96 ||
        s.width != 6986 || s.height != 4664 || crop.cleft != 172 || crop.ctop != 108 ||
        crop.cwidth != 6960 || crop.cheight != 4640) return false;

    // Quality 7 denotes C-RAW. Also require the measured lossless CMP1
    // track so a quality tag alone cannot enable another compression mode.
    const auto &u = raw.get_internal_data_pointer()->unpacker_data;
    const int i = u.crx_track_selected;
    if (i < 0 || i >= LIBRAW_CRXTRACKS_MAXCOUNT) return false;
    const auto &track = u.crx_header[i];
    if (track.MediaType != 1 || track.f_width != width || track.f_height != height ||
        track.nBits != 14 || track.nPlanes != 4 || track.cfaLayout || track.encType || track.imageLevels ||
        track.MediaOffset < 0 || size_t(track.MediaOffset) > length || !track.MediaSize ||
        track.MediaSize > length - size_t(track.MediaOffset)) return false;

    const auto focal = d.other.focal_len;
    return (focal == 20 && m.RF_lensID == 327 && !std::strcmp(d.lens.Lens, "RF20mm F1.4 L VCM")) ||
           (focal == 45 && m.RF_lensID == 330 && !std::strcmp(d.lens.Lens, "RF45mm F1.2 STM")) ||
           (focal == 50 && m.RF_lensID == 325 && !std::strcmp(d.lens.Lens, "RF50mm F1.4 L VCM"));
}

static bool validSensor(const libraw_data_t &d) {
    const auto &m = d.makernotes.canon;
    const auto &sensor = d.rawdata;
    const auto &s = sensor.sizes;
    const auto &c = sensor.color;
    if (!sensor.raw_image || sensor.raw_image != sensor.raw_alloc || s.raw_width != width ||
        s.raw_height != height || s.raw_pitch != 2 * width || m.AverageBlackLevel != 512 ||
        m.SpecularWhiteLevel != 13995 || c.maximum != 16383 || c.cblack[4] || c.cblack[5] ||
        (c.black != 511 && c.black != 512) || c.as_shot_wb_applied ||
        c.cam_mul[1] != 1024 || c.cam_mul[3] != 1024) return false;
    for (int i = 0; i < 4; ++i) {
        const float gain = c.cam_mul[i];
        if (!(gain >= 1024 && gain <= 16383 && std::trunc(gain) == gain) ||
            m.ChannelBlackLevel[i] != 512 || c.linear_max[i] != 13995 || c.cblack[i] > 512 - c.black) return false;
    }
    return true;
}

static int fail(const char *message) {
    std::fprintf(stderr, "%s\n", message);
    return 1;
}

int main(int argc, char **argv) {
    if (argc != 2) return fail("Expected one original EOS R6 Mark III CR3.");
    const int fd = open(argv[1], O_RDONLY | O_NONBLOCK);
    if (fd < 0) return fail("Cannot open input.");
    struct stat st{};
    if (fstat(fd, &st) || !S_ISREG(st.st_mode) || st.st_size < 16 || st.st_size > (256 << 20)) {
        close(fd);
        return fail("Expected a bounded regular CR3 file.");
    }
    std::vector<unsigned char> file(st.st_size);
    size_t done = 0;
    while (done < file.size()) {
        const auto n = read(fd, file.data() + done, file.size() - done);
        if (n <= 0) break;
        done += n;
    }
    close(fd);
    if (done != file.size()) return fail("Incomplete input.");
    if (std::memcmp(file.data() + 4, "ftypcrx ", 8)) return fail("Expected Canon CR3 input.");
    Metadata metadata{file};
    LibRaw raw(LIBRAW_OPTIONS_NO_DATAERR_CALLBACK);
    raw.imgdata.rawparams.max_raw_memory_mb = 256;
    raw.set_exifparser_handler(capture, &metadata);
    if (raw.open_buffer(file.data(), file.size()) || raw.error_count() || !metadata.model || !supported(raw, file.size()))
        return fail("Expected a supported full-size upright ISO 100 R6 Mark III RAW, excluding C-RAW.");
    if (metadata.invalid || !metadata.color || !metadata.lens) return fail("Invalid Canon CTMD metadata.");
    if (raw.unpack() || raw.error_count() || !validSensor(raw.imgdata)) return fail("Invalid sensor samples or calibration.");
    const auto &d = raw.imgdata;
    const auto &g = d.rawdata.color.cam_mul;
    const uint16_t header[] = {uint16_t(g[0]), uint16_t(g[2]), uint16_t(d.other.focal_len)};
    if (std::fwrite("SGR6RAW1", 1, 8, stdout) != 8 ||
        std::fwrite(header, 1, sizeof header, stdout) != sizeof header ||
        std::fwrite(metadata.color, 1, 7556, stdout) != 7556 ||
        std::fwrite(metadata.lens, 1, 1500, stdout) != 1500 ||
        std::fwrite(d.rawdata.raw_image, width * 2, height, stdout) != height ||
        std::fflush(stdout)) return fail("Incomplete sensor output.");
    return 0;
}
