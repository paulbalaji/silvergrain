// Keep the experimental decoder out of the desktop executable.
comptime {
    _ = @import("root.zig");
    _ = @import("q3_profile.zig");
}
