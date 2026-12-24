//! Build both offline import filters into one shared library.
comptime {
    _ = @import("import_chroma.zig");
    _ = @import("import_sharpen.zig");
}
