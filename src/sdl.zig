//! The part of SDL3 that Retrobian uses, as a Zig API: methods, errors, slices and tagged
//! unions. Nothing outside this file sees a C type.
const std = @import("std");
const c = @import("c");

pub const Error = error{Sdl};

fn check(ok: bool) Error!void {
    if (!ok) return error.Sdl;
}

/// Why the last call returned `error.Sdl`.
pub fn lastError() []const u8 {
    return std.mem.span(c.SDL_GetError());
}

pub fn init() Error!void {
    // the first click on an unfocused window also presses the key under it
    _ = c.SDL_SetHint(c.SDL_HINT_MOUSE_FOCUS_CLICKTHROUGH, "1");
    try check(c.SDL_Init(c.SDL_INIT_VIDEO));
}

pub const deinit = c.SDL_Quit;

/// Milliseconds since `init`.
pub const ticks = c.SDL_GetTicks;

pub const Point = struct {
    x: f32,
    y: f32,
};

pub const Rect = struct {
    x: f32,
    y: f32,
    w: f32,
    h: f32,

    pub fn contains(r: Rect, p: Point) bool {
        return p.x >= r.x and p.x < r.x + r.w and p.y >= r.y and p.y < r.y + r.h;
    }

    pub fn center(r: Rect) Point {
        return .{ .x = r.x + r.w / 2, .y = r.y + r.h / 2 };
    }

    fn raw(r: Rect) c.SDL_FRect {
        return .{ .x = r.x, .y = r.y, .w = r.w, .h = r.h };
    }
};

pub const Color = struct {
    r: u8,
    g: u8,
    b: u8,
    a: u8 = 255,

    pub const transparent: Color = .{ .r = 0, .g = 0, .b = 0, .a = 0 };
};

/// Height of the main display without the menu bar and dock, in points.
pub fn usableHeight() ?f32 {
    var bounds: c.SDL_Rect = undefined;
    if (!c.SDL_GetDisplayUsableBounds(c.SDL_GetPrimaryDisplay(), &bounds)) return null;
    return @floatFromInt(bounds.h);
}

pub const Window = struct {
    ptr: *c.SDL_Window,

    pub const Options = struct {
        width: u31,
        height: u31,
        borderless: bool = false,
        transparent: bool = false,
    };

    pub fn open(title: [:0]const u8, options: Options) Error!Window {
        var flags: c.SDL_WindowFlags = c.SDL_WINDOW_HIGH_PIXEL_DENSITY;
        if (options.borderless) flags |= c.SDL_WINDOW_BORDERLESS;
        if (options.transparent) flags |= c.SDL_WINDOW_TRANSPARENT;
        return .{ .ptr = c.SDL_CreateWindow(title.ptr, options.width, options.height, flags) orelse return error.Sdl };
    }

    pub fn close(w: Window) void {
        c.SDL_DestroyWindow(w.ptr);
    }

    pub const Region = enum { normal, draggable };

    /// Lets `regionAt` turn parts of the window into a title bar. It gets a point from 0 to 1 on each axis.
    pub fn onHitTest(w: Window, comptime regionAt: fn (Point) Region) Error!void {
        const wrapper = struct {
            fn call(win: ?*c.SDL_Window, at: [*c]const c.SDL_Point, _: ?*anyopaque) callconv(.c) c.SDL_HitTestResult {
                var width: c_int = 1;
                var height: c_int = 1;
                _ = c.SDL_GetWindowSize(win, &width, &height);
                const p: Point = .{
                    .x = @as(f32, @floatFromInt(at.*.x)) / @as(f32, @floatFromInt(width)),
                    .y = @as(f32, @floatFromInt(at.*.y)) / @as(f32, @floatFromInt(height)),
                };
                return switch (regionAt(p)) {
                    .normal => c.SDL_HITTEST_NORMAL,
                    .draggable => c.SDL_HITTEST_DRAGGABLE,
                };
            }
        };
        try check(c.SDL_SetWindowHitTest(w.ptr, wrapper.call, null));
    }

    /// Opens the system's folder picker. The choice arrives as `Event.folder_chosen`.
    pub fn chooseFolder(w: Window) void {
        const wrapper = struct {
            fn call(_: ?*anyopaque, files: [*c]const [*c]const u8, _: c_int) callconv(.c) void {
                if (files == null or files[0] == null) return;
                var event = std.mem.zeroes(c.SDL_Event);
                event.type = c.SDL_EVENT_USER;
                event.user.data1 = c.SDL_strdup(files[0]);
                _ = c.SDL_PushEvent(&event);
            }
        };
        c.SDL_ShowOpenFolderDialog(wrapper.call, null, w.ptr, null, false);
    }
};

