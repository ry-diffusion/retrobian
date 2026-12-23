//! The phone window: draws the shell and the screen, and turns clicks and keys into phone keys.
const std = @import("std");
const Io = std.Io;
const sdl = @import("sdl.zig");
const keypad = @import("keypad.zig");
const model = @import("model.zig");
const LineBuffer = @import("line_buffer.zig");
const Vm = @import("vm.zig");

const Phone = @This();

const width = 450;
const height = 850;
const lcd_area: sdl.Rect = .{ .x = 93, .y = 100, .w = 264, .h = 312 };

io: Io,
home: Io.Dir,
home_path: []const u8,
sim: bool,
window: sdl.Window,
renderer: sdl.Renderer,
shell: sdl.Texture,
lcd: sdl.Texture,

state: State = .off,
message: [256]u8 = undefined,
message_len: usize = 0,
/// The LCD has a picture, not the blank screen of a starting phone.
has_picture: bool = false,
picture_since: u64 = 0,
/// Symbian is up: from here on a blank screen is its own business.
booted: bool = false,
keys: [keypad.keys.len]KeyState = @splat(.{}),
clicked: ?usize = null,

const State = union(enum) {
    off,
    needs_emulator,
    needs_firmware,
    installing: struct { process: sdl.Process, lines: LineBuffer = .{} },
    on: Vm,
};

const KeyState = struct {
    held: bool = false,
    sent: bool = false,
    sent_at: u64 = 0,
};

pub fn run(io: Io, home: Io.Dir, home_path: []const u8, sim: bool) !void {
    try sdl.init();
    defer sdl.deinit();
    openWindow(io, home, home_path, sim) catch |err| {
        // here, because `deinit` forgets the reason
        if (err == error.Sdl) std.debug.print("error: {s}\n", .{sdl.lastError()});
        return err;
    };
}

fn openWindow(io: Io, home: Io.Dir, home_path: []const u8, sim: bool) !void {
    const scale = @min(1, (sdl.usableHeight() orelse height) * 0.95 / height);
    const window = try sdl.Window.open("Retrobian", .{
        .width = @round(width * scale),
        .height = @round(height * scale),
        .borderless = true,
        .transparent = true,
    });
    defer window.close();
    window.onHitTest(regionAt) catch {}; // some window systems cannot, and then the shell just does not drag
    const renderer = try sdl.Renderer.create(window, width, height);
    defer renderer.destroy();
    const shell = try sdl.Texture.fromPng(renderer, @embedFile("nokia6600.png"));
    defer shell.destroy();
    const lcd = try sdl.Texture.streaming(renderer, model.lcd_width, model.lcd_height);
    defer lcd.destroy();

    var phone: Phone = .{ .io = io, .home = home, .home_path = home_path, .sim = sim, .window = window, .renderer = renderer, .shell = shell, .lcd = lcd };
    phone.powerOn();
    defer phone.powerOff();

    while (true) {
        var pending = renderer.waitEvent(15);
        while (pending) |event| : (pending = renderer.pollEvent()) {
            if (phone.handle(event) == .quit) return;
        }
        try phone.update();
        try phone.draw();
    }
}

/// The shell drags the window; keys and screen stay clickable.
fn regionAt(p: sdl.Point) sdl.Window.Region {
    const point: sdl.Point = .{ .x = p.x * width, .y = p.y * height };
    return if (lcd_area.contains(point) or keypad.at(point) != null) .normal else .draggable;
}

/// Turns the phone on, or shows what is missing.
fn powerOn(phone: *Phone) void {
    phone.has_picture = false;
    phone.booted = false;
    phone.keys = @splat(.{});
    if (!phone.has("emulator/qemu-system-arm")) {
        phone.state = .needs_emulator;
    } else if (!phone.has("phones/" ++ model.id ++ "/ROM.bin") or !phone.has("phones/" ++ model.id ++ "/ppm")) {
        phone.state = .needs_firmware;
    } else {
        phone.message_len = 0;
        phone.state = .{ .on = undefined };
        phone.state.on.start(phone.io, phone.home, phone.home_path, phone.sim) catch |err| {
            phone.state = .off;
            phone.say("The emulator did not start: {t}", .{err});
        };
    }
}

fn powerOff(phone: *Phone) void {
    switch (phone.state) {
        .on => |*vm| {
            const half_formatted = vm.first_boot and !phone.booted;
            vm.stop();
            if (half_formatted) phone.home.deleteFile(phone.io, "phones/" ++ model.id ++ "/flash.img") catch {};
        },
        .installing => |*job| {
            job.process.kill(.terminate);
            job.process.wait();
            job.process.destroy();
        },
        else => {},
    }
    phone.state = .off;
}

fn has(phone: *Phone, path: []const u8) bool {
    return Vm.exists(phone.io, phone.home, path);
}

