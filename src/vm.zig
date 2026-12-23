//! QEMU running the phone. QMP carries the keys and the screen; the gdbstub tells when
//! the Symbian kernel crashes.
const std = @import("std");
const Io = std.Io;
const sdl = @import("sdl.zig");
const model = @import("model.zig");
const LineBuffer = @import("line_buffer.zig");

const Vm = @This();

pub const Status = enum { running, crashed, exited };

const frame_interval_ms = 66;
const ppm_header = std.fmt.comptimePrint("P6\n{d} {d}\n255\n", .{ model.lcd_width, model.lcd_height });
const frame_size = model.lcd_width * model.lcd_height * 3;
const phone_dir = "phones/" ++ model.id;

io: Io,
home: Io.Dir,
home_path: []const u8,
process: sdl.Process,
status: Status = .running,
first_boot: bool,
started_at: u64,

qmp: ?Io.net.Stream = null,
qmp_ready: bool = false,
lines: LineBuffer = .{},
gdb: ?Io.net.Stream = null,
gdb_replies: u8 = 0,

ppm: [ppm_header.len + frame_size + 1]u8 = undefined,
frame_requested: bool = false,
frame_requested_at: u64 = 0,

/// With `sim`, the phone's own modem software runs and reads an emulated SIM card, instead of scripted replies.
pub fn start(vm: *Vm, io: Io, home: Io.Dir, home_path: []const u8, sim: bool) !void {
    for ([_][]const u8{ "run/qmp", "run/gdb", "run/monitor" }) |socket| home.deleteFile(io, socket) catch |err| switch (err) {
        error.FileNotFound => {},
        else => return err,
    };

    var buffer: [8 * 1024]u8 = undefined;
    var fixed: std.heap.FixedBufferAllocator = .init(&buffer);
    const paths: Paths = .{ .gpa = fixed.allocator(), .home = home_path };
    const has_card = exists(io, home, phone_dir ++ "/card.img");

    vm.* = .{
        .io = io,
        .home = home,
        .home_path = home_path,
        .first_boot = !exists(io, home, phone_dir ++ "/flash.img"),
        .started_at = sdl.ticks(),
        .process = try sdl.Process.spawn(&.{
            try paths.format("{s}/emulator/qemu-system-arm", .{home_path}),
            "-M",
            try paths.format(model.id ++ ",ppm={0s}/" ++ phone_dir ++ "/ppm,isi={0s}/emulator/" ++ model.id ++ ".isi,flash={0s}/" ++ phone_dir ++ "/flash.img{1s}{2s}{3s}{4s}", .{
                home_path,
                if (has_card) ",mmc=" else "",
                if (has_card) home_path else "",
                if (has_card) "/" ++ phone_dir ++ "/card.img" else "",
                if (sim) try paths.format(",nos=real,dsp={0s}/emulator/" ++ model.id ++ ".dsp,sim={0s}/" ++ phone_dir ++ "/sim.txt", .{home_path}) else "",
            }),
            "-bios",
            try paths.format("{s}/" ++ phone_dir ++ "/{s}", .{ home_path, if (sim) "ROM-sim.bin" else "ROM.bin" }),
            "-rtc",
            "base=localtime",
            "-display",
            "none",
            "-serial",
            "null",
            "-serial",
            "null",
            "-serial",
            "null",
            "-monitor",
            try paths.format("unix:{s}/run/monitor,server,nowait", .{home_path}),
            "-qmp",
            try paths.format("unix:{s}/run/qmp,server,nowait", .{home_path}),
            "-gdb",
            try paths.format("unix:{s}/run/gdb,server,nowait", .{home_path}),
            "-D",
            try paths.format("{s}/run/qemu.log", .{home_path}),
            "-S", // the gdb handshake resumes it, so no crash goes unseen
        }, .inherit),
    };
}

const Paths = struct {
    gpa: std.mem.Allocator,
    home: []const u8,

    fn format(p: Paths, comptime fmt: []const u8, args: anytype) ![:0]const u8 {
        return std.fmt.allocPrintSentinel(p.gpa, fmt, args, 0);
    }
};

pub fn exists(io: Io, home: Io.Dir, path: []const u8) bool {
    home.access(io, path, .{}) catch return false;
    return true;
}

/// QEMU only saves the phone's memory on a normal exit, so ask first and force it as a last resort.
pub fn stop(vm: *Vm) void {
    if (vm.status != .exited) {
        if (vm.qmp_ready) vm.command("{{\"execute\":\"quit\"}}", .{}) else vm.process.kill(.terminate);
        const deadline = sdl.ticks() + 10_000;
        while (vm.process.poll() == null) {
            if (sdl.ticks() > deadline) {
                vm.process.kill(.force);
                vm.process.wait();
                break;
            }
            vm.io.sleep(.fromMilliseconds(20), .awake) catch {};
        }
    }
    vm.process.destroy();
    if (vm.qmp) |s| s.close(vm.io);
    if (vm.gdb) |s| s.close(vm.io);
    vm.* = undefined;
}