pub const Renderer = struct {
    ptr: *c.SDL_Renderer,

    /// Every coordinate, mouse included, is then in a `width` x `height` space, whatever the window size.
    pub fn create(window: Window, width: u31, height: u31) Error!Renderer {
        const r: Renderer = .{ .ptr = c.SDL_CreateRenderer(window.ptr, null) orelse return error.Sdl };
        errdefer r.destroy();
        try check(c.SDL_SetRenderLogicalPresentation(r.ptr, width, height, c.SDL_LOGICAL_PRESENTATION_LETTERBOX));
        try check(c.SDL_SetRenderDrawBlendMode(r.ptr, c.SDL_BLENDMODE_BLEND));
        _ = c.SDL_SetRenderVSync(r.ptr, 1); // a nicety: some drivers do not have it
        return r;
    }

    pub fn destroy(r: Renderer) void {
        c.SDL_DestroyRenderer(r.ptr);
    }

    pub fn setColor(r: Renderer, color: Color) Error!void {
        try check(c.SDL_SetRenderDrawColor(r.ptr, color.r, color.g, color.b, color.a));
    }

    pub fn clear(r: Renderer, color: Color) Error!void {
        try r.setColor(color);
        try check(c.SDL_RenderClear(r.ptr));
    }

    pub fn fill(r: Renderer, rect: Rect) Error!void {
        try check(c.SDL_RenderFillRect(r.ptr, &rect.raw()));
    }

    /// Draws the whole texture into `dest`, or over the whole output.
    pub fn draw(r: Renderer, texture: Texture, dest: ?Rect) Error!void {
        const raw = if (dest) |d| d.raw() else undefined;
        try check(c.SDL_RenderTexture(r.ptr, texture.ptr, null, if (dest != null) &raw else null));
    }

    /// One line in SDL's built-in 8x8 font, `zoom` times bigger.
    pub fn text(r: Renderer, at: Point, zoom: f32, line: [:0]const u8) Error!void {
        try check(c.SDL_SetRenderScale(r.ptr, zoom, zoom));
        defer _ = c.SDL_SetRenderScale(r.ptr, 1, 1);
        try check(c.SDL_RenderDebugText(r.ptr, at.x / zoom, at.y / zoom, line.ptr));
    }

    pub fn present(r: Renderer) Error!void {
        try check(c.SDL_RenderPresent(r.ptr));
    }

    /// Waits up to `timeout_ms` for an event.
    pub fn waitEvent(r: Renderer, timeout_ms: u31) ?Event {
        var raw: c.SDL_Event = undefined;
        return if (c.SDL_WaitEventTimeout(&raw, timeout_ms)) r.translate(&raw) else null;
    }

    pub fn pollEvent(r: Renderer) ?Event {
        var raw: c.SDL_Event = undefined;
        return if (c.SDL_PollEvent(&raw)) r.translate(&raw) else null;
    }

    fn translate(r: Renderer, raw: *c.SDL_Event) Event {
        _ = c.SDL_ConvertEventToRenderCoordinates(r.ptr, raw);
        return switch (raw.type) {
            c.SDL_EVENT_QUIT => .quit,
            c.SDL_EVENT_KEY_DOWN, c.SDL_EVENT_KEY_UP => .{ .key = .{
                .code = @fromBackingInt(@intCast(raw.key.key)),
                .down = raw.key.down,
                .repeat = raw.key.repeat,
                .command = raw.key.mod & @as(c_int, c.SDL_KMOD_CTRL | c.SDL_KMOD_GUI) != 0,
            } },
            c.SDL_EVENT_MOUSE_BUTTON_DOWN, c.SDL_EVENT_MOUSE_BUTTON_UP => if (raw.button.button == c.SDL_BUTTON_LEFT)
                .{ .click = .{ .at = .{ .x = raw.button.x, .y = raw.button.y }, .down = raw.button.down } }
            else
                .other,
            c.SDL_EVENT_WINDOW_FOCUS_LOST => .focus_lost,
            c.SDL_EVENT_DROP_FILE => .{ .file_dropped = std.mem.span(raw.drop.data) },
            c.SDL_EVENT_USER => .{ .folder_chosen = .{ .ptr = @ptrCast(raw.user.data1) } },
            else => .other,
        };
    }
};

pub const Texture = struct {
    ptr: *c.SDL_Texture,

    pub fn fromPng(r: Renderer, png: []const u8) Error!Texture {
        const surface = c.SDL_LoadPNG_IO(c.SDL_IOFromConstMem(png.ptr, png.len), true) orelse return error.Sdl;
        defer c.SDL_DestroySurface(surface);
        return .{ .ptr = c.SDL_CreateTextureFromSurface(r.ptr, surface) orelse return error.Sdl };
    }

    /// An RGB image that changes often and scales to crisp pixels.
    pub fn streaming(r: Renderer, width: u31, height: u31) Error!Texture {
        const t: Texture = .{ .ptr = c.SDL_CreateTexture(r.ptr, c.SDL_PIXELFORMAT_RGB24, c.SDL_TEXTUREACCESS_STREAMING, width, height) orelse return error.Sdl };
        errdefer t.destroy();
        try check(c.SDL_SetTextureScaleMode(t.ptr, c.SDL_SCALEMODE_NEAREST));
        return t;
    }

    pub fn destroy(t: Texture) void {
        c.SDL_DestroyTexture(t.ptr);
    }

    pub fn update(t: Texture, rgb: []const u8, width: u31) Error!void {
        try check(c.SDL_UpdateTexture(t.ptr, null, rgb.ptr, width * 3));
    }
};

