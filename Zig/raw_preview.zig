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

pub const Blend = struct {
    mode: @import("dcp_map.zig").LookMode,
    weight: u32,
};

pub fn mix(a: Camera, b: Camera, weight: u32) Camera {
    var out: Camera = undefined;
    inline for (0..3) |i| out[i] = @intCast((a[i] * (65535 - weight) + b[i] * weight + 32767) / 65535);
    return out;
}

const Preview = struct {
    job: *const sdr.Render,
    axis: []const Axis,
    cube: []u64,
    blend: ?Blend,

    fn vertex(self: *const Preview, point: *sdr.Render, index: usize) !Vec {
        // Workers may compute the same vertex. Publish the entire opaque
        // pixel in one word, reserving zero for an unevaluated vertex.
        const slot = &self.cube[index];
        var word = @atomicLoad(u64, slot, .monotonic);
        if (word == 0) {
            point.camera[0] = .{ knot(index % side), knot(index / side % side), knot(index / (side * side)) };
            const rgb: Camera = if (self.blend) |blend| blk: {
                // Only the Look differs. Share the camera transform and mix
                // the endpoints before interpolating the four vertices.
                const apply = @import("profile_render.zig").applyLook;
                const codes = @import("import_scene.zig").proPhotoCodes;
                const linear = try point.linearPixel(0);
                var look = point.look.?;
                const first = codes(apply(look, point.response, linear));
                look.mode = blend.mode;
                break :blk mix(first, codes(apply(look, point.response, linear)), blend.weight);
            } else if (point.gr3_hue) |projection|
                @splat(try point.gr3HueCode(0, projection))
            else if (point.hue_projection) blk: {
                const mono = @import("mono_projection.zig");
                const pair = mono.pack(point.look.?, point.response, try point.linearPixel(0));
                break :blk @splat(mono.uniform(pair, if (point.sensor == .iphone) .iphone else .a7iv));
            } else if (point.treatment == .monochrome)
                @splat(point.monoCode(try point.develop(0)))
            else
                @import("import_scene.zig").proPhotoCodes(try point.develop(0));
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

pub fn render(job: *const sdr.Render, blend: ?Blend) !void {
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
    const preview = Preview{ .job = job, .axis = axis, .cube = cube, .blend = blend };
    try sdr.parallel(&preview, Preview.run);
}
