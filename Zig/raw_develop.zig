//! As Shot, controlled Adobe Color. Own only unbalanced linear camera codes
//! and photo metadata. The DCP and decoded XMP are borrowed per Look call.
const std = @import("std");
const sdr = @import("sdr_profile.zig");
const dng = @import("dng_warp.zig");
const gr3 = @import("gr3_dng.zig");
const profile = @import("profile_render.zig");
const Transform = @import("profile_probe.zig").Transform;
const Camera = [3]u16;
const Pixel = [4]u16;
const allocator = std.heap.page_allocator;

const Prepared = struct {
    model: enum { q3, gr3 },
    // A landscape GR III crop occupies the prefix of the active allocation.
    storage: []Camera,
    width: usize,
    height: usize,
    neutral: [3]f64,
    baseline: f64,
    floor: f64 = 0,
    reverse: bool = false,
    reduced: bool = false,

    fn pixels(self: *const Prepared) []Camera {
        return self.storage[0 .. self.width * self.height];
    }
};

fn decode(data: []const u8, frame: *Prepared) c_int {
    if (gr3.parse(data)) |input| {
        const w, const h = gr3.dimensions(input.orientation);
        frame.* = .{
            .model = .gr3,
            .storage = @import("gr3_frame.zig").cameraFrame(allocator, input, .profile) catch return 5,
            .width = w,
            .height = h,
            .neutral = input.neutral,
            .baseline = input.baseline,
            .reverse = input.orientation == 6,
        };
    } else |_| {
        var geometry: [17]f64 = undefined;
        if (!dng.sg_q3_geometry(data.ptr, data.len, &geometry)) return 1;
        const w: usize = @intFromFloat(geometry[0]);
        const h: usize = @intFromFloat(geometry[1]);
        const cal = dng.q3Calibration(data) catch return 3;
        // The Q3 v2 profile selects the low ISO green interpolation.
        const noise = sdr.q3Noise(.prophoto, true, dng.q3ImportIso(data) catch 0, true);
        frame.* = .{
            .model = .q3,
            .storage = sdr.corrected(allocator, data, geometry, cal.neutral, w, h, true, noise) catch return 5,
            .width = w,
            .height = h,
            .neutral = cal.neutral,
            .baseline = 0,
        };
    }
    return 0;
}

pub export fn sg_raw_prepare(bytes: [*]const u8, len: usize, out: *?*Prepared, w: *usize, h: *usize) c_int {
    const frame = allocator.create(Prepared) catch return 5;
    const status = decode(bytes[0..len], frame);
    if (status != 0) {
        allocator.destroy(frame);
        return status;
    }
    frame.floor = sdr.estimateBlack(allocator, frame.pixels(), frame.width, frame.neutral) catch {
        sg_raw_release(frame);
        return 6;
    };
    w.* = frame.width;
    h.* = frame.height;
    out.* = frame;
    return 0;
}

pub export fn sg_raw_release(frame: ?*Prepared) void {
    const f = frame orelse return;
    allocator.free(f.storage);
    allocator.destroy(f);
}

// Measure footprint overlap in integer units. Each source pixel spans
// dst.width by dst.height units, each output spans src.width by src.height.
const Reduction = struct {
    src: *const Prepared,
    dst: *Prepared,

    fn run(self: *const Reduction, index: usize, ok: *bool) void {
        const src = self.src;
        const dst = self.dst;
        const area = src.width * src.height;
        var y = index;
        while (y < dst.height) : (y += sdr.workers) {
            const top = y * src.height;
            const bottom = top + src.height;
            for (0..dst.width) |x| {
                const left = x * src.width;
                const right = left + src.width;
                var sum = [3]u64{ 0, 0, 0 };
                for (top / dst.height..(bottom - 1) / dst.height + 1) |sy| {
                    const dy = @min(bottom, (sy + 1) * dst.height) - @max(top, sy * dst.height);
                    for (left / dst.width..(right - 1) / dst.width + 1) |sx| {
                        const dx = @min(right, (sx + 1) * dst.width) - @max(left, sx * dst.width);
                        const pixel = src.storage[sy * src.width + sx];
                        inline for (0..3) |c| sum[c] += pixel[c] * dx * dy;
                    }
                }
                const out = &dst.storage[y * dst.width + x];
                inline for (0..3) |c| out[c] = @intCast((sum[c] + area / 2) / area);
            }
        }
        ok.* = true;
    }
};

