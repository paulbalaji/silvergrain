//! Build one kernel for the Python comparison tools, reusing it until its sources change.
const std = @import("std");

pub fn build(b: *std.Build) void {
    const name = b.option([]const u8, "kernel", "Zig file without its extension") orelse @panic("Pass -Dkernel=NAME");
    b.installArtifact(b.addLibrary(.{
        .name = name,
        .linkage = .dynamic,
        .root_module = b.createModule(.{
            .root_source_file = b.path(b.fmt("{s}.zig", .{name})),
            .target = b.graph.host,
            .optimize = .safe,
            .link_libc = true,
        }),
    }));
}
