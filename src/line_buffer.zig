//! Splits a byte stream into lines.
const std = @import("std");

const LineBuffer = @This();

bytes: [16 * 1024]u8 = undefined,
start: usize = 0,
end: usize = 0,

/// Room for new bytes; follow with `commit`. A line longer than the buffer is dropped.
pub fn free(b: *LineBuffer) []u8 {
    if (b.start > 0) {
        @memmove(b.bytes[0 .. b.end - b.start], b.bytes[b.start..b.end]);
        b.end -= b.start;
        b.start = 0;
    }
    if (b.end == b.bytes.len) b.end = 0;
    return b.bytes[b.end..];
}

pub fn commit(b: *LineBuffer, len: usize) void {
    b.end += len;
}

/// The next whole line, valid until `free`.
pub fn next(b: *LineBuffer) ?[]const u8 {
    const pending = b.bytes[b.start..b.end];
    const len = std.mem.findScalar(u8, pending, '\n') orelse return null;
    b.start += len + 1;
    return std.mem.trimEnd(u8, pending[0..len], "\r");
}

test "joins split lines and keeps the rest" {
    var b: LineBuffer = .{};
    for ([_][]const u8{ "on", "e\r\ntwo\nthr" }) |part| {
        @memcpy(b.free()[0..part.len], part);
        b.commit(part.len);
    }
    try std.testing.expectEqualStrings("one", b.next().?);
    try std.testing.expectEqualStrings("two", b.next().?);
    try std.testing.expect(b.next() == null);
    @memcpy(b.free()[0..3], "ee\n");
    b.commit(3);
    try std.testing.expectEqualStrings("three", b.next().?);
}