fn say(phone: *Phone, comptime fmt: []const u8, args: anytype) void {
    var writer: Io.Writer = .fixed(&phone.message);
    writer.print(fmt, args) catch {}; // too long: keep what fits
    phone.message_len = writer.end;
}

/// Runs an installer command with the phone off; it turns on again at the end.
fn install(phone: *Phone, args: []const [:0]const u8) void {
    if (phone.state == .installing) return;
    phone.powerOff();
    var path: [Io.Dir.max_path_bytes]u8 = undefined;
    const script = std.fmt.bufPrintSentinel(&path, "{s}/setup.sh", .{phone.home_path}, 0) catch return;
    var argv: [6][:0]const u8 = undefined;
    argv[0..2].* = .{ "bash", script };
    @memcpy(argv[2..][0..args.len], args);
    const process = sdl.Process.spawn(argv[0 .. 2 + args.len], .pipe) catch return phone.say("Could not run bash: {s}", .{sdl.lastError()});
    phone.state = .{ .installing = .{ .process = process } };
    phone.say("Preparing...", .{});
}

fn installDropped(phone: *Phone, path: [:0]const u8) void {
    if (std.ascii.endsWithIgnoreCase(path, ".sis")) {
        if (phone.state == .on or phone.state == .off) phone.install(&.{ "app", "install", path });
    } else if (phone.state == .needs_firmware) {
        phone.install(&.{ "firmware", path });
    }
}

fn handle(phone: *Phone, event: sdl.Event) enum { go_on, quit } {
    switch (event) {
        .quit => return .quit,
        .key => |key| {
            if (key.command) {
                if (key.down and key.code == sdl.Key.char('q')) return .quit;
            } else if (!key.repeat) {
                if (keypad.forShortcut(key.code)) |i| phone.press(i, key.down);
            }
        },
        .click => |click| {
            if (click.down) phone.clicked = keypad.at(click.at);
            const i = phone.clicked orelse return .go_on;
            if (!click.down) phone.clicked = null;
            if (i == keypad.power) return if (click.down) .quit else .go_on;
            phone.press(i, click.down);
        },
        .focus_lost => for (&phone.keys) |*key| {
            key.held = false;
        },
        .file_dropped => |path| phone.installDropped(path),
        .folder_chosen => |path| {
            defer path.deinit();
            phone.installDropped(path.slice());
        },
        .other => {},
    }
    return .go_on;
}

/// While Symbian is not running, the joystick answers the message on screen.
fn press(phone: *Phone, i: usize, down: bool) void {
    switch (phone.state) {
        .on => |*vm| if (vm.status == .running) {
            phone.keys[i].held = down;
            return;
        },
        else => {},
    }
    if (!down or i != keypad.select) return;
    switch (phone.state) {
        .needs_emulator => phone.install(&.{"emulator"}),
        .needs_firmware => phone.window.chooseFolder(),
        .installing => {},
        .off, .on => {
            phone.powerOff();
            phone.powerOn();
        },
    }
}

fn update(phone: *Phone) !void {
    switch (phone.state) {
        .installing => phone.updateInstaller(),
        .on => |*vm| {
            if (try vm.update()) |rgb| {
                try phone.lcd.update(rgb, model.lcd_width);
                const now = sdl.ticks();
                const picture = hasPicture(rgb);
                if (picture and !phone.has_picture) phone.picture_since = now;
                phone.has_picture = picture;
                if (picture and now - phone.picture_since > 20_000) phone.booted = true;
            }
            switch (vm.status) {
                .running => if (vm.qmp_ready) phone.sendKeys(vm),
                .crashed => {},
                .exited => {
                    phone.powerOff();
                    phone.say("The phone turned off.", .{});
                },
            }
        },
        else => {},
    }
}

/// Stray pixels show up while the phone starts, so a picture is more than 2% of the screen.
fn hasPicture(rgb: []const u8) bool {
    var different: usize = 0;
    var pixels = std.mem.window(u8, rgb, 3, 3);
    while (pixels.next()) |pixel| {
        if (!std.mem.eql(u8, pixel, rgb[0..3])) different += 1;
    }
    return different * 3 * 50 > rgb.len;
}

fn sendKeys(phone: *Phone, vm: *Vm) void {
    const now = sdl.ticks();
    for (&phone.keys, keypad.keys) |*state, key| {
        if (state.held == state.sent) continue;
        if (state.sent and now - state.sent_at < model.min_press_ms) continue;
        vm.key(key.qcode, state.held);
        state.sent = state.held;
        state.sent_at = now;
    }
}