pub export fn sg_raw_reduce(src: *const Prepared, w: usize, h: usize, out: *?*Prepared) c_int {
    if (w == 0 or h == 0 or w >= src.width or h >= src.height) return 2;
    const dst = allocator.create(Prepared) catch return 5;
    dst.* = src.*;
    dst.width = w;
    dst.height = h;
    dst.reduced = true;
    dst.storage = allocator.alloc(Camera, w * h) catch {
        allocator.destroy(dst);
        return 5;
    };
    const reduction = Reduction{ .src = src, .dst = dst };
    sdr.parallel(&reduction, Reduction.run) catch {
        sg_raw_release(dst);
        return 5;
    };
    out.* = dst;
    return 0;
}

pub export fn sg_raw_look(frame: *const Prepared, dcp: [*]const u8, dcp_len: usize, rgba: [*]Pixel, w: usize, h: usize, table: [*]const u8, table_len: usize, points: [*]const u8, points_len: usize, exposure: f64) c_int {
    if (w != frame.width or h != frame.height) return 2;
    if (exposure != 0) return 8;
    const p = @import("dcp.zig").parse(dcp[0..dcp_len]) catch return 4;
    const q3 = frame.model == .q3;
    const name = if (q3) "Adobe Standard v2" else "Adobe Standard";
    if (!std.mem.eql(u8, p.name, name) or p.curve != null or p.disable_black) return 4;
    const ev = frame.baseline + p.exposure_offset + exposure;
    if (!std.math.isFinite(ev) or @abs(ev) > 32 or (q3 and ev < 0)) return 4;
    const transform = Transform.init(p, if (q3) "LEICA Q3" else "RICOH GR III", 0, frame.neutral) catch return 4;
    const look = @import("enhanced_profile.zig").init(table[0..table_len], points[0..points_len]) catch return 8;
    defer look.deinit();
    var response: profile.Response = undefined;
    profile.sg_fitted_response(&response);
    const ramp = @exp2(ev);
    const job = sdr.Render{
        .sensor = if (q3)
            .{ .q3 = (sdr.controlledExposure(transform.neutral, ev, false) catch return 4)[1] }
        else if (sdr.gr3Shoulder(transform.neutral, ramp, .prophoto, 0, false) catch return 4) |patch|
            .{ .gr3_shoulder = patch }
        else
            .{ .gr3 = .standard },
        .treatment = .prophoto,
        .camera = frame.pixels(),
        .rgba = rgba[0 .. w * h],
        .width = w,
        .transform = transform,
        .ramp = ramp,
        .black = @min(1.0 / 256.0, ramp * frame.floor),
        .look = look,
        .response = &response,
    };
    if (frame.reduced) {
        tryPreview(&job) catch return 7;
    } else {
        const status = sdr.finishProfile(job);
        if (status != 0) return status;
    }
    if (frame.reverse) std.mem.reverse(Pixel, job.rgba);
    return 0;
}

// The preview samples the same point transform on a tetrahedral grid.
// Space knots more closely in shadows and evaluate only occupied vertices.
// A vertex is a uniform patch: no sensor-scale green or colour detail halo.
const steps = 128;
const side = steps + 1;
const Axis = struct { lo: usize, fraction: f32 };
const Vec = @Vector(4, f32);

fn knot(i: usize) u16 {
    return @intCast(i + (65535 - steps) * i * i * i / (steps * steps * steps));
}

