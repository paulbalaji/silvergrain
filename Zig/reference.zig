// Keep the experimental decoder out of the desktop executable.
comptime {
    _ = @import("root.zig");
    _ = @import("sdr_profile.zig");
}