fn updateInstaller(phone: *Phone) void {
    const job = &phone.state.installing;
    const exit_code = job.process.poll(); // before reading, so the last lines are not lost
    while (true) {
        const bytes = job.process.read(job.lines.free());
        if (bytes.len == 0) break;
        job.lines.commit(bytes.len);
        while (job.lines.next()) |line| {
            std.debug.print("{s}\n", .{line});
            if (std.mem.cutPrefix(u8, line, "==> ")) |step| phone.say("{s}", .{step});
            for ([_][]const u8{ "error: ", "Missing ", "Run: " }) |prefix| {
                if (std.mem.startsWith(u8, line, prefix)) phone.say("{s}", .{line});
            }
        }
    }
    const code = exit_code orelse return;
    job.process.destroy();
    phone.state = .off;
    // after a failure the message stays, unless something is still missing
    if (code == 0 or !phone.has("emulator/qemu-system-arm") or !phone.has("phones/" ++ model.id ++ "/ROM.bin")) phone.powerOn();
}

fn draw(phone: *Phone) !void {
    const r = phone.renderer;
    try r.clear(.transparent);
    try r.draw(phone.shell, null);
    try r.setColor(.{ .r = 20, .g = 90, .b = 170, .a = 80 });
    for (phone.keys, keypad.keys) |state, key| if (state.held) try fillPill(r, key.area);

    if (phone.state == .on and (phone.has_picture or phone.booted)) try r.draw(phone.lcd, lcd_area);
    var buffer: [512]u8 = undefined;
    const text = phone.status(&buffer);
    if (text.len > 0) {
        try r.setColor(.{ .r = 12, .g = 34, .b = 64, .a = 235 });
        try r.fill(lcd_area);
        try r.setColor(.{ .r = 235, .g = 243, .b = 252 });
        try drawText(r, text);
    }
    try r.present();
}

/// What to write over the LCD; empty while Symbian is in charge.
fn status(phone: *Phone, buffer: []u8) []const u8 {
    const message = phone.message[0..phone.message_len];
    const gap = if (message.len > 0) "\n\n" else "";
    return switch (phone.state) {
        .on => |*vm| if (vm.status == .crashed)
            "Symbian crashed.\n\nPress the joystick to restart."
        else if (phone.has_picture or phone.booted)
            ""
        else
            std.fmt.bufPrint(buffer, "Starting... {d}s{s}", .{
                (sdl.ticks() - vm.started_at) / 1000,
                if (vm.first_boot) "\n\nThe first start formats the memory and takes about 3 minutes." else "",
            }),
        .installing => message,
        .needs_emulator => std.fmt.bufPrint(buffer, "{s}{s}The emulator is missing.\n\nPress the joystick to install it (about 7 minutes).", .{ message, gap }),
        .needs_firmware => std.fmt.bufPrint(buffer, "{s}{s}Drop the folder with the " ++ model.firmware ++ " here, or press the joystick to choose it.", .{ message, gap }),
        .off => std.fmt.bufPrint(buffer, "{s}{s}Press the joystick to turn it on.", .{ message, gap }),
    } catch "";
}

fn fillPill(r: sdl.Renderer, area: sdl.Rect) !void {
    const radius = @min(area.w, area.h) / 2;
    var y: f32 = 0;
    while (y < area.h) : (y += 1) {
        const from_end = @min(y + 0.5, area.h - y - 0.5);
        const d = @max(0, radius - from_end);
        const inset = radius - @sqrt(@max(0, radius * radius - d * d));
        try r.fill(.{ .x = area.x + inset, .y = area.y + y, .w = area.w - 2 * inset, .h = 1 });
    }
}

const text_columns = 20;
const text_zoom = 1.5;

fn drawText(r: sdl.Renderer, text: []const u8) !void {
    var at: sdl.Point = .{ .x = lcd_area.x + 12, .y = lcd_area.y + 24 };
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        var rest = line;
        while (true) {
            const len = wrap(rest, text_columns);
            var buffer: [4 * text_columns + 1]u8 = undefined;
            try r.text(at, text_zoom, std.fmt.bufPrintSentinel(&buffer, "{s}", .{rest[0..len]}, 0) catch unreachable);
            at.y += 18;
            rest = std.mem.trimStart(u8, rest[len..], " ");
            if (rest.len == 0) break;
        }
    }
}

/// How many bytes of `s` fit in `columns` UTF-8 letters, keeping words whole when possible.
fn wrap(s: []const u8, columns: usize) usize {
    var letters: usize = 0;
    var last_space: usize = 0;
    for (s, 0..) |byte, i| {
        if (byte & 0xC0 == 0x80) continue;
        if (byte == ' ') last_space = i;
        if (letters == columns) return if (last_space > 0) last_space else i;
        letters += 1;
    }
    return s.len;
}

test "a blank screen with stray pixels is not a picture" {
    var rgb: [3000]u8 = @splat(255);
    rgb[30] = 0;
    try std.testing.expect(!hasPicture(&rgb));
    @memset(rgb[300..900], 0);
    try std.testing.expect(hasPicture(&rgb));
}

test "wrapping never splits a word or a UTF-8 letter" {
    try std.testing.expectEqual(3, wrap("abc def", 5));
    try std.testing.expectEqual(4, wrap("ééé", 2));
    try std.testing.expectEqual(3, wrap("abc", 20));
}
