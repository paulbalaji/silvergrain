const std = @import("std");

extern fn sg_macos_run() void;
extern fn sg_macos_check() c_int;

// macOS supplies the process arguments. Let the native host own the main
// run loop; the app and CLI share the same compiled engine.
export fn main(argc: c_int, argv: [*]const [*:0]const u8) c_int {
    if (argc == 2 and std.mem.eql(u8, std.mem.span(argv[1]), "--check-workspace")) {
        return sg_macos_check();
    }
    sg_macos_run();
    return 0;
}
