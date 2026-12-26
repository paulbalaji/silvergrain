const std = @import("std");
const sdr = @import("sdr_profile.zig");
const Camera = [3]u16;
const Pixel = [4]u16;
const allocator = std.heap.page_allocator;

// The preview samples the same point transform on a tetrahedral grid.
// Space knots more closely in shadows and evaluate only occupied vertices.
// A vertex is a uniform patch: no sensor-scale green or colour detail halo.
const steps = 128;
const side = steps + 1;
const Axis = struct { lo: usize, fraction: f32 };
const Vec = @Vector(4, f32);

pub fn knot(i: usize) u16 {
    return @intCast(i + (65535 - steps) * i * i * i / (steps * steps * steps));
}

pub const Stop = struct {
    job: sdr.Render,
    direction: enum { down, up, fixed },
    weight: u32,

    pub fn blend(self: *const Stop, previous: Pixel, next: Pixel) Pixel {
        var out = previous;
        inline for (0..3) |i| {
            const a: u32 = previous[i];
            const b: u32 = switch (self.direction) {
                .down => @min(a, next[i]),
                .up => @max(a, next[i]),
                .fixed => next[i],
            };
            out[i] = @intCast((a * (65535 - self.weight) + b * self.weight + 32767) / 65535);
        }
        return out;
    }
};

const Preview = struct {
    stops: []const Stop,
    cube: []u64,

    fn vertex(self: *const Preview, points: []const Stop, index: usize) !Vec {
        // Workers may compute the same vertex. Publish the entire opaque
        // pixel in one word, reserving zero for an unevaluated vertex.
        const slot = &self.cube[index];
        var word = @atomicLoad(u64, slot, .monotonic);
        if (word == 0) {
            // Evaluate the stop sequence once per occupied vertex, then
            // interpolate the result in a single pass over the preview.
            points[0].job.camera[0] = .{ knot(index % side), knot(index / side % side), knot(index / (side * side)) };
            var result: Pixel = undefined;
            for (points, 0..) |*stop, i| {
                const point = &stop.job;
                const rgb: Camera = if (point.gr3_hue) |projection|
                    @splat(try point.gr3HueCode(0, projection))
                else if (point.treatment == .monochrome)
                    @splat(point.monoCode(try point.develop(0)))
                else
                    @import("import_scene.zig").proPhotoCodes(try point.develop(0));
                const code = Pixel{ rgb[0], rgb[1], rgb[2], 65535 };
                result = if (i == 0) code else stop.blend(result, code);
            }
            word = @bitCast(result);
            @atomicStore(u64, slot, word, .monotonic);
        }
        return @floatFromInt(@as(@Vector(4, u16), @bitCast(word)));
    }

    fn sample(self: *const Preview, points: []const Stop, rgb: Camera) !Pixel {
        const r = axis[rgb[0]];
        const g = axis[rgb[1]];
        const b = axis[rgb[2]];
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
        // Nonnegative barycentric weights preserve channel order even
        // at rounding boundaries when only one vertex changes.
        var value: Vec = @splat(0);
        var previous: f32 = 1;
        var index = base;
        for (order) |step| {
            value += try self.vertex(points, index) * @as(Vec, @splat(previous - step.t));
            index += step.stride;
            previous = step.t;
        }
        value += try self.vertex(points, index) * @as(Vec, @splat(previous));
        return @as(@Vector(4, u16), @intFromFloat(@round(value)));
    }

    fn run(self: *const Preview, index: usize, ok: *bool) void {
        var pixel: [1]Camera = undefined;
        var storage: [6]Stop = undefined;
        const points = storage[0..self.stops.len];
        @memcpy(points, self.stops);
        for (points) |*point| {
            point.job.camera = &pixel;
            point.job.width = 1;
        }
        const job = &self.stops[0].job;
        const n = job.camera.len;
        const start = index * n / sdr.workers;
        const end = (index + 1) * n / sdr.workers;
        for (job.camera[start..end], job.rgba[start..end]) |rgb, *dst| {
            dst.* = self.sample(points, rgb) catch return;
        }
        ok.* = true;
    }
};

const axis = blk: {
    @setEvalBranchQuota(100000);
    var entries: [65536]Axis = undefined;
    for (0..steps) |i| {
        const lo = knot(i);
        const hi = knot(i + 1);
        const span: f32 = @floatFromInt(hi - lo);
        for (lo..hi) |code| entries[code] = .{ .lo = i, .fraction = @as(f32, @floatFromInt(code - lo)) / span };
    }
    entries[65535] = .{ .lo = steps - 1, .fraction = 1 };
    break :blk entries;
};

pub fn render(stops: []const Stop) !void {
    const cube = try allocator.alloc(u64, side * side * side);
    defer allocator.free(cube);
    @memset(cube, 0);
    const preview = Preview{ .stops = stops, .cube = cube };
    try sdr.parallel(&preview, Preview.run);
}