pub const Event = union(enum) {
    quit,
    key: struct { code: Key, down: bool, repeat: bool, command: bool },
    click: struct { at: Point, down: bool },
    focus_lost,
    /// Valid until the next event.
    file_dropped: [:0]const u8,
    folder_chosen: OwnedPath,
    other,
};

pub const OwnedPath = struct {
    ptr: [*:0]u8,

    pub fn slice(p: OwnedPath) [:0]const u8 {
        return std.mem.span(p.ptr);
    }

    pub fn deinit(p: OwnedPath) void {
        c.SDL_free(p.ptr);
    }
};

/// Printable keys are their own character: `Key.char('q')`.
pub const Key = enum(u32) {
    enter = c.SDLK_RETURN,
    tab = c.SDLK_TAB,
    backspace = c.SDLK_BACKSPACE,
    up = c.SDLK_UP,
    down = c.SDLK_DOWN,
    left = c.SDLK_LEFT,
    right = c.SDLK_RIGHT,
    left_shift = c.SDLK_LSHIFT,
    right_shift = c.SDLK_RSHIFT,
    f1 = c.SDLK_F1,
    f2 = c.SDLK_F2,
    f3 = c.SDLK_F3,
    f4 = c.SDLK_F4,
    f5 = c.SDLK_F5,
    f9 = c.SDLK_F9,
    f10 = c.SDLK_F10,
    kp_enter = c.SDLK_KP_ENTER,
    kp_multiply = c.SDLK_KP_MULTIPLY,
    kp_0 = c.SDLK_KP_0,
    kp_1 = c.SDLK_KP_1,
    kp_2 = c.SDLK_KP_2,
    kp_3 = c.SDLK_KP_3,
    kp_4 = c.SDLK_KP_4,
    kp_5 = c.SDLK_KP_5,
    kp_6 = c.SDLK_KP_6,
    kp_7 = c.SDLK_KP_7,
    kp_8 = c.SDLK_KP_8,
    kp_9 = c.SDLK_KP_9,
    _,

    pub fn char(ch: u8) Key {
        return @fromBackingInt(@intCast(ch));
    }
};

/// A child process that can be polled from the event loop.
pub const Process = struct {
    ptr: *c.SDL_Process,

    pub const Output = enum { inherit, pipe };

    /// With `.pipe`, `read` gets stdout and stderr together.
    pub fn spawn(argv: []const [:0]const u8, output: Output) Error!Process {
        var args: [32:null]?[*:0]const u8 = @splat(null);
        std.debug.assert(argv.len <= args.len);
        for (argv, args[0..argv.len]) |from, *to| to.* = from.ptr;

        const props = c.SDL_CreateProperties();
        defer c.SDL_DestroyProperties(props);
        try check(c.SDL_SetPointerProperty(props, c.SDL_PROP_PROCESS_CREATE_ARGS_POINTER, @ptrCast(&args)));
        try check(c.SDL_SetNumberProperty(props, c.SDL_PROP_PROCESS_CREATE_STDOUT_NUMBER, switch (output) {
            .inherit => c.SDL_PROCESS_STDIO_INHERITED,
            .pipe => c.SDL_PROCESS_STDIO_APP,
        }));
        try check(c.SDL_SetBooleanProperty(props, c.SDL_PROP_PROCESS_CREATE_STDERR_TO_STDOUT_BOOLEAN, output == .pipe));
        return .{ .ptr = c.SDL_CreateProcessWithProperties(props) orelse return error.Sdl };
    }

    /// The exit code, or null while it runs.
    pub fn poll(p: Process) ?c_int {
        var code: c_int = 0;
        return if (c.SDL_WaitProcess(p.ptr, false, &code)) code else null;
    }

    pub fn wait(p: Process) void {
        _ = c.SDL_WaitProcess(p.ptr, true, null);
    }

    /// What it printed since the last read; empty when there is nothing new.
    pub fn read(p: Process, buffer: []u8) []u8 {
        const stream = c.SDL_GetProcessOutput(p.ptr) orelse return buffer[0..0];
        return buffer[0..c.SDL_ReadIO(stream, buffer.ptr, buffer.len)];
    }

    pub const Kill = enum { terminate, force };

    pub fn kill(p: Process, how: Kill) void {
        _ = c.SDL_KillProcess(p.ptr, how == .force);
    }

    pub fn destroy(p: Process) void {
        c.SDL_DestroyProcess(p.ptr);
    }
};
