//! The keys drawn in nokia6600.svg: where they are, what QEMU calls them and which computer keys press them.
const std = @import("std");
const sdl = @import("sdl.zig");

pub const Key = struct {
    /// QEMU's name; empty for the power key, which the app handles.
    qcode: []const u8,
    area: sdl.Rect,
    shortcuts: []const sdl.Key = &.{},
};

pub const keys = [_]Key{
    .{ .qcode = "f1", .area = .{ .x = 58, .y = 438, .w = 112, .h = 32 }, .shortcuts = &.{.f1} },
    .{ .qcode = "f2", .area = .{ .x = 280, .y = 438, .w = 112, .h = 32 }, .shortcuts = &.{.f2} },
    .{ .qcode = "f3", .area = .{ .x = 46, .y = 482, .w = 108, .h = 40 }, .shortcuts = &.{.f3} },
    .{ .qcode = "f4", .area = .{ .x = 296, .y = 482, .w = 108, .h = 40 }, .shortcuts = &.{.f4} },
    .{ .qcode = "f5", .area = .{ .x = 58, .y = 534, .w = 100, .h = 32 }, .shortcuts = &.{ .f5, .tab } },
    .{ .qcode = "backspace", .area = .{ .x = 292, .y = 534, .w = 100, .h = 32 }, .shortcuts = &.{.backspace} },
    .{ .qcode = "shift", .area = .{ .x = 195, .y = 548, .w = 60, .h = 24 }, .shortcuts = &.{ .left_shift, .right_shift } },
    .{ .qcode = "up", .area = .{ .x = 203, .y = 443, .w = 44, .h = 30 }, .shortcuts = &.{.up} },
    .{ .qcode = "down", .area = .{ .x = 203, .y = 513, .w = 44, .h = 30 }, .shortcuts = &.{.down} },
    .{ .qcode = "left", .area = .{ .x = 175, .y = 470, .w = 30, .h = 46 }, .shortcuts = &.{.left} },
    .{ .qcode = "right", .area = .{ .x = 245, .y = 470, .w = 30, .h = 46 }, .shortcuts = &.{.right} },
    .{ .qcode = "ret", .area = .{ .x = 205, .y = 473, .w = 40, .h = 40 }, .shortcuts = &.{ .enter, .kp_enter } },
    .{ .qcode = "1", .area = .{ .x = 91, .y = 576, .w = 84, .h = 40 }, .shortcuts = &.{ .char('1'), .kp_1 } },
    .{ .qcode = "2", .area = .{ .x = 183, .y = 585, .w = 84, .h = 40 }, .shortcuts = &.{ .char('2'), .kp_2 } },
    .{ .qcode = "3", .area = .{ .x = 275, .y = 576, .w = 84, .h = 40 }, .shortcuts = &.{ .char('3'), .kp_3 } },
    .{ .qcode = "4", .area = .{ .x = 91, .y = 626, .w = 84, .h = 40 }, .shortcuts = &.{ .char('4'), .kp_4 } },
    .{ .qcode = "5", .area = .{ .x = 183, .y = 635, .w = 84, .h = 40 }, .shortcuts = &.{ .char('5'), .kp_5 } },
    .{ .qcode = "6", .area = .{ .x = 275, .y = 626, .w = 84, .h = 40 }, .shortcuts = &.{ .char('6'), .kp_6 } },
    .{ .qcode = "7", .area = .{ .x = 91, .y = 676, .w = 84, .h = 40 }, .shortcuts = &.{ .char('7'), .kp_7 } },
    .{ .qcode = "8", .area = .{ .x = 183, .y = 685, .w = 84, .h = 40 }, .shortcuts = &.{ .char('8'), .kp_8 } },
    .{ .qcode = "9", .area = .{ .x = 275, .y = 676, .w = 84, .h = 40 }, .shortcuts = &.{ .char('9'), .kp_9 } },
    .{ .qcode = "kp_multiply", .area = .{ .x = 91, .y = 726, .w = 84, .h = 40 }, .shortcuts = &.{ .kp_multiply, .f9 } },
    .{ .qcode = "0", .area = .{ .x = 183, .y = 735, .w = 84, .h = 40 }, .shortcuts = &.{ .char('0'), .kp_0 } },
    .{ .qcode = "f10", .area = .{ .x = 275, .y = 726, .w = 84, .h = 40 }, .shortcuts = &.{.f10} },
    .{ .qcode = "", .area = .{ .x = 196, .y = 0, .w = 58, .h = 18 } },
};
pub const select = indexOf("ret");
pub const power = indexOf("");

fn indexOf(comptime qcode: []const u8) usize {
    return for (keys, 0..) |key, i| {
        if (std.mem.eql(u8, key.qcode, qcode)) break i;
    } else unreachable;
}

pub fn at(point: sdl.Point) ?usize {
    // backwards: the joystick center comes after the arrows and sits on top of them
    var i = keys.len;
    while (i > 0) {
        i -= 1;
        if (keys[i].area.contains(point)) return i;
    }
    return null;
}

pub fn forShortcut(code: sdl.Key) ?usize {
    return for (keys, 0..) |key, i| {
        if (std.mem.findScalar(sdl.Key, key.shortcuts, code) != null) break i;
    } else null;
}

test "every key answers at its own center and no qcode repeats" {
    for (keys, 0..) |key, i| {
        try std.testing.expectEqual(i, at(key.area.center()).?);
        for (keys[i + 1 ..]) |other| try std.testing.expect(!std.mem.eql(u8, key.qcode, other.qcode));
    }
}