const Preview = struct {
    job: *const sdr.Render,
    axis: []const Axis,
    cube: []u64,

    fn vertex(self: *const Preview, point: *sdr.Render, index: usize) !Vec {
        // Workers may compute the same vertex. Publish the entire opaque
        // pixel in one word, reserving zero for an unevaluated vertex.
        const slot = &self.cube[index];
        var word = @atomicLoad(u64, slot, .monotonic);
        if (word == 0) {
            point.camera[0] = .{ knot(index % side), knot(index / side % side), knot(index / (side * side)) };
            const rgb = @import("import_scene.zig").proPhotoCodes(try point.develop(0));
            word = @bitCast(Pixel{ rgb[0], rgb[1], rgb[2], 65535 });
            @atomicStore(u64, slot, word, .monotonic);
        }
        return @floatFromInt(@as(@Vector(4, u16), @bitCast(word)));
    }

    fn sample(self: *const Preview, point: *sdr.Render, rgb: Camera) !Pixel {
        const r = self.axis[rgb[0]];
        const g = self.axis[rgb[1]];
        const b = self.axis[rgb[2]];
        const base = r.lo + g.lo * side + b.lo * side * side;
        // Descending fractions select the four corners of one tetrahedron.
        const Step = struct { stride: usize, t: f32 };
        var order = [3]Step{
            .{ .stride = 1, .t = r.fraction },
            .{ .stride = side, .t = g.fraction },
            .{ .stride = side * side, .t = b.fraction },
        };
        inline for (.{ 0, 1, 0 }) |k| {
            if (order[k].t < order[k + 1].t) std.mem.swap(Step, &order[k], &order[k + 1]);
        }
        var value = try self.vertex(point, base);
        var previous = value;
        var index = base;
        for (order) |step| {
            index += step.stride;
            const next = try self.vertex(point, index);
            value += (next - previous) * @as(Vec, @splat(step.t));
            previous = next;
        }
        return @as(@Vector(4, u16), @intFromFloat(@round(value)));
    }

    fn run(self: *const Preview, index: usize, ok: *bool) void {
        var pixel: [1]Camera = undefined;
        var point = self.job.*;
        point.camera = &pixel;
        point.width = 1;
        const n = self.job.camera.len;
        const start = index * n / sdr.workers;
        const end = (index + 1) * n / sdr.workers;
        for (self.job.camera[start..end], self.job.rgba[start..end]) |rgb, *dst| {
            dst.* = self.sample(&point, rgb) catch return;
        }
        ok.* = true;
    }
};

fn tryPreview(job: *const sdr.Render) !void {
    const axis = try allocator.alloc(Axis, 65536);
    defer allocator.free(axis);
    for (0..steps) |i| {
        const lo = knot(i);
        const hi = knot(i + 1);
        const span: f32 = @floatFromInt(hi - lo);
        for (lo..hi) |code| axis[code] = .{ .lo = i, .fraction = @as(f32, @floatFromInt(code - lo)) / span };
    }
    axis[65535] = .{ .lo = steps - 1, .fraction = 1 };
    const cube = try allocator.alloc(u64, side * side * side);
    defer allocator.free(cube);
    @memset(cube, 0);
    const preview = Preview{ .job = job, .axis = axis, .cube = cube };
    try sdr.parallel(&preview, Preview.run);
}

test "RAW prepare rejects incomplete input without publishing a partial frame" {
    var frame: ?*Prepared = null;
    var w: usize = 1;
    var h: usize = 2;
    try std.testing.expectEqual(1, sg_raw_prepare("", 0, &frame, &w, &h));
    const data = gr3.fixture();
    try std.testing.expectEqual(5, sg_raw_prepare(&data, data.len, &frame, &w, &h));
    try std.testing.expect(frame == null and w == 1 and h == 2);
    sg_raw_release(frame);
}

test "RAW prepare decodes a constant GR III strip and keeps the active crop after input release" {
    // Category zero takes a single zero bit. All predictions remain 8192.
    const payload = 72 + gr3.sensor_width * gr3.sensor_height / 8 + 2;
    var frame: ?*Prepared = null;
    defer sg_raw_release(frame);
    var w: usize = 0;
    var h: usize = 0;
    {
        const data = try std.testing.allocator.alloc(u8, 656 + payload);
        defer std.testing.allocator.free(data);
        data[0..660].* = gr3.fixture();
        dng.field(data, 286, .little, 279, 4, 1, payload);
        const jpeg = data[656..];
        @memset(jpeg, 0);
        _ = try std.fmt.hexToBytes(jpeg, "ffd8ffc3000e0e0fe00bf002001100011100ffc4002200");
        jpeg[23] = 1;
        jpeg[27] = 14;
        for (jpeg[39..54], 0..) |*code, i| code.* = @intCast(i);
        _ = try std.fmt.hexToBytes(jpeg[54..], "ffe000040000ffda000a0200000100010000");
        @memcpy(jpeg[payload - 2 ..], "\xff\xd9");
        try std.testing.expectEqual(0, sg_raw_prepare(data.ptr, data.len, &frame, &w, &h));
    }
    const f = frame.?;
    try std.testing.expect(w == gr3.width and h == gr3.height and f.pixels().len == w * h);
    try std.testing.expect(f.model == .gr3 and !f.reverse and !f.reduced);
    try std.testing.expectEqual(@as(f64, 0), f.floor);
    const code = @as(u16, @intFromFloat(@as(f32, 8192 - 64) * (65535.0 / (16314.0 - 64.0))));
    try std.testing.expectEqual(code, f.pixels()[0][0]);
    try std.testing.expectEqual(code, f.pixels()[w * h - 1][2]);
}