/// Moves the conversation with QEMU forward without blocking. Returns the new screen as RGB, when there is one.
pub fn update(vm: *Vm) !?[]const u8 {
    if (vm.process.poll() != null) {
        vm.status = .exited;
        return null;
    }
    if (vm.qmp == null) vm.qmp = vm.connect("qmp");
    if (vm.gdb == null) {
        vm.gdb = vm.connect("gdb");
        if (vm.gdb != null) vm.gdbSend("?");
    }
    if (vm.gdb) |s| try vm.readGdb(s);
    const frame = if (vm.qmp) |s| try vm.readQmp(s) else null;

    const now = sdl.ticks();
    if (vm.qmp_ready and vm.status == .running and !vm.frame_requested and now - vm.frame_requested_at >= frame_interval_ms) {
        vm.command("{{\"execute\":\"screendump\",\"id\":\"screen\",\"arguments\":{{\"filename\":\"{s}/run/screen.ppm\"}}}}", .{vm.home_path});
        vm.frame_requested = true;
        vm.frame_requested_at = now;
    }
    return frame;
}

pub fn key(vm: *Vm, qcode: []const u8, down: bool) void {
    vm.command("{{\"execute\":\"input-send-event\",\"arguments\":{{\"events\":[{{\"type\":\"key\",\"data\":{{\"down\":{},\"key\":{{\"type\":\"qcode\",\"data\":\"{s}\"}}}}}}]}}}}", .{ down, qcode });
}

fn connect(vm: *Vm, name: []const u8) ?Io.net.Stream {
    var buffer: [Io.net.UnixAddress.max_len]u8 = undefined;
    const path = std.fmt.bufPrint(&buffer, "{s}/run/{s}", .{ vm.home_path, name }) catch return null;
    const address = Io.net.UnixAddress.init(path) catch return null;
    return address.connect(vm.io) catch null; // QEMU is still starting
}

/// Bytes already waiting on the socket; null when there are none.
fn readAvailable(stream: Io.net.Stream, buffer: []u8) !?[]u8 {
    var fds = [_]std.posix.pollfd{.{ .fd = stream.socket.handle, .events = std.posix.POLL.IN, .revents = 0 }};
    if (try std.posix.poll(&fds, 0) == 0) return null;
    const len = try std.posix.read(stream.socket.handle, buffer);
    return if (len == 0) null else buffer[0..len];
}

fn readGdb(vm: *Vm, stream: Io.net.Stream) !void {
    var buffer: [1024]u8 = undefined;
    while (try readAvailable(stream, &buffer)) |bytes| {
        for (bytes) |byte| if (byte == '$') {
            // replies come in order: halted, breakpoint set, and then nothing until the phone crashes
            switch (vm.gdb_replies) {
                0 => vm.gdbSend("Z1," ++ model.crash_address ++ ",4"),
                1 => vm.gdbSend("c"),
                else => vm.status = .crashed,
            }
            vm.gdb_replies +|= 1;
        };
    }
}

fn gdbSend(vm: *Vm, data: []const u8) void {
    var buffer: [64]u8 = undefined;
    vm.write(vm.gdb.?, "+{s}", .{gdbPacket(&buffer, data)});
}

fn gdbPacket(buffer: []u8, data: []const u8) []const u8 {
    var sum: u8 = 0;
    for (data) |byte| sum +%= byte;
    return std.fmt.bufPrint(buffer, "${s}#{x:0>2}", .{ data, sum }) catch unreachable;
}

fn readQmp(vm: *Vm, stream: Io.net.Stream) !?[]const u8 {
    while (try readAvailable(stream, vm.lines.free())) |bytes| {
        vm.lines.commit(bytes.len);
        if (vm.lines.end == vm.lines.bytes.len) break;
    }
    var frame: ?[]const u8 = null;
    while (vm.lines.next()) |line| {
        if (std.mem.find(u8, line, "\"QMP\"") != null) {
            vm.command("{{\"execute\":\"qmp_capabilities\"}}", .{});
            vm.qmp_ready = true;
        } else if (std.mem.find(u8, line, "\"screen\"") != null) {
            vm.frame_requested = false;
            if (std.mem.find(u8, line, "\"return\"") != null) {
                frame = parsePpm(try vm.home.readFile(vm.io, "run/screen.ppm", &vm.ppm));
            }
        }
    }
    return frame;
}

fn parsePpm(data: []const u8) ?[]const u8 {
    const rgb = std.mem.cutPrefix(u8, data, ppm_header) orelse return null;
    return if (rgb.len == frame_size) rgb else null;
}

fn command(vm: *Vm, comptime fmt: []const u8, args: anytype) void {
    vm.write(vm.qmp.?, fmt ++ "\n", args);
}

/// A failed write means QEMU is gone, and `update` notices that by itself.
fn write(vm: *Vm, stream: Io.net.Stream, comptime fmt: []const u8, args: anytype) void {
    var buffer: [1024]u8 = undefined;
    var writer = stream.writer(vm.io, &buffer);
    writer.interface.print(fmt, args) catch return;
    writer.interface.flush() catch return;
}

test "gdb packets carry their checksum" {
    var buffer: [64]u8 = undefined;
    try std.testing.expectEqualStrings("$c#63", gdbPacket(&buffer, "c"));
    try std.testing.expectEqualStrings("$Z1,50312b34,4#db", gdbPacket(&buffer, "Z1,50312b34,4"));
}

test "only a whole screen is accepted" {
    const full = ppm_header ++ @as([frame_size]u8, @splat(7));
    try std.testing.expect(parsePpm(full) != null);
    try std.testing.expect(parsePpm(full[0 .. full.len - 1]) == null);
    try std.testing.expect(parsePpm("P6\n800 600\n255\n") == null);
}
