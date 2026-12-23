const std = @import("std");
const Io = std.Io;
const Phone = @import("phone.zig");

const usage =
    \\Retrobian: a Nokia 6600 running Symbian OS on your computer.
    \\
    \\  retrobian                    open the phone
    \\  retrobian sim                open it with a SIM card (it asks for the time at every start)
    \\  retrobian setup [FIRMWARE]   install the emulator, the compiler and the 6600 SDK
    \\  retrobian emulator           install only the emulator
    \\  retrobian firmware FOLDER    import the phone's firmware (Nokia 6600, version 5.53)
    \\
    \\  retrobian app list           apps on the phone's memory card
    \\  retrobian app install APP    a .sis file, or the name of an app you built
    \\  retrobian app remove APP     delete an app
    \\
    \\  retrobian sdk list           SDK versions
    \\  retrobian sdk install [2.0]  install a version
    \\  retrobian sdk use 2.0        choose the version in use
    \\  retrobian sdk remove 2.6     delete a version
    \\
    \\  retrobian new NAME           create a C++ project
    \\  retrobian build              build the project in this folder
    \\
    \\Everything lives in ~/.retrobian (change it with RETROBIAN_HOME).
    \\
;

pub fn main(init: std.process.Init) !u8 {
    const io = init.io;
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);

    if (args.len > 1) for ([_][]const u8{ "help", "--help", "-h" }) |help| if (std.mem.eql(u8, args[1], help)) {
        try Io.File.stdout().writeStreamingAll(io, usage);
        return 0;
    };

    const env = init.environ_map;
    // a copy, because `put` below frees the old value
    const home_path = if (env.get("RETROBIAN_HOME")) |path|
        try arena.dupe(u8, path)
    else
        try std.fmt.allocPrint(arena, "{s}/.retrobian", .{env.get("HOME") orelse return fail("HOME is not set", .{})});
    if (!std.fs.path.isAbsolute(home_path)) return fail("RETROBIAN_HOME must be an absolute path", .{});
    // macOS only takes 104 bytes in a socket path, and QEMU's options cannot escape these characters in JSON
    if (home_path.len > 88) return fail("RETROBIAN_HOME is too long (88 letters at most)", .{});
    if (std.mem.findAny(u8, home_path, ",\"\\") != null) return fail("RETROBIAN_HOME cannot have commas, quotes or backslashes", .{});
    try env.put("RETROBIAN_HOME", home_path);

    const home = Io.Dir.cwd().createDirPathOpen(io, home_path, .{}) catch |err| return fail("cannot open {s}: {t}", .{ home_path, err });
    defer home.close(io);
    try home.createDirPath(io, "run");
    inline for (.{ "setup.sh", "apps.py" }) |name| {
        // renamed into place: bash may still be reading the old one in another terminal
        try home.writeFile(io, .{ .sub_path = name ++ ".new", .data = @embedFile(name) });
        try home.rename(name ++ ".new", home, name, io);
    }

    // the phone and the app commands write to the same memory card, so only one runs at a time
    const sim = args.len == 2 and std.mem.eql(u8, args[1], "sim");
    const opens_phone = args.len == 1 or sim;
    const lock = if (opens_phone or std.mem.eql(u8, args[1], "app"))
        home.createFile(io, "run/lock", .{ .truncate = false, .lock = .exclusive, .lock_nonblocking = true }) catch |err| switch (err) {
            error.WouldBlock => return fail("the phone is open; close it first, or drop the .sis file on it", .{}),
            else => return err,
        }
    else
        null;
    defer if (lock) |file| file.close(io);

    if (opens_phone) {
        if (sim) {
            const code = try runSetup(io, arena, env, home_path, &.{"sim"});
            if (code != 0) return code;
        }
        // QEMU may close a socket while we write to it
        std.posix.sigaction(.PIPE, &.{ .handler = .{ .handler = std.posix.SIG.IGN }, .mask = std.posix.sigemptyset(), .flags = 0 }, null);
        Phone.run(io, home, home_path, sim) catch |err| switch (err) {
            error.Sdl => return 1, // already explained
            else => return err,
        };
        return 0;
    }

    return runSetup(io, arena, env, home_path, @ptrCast(args[1..]));
}

fn runSetup(io: Io, arena: std.mem.Allocator, env: *const std.process.Environ.Map, home_path: []const u8, args: []const []const u8) !u8 {
    const script = try std.fmt.allocPrint(arena, "{s}/setup.sh", .{home_path});
    const argv = try std.mem.concat(arena, []const u8, &.{ &.{ "bash", script }, args });
    var child = std.process.spawn(io, .{ .argv = argv, .environ_map = env }) catch |err| return fail("cannot run bash: {t}", .{err});
    return switch (try child.wait(io)) {
        .exited => |code| code,
        else => 1,
    };
}

fn fail(comptime fmt: []const u8, args: anytype) u8 {
    std.debug.print("error: " ++ fmt ++ "\n", args);
    return 1;
}

test {
    _ = Phone;
    _ = @import("vm.zig");
    _ = @import("keypad.zig");
    _ = @import("line_buffer.zig");
}