test "RAW reduction shares fractional footprints and preserves full-size calibration" {
    const row = [_]Camera{ @splat(0), @splat(12), @splat(60) };
    var pixels = row ++ row;
    const src = Prepared{
        .model = .q3,
        .storage = &pixels,
        .width = 3,
        .height = 2,
        .neutral = .{ 0.5, 1, 0.75 },
        .floor = 0.001,
        .baseline = 0,
    };
    var out: ?*Prepared = null;
    defer sg_raw_release(out);
    try std.testing.expectEqual(2, sg_raw_reduce(&src, 0, 1, &out));
    try std.testing.expectEqual(2, sg_raw_reduce(&src, 4, 1, &out));
    try std.testing.expectEqual(0, sg_raw_reduce(&src, 2, 1, &out));
    @memset(&pixels, @splat(0));
    try std.testing.expectEqualSlices(Camera, &.{ @splat(4), @splat(44) }, out.?.pixels());
    try std.testing.expectEqual(src.floor, out.?.floor);
    try std.testing.expectEqual(src.neutral, out.?.neutral);
    try std.testing.expect(out.?.reduced);
}

fn testProfile(model: []const u8, name: []const u8) [192]u8 {
    var bytes: [192]u8 = @splat(0);
    @memcpy(bytes[0..10], "IIRC\x08\x00\x00\x00\x05\x00");
    dng.field(&bytes, 10, .little, 50708, 2, @intCast(model.len + 1), 80);
    dng.field(&bytes, 22, .little, 50721, 10, 9, 112);
    dng.field(&bytes, 34, .little, 50936, 2, @intCast(name.len + 1), 94);
    dng.field(&bytes, 46, .little, 50964, 10, 9, 112);
    dng.field(&bytes, 58, .little, 51109, 10, 1, 184);
    @memcpy(bytes[80..][0..model.len], model);
    @memcpy(bytes[94..][0..name.len], name);
    for (0..10) |i| {
        bytes[112 + 8 * i] = @intFromBool(i % 4 == 0 or i == 9);
        bytes[116 + 8 * i] = 1;
    }
    return bytes;
}

test "RAW Look validates the profile and EV, preserves camera samples and reverses a GR III portrait" {
    const original = [_]Camera{ @splat(0), @splat(knot(48)), @splat(knot(80)), @splat(65535) };
    var pixels = original;
    var frame = Prepared{
        .model = .gr3,
        .storage = &pixels,
        .width = 2,
        .height = 2,
        .neutral = @splat(1),
        .baseline = 0,
        .reverse = true,
    };
    const gr = testProfile("RICOH GR III", "Adobe Standard");
    const q = testProfile("LEICA Q3", "Adobe Standard v2");
    var table: [24 + 36 * 16 * 16 * 12]u8 = undefined;
    @import("enhanced_profile.zig").fixture(&table);
    const points = std.mem.asBytes(&[_]f32{ 0, 0, 1, 1 });
    var out: [4]Pixel = @splat(@splat(1));
    try std.testing.expectEqual(2, sg_raw_look(&frame, &gr, gr.len, &out, 1, 4, &table, table.len, points, points.len, 0));
    try std.testing.expectEqual(8, sg_raw_look(&frame, &gr, gr.len, &out, 2, 2, &table, table.len, points, points.len, 1));
    try std.testing.expectEqual(4, sg_raw_look(&frame, &q, q.len, &out, 2, 2, &table, table.len, points, points.len, 0));
    try std.testing.expectEqual(8, sg_raw_look(&frame, &gr, gr.len, &out, 2, 2, "", 0, points, points.len, 0));
    try std.testing.expectEqual(@as(Pixel, @splat(1)), out[0]);
    try std.testing.expectEqual(0, sg_raw_look(&frame, &gr, gr.len, &out, 2, 2, &table, table.len, points, points.len, 0));
    try std.testing.expect(out[0][0] > out[1][0] and out[1][0] > out[2][0] and out[2][0] > out[3][0]);
    for (out) |pixel| try std.testing.expectEqual(65535, pixel[3]);
    frame.model = .q3;
    frame.reverse = false;
    frame.reduced = true;
    var preview: [4]Pixel = undefined;
    try std.testing.expectEqual(0, sg_raw_look(&frame, &q, q.len, &preview, 2, 2, &table, table.len, points, points.len, 0));
    std.mem.reverse(Pixel, &out);
    try std.testing.expectEqual(out, preview);
    try std.testing.expectEqual(original, pixels);
}
