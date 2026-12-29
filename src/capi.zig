//! The C ABI: `include/charttable.h`, implemented.
//!
//! House rules, inherited from lookout's capi.zig because they were learned
//! the hard way there and restated in DESIGN.md:
//!   * ONE opaque handle; every entry point takes it and runs under ONE
//!     mutex, taken by `locked()` so no path can forget it.
//!   * Borrowed pointers are valid until the NEXT call of their kind. The
//!     host copies or uses them before calling again; nothing here hands out
//!     ownership.
//!   * Logical points in, pixels internal. The host declares its scale
//!     factor and may change it after open.
//!   * No wall-clock reads: the host passes elapsed time to `tick`.
//!   * Every function is null-safe on the handle, so a host that closed early
//!     gets an error code rather than a crash.
//!
//! The thread contract. The mutex serializes the calls. No code checks the
//! thread of the surface, so the host must keep that rule:
//! all of these are safe to call from any thread, serialized by the mutex,
//! EXCEPT that `attach_surface`, `render` and `snapshot` must come from the
//! thread that owns the surface, because that is a platform requirement, not
//! ours.

const std = @import("std");
const map_object = @import("map_object.zig");
const query = @import("query.zig");
const caches = @import("source/cache.zig");
const pmtiles = @import("source/pmtiles.zig");
const providers = @import("source/provider.zig");
const sprites = @import("symbol/sprite.zig");
const glyphs = @import("symbol/glyphs.zig");
const cameras = @import("camera.zig");
const coord = @import("source/coord.zig");
const gpu = @import("gpu/gpu.zig");
const Lock = @import("util/lock.zig").Lock;
const jsondepth = @import("util/jsondepth.zig");
const png = @import("util/png.zig");

/// Status codes. 0 is success; everything else is negative so `if (rc)` in C
/// reads as "something went wrong".
pub const OK: c_int = 0;
pub const ERR_HANDLE: c_int = -1;
pub const ERR_ARG: c_int = -2;
pub const ERR_STYLE: c_int = -3;
pub const ERR_SOURCE: c_int = -4;
pub const ERR_SURFACE: c_int = -5;
pub const ERR_MEMORY: c_int = -6;
pub const ERR_UNSUPPORTED: c_int = -7;

// ---- input ceilings ---------------------------------------------------------
//
// The host is in this address space and can already read any byte it likes,
// so these are NOT a defence against a hostile host. They are a defence
// against the bytes the host RELAYS: a tile body, a sprite sheet or a style
// document that arrived over the network and that the host passed straight
// through. Each one bounds work that would otherwise scale with whatever a
// tile server chose to send.

/// Largest side of an image handed to charttable_add_image or
/// charttable_set_glyph_sheet. Bounds `w * h_px * 4` well inside usize, and
/// matches sprites.max_height / glyphs.max_height / png.max_dim so the C
/// entry point is no stricter than the decoders behind it.
const max_image_dim: u32 = 16384;

/// The most pixels of an image or a glyph sheet, with `max_image_dim` for
/// one side: the limit of the PNG decoder, so a sheet as pixels and a sheet
/// as a PNG have the same one.
const max_image_pixels: usize = png.max_pixels;

/// Largest index JSON of a sprite or a glyph sheet: as a style document.
const max_index_bytes: usize = max_style_bytes;

/// Largest PNG of a sprite sheet and largest glyph PBF: as one answer for a
/// tile.
const max_asset_bytes: usize = max_resource_bytes;

/// Largest body accepted for one resource answer. This is the ingest point
/// for every network tile, so it is the single place that bounds MVT decode
/// work: layer, feature, key and point counts are all bounded by the bytes
/// that encode them, and this bounds the bytes.
const max_resource_bytes: usize = 32 << 20;

/// Largest style document. A real style is tens of kilobytes; the cap is a
/// sanity ceiling, not a budget.
const max_style_bytes: usize = 16 << 20;

/// Largest JSON accepted for ONE paint or layout property value. A property
/// value is an expression, not a document.
const max_property_json_bytes: usize = 1 << 20;

pub const NativeKind = enum(c_int) {
    none = 0, // offscreen only (snapshot)
    metal_layer = 1, // CAMetalLayer*        (metal backend)
    win32_hwnd = 4, // struct { hinstance, hwnd }*   (vk + d3d12 backends)
    x11_window = 5, // struct { display, window }*   (vk backend)
    android_window = 7, // ANativeWindow*        (vk backend)
    wayland_surface = 8, // struct { display, surface }* (vk backend)
    d3d12_panel = 10, // no handle (d3d12 backend); see charttable_d3d12_swapchain
    gles_context = 11, // charttable_gles_context* (gles backend)
};

/// `charttable_gles_target`: a framebuffer of the host's current GL context.
pub const GlesTarget = extern struct {
    framebuffer: u32,
    width: u32,
    height: u32,
};

pub const Options = extern struct {
    /// Decode threads. 0 takes the default.
    workers: u32 = 0,
    /// Resident decoded-tile budget. 0 takes the default.
    cache_bytes: u64 = 0,
};

pub const View = extern struct {
    lon: f64 = 0,
    lat: f64 = 0,
    /// MapLibre convention: a 512 px world tile at z0.
    zoom: f64 = 0,
    bearing_deg: f64 = 0,
};

/// Called when the style asks for an image the sprite cannot resolve. The
/// name is borrowed for the duration of the call; the host answers by calling
/// charttable_add_image (from inside the callback is fine — the mutex is
/// recursive-safe here because the callback runs OUTSIDE the lock).
pub const MissingImageFn = *const fn (name: [*:0]const u8, user: ?*anyopaque) callconv(.c) void;

/// Called when charttable needs tile bytes it cannot get itself. Answer with
/// charttable_resource_respond, at any time and from any thread — the
/// request PARKS until you do, and a slow answer never becomes a permanently
/// missing tile. Answering from inside the callback is supported (it runs
/// outside the handle's lock).
pub const ResourceFn = *const fn (
    req_id: u64,
    source: [*:0]const u8,
    z: u32,
    x: u32,
    y: u32,
    user: ?*anyopaque,
) callconv(.c) void;

const Handle = struct {
    gpa: std.mem.Allocator,
    mu: Lock = .{},
    m: map_object.Map,

    g: ?gpu.Gpu = null,
    uploaded: map_object.Map.Uploaded = .{},

    /// Archives the handle opened and therefore owns.
    archives: std.ArrayListUnmanaged(*Archive) = .empty,
    /// Host-backed sources, likewise owned. The name travels with each one
    /// so a request can tell the host WHICH source it is for.
    provided: std.ArrayListUnmanaged(*Provided) = .empty,
    libraries: std.ArrayListUnmanaged(*Library) = .empty,
    on_resource: ?ResourceFn = null,
    resource_user: ?*anyopaque = null,
    /// Scratch for draining asks, so a tick allocates nothing new.
    asks: std.ArrayListUnmanaged(providers.Request) = .empty,

    sprite: ?sprites.Sprite = null,
    glyph_atlas: ?glyphs.GlyphAtlas = null,
    /// Atlas pixels the SURFACE currently holds. The Map's assets and the
    /// GPU's textures are two different things: loading a sprite tells the
    /// layout what an icon looks like, uploading it is what lets the batcher
    /// draw the range at all.
    sprite_uploaded: u32 = 0,
    glyphs_dirty: bool = false,

    /// The decoder of the host. Set before the first source, so the worker
    /// threads read both with no lock.
    tile_decode: ?TileDecodeFn = null,
    tile_decode_user: ?*anyopaque = null,

    on_missing: ?MissingImageFn = null,
    missing_user: ?*anyopaque = null,
    /// Names already handed to the host, so the callback fires once per name
    /// rather than once per frame.
    reported: std.StringHashMapUnmanaged(void) = .empty,
    /// Names collected during the last render, to report after the lock drops.
    pending_missing: std.ArrayListUnmanaged([:0]u8) = .empty,

    /// Images the host handed over while a build was reading the atlases.
    /// Applied as soon as it lands.
    pending_images: std.ArrayListUnmanaged(PendingImage) = .empty,

    /// Scratch for borrowed strings (diagnostics), valid until the next call
    /// of the same kind.
    scratch: std.ArrayListUnmanaged(u8) = .empty,
    /// The last charttable_query result, NUL-terminated. Borrowed by the
    /// host until the next query.
    query_json: std.ArrayListUnmanaged(u8) = .empty,

    const Archive = struct {
        reader: pmtiles.Reader,
        src: caches.PmtilesSource,
    };

    const PendingImage = struct {
        name: []u8,
        rgba: []u8,
        w: u32,
        h: u32,
        ratio: f32,
    };

    const Provided = struct {
        provider: providers.Provider,
        name: [:0]u8,
    };

    /// A style source name backed by a LIBRARY of archives. Calling
    /// charttable_add_source_pmtiles again with the same name adds to it.
    const Library = struct {
        lib: caches.PmtilesLibrary,
        name: [:0]u8,
        /// `charttable_remove_source` took it away. The archives stay open,
        /// because a worker can still read one.
        gone: bool = false,
    };
};

const State = struct {
    var gpa_impl: std.heap.DebugAllocator(.{ .thread_safe = true }) = .init;
};

/// The allocator every handle and its map run on.
///
/// DebugAllocator earns its keep in a safety build -- it catches the leaks
/// and double-frees a C host would otherwise blame on charttable -- but leak
/// tracking is a development tool, and a shipped library should not impose it
/// on every host. An optimized build takes the fast general-purpose allocator,
/// which is thread-safe as the tile workers require.
///
/// Measured, so the claim is not overstated: over 6 paced-pinch runs the
/// medians were 257 ms (smp) against 268 ms (debug) of total frame time --
/// inside the run-to-run noise. Allocation is not this renderer's bottleneck;
/// this change is for correctness of packaging, not speed.
fn generalAllocator() std.mem.Allocator {
    return switch (@import("builtin").mode) {
        .debug, .safe => State.gpa_impl.allocator(),
        .fast, .small => std.heap.smp_allocator,
    };
}

fn handle(h: ?*anyopaque) ?*Handle {
    return @ptrCast(@alignCast(h orelse return null));
}

/// Take the lock and hand back the handle, or null. Every entry point starts
/// with this and `defer self.mu.unlock()`, so the lock can't be skipped.
fn locked(h: ?*anyopaque) ?*Handle {
    const self = handle(h) orelse return null;
    self.mu.lock();
    return self;
}

// ---- lifecycle -------------------------------------------------------------

export fn charttable_open(opts: ?*const Options) callconv(.c) ?*anyopaque {
    const gpa = generalAllocator();
    const self = gpa.create(Handle) catch return null;
    var copts = map_object.Options{};
    if (opts) |o| {
        if (o.workers > 0) copts.cache.workers = @min(o.workers, 16);
        if (o.cache_bytes > 0) copts.cache.budget_bytes = @intCast(o.cache_bytes);
    }
    self.* = .{ .gpa = gpa, .m = map_object.Map.init(gpa, copts) };
    return self;
}

export fn charttable_close(h: ?*anyopaque) callconv(.c) void {
    const self = handle(h) orelse return;
    self.mu.lock();
    if (self.g) |*g| g.deinit();
    self.m.deinit();
    for (self.archives.items) |ar| {
        ar.reader.deinit();
        self.gpa.destroy(ar);
    }
    self.archives.deinit(self.gpa);
    for (self.provided.items) |pr| {
        pr.provider.deinit();
        self.gpa.free(pr.name);
        self.gpa.destroy(pr);
    }
    self.provided.deinit(self.gpa);
    for (self.libraries.items) |lb| {
        lb.lib.deinit();
        self.gpa.free(lb.name);
        self.gpa.destroy(lb);
    }
    self.libraries.deinit(self.gpa);
    self.asks.deinit(self.gpa);
    if (self.sprite) |*s| s.deinit();
    if (self.glyph_atlas) |*a| a.deinit();
    var it = self.reported.keyIterator();
    while (it.next()) |k| self.gpa.free(k.*);
    self.reported.deinit(self.gpa);
    for (self.pending_missing.items) |n| self.gpa.free(n);
    self.pending_missing.deinit(self.gpa);
    for (self.pending_images.items) |img| {
        self.gpa.free(img.name);
        self.gpa.free(img.rgba);
    }
    self.pending_images.deinit(self.gpa);
    self.scratch.deinit(self.gpa);
    self.query_json.deinit(self.gpa);
    const gpa = self.gpa;
    self.mu.unlock();
    gpa.destroy(self);
}

export fn charttable_attach_surface(
    h: ?*anyopaque,
    kind: c_int,
    native: ?*anyopaque,
    w_px: u32,
    h_px: u32,
) callconv(.c) c_int {
    const self = locked(h) orelse return ERR_HANDLE;
    defer self.mu.unlock();
    if (w_px == 0 or h_px == 0) return ERR_ARG;
    // A kind this backend does not know is refused here. @enumFromInt on it
    // would be undefined behaviour.
    const native_kind = std.enums.fromInt(gpu.NativeKind, kind) orelse return ERR_UNSUPPORTED;
    if (self.g) |*g| g.deinit();
    self.g = gpu.Gpu.init(.{
        .width = w_px,
        .height = h_px,
        .native_handle = native,
        .native_kind = native_kind,
    }) catch {
        self.g = null;
        return ERR_SURFACE;
    };
    self.uploaded = .{};
    // A fresh surface holds no textures.
    self.sprite_uploaded = 0;
    self.glyphs_dirty = self.glyph_atlas != null;
    self.m.setViewport(@floatFromInt(w_px), @floatFromInt(h_px));
    return OK;
}

/// The renderer-owned IDXGISwapChain* to compose, for a surface attached with
/// kind d3d12_panel (ISwapChainPanelNative::SetSwapChain). NULL on every other
/// kind and on every other backend.
///
/// The renderer keeps ownership: charttable_resize rebuilds its buffers and
/// charttable_detach_surface releases it, so a host must drop its own
/// reference before detaching.
export fn charttable_d3d12_swapchain(h: ?*anyopaque) callconv(.c) ?*anyopaque {
    const self = locked(h) orelse return null;
    defer self.mu.unlock();
    const g = if (self.g) |*x| x else return null;
    return g.swapchainPtr();
}

export fn charttable_detach_surface(h: ?*anyopaque) callconv(.c) void {
    const self = locked(h) orelse return;
    defer self.mu.unlock();
    if (self.g) |*g| g.deinit();
    self.g = null;
    self.uploaded = .{};
}

export fn charttable_resize(h: ?*anyopaque, w_pt: u32, h_pt: u32) callconv(.c) c_int {
    const self = locked(h) orelse return ERR_HANDLE;
    defer self.mu.unlock();
    if (w_pt == 0 or h_pt == 0) return ERR_ARG;
    if (self.g) |*g| g.resize(w_pt, h_pt);
    self.m.setViewport(@floatFromInt(w_pt), @floatFromInt(h_pt));
    return OK;
}

/// The zoom band the camera may move in. A chart library has a natural
/// floor; below it every tile in the world is wanted and the data is a
/// smear. Defaults to 0..24.
export fn charttable_set_zoom_range(h: ?*anyopaque, min_zoom: f64, max_zoom: f64) callconv(.c) void {
    const self = locked(h) orelse return;
    defer self.mu.unlock();
    self.m.setZoomRange(min_zoom, max_zoom);
}

/// The physical size multiplier for symbols, text and line widths. S-52
/// specifies symbol sizes in millimeters; the sprite is rasterized at the
/// catalogue's own px-per-mm, so a host that wants those physical sizes on
/// ITS display passes the ratio here. 1.0 (the default) draws sprite cells
/// at their logical size. A new value builds the scene again, because the
/// placement of the symbols uses the drawn size.
export fn charttable_set_size_scale(h: ?*anyopaque, scale: f32) callconv(.c) void {
    const self = locked(h) orelse return;
    defer self.mu.unlock();
    self.m.setSizeScale(scale);
}

export fn charttable_set_pixel_density(h: ?*anyopaque, d: f32) callconv(.c) void {
    const self = locked(h) orelse return;
    defer self.mu.unlock();
    if (self.g) |*g| g.setPixelDensity(d);
}

/// The scene contract's layout guard. A host that links against a header from
/// a different build gets a loud mismatch instead of a wrong picture.
export fn charttable_abi_layout() callconv(.c) u32 {
    return @import("scene/types.zig").abiLayout();
}

/// The version this library was built as ("0.4.1"). A release build takes it
/// from the tag. The string is static: it needs no free and outlives the
/// handle, so there is no handle to pass.
export fn charttable_version() callconv(.c) [*:0]const u8 {
    return @import("ct_build").version;
}

// ---- style + sources -------------------------------------------------------

export fn charttable_set_style_json(h: ?*anyopaque, json: [*]const u8, len: usize) callconv(.c) c_int {
    const self = locked(h) orelse return ERR_HANDLE;
    defer self.mu.unlock();
    if (len > max_style_bytes) return ERR_STYLE;
    self.m.setStyleJson(json[0..len]) catch return ERR_STYLE;
    self.uploaded = .{};
    return OK;
}

/// The style's degradation log, as one NUL-terminated block of lines.
/// Borrowed until the next call of this function.
export fn charttable_style_diagnostics(h: ?*anyopaque, out_len: ?*usize) callconv(.c) ?[*:0]const u8 {
    const self = locked(h) orelse return null;
    defer self.mu.unlock();
    self.scratch.clearRetainingCapacity();
    for (self.m.styleDiagnostics()) |d| {
        self.scratch.appendSlice(self.gpa, d.layer) catch return null;
        self.scratch.appendSlice(self.gpa, ": ") catch return null;
        self.scratch.appendSlice(self.gpa, d.property) catch return null;
        self.scratch.appendSlice(self.gpa, ": ") catch return null;
        self.scratch.appendSlice(self.gpa, d.message) catch return null;
        self.scratch.append(self.gpa, '\n') catch return null;
    }
    self.scratch.append(self.gpa, 0) catch return null;
    if (out_len) |p| p.* = self.scratch.items.len - 1;
    return @ptrCast(self.scratch.items.ptr);
}

/// Bind a style source name to a local pmtiles archive. The decoder comes
/// from the style's `encoding`, falling back to the archive's declared tile
/// type — the host never has to say "this one is MLT".
export fn charttable_add_source_pmtiles(
    h: ?*anyopaque,
    name: [*:0]const u8,
    path: [*:0]const u8,
) callconv(.c) c_int {
    const self = locked(h) orelse return ERR_HANDLE;
    defer self.mu.unlock();
    const io = std.Io.Threaded.global_single_threaded.io();
    const want = std.mem.span(name);

    const ar = self.gpa.create(Handle.Archive) catch return ERR_MEMORY;
    errdefer self.gpa.destroy(ar);
    ar.reader = pmtiles.Reader.open(self.gpa, io, std.mem.span(path)) catch return ERR_SOURCE;
    ar.src = .{ .reader = &ar.reader };
    self.archives.append(self.gpa, ar) catch {
        ar.reader.deinit();
        return ERR_MEMORY;
    };

    // Repeat calls for one source name build a LIBRARY: many archives, one
    // source, finest cell first. That is how a chart plotter opens a folder.
    for (self.libraries.items) |lb| {
        if (lb.gone or !std.mem.eql(u8, lb.name, want)) continue;
        lb.lib.add(&ar.reader) catch return ERR_MEMORY;
        _ = self.m.bindPmtilesLibrary(want, &lb.lib) catch |e| return bindErr(e);
        return OK;
    }
    const lb = self.gpa.create(Handle.Library) catch return ERR_MEMORY;
    lb.name = self.gpa.dupeSentinel(u8, want, 0) catch {
        self.gpa.destroy(lb);
        return ERR_MEMORY;
    };
    lb.gone = false;
    lb.lib = caches.PmtilesLibrary.init(self.gpa);
    lb.lib.add(&ar.reader) catch return ERR_MEMORY;
    self.libraries.append(self.gpa, lb) catch return ERR_MEMORY;
    _ = self.m.bindPmtilesLibrary(want, &lb.lib) catch |e| return bindErr(e);
    return OK;
}

/// How many archives a source name currently has, for a host that wants to
/// report "opened N charts".
export fn charttable_source_archive_count(h: ?*anyopaque, name: [*:0]const u8) callconv(.c) u32 {
    const self = locked(h) orelse return 0;
    defer self.mu.unlock();
    const want = std.mem.span(name);
    for (self.libraries.items) |lb| {
        if (!lb.gone and std.mem.eql(u8, lb.name, want)) return @intCast(lb.lib.count());
    }
    return 0;
}

/// Set one paint property from a JSON fragment (`"#ff0000"`, `0.5`, or a
/// whole expression). A uniform color or opacity refills the paint stream
/// and never re-lays-out; returns 1 when it was served that way, 0 when it
/// needed a rebuild, negative on error.
export fn charttable_set_paint_property(
    h: ?*anyopaque,
    layer: [*:0]const u8,
    name: [*:0]const u8,
    json_value: [*]const u8,
    len: usize,
) callconv(.c) c_int {
    const self = locked(h) orelse return ERR_HANDLE;
    defer self.mu.unlock();
    var arena = std.heap.ArenaAllocator.init(self.gpa);
    defer arena.deinit();
    if (len > max_property_json_bytes or !jsondepth.ok(json_value[0..len])) return ERR_ARG;
    const v = std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(), json_value[0..len], .{}) catch
        return ERR_ARG;
    const paint_only = self.m.setPaintProperty(std.mem.span(layer), std.mem.span(name), v) catch |e|
        return setErr(e);
    return if (paint_only) 1 else 0;
}

export fn charttable_set_layout_property(
    h: ?*anyopaque,
    layer: [*:0]const u8,
    name: [*:0]const u8,
    json_value: [*]const u8,
    len: usize,
) callconv(.c) c_int {
    const self = locked(h) orelse return ERR_HANDLE;
    defer self.mu.unlock();
    var arena = std.heap.ArenaAllocator.init(self.gpa);
    defer arena.deinit();
    if (len > max_property_json_bytes or !jsondepth.ok(json_value[0..len])) return ERR_ARG;
    const v = std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(), json_value[0..len], .{}) catch
        return ERR_ARG;
    self.m.setLayoutProperty(std.mem.span(layer), std.mem.span(name), v) catch |e| return setErr(e);
    return OK;
}

/// Replace a layer's filter WHOLESALE. Passing NULL clears it. There is no
/// merge and no partial update: whatever you pass becomes the entire filter,
/// and a host that assumes otherwise silently widens what draws.
export fn charttable_set_filter(
    h: ?*anyopaque,
    layer: [*:0]const u8,
    json_filter: ?[*]const u8,
    len: usize,
) callconv(.c) c_int {
    const self = locked(h) orelse return ERR_HANDLE;
    defer self.mu.unlock();
    var arena = std.heap.ArenaAllocator.init(self.gpa);
    defer arena.deinit();
    var v: ?std.json.Value = null;
    if (json_filter) |bytes| {
        if (len > max_property_json_bytes or !jsondepth.ok(bytes[0..len])) return ERR_ARG;
        v = std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(), bytes[0..len], .{}) catch
            return ERR_ARG;
    }
    self.m.setFilter(std.mem.span(layer), v) catch |e| return setErr(e);
    return OK;
}

export fn charttable_set_layer_visibility(h: ?*anyopaque, layer: [*:0]const u8, on: c_int) callconv(.c) c_int {
    const self = locked(h) orelse return ERR_HANDLE;
    defer self.mu.unlock();
    self.m.setLayerVisibility(std.mem.span(layer), on != 0) catch |e| return setErr(e);
    return OK;
}

fn setErr(e: anyerror) c_int {
    return switch (e) {
        error.UnknownLayer, error.UnknownProperty => ERR_ARG,
        error.BadValue => ERR_ARG,
        error.NoStyle => ERR_STYLE,
        else => ERR_MEMORY,
    };
}

/// `charttable_provided_opts`: what a host-provided source serves. A NULL
/// pointer gives the defaults below. A struct with only zeros has maxzoom 0.
pub const ProvidedOpts = extern struct {
    kind: u32 = 0, // 0 vector, 1 raster
    encoding: u32 = 0, // 0 mvt, 1 mlt
    minzoom: u32 = 0,
    maxzoom: u32 = 22,
};

/// Route a style source name through the host. Every tile of that source
/// becomes a callback, answered by charttable_resource_respond.
export fn charttable_add_source_provided(h: ?*anyopaque, name: [*:0]const u8) callconv(.c) c_int {
    return charttable_add_source_provided_opts(h, name, null);
}

export fn charttable_add_source_provided_opts(
    h: ?*anyopaque,
    name: [*:0]const u8,
    opts: ?*const ProvidedOpts,
) callconv(.c) c_int {
    const self = locked(h) orelse return ERR_HANDLE;
    defer self.mu.unlock();
    const o: ProvidedOpts = if (opts) |p| p.* else .{};
    const pr = self.gpa.create(Handle.Provided) catch return ERR_MEMORY;
    errdefer self.gpa.destroy(pr);
    pr.name = self.gpa.dupeSentinel(u8, std.mem.span(name), 0) catch return ERR_MEMORY;
    pr.provider = providers.Provider.init(self.gpa);
    // Request ids must be unique across ALL provided sources: one callback
    // and one respond() serve every source, so two providers numbering from
    // 1 would answer each other's requests.
    pr.provider.id_bias = @as(u64, self.provided.items.len + 1) << 48;
    pr.provider.kind = if (o.kind == 1) .raster else .vector;
    pr.provider.encoding = if (o.encoding == 1) .mlt else .mvt;
    // A source that stops at z12 must SAY so: the build zoom is clamped by
    // the largest maxzoom of the sources, and a default of 22 sends the map asking
    // for tiles the host has to answer 404 to, forever.
    pr.provider.minzoom = @intCast(@min(o.minzoom, 22));
    pr.provider.maxzoom = @intCast(@min(@max(o.maxzoom, o.minzoom), 22));
    self.provided.append(self.gpa, pr) catch {
        pr.provider.deinit();
        self.gpa.free(pr.name);
        self.gpa.destroy(pr);
        return ERR_MEMORY;
    };
    // A refused bind leaves nothing behind: keeping the entry would shift
    // id_bias for every source added after it, and the provider is unusable.
    // Freed exactly the way charttable_close frees one.
    _ = self.m.bindProvider(std.mem.span(name), &pr.provider) catch |e| {
        _ = self.provided.pop();
        pr.provider.deinit();
        self.gpa.free(pr.name);
        self.gpa.destroy(pr);
        return bindErr(e);
    };
    return OK;
}

/// Ask the host again for each tile of a source of
/// charttable_add_source_provided. The picture stays until the answers are here.
export fn charttable_refresh_source(h: ?*anyopaque, name: [*:0]const u8) callconv(.c) c_int {
    const self = locked(h) orelse return ERR_HANDLE;
    defer self.mu.unlock();
    const n = std.mem.span(name);
    const now = for (self.m.bound.items) |b| {
        if (std.mem.eql(u8, b.name, n)) break self.m.cache.sources.items[b.index].ptr;
    } else return OK;
    // The provider that the map reads now, and not each one with this name: an
    // archive can have the name of a provider that was taken away.
    for (self.provided.items) |pr| {
        if (now != @as(?*anyopaque, &pr.provider)) continue;
        // No answer to an older request may pass for a new tile.
        pr.provider.reset();
        _ = self.m.refreshSource(n, pr.provider.source()) catch |e| return bindErr(e);
        break;
    }
    return OK;
}

/// Take a source away with its tiles and its open requests. The next source
/// gets its place.
export fn charttable_remove_source(h: ?*anyopaque, name: [*:0]const u8) callconv(.c) c_int {
    const self = locked(h) orelse return ERR_HANDLE;
    defer self.mu.unlock();
    const n = std.mem.span(name);
    self.m.unbindSource(n);
    for (self.libraries.items) |lb| {
        if (std.mem.eql(u8, lb.name, n)) lb.gone = true;
    }
    // The entry stays, because a request id names its place in the list.
    for (self.provided.items) |pr| {
        if (std.mem.eql(u8, pr.name, n)) pr.provider.reset();
    }
    return OK;
}

export fn charttable_set_resource_provider(
    h: ?*anyopaque,
    cb: ?ResourceFn,
    user: ?*anyopaque,
) callconv(.c) void {
    const self = locked(h) orelse return;
    defer self.mu.unlock();
    self.on_resource = cb;
    self.resource_user = user;
}

const TileDecodeFn = *const fn (
    bytes: [*]const u8,
    len: usize,
    out: *TileImage,
    user: ?*anyopaque,
) callconv(.c) c_int;

/// The picture that a call of the host's decoder makes.
const TileImage = struct {
    arena: std.mem.Allocator,
    image: ?caches.Image = null,
};

/// Set the function that decodes the raster tiles that charttable cannot
/// read, or null for none. Refused once the map has a source: from then on the
/// worker threads read the function with no lock.
export fn charttable_set_tile_decoder(
    h: ?*anyopaque,
    cb: ?TileDecodeFn,
    user: ?*anyopaque,
) callconv(.c) c_int {
    const self = locked(h) orelse return ERR_HANDLE;
    defer self.mu.unlock();
    self.m.setTileDecoder(if (cb == null) null else .{ .ptr = self, .decode = decodeTile }) catch
        return ERR_SOURCE;
    self.tile_decode = cb;
    self.tile_decode_user = user;
    return OK;
}

/// Runs on a worker thread, with no lock.
fn decodeTile(ptr: ?*anyopaque, arena: std.mem.Allocator, bytes: []const u8) ?caches.Image {
    const self: *const Handle = @ptrCast(@alignCast(ptr.?));
    const cb = self.tile_decode orelse return null;
    if (bytes.len == 0) return null;
    var out = TileImage{ .arena = arena };
    if (cb(bytes.ptr, bytes.len, &out, self.tile_decode_user) != OK) return null;
    return out.image;
}

/// The memory for the pixels of a tile, for a call of the host's decoder.
/// charttable owns it. It starts as zeros, so a picture that the host fills
/// in part shows no old memory.
export fn charttable_tile_pixels(out: ?*TileImage, w: u32, h: u32) callconv(.c) ?[*]u8 {
    const o = out orelse return null;
    o.image = null;
    if (w == 0 or h == 0 or w > caches.Decoder.max_dim or h > caches.Decoder.max_dim) return null;
    const px = o.arena.alloc(u8, @as(usize, w) * h * 4) catch return null;
    @memset(px, 0);
    o.image = .{ .w = w, .h = h, .rgba = px };
    return px.ptr;
}

/// Answer one request. `status` is 0 for bytes, 1 for "no tile there", 2 for
/// "I tried and failed". Only 0 reads `bytes`, which is copied before this
/// returns. An unknown or already-answered id is ignored.
export fn charttable_resource_respond(
    h: ?*anyopaque,
    req_id: u64,
    bytes: ?[*]const u8,
    len: usize,
    status: c_int,
) callconv(.c) void {
    const self = locked(h) orelse return;
    defer self.mu.unlock();
    const st: providers.Status = switch (status) {
        0 => .ok,
        1 => .empty,
        else => .failed,
    };
    // Every network tile enters here. A body past the ceiling is a tile that
    // does not decode: the decoders downstream allocate in proportion to
    // their input, so bounding the input is what bounds them. A new request
    // would get the same bytes, so the map does not ask again.
    if (st == .ok and len > max_resource_bytes) {
        const slice: []const u8 = &.{};
        respondTo(self, req_id, slice, .unusable);
        return;
    }
    const slice: []const u8 = if (st == .ok and bytes != null) bytes.?[0..len] else &.{};
    respondTo(self, req_id, slice, st);
}

/// Map a source-binding failure to a status code. A Cache holds at most
/// caches.max_sources sources, because the key of a tile has only so many bits
/// for one. The next bind is refused rather than silently aliased onto the first.
fn bindErr(e: anyerror) c_int {
    return switch (e) {
        error.TooManySources => ERR_SOURCE,
        error.OutOfMemory => ERR_MEMORY,
        else => ERR_SOURCE,
    };
}

/// Route one answer to the provider that asked for it. Caller holds the lock.
///
/// The id says which source asked (see id_bias); only that provider is
/// offered the answer. Broadcasting it was how a raster tile's PNG ended up
/// being decoded as someone else's vector tile.
fn respondTo(self: *Handle, req_id: u64, slice: []const u8, st: providers.Status) void {
    const which = req_id >> 48;
    if (which >= 1 and which <= self.provided.items.len) {
        self.provided.items[which - 1].provider.respond(req_id, slice, st);
        return;
    }
    for (self.provided.items) |pr| pr.provider.respond(req_id, slice, st);
}

/// Apply images queued while a build was reading the atlases.
fn flushPendingImages(self: *Handle) void {
    if (self.pending_images.items.len == 0 or self.m.buildInFlight()) return;
    for (self.pending_images.items) |img| {
        _ = applyImage(self, img.name, img.rgba, img.w, img.h, img.ratio);
        self.gpa.free(img.name);
        self.gpa.free(img.rgba);
    }
    self.pending_images.clearRetainingCapacity();
}

/// Hand the host every ask raised since the last call. Runs OUTSIDE the
/// lock so the callback may answer immediately.
///
/// The callback may also ADD a source, and charttable_add_source_provided
/// appends to `self.provided`. An append that reallocates frees the buffer
/// a `for (self.provided.items)` loop is in the middle of reading, so this
/// walks by index and re-reads `self.provided.items` on every step. The
/// elements are heap pointers and only charttable_close destroys them, so
/// `pr` itself stays good across the unlock.
fn pumpResources(self: *Handle) void {
    const cb = self.on_resource orelse return;
    const user = self.resource_user;
    var i: usize = 0;
    while (i < self.provided.items.len) : (i += 1) {
        const pr = self.provided.items[i];
        self.asks.clearRetainingCapacity();
        pr.provider.drain(&self.asks, self.gpa);
        if (self.asks.items.len == 0) continue;
        const batch = self.asks.toOwnedSlice(self.gpa) catch continue;
        defer self.gpa.free(batch);
        const name = pr.name;
        self.mu.unlock();
        for (batch) |r| cb(r.id, name.ptr, r.z, r.x, r.y, user);
        self.mu.lock();
    }
}

// ---- images ----------------------------------------------------------------

export fn charttable_set_missing_image_callback(
    h: ?*anyopaque,
    cb: ?MissingImageFn,
    user: ?*anyopaque,
) callconv(.c) void {
    const self = locked(h) orelse return;
    defer self.mu.unlock();
    self.on_missing = cb;
    self.missing_user = user;
}

/// Add (or replace) a runtime image. Straight-alpha RGBA8, w*h*4 bytes,
/// copied before this returns. Answers the missing-image callback.
export fn charttable_add_image(
    h: ?*anyopaque,
    name: [*:0]const u8,
    rgba: [*]const u8,
    w: u32,
    h_px: u32,
    pixel_ratio: f32,
) callconv(.c) c_int {
    const self = locked(h) orelse return ERR_HANDLE;
    defer self.mu.unlock();
    if (w == 0 or h_px == 0) return ERR_ARG;
    // w and h_px are u32 straight from the caller, and `w * h_px * 4` is a
    // usize multiply: 2^31 x 2^31 overflows 64 bits, which panics under
    // the safe mode and silently wraps in the fast mode into a SHORT slice of
    // a buffer the host said was huge. Reject the dimensions instead. The
    // cap matches sprites.max_height and png.max_dim, so the C entry point
    // is no stricter than the decoders behind it.
    if (w > max_image_dim or h_px > max_image_dim) return ERR_ARG;
    if (@as(usize, w) * h_px > max_image_pixels) return ERR_ARG;
    // A build in flight is reading the atlases, and this is the ONE asset
    // call a host makes at frame rate: answering missing images. Blocking
    // here would hand the frame thread the rest of the build -- measured at
    // a 190 ms frame across a zoom-out. Queue the pixels and apply them when
    // the build lands; a symbol that appears one frame later is invisible
    // next to a stall.
    if (self.m.buildInFlight()) {
        const n = @as(usize, w) * h_px * 4;
        const img = Handle.PendingImage{
            .name = self.gpa.dupe(u8, std.mem.span(name)) catch return ERR_MEMORY,
            .rgba = self.gpa.dupe(u8, rgba[0..n]) catch return ERR_MEMORY,
            .w = w,
            .h = h_px,
            .ratio = pixel_ratio,
        };
        self.pending_images.append(self.gpa, img) catch return ERR_MEMORY;
        return OK;
    }
    // An older image of the same name must not come after this one.
    flushPendingImages(self);
    return applyImage(self, std.mem.span(name), rgba[0 .. @as(usize, w) * h_px * 4], w, h_px, pixel_ratio);
}

/// Put one image into the sprite atlas. Caller holds the lock and has
/// already made sure no build is reading it.
fn applyImage(
    self: *Handle,
    name: []const u8,
    rgba: []const u8,
    w: u32,
    h_px: u32,
    pixel_ratio: f32,
) c_int {
    if (self.sprite == null) {
        // A style with no sprite still has to accept runtime images.
        self.sprite = sprites.Sprite.initEmpty(self.gpa, 512) catch return ERR_MEMORY;
        self.m.setAssets(.{ .sprite = &self.sprite.?, .glyph_atlas = if (self.glyph_atlas) |*a| a else null });
    }
    self.sprite.?.addImage(name, rgba, w, h_px, pixel_ratio) catch return ERR_ARG;
    // New pixels mean an icon that was missing may now resolve: re-lay-out.
    self.m.setAssets(.{ .sprite = &self.sprite.?, .glyph_atlas = if (self.glyph_atlas) |*a| a else null });
    self.uploaded = .{};
    return OK;
}

export fn charttable_remove_image(h: ?*anyopaque, name: [*:0]const u8) callconv(.c) void {
    const self = locked(h) orelse return;
    defer self.mu.unlock();
    // A build in flight is reading these atlases.
    self.m.waitForBuild();
    flushPendingImages(self);
    if (self.sprite) |*s| s.removeImage(std.mem.span(name));
}

/// Add one sheet of the style's sprite array (`"sprite": [{"id", "url"}]`)
/// besides the default sheet: the style names its images "ID:NAME". Load the
/// default sheet first: charttable_set_sprite replaces the whole atlas.
export fn charttable_add_sprite_sheet(
    h: ?*anyopaque,
    id: [*:0]const u8,
    index_json: [*]const u8,
    json_len: usize,
    png_bytes: [*]const u8,
    png_len: usize,
) callconv(.c) c_int {
    const self = locked(h) orelse return ERR_HANDLE;
    defer self.mu.unlock();
    if (json_len > max_index_bytes or png_len > max_asset_bytes) return ERR_ARG;
    // A build in flight is reading these atlases.
    self.m.waitForBuild();
    flushPendingImages(self);
    if (self.sprite == null) {
        self.sprite = sprites.Sprite.initEmpty(self.gpa, 512) catch return ERR_MEMORY;
    }
    self.sprite.?.addSheet(std.mem.span(id), index_json[0..json_len], png_bytes[0..png_len]) catch |e| return switch (e) {
        error.OutOfMemory => ERR_MEMORY,
        else => ERR_ARG,
    };
    self.m.setAssets(.{ .sprite = &self.sprite.?, .glyph_atlas = if (self.glyph_atlas) |*a| a else null });
    return OK;
}

/// Load the style's sprite sheet (MapLibre sprite JSON + PNG). Replaces any
/// sheet already loaded; runtime images added before this are lost with it.
export fn charttable_set_sprite(
    h: ?*anyopaque,
    index_json: [*]const u8,
    json_len: usize,
    png_bytes: [*]const u8,
    png_len: usize,
) callconv(.c) c_int {
    const self = locked(h) orelse return ERR_HANDLE;
    defer self.mu.unlock();
    if (json_len > max_index_bytes or png_len > max_asset_bytes) return ERR_ARG;
    // A build in flight is reading these atlases.
    self.m.waitForBuild();
    flushPendingImages(self);
    var loaded = sprites.Sprite.load(self.gpa, index_json[0..json_len], png_bytes[0..png_len]) catch
        return ERR_ARG;
    if (self.sprite) |*s| s.deinit();
    self.sprite = loaded;
    errdefer loaded.deinit();
    self.m.setAssets(.{ .sprite = &self.sprite.?, .glyph_atlas = if (self.glyph_atlas) |*a| a else null });
    self.uploaded = .{};
    return OK;
}

/// Add one fontstack range (a fontnik glyph PBF) to the SDF atlas.
/// A host-baked SDF glyph sheet: RGBA atlas + an index of UVs and EM-unit
/// metrics (see glyphs.addSdfSheet). For a host whose text engine already
/// bakes one, so it need not also produce fontnik PBFs.
export fn charttable_set_glyph_sheet(
    h: ?*anyopaque,
    index_json: [*]const u8,
    json_len: usize,
    rgba: [*]const u8,
    w: u32,
    h_px: u32,
) callconv(.c) c_int {
    const self = locked(h) orelse return ERR_HANDLE;
    defer self.mu.unlock();
    // Same overflow guard as charttable_add_image.
    if (w == 0 or h_px == 0) return ERR_ARG;
    if (w > max_image_dim or h_px > max_image_dim) return ERR_ARG;
    if (@as(usize, w) * h_px > max_image_pixels or json_len > max_index_bytes) return ERR_ARG;
    self.m.waitForBuild();
    if (self.glyph_atlas == null) {
        self.glyph_atlas = glyphs.GlyphAtlas.init(self.gpa, glyphs.default_width) catch
            return ERR_MEMORY;
    }
    const n = @as(usize, w) * h_px * 4;
    const added = self.glyph_atlas.?.addSdfSheet(index_json[0..json_len], rgba[0..n], w, h_px) catch
        return ERR_ARG;
    if (added == 0) return ERR_ARG;
    self.glyphs_dirty = true;
    self.m.setAssets(.{
        .sprite = if (self.sprite) |*sp| sp else null,
        .glyph_atlas = if (self.glyph_atlas) |*ga| ga else null,
    });
    return OK;
}

export fn charttable_add_glyphs(h: ?*anyopaque, pbf: [*]const u8, len: usize) callconv(.c) c_int {
    const self = locked(h) orelse return ERR_HANDLE;
    defer self.mu.unlock();
    if (len > max_asset_bytes) return ERR_ARG;
    // A build in flight is reading these atlases.
    self.m.waitForBuild();
    if (self.glyph_atlas == null) {
        self.glyph_atlas = glyphs.GlyphAtlas.init(self.gpa, glyphs.default_width) catch
            return ERR_MEMORY;
    }
    _ = self.glyph_atlas.?.addRange(pbf[0..len]) catch return ERR_ARG;
    self.glyphs_dirty = true;
    self.m.setAssets(.{
        .sprite = if (self.sprite) |*s| s else null,
        .glyph_atlas = &self.glyph_atlas.?,
    });
    self.uploaded = .{};
    return OK;
}

// ---- camera ----------------------------------------------------------------

export fn charttable_set_view(h: ?*anyopaque, v: ?*const View) callconv(.c) void {
    const self = locked(h) orelse return;
    defer self.mu.unlock();
    const view = v orelse return;
    self.m.setView(view.lon, view.lat, view.zoom);
    self.m.cam.rotation = view.bearing_deg * std.math.pi / 180.0;
}

export fn charttable_get_view(h: ?*anyopaque, v: ?*View) callconv(.c) void {
    const self = locked(h) orelse return;
    defer self.mu.unlock();
    const out = v orelse return;
    const ll = coord.worldToLonLat(.{ self.m.cam.center.x, self.m.cam.center.y });
    out.* = .{
        .lon = ll[0],
        .lat = ll[1],
        .zoom = self.m.cam.zoom,
        .bearing_deg = self.m.cam.rotation * 180.0 / std.math.pi,
    };
}

/// The same with the compass direction that is up: 90 puts east at the top. The
/// bearing of `View` has the other sign, and it stays for the programs that
/// use it.
export fn charttable_set_view_up(h: ?*anyopaque, lon: f64, lat: f64, zoom: f64, up_deg: f64) callconv(.c) c_int {
    const self = locked(h) orelse return ERR_HANDLE;
    defer self.mu.unlock();
    for ([_]f64{ lon, lat, zoom, up_deg }) |x| {
        if (!std.math.isFinite(x)) return ERR_ARG;
    }
    self.m.setView(lon, lat, zoom);
    self.m.cam.rotation = -std.math.degreesToRadians(@mod(up_deg, 360));
    return OK;
}

/// The compass direction that is up, from 0 to 360.
export fn charttable_get_view_up(h: ?*anyopaque) callconv(.c) f64 {
    const self = locked(h) orelse return 0;
    defer self.mu.unlock();
    const up = @mod(-std.math.radiansToDegrees(self.m.cam.rotation), 360);
    // A very small negative angle rounds to 360.
    return if (up >= 360) 0 else up;
}

export fn charttable_pan(h: ?*anyopaque, dx_pt: f32, dy_pt: f32) callconv(.c) void {
    const self = locked(h) orelse return;
    defer self.mu.unlock();
    self.m.pan(dx_pt, dy_pt);
}

export fn charttable_zoom_at(h: ?*anyopaque, dzoom: f64, x_pt: f32, y_pt: f32) callconv(.c) void {
    const self = locked(h) orelse return;
    defer self.mu.unlock();
    self.m.zoomAt(dzoom, x_pt, y_pt);
}

/// Zoom about a screen point, EASED over the next frames (the cursor's world
/// point stays put). This is what a wheel, a pinch or a zoom button should
/// call; charttable_zoom_at is the instant form.
export fn charttable_zoom_toward(h: ?*anyopaque, dzoom: f64, x_pt: f32, y_pt: f32) callconv(.c) void {
    const self = locked(h) orelse return;
    defer self.mu.unlock();
    self.m.zoomToward(dzoom, x_pt, y_pt);
}

/// Start a fling at `vx`, `vy` LOGICAL POINTS PER SECOND; (0, 0) stops one.
/// It decays in charttable_tick and keeps needs_redraw true until it settles.
export fn charttable_fling(h: ?*anyopaque, vx: f64, vy: f64) callconv(.c) void {
    const self = locked(h) orelse return;
    defer self.mu.unlock();
    self.m.fling(vx, vy);
}

export fn charttable_screen_to_geo(
    h: ?*anyopaque,
    x_pt: f32,
    y_pt: f32,
    lon: ?*f64,
    lat: ?*f64,
) callconv(.c) void {
    const self = locked(h) orelse return;
    defer self.mu.unlock();
    const w = self.m.cam.screenToWorld(x_pt, y_pt);
    const ll = coord.worldToLonLat(.{ w.x, w.y });
    if (lon) |p| p.* = ll[0];
    if (lat) |p| p.* = ll[1];
}

export fn charttable_geo_to_screen(
    h: ?*anyopaque,
    lon: f64,
    lat: f64,
    x_pt: ?*f32,
    y_pt: ?*f32,
) callconv(.c) void {
    const self = locked(h) orelse return;
    defer self.mu.unlock();
    const w = coord.lonLatToWorld(lon, lat);
    const s = self.m.cam.worldToScreen(.{ .x = w[0], .y = w[1] });
    if (x_pt) |p| p.* = @floatCast(s.x);
    if (y_pt) |p| p.* = @floatCast(s.y);
}

// ---- the frame loop --------------------------------------------------------

/// Advance animation and tile loading by `dt_ms`. The host owns the clock —
/// nothing here reads a wall clock.
export fn charttable_tick(h: ?*anyopaque, dt_ms: f64) callconv(.c) c_int {
    const self = locked(h) orelse return ERR_HANDLE;
    defer self.mu.unlock();
    self.m.advance(dt_ms / 1000.0);
    _ = self.m.update() catch return ERR_MEMORY;
    flushPendingImages(self);
    collectMissing(self);
    pumpResources(self);
    return OK;
}

export fn charttable_needs_redraw(h: ?*anyopaque) callconv(.c) c_int {
    const self = locked(h) orelse return 0;
    defer self.mu.unlock();
    return if (self.m.needsRedraw()) 1 else 0;
}

/// Honest completeness: every tile this view asked for has an answer, the
/// scene covers the view, and nothing is animating.
export fn charttable_idle(h: ?*anyopaque) callconv(.c) c_int {
    const self = locked(h) orelse return 0;
    defer self.mu.unlock();
    return if (self.m.idle()) 1 else 0;
}

/// Draw a frame into the attached surface. Returns 1 if it drew, 0 if there
/// was nothing to do, negative on error.
export fn charttable_render(h: ?*anyopaque) callconv(.c) c_int {
    const self = locked(h) orelse return ERR_HANDLE;
    defer self.mu.unlock();
    const g = if (self.g) |*g| g else return ERR_SURFACE;
    _ = self.m.update() catch return ERR_MEMORY;
    flushPendingImages(self);
    collectMissing(self);
    pumpResources(self);
    syncAtlases(self);
    _ = self.m.uploadIfChanged(g, &self.uploaded) catch return ERR_MEMORY;
    const drew = g.renderWindow(self.m.uniforms());
    if (drew) self.m.markDrawn();
    return if (drew) 1 else 0;
}

/// Draw a frame into a framebuffer of the host's OpenGL ES context, which
/// must be current on this thread. Only for a surface attached with kind
/// gles_context; every other backend and kind returns ERR_UNSUPPORTED. The
/// GL state the call changes is restored before it returns.
export fn charttable_render_gles(h: ?*anyopaque, target: ?*const GlesTarget) callconv(.c) c_int {
    const self = locked(h) orelse return ERR_HANDLE;
    defer self.mu.unlock();
    const t = target orelse return ERR_ARG;
    if (t.width == 0 or t.height == 0) return ERR_ARG;
    const g = if (self.g) |*g| g else return ERR_SURFACE;
    if (comptime !@hasDecl(gpu.Gpu, "renderFramebuffer")) {
        return ERR_UNSUPPORTED;
    } else {
        // A snapshot-only surface has its own context, not the host's.
        if (g.egl != null) return ERR_UNSUPPORTED;
        _ = self.m.update() catch return ERR_MEMORY;
        flushPendingImages(self);
        collectMissing(self);
        pumpResources(self);
        syncAtlases(self);
        _ = self.m.uploadIfChanged(g, &self.uploaded) catch return ERR_MEMORY;
        const drew = g.renderFramebuffer(self.m.uniforms(), t.framebuffer, t.width, t.height);
        if (drew) self.m.markDrawn();
        return if (drew) 1 else 0;
    }
}

/// Render offscreen and copy RGBA8 (top-down, w*h*4) into `dst`.
export fn charttable_snapshot_rgba(h: ?*anyopaque, dst: [*]u8, len: usize) callconv(.c) c_int {
    const self = locked(h) orelse return ERR_HANDLE;
    defer self.mu.unlock();
    const g = if (self.g) |*g| g else return ERR_SURFACE;
    const need = @as(usize, g.width) * g.height * 4;
    if (len < need) return ERR_ARG;
    _ = self.m.update() catch return ERR_MEMORY;
    // Before the first scene there is no picture and no background color.
    if (self.m.scene() == null) self.m.waitForBuild();
    flushPendingImages(self);
    collectMissing(self);
    syncAtlases(self);
    _ = self.m.uploadIfChanged(g, &self.uploaded) catch return ERR_MEMORY;
    const px = g.renderOffscreen(self.gpa, self.m.uniforms()) catch return ERR_SURFACE;
    defer self.gpa.free(px);
    self.m.markDrawn();
    @memcpy(dst[0..need], px[0..need]);
    return OK;
}

/// How many tiles this view is still waiting on — for a host that wants a
/// progress readout rather than a boolean.
export fn charttable_pending_tiles(h: ?*anyopaque) callconv(.c) u32 {
    const self = locked(h) orelse return 0;
    defer self.mu.unlock();
    return @intCast(self.m.pendingWanted());
}

/// How many tiles of this view failed, so that a host can say that a part of
/// the map is missing.
export fn charttable_failed_tiles(h: ?*anyopaque) callconv(.c) u32 {
    const self = locked(h) orelse return 0;
    defer self.mu.unlock();
    return @intCast(self.m.failedWanted());
}

/// What the style draws at lon/lat, as a JSON array of hits in drawing
/// order (query.zig). Returns the hit count, or a negative error. The JSON is
/// borrowed until the next call of this function.
export fn charttable_query(
    h: ?*anyopaque,
    lon: f64,
    lat: f64,
    zoom: f64,
    tolerance_px: f64,
    layers: ?[*]const ?[*:0]const u8,
    layer_count: usize,
    out_json: ?*?[*:0]const u8,
    out_len: ?*usize,
) callconv(.c) c_int {
    if (out_json) |p| p.* = null;
    if (out_len) |p| p.* = 0;
    const self = locked(h) orelse return ERR_HANDLE;
    defer self.mu.unlock();
    const out = out_json orelse return ERR_ARG;
    if (layer_count > 0 and layers == null) return ERR_ARG;

    var arena = std.heap.ArenaAllocator.init(self.gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var ids: ?[]const []const u8 = null;
    if (layers) |ls| {
        const list = a.alloc([]const u8, layer_count) catch return ERR_MEMORY;
        for (list, 0..) |*id, i| id.* = std.mem.span(ls[i] orelse return ERR_ARG);
        ids = list;
    }
    const hits = self.m.query(a, lon, lat, zoom, .{ .tolerance_px = tolerance_px, .layers = ids }) catch |e| return switch (e) {
        error.NoStyle => ERR_STYLE,
        error.BadArgument => ERR_ARG,
        else => ERR_MEMORY,
    };
    const json = query.toJson(a, hits) catch return ERR_MEMORY;
    self.query_json.clearRetainingCapacity();
    self.query_json.appendSlice(self.gpa, json) catch return ERR_MEMORY;
    self.query_json.append(self.gpa, 0) catch return ERR_MEMORY;
    out.* = @ptrCast(self.query_json.items.ptr);
    if (out_len) |p| p.* = json.len;
    return std.math.cast(c_int, hits.len) orelse std.math.maxInt(c_int);
}

/// Push atlas pixels to the surface when they have changed. Sprite growth
/// bumps Sprite.generation (the host's re-upload signal), glyph ranges set a
/// dirty flag, and a re-attached surface starts empty.
///
/// Without this the batcher sees no atlases and DROPS every quads range: the
/// map draws its fills and patterns and silently loses every icon and label.
fn syncAtlases(self: *Handle) void {
    const g = if (self.g) |*gg| gg else return;
    if (self.sprite) |*sp| {
        if (self.sprite_uploaded != sp.generation) {
            g.uploadSpriteAtlas(sp.rgba, sp.width, sp.height) catch return;
            self.sprite_uploaded = sp.generation;
        }
    }
    if (self.glyph_atlas) |*ga| {
        if (self.glyphs_dirty) {
            const rgba = ga.toRgba(self.gpa) catch return;
            defer self.gpa.free(rgba);
            g.uploadGlyphAtlas(rgba, ga.width, ga.height) catch return;
            self.glyphs_dirty = false;
        }
    }
}

/// Names the scene could not resolve are reported ONCE each, and the
/// callback runs outside the lock so the host may answer with add_image
/// from inside it.
fn collectMissing(self: *Handle) void {
    const b = self.m.scene() orelse return;
    if (self.on_missing == null) return;
    for (b.missing_images) |name| {
        if (self.reported.contains(name)) continue;
        const owned = self.gpa.dupe(u8, name) catch continue;
        self.reported.put(self.gpa, owned, {}) catch {
            self.gpa.free(owned);
            continue;
        };
        const z = self.gpa.dupeSentinel(u8, name, 0) catch continue;
        self.pending_missing.append(self.gpa, z) catch self.gpa.free(z);
    }
    if (self.pending_missing.items.len == 0) return;
    const cb = self.on_missing.?;
    const user = self.missing_user;
    const names = self.pending_missing.toOwnedSlice(self.gpa) catch return;
    self.mu.unlock();
    for (names) |n| cb(n.ptr, user);
    self.mu.lock();
    for (names) |n| self.gpa.free(n);
    self.gpa.free(names);
}

// ---- tests -----------------------------------------------------------------

const testing = std.testing;

const smoke_style =
    \\{"version": 8,
    \\ "sources": {"chart": {"type": "vector", "tiles": ["x/{z}/{x}/{y}"]}},
    \\ "layers": [{"id": "bg", "type": "background",
    \\   "paint": {"background-color": "#204060"}}]}
;

test "capi: a handle opens, takes a style, moves the camera, and closes" {
    const h = charttable_open(&.{ .workers = 1, .cache_bytes = 1 << 20 }) orelse
        return error.OpenFailed;
    defer charttable_close(h);

    try testing.expectEqual(OK, charttable_set_style_json(h, smoke_style.ptr, smoke_style.len));

    var v = View{ .lon = -76.4767, .lat = 38.9763, .zoom = 14 };
    charttable_set_view(h, &v);
    var back = View{};
    charttable_get_view(h, &back);
    try testing.expectApproxEqAbs(@as(f64, -76.4767), back.lon, 1e-6);
    try testing.expectApproxEqAbs(@as(f64, 38.9763), back.lat, 1e-6);
    try testing.expectEqual(@as(f64, 14), back.zoom);

    // Round-trip a screen point through the projection.
    try testing.expectEqual(OK, charttable_resize(h, 512, 512));
    var lon: f64 = 0;
    var lat: f64 = 0;
    charttable_screen_to_geo(h, 256, 256, &lon, &lat);
    var sx: f32 = 0;
    var sy: f32 = 0;
    charttable_geo_to_screen(h, lon, lat, &sx, &sy);
    try testing.expectApproxEqAbs(@as(f32, 256), sx, 0.5);
    try testing.expectApproxEqAbs(@as(f32, 256), sy, 0.5);

    // A style with no bound source has nothing to wait for.
    try testing.expectEqual(OK, charttable_tick(h, 16));
    try testing.expectEqual(@as(u32, 0), charttable_pending_tiles(h));

    // Runtime images work without a style sprite.
    const px: [4 * 4]u8 = @bitCast(@as([4][4]u8, @splat(.{ 255, 0, 255, 255 })));
    try testing.expectEqual(OK, charttable_add_image(h, "marker", &px, 2, 2, 1.0));
    charttable_remove_image(h, "marker");

    // Diagnostics are borrowed, NUL-terminated, and never null.
    var dlen: usize = 0;
    const diags = charttable_style_diagnostics(h, &dlen) orelse return error.NoDiagnostics;
    try testing.expectEqual(@as(u8, 0), diags[dlen]);

    // The layout guard is the scene contract's, not a second copy.
    try testing.expectEqual(@import("scene/types.zig").abiLayout(), charttable_abi_layout());
}

test "capi: the version comes from the build" {
    const built = @import("ct_build").version;
    try testing.expectEqualStrings(built, std.mem.span(charttable_version()));
    // A tag drives this, so it has to parse as one.
    _ = try std.SemanticVersion.parse(built);
}

test "capi: a query returns borrowed JSON and its hit count" {
    var json: ?[*:0]const u8 = null;
    var len: usize = 99;
    try testing.expectEqual(ERR_HANDLE, charttable_query(null, 0, 0, 14, 0, null, 0, &json, &len));
    try testing.expectEqual(@as(?[*:0]const u8, null), json);
    try testing.expectEqual(@as(usize, 0), len);

    const h = charttable_open(null) orelse return error.OpenFailed;
    defer charttable_close(h);
    try testing.expectEqual(ERR_STYLE, charttable_query(h, 0, 0, 14, 0, null, 0, &json, &len));
    const style =
        \\{"version": 8, "sources": {},
        \\ "layers": [{"id": "bg", "type": "background", "paint": {"background-color": "#000000"}}]}
    ;
    try testing.expectEqual(OK, charttable_set_style_json(h, style.ptr, style.len));
    try testing.expectEqual(ERR_ARG, charttable_query(h, 0, 0, 14, 0, null, 0, null, &len));
    try testing.expectEqual(ERR_ARG, charttable_query(h, 0, 0, 14, 0, null, 2, &json, &len));
    try testing.expectEqual(ERR_ARG, charttable_query(h, 0, 0, 14, -1, null, 0, &json, &len));
    const ids = [_]?[*:0]const u8{"bg"};
    try testing.expectEqual(@as(c_int, 0), charttable_query(h, 0, 0, 14, 4, &ids, 1, &json, &len));
    try testing.expectEqualStrings("[]", std.mem.span(json.?));
    try testing.expectEqual(@as(usize, 2), len);
}

test "capi: every entry point is null-safe" {
    try testing.expectEqual(ERR_HANDLE, charttable_set_style_json(null, smoke_style.ptr, smoke_style.len));
    try testing.expectEqual(ERR_HANDLE, charttable_tick(null, 16));
    try testing.expectEqual(ERR_HANDLE, charttable_render(null));
    try testing.expectEqual(@as(c_int, 0), charttable_needs_redraw(null));
    try testing.expectEqual(@as(c_int, 0), charttable_idle(null));
    try testing.expectEqual(@as(u32, 0), charttable_pending_tiles(null));
    try testing.expectEqual(@as(u32, 0), charttable_failed_tiles(null));
    try testing.expect(charttable_style_diagnostics(null, null) == null);
    charttable_close(null);
    charttable_pan(null, 1, 1);
    charttable_set_view(null, null);
}

// The host-provided source, end to end through the ABI: the map asks, the
// host answers late, and the tile lands. A slow answer must never become a
// permanently missing tile.
const ResourceProbe = struct {
    var map_handle: ?*anyopaque = null;
    var seen: usize = 0;
    var last_source: [64]u8 = @splat(0);
    var tile_bytes: []const u8 = &.{};

    fn onResource(req_id: u64, source: [*:0]const u8, z: u32, x: u32, y: u32, user: ?*anyopaque) callconv(.c) void {
        _ = user;
        _ = z;
        _ = x;
        _ = y;
        seen += 1;
        const name = std.mem.span(source);
        @memcpy(last_source[0..@min(name.len, last_source.len)], name[0..@min(name.len, last_source.len)]);
        // Answering from inside the callback is supported: the handle's lock
        // is released around it.
        charttable_resource_respond(map_handle, req_id, tile_bytes.ptr, tile_bytes.len, 0);
    }
};

/// Answers each request with an error while `down` is true.
const NetworkProbe = struct {
    var map_handle: ?*anyopaque = null;
    var down = true;
    var seen: usize = 0;

    fn onResource(req_id: u64, _: [*:0]const u8, _: u32, _: u32, _: u32, _: ?*anyopaque) callconv(.c) void {
        seen += 1;
        const tile = [_]u8{ 3 << 3 | 2, 12, 15 << 3 | 0, 2, 1 << 3 | 2, 5, 'a', 'r', 'e', 'a', 's', 5 << 3 | 0, 0x80, 0x20 };
        charttable_resource_respond(map_handle, req_id, &tile, if (down) 0 else tile.len, if (down) 2 else 0);
    }
};

test "capi: a tile that the host could not get comes when the network is back" {
    const style =
        \\{"version": 8,
        \\ "sources": {"remote": {"type": "vector", "tiles": ["https://x/{z}/{x}/{y}"], "maxzoom": 14}},
        \\ "layers": [{"id": "f", "type": "fill", "source": "remote", "source-layer": "areas"}]}
    ;
    const h = charttable_open(&.{ .workers = 1 }) orelse return error.OpenFailed;
    defer charttable_close(h);
    NetworkProbe.map_handle = h;
    NetworkProbe.down = true;
    NetworkProbe.seen = 0;
    try testing.expectEqual(OK, charttable_resize(h, 256, 256));
    try testing.expectEqual(OK, charttable_set_style_json(h, style.ptr, style.len));
    charttable_set_resource_provider(h, NetworkProbe.onResource, null);
    try testing.expectEqual(OK, charttable_add_source_provided(h, "remote"));
    var v = View{ .lon = -76.4767, .lat = 38.9763, .zoom = 14 };
    charttable_set_view(h, &v);

    const cache = &handle(h).?.m.cache;
    var spins: usize = 0;
    while (spins < 2000 and charttable_idle(h) == 0) : (spins += 1) {
        _ = charttable_tick(h, 0);
        @import("util/lock.zig").sleepMs(1);
    }
    try testing.expectEqual(@as(c_int, 1), charttable_idle(h));
    try testing.expect(NetworkProbe.seen > 0);
    try testing.expectEqual(@as(usize, 0), cache.residentBytes());

    NetworkProbe.down = false;
    spins = 0;
    while (spins < 200 and cache.residentBytes() == 0) : (spins += 1) {
        _ = charttable_tick(h, 100);
        @import("util/lock.zig").sleepMs(1);
    }
    try testing.expect(cache.residentBytes() > 0);
}

test "capi: the map counts the failed tiles of the view, and not the empty ones" {
    const Answers = struct {
        const Answer = enum { tile, empty, no_tile, lost };
        var map_handle: ?*anyopaque = null;
        var answer: Answer = .tile;

        fn onResource(req_id: u64, _: [*:0]const u8, _: u32, _: u32, _: u32, _: ?*anyopaque) callconv(.c) void {
            const tile = [_]u8{ 3 << 3 | 2, 12, 15 << 3 | 0, 2, 1 << 3 | 2, 5, 'a', 'r', 'e', 'a', 's', 5 << 3 | 0, 0x80, 0x20 };
            const page = "<html>Sign in</html>";
            switch (answer) {
                .tile => charttable_resource_respond(map_handle, req_id, &tile, tile.len, 0),
                .empty => charttable_resource_respond(map_handle, req_id, null, 0, 1),
                .no_tile => charttable_resource_respond(map_handle, req_id, page, page.len, 0),
                .lost => charttable_resource_respond(map_handle, req_id, null, 0, 2),
            }
        }
    };
    const style =
        \\{"version": 8,
        \\ "sources": {"remote": {"type": "vector", "tiles": ["https://x/{z}/{x}/{y}"], "maxzoom": 14}},
        \\ "layers": [{"id": "f", "type": "fill", "source": "remote", "source-layer": "areas"}]}
    ;
    const h = charttable_open(&.{ .workers = 1 }) orelse return error.OpenFailed;
    defer charttable_close(h);
    Answers.map_handle = h;
    try testing.expectEqual(OK, charttable_resize(h, 256, 256));
    try testing.expectEqual(OK, charttable_set_style_json(h, style.ptr, style.len));
    charttable_set_resource_provider(h, Answers.onResource, null);
    try testing.expectEqual(OK, charttable_add_source_provided(h, "remote"));

    // Each view is far from the others, so that it asks for tiles of its own.
    for ([_]Answers.Answer{ .tile, .no_tile, .empty, .lost, .tile }, 0..) |answer, i| {
        Answers.answer = answer;
        var v = View{ .lon = -76.4767 + 10 * @as(f64, @floatFromInt(i)), .lat = 38.9763, .zoom = 14 };
        charttable_set_view(h, &v);
        var spins: usize = 0;
        while (spins < 2000) : (spins += 1) {
            _ = charttable_tick(h, 0);
            if (charttable_idle(h) == 1) break;
            @import("util/lock.zig").sleepMs(1);
        }
        try testing.expectEqual(@as(c_int, 1), charttable_idle(h));
        const all: u32 = @intCast(handle(h).?.m.wanted.items.len);
        try testing.expect(all > 0);
        const failed: u32 = if (answer == .no_tile or answer == .lost) all else 0;
        try testing.expectEqual(failed, charttable_failed_tiles(h));
    }
}

test "capi: the host decodes the raster tiles that charttable cannot read" {
    const Host = struct {
        var map_handle: ?*anyopaque = null;
        var on_other_thread = std.atomic.Value(bool).init(true);
        var main_thread: std.Thread.Id = undefined;
        const Tile = enum { good, cut, no_pixels };
        var tile: Tile = .good;

        fn onResource(req_id: u64, _: [*:0]const u8, _: u32, _: u32, _: u32, _: ?*anyopaque) callconv(.c) void {
            const jpeg = "\xff\xd8\xff\xe0";
            charttable_resource_respond(map_handle, req_id, jpeg, if (tile == .cut) 3 else 4, 0);
        }

        fn decode(bytes: [*]const u8, len: usize, out: *TileImage, user: ?*anyopaque) callconv(.c) c_int {
            if (std.Thread.getCurrentId() == main_thread) on_other_thread.store(false, .monotonic);
            const size: *const u32 = @ptrCast(@alignCast(user.?));
            if (bytes[0] != 0xff) return ERR_ARG;
            if (tile == .no_pixels) return OK;
            const px = charttable_tile_pixels(out, size.*, size.*) orelse return ERR_MEMORY;
            // A real decoder finds the end of the bytes only after it has the size.
            if (len < 4) return ERR_ARG;
            @memset(px[0 .. @as(usize, size.*) * size.* * 4], 0x80);
            return OK;
        }
    };
    const style =
        \\{"version": 8,
        \\ "sources": {"photo": {"type": "raster", "tiles": ["https://x/{z}/{x}/{y}"], "maxzoom": 14}},
        \\ "layers": [{"id": "p", "type": "raster", "source": "photo"}]}
    ;
    Host.main_thread = std.Thread.getCurrentId();
    const Case = struct { size: u32, tile: Host.Tile = .good, decoder: bool = true, draws: bool = false, early: bool = false, refresh: bool = false };
    for ([_]Case{
        .{ .size = 256, .draws = true },
        .{ .size = 512, .draws = true },
        // The source comes before the style that says what it is.
        .{ .size = 256, .draws = true, .early = true },
        .{ .size = 256, .draws = true, .early = true, .refresh = true },
        .{ .size = 256, .tile = .cut },
        .{ .size = 256, .tile = .no_pixels },
        .{ .size = caches.Decoder.max_dim + 1 },
        .{ .size = 256, .decoder = false },
    }) |case| {
        const h = charttable_open(&.{ .workers = 3 }) orelse return error.OpenFailed;
        defer charttable_close(h);
        Host.map_handle = h;
        Host.tile = case.tile;
        var size = case.size;
        if (case.decoder) try testing.expectEqual(OK, charttable_set_tile_decoder(h, Host.decode, &size));
        try testing.expectEqual(OK, charttable_resize(h, 256, 256));
        charttable_set_resource_provider(h, Host.onResource, null);
        if (case.early) try testing.expectEqual(OK, charttable_add_source_provided(h, "photo"));
        if (case.refresh) try testing.expectEqual(OK, charttable_refresh_source(h, "photo"));
        try testing.expectEqual(OK, charttable_set_style_json(h, style.ptr, style.len));
        if (!case.early) try testing.expectEqual(OK, charttable_add_source_provided(h, "photo"));
        try testing.expectEqual(ERR_SOURCE, charttable_set_tile_decoder(h, null, null));
        var v = View{ .lon = -76.4767, .lat = 38.9763, .zoom = 14 };
        charttable_set_view(h, &v);
        var spins: usize = 0;
        while (spins < 5000 and charttable_idle(h) == 0) : (spins += 1) {
            _ = charttable_tick(h, 0);
            @import("util/lock.zig").sleepMs(1);
        }
        try testing.expectEqual(@as(c_int, 1), charttable_idle(h));
        const m = &handle(h).?.m;
        const all: u32 = @intCast(m.wanted.items.len);
        try testing.expect(all > 0);
        try testing.expectEqual(if (case.draws) 0 else all, charttable_failed_tiles(h));
        const pictures = if (m.scene()) |b| b.patterns else &.{};
        try testing.expectEqual(case.draws, pictures.len > 0);
        if (case.draws) {
            try testing.expectEqual(case.size, pictures[0].w);
            try testing.expectEqual(@as(u8, 0x80), pictures[0].rgba[0]);
        }
    }
    try testing.expect(Host.on_other_thread.load(.monotonic));
    try testing.expectEqual(ERR_HANDLE, charttable_set_tile_decoder(null, null, null));
    try testing.expect(charttable_tile_pixels(null, 1, 1) == null);
}

test "capi: a source has the type and the tile size of the newest style" {
    const Asked = struct {
        var z: [32]u32 = undefined;
        var n: usize = 0;

        fn onResource(_: u64, _: [*:0]const u8, zoom: u32, _: u32, _: u32, _: ?*anyopaque) callconv(.c) void {
            if (n < z.len) z[n] = zoom;
            n += 1;
        }
    };
    const photo =
        \\{"version": 8,
        \\ "sources": {"a": {"type": "raster", "tiles": ["https://x/{z}/{x}/{y}"], "tileSize": 256}},
        \\ "layers": [{"id": "p", "type": "raster", "source": "a"}]}
    ;
    const areas =
        \\{"version": 8,
        \\ "sources": {"a": {"type": "vector", "tiles": ["https://x/{z}/{x}/{y}"], "maxzoom": 14}},
        \\ "layers": [{"id": "f", "type": "fill", "source": "a", "source-layer": "areas"}]}
    ;
    const h = charttable_open(&.{ .workers = 1 }) orelse return error.OpenFailed;
    defer charttable_close(h);
    charttable_set_resource_provider(h, Asked.onResource, null);
    try testing.expectEqual(OK, charttable_resize(h, 256, 256));
    try testing.expectEqual(OK, charttable_add_source_provided(h, "a"));
    var v = View{ .lon = -76.4767, .lat = 38.9763, .zoom = 8 };
    charttable_set_view(h, &v);
    const m = &handle(h).?.m;
    // Tiles of 256 pixels come from one zoom deeper.
    for ([_]struct { style: []const u8, z: u32, kind: caches.Kind }{
        .{ .style = photo, .z = 9, .kind = .raster },
        .{ .style = areas, .z = 8, .kind = .vector },
        .{ .style = photo, .z = 9, .kind = .raster },
    }) |case| {
        Asked.n = 0;
        try testing.expectEqual(OK, charttable_set_style_json(h, case.style.ptr, case.style.len));
        var spins: usize = 0;
        while (spins < 5000 and (Asked.n == 0 or Asked.n < m.wanted.items.len)) : (spins += 1) {
            _ = charttable_tick(h, 0);
            @import("util/lock.zig").sleepMs(1);
        }
        try testing.expect(Asked.n > 0 and Asked.n <= Asked.z.len);
        for (Asked.z[0..Asked.n]) |z| try testing.expectEqual(case.z, z);
        try testing.expectEqual(1, m.bound.items.len);
        try testing.expectEqual(case.kind, m.cache.sources.items[m.bound.items[0].index].kind);
    }
}

test "capi: the map asks one time for a tile that is too large" {
    const Large = struct {
        var map_handle: ?*anyopaque = null;
        var seen: usize = 0;

        fn onResource(req_id: u64, _: [*:0]const u8, _: u32, _: u32, _: u32, _: ?*anyopaque) callconv(.c) void {
            seen += 1;
            const one: [1]u8 = .{0};
            charttable_resource_respond(map_handle, req_id, &one, max_resource_bytes + 1, 0);
        }
    };
    const style =
        \\{"version": 8,
        \\ "sources": {"remote": {"type": "vector", "tiles": ["https://x/{z}/{x}/{y}"], "maxzoom": 14}},
        \\ "layers": [{"id": "f", "type": "fill", "source": "remote", "source-layer": "areas"}]}
    ;
    const h = charttable_open(&.{ .workers = 1 }) orelse return error.OpenFailed;
    defer charttable_close(h);
    Large.map_handle = h;
    Large.seen = 0;
    try testing.expectEqual(OK, charttable_resize(h, 256, 256));
    try testing.expectEqual(OK, charttable_set_style_json(h, style.ptr, style.len));
    charttable_set_resource_provider(h, Large.onResource, null);
    try testing.expectEqual(OK, charttable_add_source_provided(h, "remote"));
    var v = View{ .lon = -76.4767, .lat = 38.9763, .zoom = 14 };
    charttable_set_view(h, &v);
    var spins: usize = 0;
    while (spins < 2000 and charttable_idle(h) == 0) : (spins += 1) {
        _ = charttable_tick(h, 0);
        @import("util/lock.zig").sleepMs(1);
    }
    try testing.expectEqual(@as(c_int, 1), charttable_idle(h));
    const first = Large.seen;
    try testing.expect(first > 0);
    for (0..100) |_| {
        _ = charttable_tick(h, 1000);
        @import("util/lock.zig").sleepMs(1);
    }
    try testing.expectEqual(first, Large.seen);
}

test "capi: an image that comes during a build is in the map after it" {
    const old: [16]u8 = @splat(10);
    const new: [16]u8 = @splat(200);
    // The build ends in a tick, or in a call that waits for it.
    for ([_]bool{ false, true }) |waits| {
        const h = charttable_open(&.{ .workers = 1 }) orelse return error.OpenFailed;
        defer charttable_close(h);
        try testing.expectEqual(OK, charttable_resize(h, 256, 256));
        try testing.expectEqual(OK, charttable_set_style_json(h, smoke_style.ptr, smoke_style.len));
        try testing.expectEqual(OK, charttable_tick(h, 16));
        try testing.expect(handle(h).?.m.buildInFlight());
        try testing.expectEqual(OK, charttable_add_image(h, "buoy", &old, 2, 2, 1.0));
        try testing.expectEqual(OK, charttable_add_image(h, "gone", &old, 2, 2, 1.0));
        if (waits) {
            charttable_remove_image(h, "gone");
            try testing.expectEqual(OK, charttable_add_image(h, "buoy", &new, 2, 2, 1.0));
        }
        var spins: usize = 0;
        while (spins < 2000 and (spins < 3 or charttable_idle(h) == 0)) : (spins += 1) {
            try testing.expectEqual(OK, charttable_tick(h, 16));
            @import("util/lock.zig").sleepMs(1);
        }
        const sprite = if (handle(h).?.sprite) |*s| s else return error.ImageLost;
        try testing.expectEqual(!waits, sprite.lookup("gone") != null);
        const cell = sprite.cell("buoy") orelse return error.ImageLost;
        const at = (@as(usize, cell.y) * sprite.width + cell.x) * 4;
        try testing.expectEqual(@as(u8, if (waits) 200 else 10), sprite.rgba[at]);
    }
}

test "capi: a window kind of another backend is refused, and the surface stays" {
    const h = charttable_open(&.{ .workers = 1 }) orelse return error.OpenFailed;
    defer charttable_close(h);
    const had = charttable_attach_surface(h, 0, null, 64, 32) == OK;
    var dummy: [2]usize = .{ 0, 0 };
    var refused: usize = 0;
    for ([_]c_int{ 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12 }) |kind| {
        if (std.enums.fromInt(gpu.NativeKind, kind) != null) continue;
        try testing.expectEqual(ERR_UNSUPPORTED, charttable_attach_surface(h, kind, &dummy, 64, 32));
        refused += 1;
    }
    // No backend draws to a Metal layer and to a window of another system.
    try testing.expect(refused >= 7);
    try testing.expectEqual(had, handle(h).?.g != null);
}

test "capi: a provided source parks, then lands when the host answers" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // The smallest MVT that decodes: one layer, no features.
    var buf: std.ArrayListUnmanaged(u8) = .empty;
    try buf.appendSlice(a, &.{ 3 << 3 | 2, 12 });
    try buf.appendSlice(a, &.{ 15 << 3 | 0, 2 });
    try buf.appendSlice(a, &.{ 1 << 3 | 2, 5 });
    try buf.appendSlice(a, "areas");
    try buf.appendSlice(a, &.{ 5 << 3 | 0, 0x80, 0x20 });

    const style =
        \\{"version": 8,
        \\ "sources": {"remote": {"type": "vector", "tiles": ["https://x/{z}/{x}/{y}"], "maxzoom": 14}},
        \\ "layers": [{"id": "bg", "type": "background",
        \\   "paint": {"background-color": "#000000"}}]}
    ;
    const h = charttable_open(&.{ .workers = 2 }) orelse return error.OpenFailed;
    defer charttable_close(h);
    ResourceProbe.map_handle = h;
    ResourceProbe.seen = 0;
    ResourceProbe.tile_bytes = buf.items;

    try testing.expectEqual(OK, charttable_set_style_json(h, style.ptr, style.len));
    charttable_set_resource_provider(h, ResourceProbe.onResource, null);
    try testing.expectEqual(OK, charttable_add_source_provided(h, "remote"));
    try testing.expectEqual(OK, charttable_resize(h, 512, 512));
    var v = View{ .lon = -76.4767, .lat = 38.9763, .zoom = 14 };
    charttable_set_view(h, &v);

    var spins: usize = 0;
    while (spins < 3000 and charttable_idle(h) == 0) : (spins += 1) {
        _ = charttable_tick(h, 16);
        @import("util/lock.zig").sleepMs(1);
    }
    try testing.expectEqual(@as(c_int, 1), charttable_idle(h));
    try testing.expect(ResourceProbe.seen > 0);
    try testing.expectEqualStrings("remote", std.mem.sliceTo(&ResourceProbe.last_source, 0));
    try testing.expectEqual(@as(u32, 0), charttable_pending_tiles(h));

    // A stray response is ignored rather than fatal.
    charttable_resource_respond(h, 999999, null, 0, 1);
    try testing.expectEqual(OK, charttable_tick(h, 16));

    // The host has other tiles now, and gets each question again.
    const before = ResourceProbe.seen;
    try testing.expectEqual(OK, charttable_refresh_source(h, "no such source"));
    try testing.expectEqual(OK, charttable_tick(h, 16));
    try testing.expectEqual(before, ResourceProbe.seen);
    try testing.expectEqual(OK, charttable_refresh_source(h, "remote"));
    try testing.expectEqual(@as(c_int, 0), charttable_idle(h));
    spins = 0;
    while (spins < 3000 and charttable_idle(h) == 0) : (spins += 1) {
        _ = charttable_tick(h, 16);
        @import("util/lock.zig").sleepMs(1);
    }
    try testing.expectEqual(2 * before, ResourceProbe.seen);

    // A source that is gone does not come back.
    try testing.expectEqual(OK, charttable_remove_source(h, "remote"));
    try testing.expectEqual(OK, charttable_refresh_source(h, "remote"));
    for (0..20) |_| try testing.expectEqual(OK, charttable_tick(h, 16));
    try testing.expectEqual(2 * before, ResourceProbe.seen);
}

test "capi: a refresh leaves an archive that has the name of an earlier provider" {
    const gpa = testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const bytes = try pmtiles.testBuildArchive(arena.allocator(), &.{.{ .z = 0, .x = 0, .y = 0, .payload = "x" }}, .{});
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "a.pmtiles", .data = bytes });
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const n = try tmp.dir.realPathFile(testing.io, "a.pmtiles", &buf);
    const path = try gpa.dupeSentinel(u8, buf[0..n], 0);
    defer gpa.free(path);

    const h = charttable_open(&.{ .workers = 1 }) orelse return error.OpenFailed;
    defer charttable_close(h);
    const self: *Handle = @ptrCast(@alignCast(h));
    try testing.expectEqual(OK, charttable_add_source_provided(h, "s"));
    try testing.expectEqual(OK, charttable_remove_source(h, "s"));
    try testing.expectEqual(OK, charttable_add_source_pmtiles(h, "s", path.ptr));
    const i = self.m.bound.items[0].index;
    const at = self.m.cache.sources.items[i].ptr;
    try testing.expectEqual(OK, charttable_refresh_source(h, "s"));
    try testing.expectEqual(at, self.m.cache.sources.items[i].ptr);

    // Of two providers with one name, the second one answers.
    try testing.expectEqual(OK, charttable_add_source_provided(h, "t"));
    try testing.expectEqual(OK, charttable_add_source_provided(h, "t"));
    const k = self.m.bound.items[1].index;
    try testing.expectEqual(OK, charttable_refresh_source(h, "t"));
    try testing.expectEqual(@as(?*anyopaque, &self.provided.items[2].provider), self.m.cache.sources.items[k].ptr);
}

// Symbols through the ABI. The library can hold a sprite the SURFACE has
// never seen: loading one tells the layout what an icon looks like, uploading
// it is what lets the batcher draw the range at all. Miss the upload and the
// map renders its fills and patterns and silently loses every icon and label
// — which is exactly what the example app showed.
test "capi: a loaded sprite and glyph atlas actually reach the surface" {
    if (!gpu.renders) return error.SkipZigTest;
    const ct_build = @import("ct_build");
    const io = std.Io.Threaded.global_single_threaded.io();
    const chart_env = std.c.getenv("CHARTTABLE_TEST_CHART") orelse return error.SkipZigTest;
    const sprite_env = std.c.getenv("CHARTTABLE_TEST_SPRITE_DIR") orelse return error.SkipZigTest;
    const glyph_env = std.c.getenv("CHARTTABLE_TEST_GLYPHS_DIR") orelse return error.SkipZigTest;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const sdir = std.mem.span(sprite_env);
    const gdir = std.mem.span(glyph_env);

    const style_json = try std.Io.Dir.cwd().readFileAlloc(
        io,
        try std.fmt.allocPrint(a, "{s}/chart-day-style-symbols.json", .{ct_build.assets_dir}),
        a,
        .limited(8 * 1024 * 1024),
    );
    const sprite_json = std.Io.Dir.cwd().readFileAlloc(io, try std.fmt.allocPrint(a, "{s}/sprite-mln.json", .{sdir}), a, .limited(64 << 20)) catch return error.SkipZigTest;
    const sprite_png = std.Io.Dir.cwd().readFileAlloc(io, try std.fmt.allocPrint(a, "{s}/sprite-mln.png", .{sdir}), a, .limited(256 << 20)) catch return error.SkipZigTest;

    const h = charttable_open(&.{ .workers = 3 }) orelse return error.OpenFailed;
    defer charttable_close(h);

    try testing.expectEqual(OK, charttable_set_sprite(h, sprite_json.ptr, sprite_json.len, sprite_png.ptr, sprite_png.len));
    for ([_][]const u8{ "0-255", "256-511" }) |range| {
        const pbf = std.Io.Dir.cwd().readFileAlloc(io, try std.fmt.allocPrint(a, "{s}/Noto Sans Regular/{s}.pbf", .{ gdir, range }), a, .limited(16 << 20)) catch continue;
        _ = charttable_add_glyphs(h, pbf.ptr, pbf.len);
    }
    try testing.expectEqual(OK, charttable_set_style_json(h, style_json.ptr, style_json.len));
    const path = try a.dupeSentinel(u8, std.mem.span(chart_env), 0);
    try testing.expectEqual(OK, charttable_add_source_pmtiles(h, "chart", path.ptr));
    try testing.expectEqual(OK, charttable_attach_surface(h, 0, null, 512, 512));
    try testing.expectEqual(OK, charttable_resize(h, 512, 512));
    var v = View{ .lon = -76.4767, .lat = 38.9763, .zoom = 14 };
    charttable_set_view(h, &v);

    var spins: usize = 0;
    while (spins < 3000 and charttable_idle(h) == 0) : (spins += 1) {
        _ = charttable_tick(h, 16);
        @import("util/lock.zig").sleepMs(1);
    }
    try testing.expectEqual(@as(c_int, 1), charttable_idle(h));

    const n = 512 * 512 * 4;
    const dst = try a.alloc(u8, n);
    try testing.expectEqual(OK, charttable_snapshot_rgba(h, dst.ptr, n));

    // The scene has symbol quads to draw...
    const scene = @import("map_object.zig");
    _ = scene;
    const built = handle(h).?.m.scene() orelse return error.NoScene;
    var quad_ranges: usize = 0;
    for (built.ranges) |r| {
        if (r.prim == .quads) quad_ranges += 1;
    }
    std.debug.print("\ncapi symbols: {d} quad ranges, {d} quad verts\n", .{ quad_ranges, built.quads.len });
    try testing.expect(quad_ranges > 0);
    try testing.expect(built.quads.len > 600);

    // ...and they reached the frame. Chart labels and symbol ink are dark
    // against the S-52 day palette, which has no near-black fill.
    var dark: usize = 0;
    var i: usize = 0;
    while (i < n) : (i += 4) {
        if (dst[i] < 60 and dst[i + 1] < 60 and dst[i + 2] < 60) dark += 1;
    }
    std.debug.print("  dark pixels (symbol + label ink): {d}\n", .{dark});
    try testing.expect(dark > 500);
}

test "capi: an OpenGL ES host context draws through charttable_render_gles" {
    const h = charttable_open(&.{ .workers = 1 }) orelse return error.OpenFailed;
    defer charttable_close(h);
    try testing.expectEqual(OK, charttable_set_style_json(h, smoke_style.ptr, smoke_style.len));
    const target = GlesTarget{ .framebuffer = 0, .width = 64, .height = 32 };
    if (comptime !@import("ct_build").gpu_gles) {
        // Every other backend refuses the kind and the call.
        var dummy: u8 = 0;
        try testing.expectEqual(ERR_UNSUPPORTED, charttable_attach_surface(h, @backingInt(NativeKind.gles_context), &dummy, 64, 32));
        try testing.expectEqual(ERR_SURFACE, charttable_render_gles(h, &target));
    } else {
        const host = gpu.gles.TestHost.open(64, 32) catch return error.SkipZigTest;
        defer host.close();
        var ctx = gpu.gles.GlesContext{ .get_proc_address = gpu.gles.TestHost.getProc, .user = host };
        try testing.expectEqual(OK, charttable_attach_surface(h, @backingInt(NativeKind.gles_context), &ctx, 64, 32));
        defer charttable_detach_surface(h);
        try testing.expectEqual(OK, charttable_resize(h, 64, 32));
        try testing.expectEqual(ERR_ARG, charttable_render_gles(h, null));

        var spins: usize = 0;
        while (spins < 200 and charttable_idle(h) == 0) : (spins += 1) {
            _ = charttable_tick(h, 16);
            @import("util/lock.zig").sleepMs(1);
        }
        // The host left its own content in the framebuffer.
        host.clearTo(0, 1, 0);
        const bound = host.boundFramebuffer();
        const t = GlesTarget{ .framebuffer = host.fbo, .width = 64, .height = 32 };
        try testing.expectEqual(@as(c_int, 1), charttable_render_gles(h, &t));
        // charttable cleared it to the scene's background, and the binding
        // the host had is the binding it gets back.
        const bg = handle(h).?.g.?.clear;
        const want = [4]u8{
            @intFromFloat(@round(bg.r * 255)), @intFromFloat(@round(bg.g * 255)),
            @intFromFloat(@round(bg.b * 255)), @intFromFloat(@round(bg.a * 255)),
        };
        try testing.expectEqual(want, host.pixel(10, 10));
        try testing.expectEqual(bound, host.boundFramebuffer());

        // A snapshot on the host's context draws into a framebuffer of its
        // own and leaves the host's alone.
        host.clearTo(0, 1, 0);
        var snap: [64 * 32 * 4]u8 = undefined;
        try testing.expectEqual(OK, charttable_snapshot_rgba(h, &snap, snap.len));
        try testing.expectEqualSlices(u8, &want, snap[0..4]);
        try testing.expectEqual([4]u8{ 0, 255, 0, 255 }, host.pixel(10, 10));
    }
}

test "capi: a snapshot right after the first style has its background" {
    if (!gpu.renders) return error.SkipZigTest;
    const red_style =
        \\{"version":8,"sources":{},"layers":[
        \\ {"id":"bg","type":"background","paint":{"background-color":"#ff0000"}}]}
    ;
    for (0..20) |_| {
        const h = charttable_open(&.{ .workers = 1 }) orelse return error.OpenFailed;
        defer charttable_close(h);
        if (charttable_attach_surface(h, 0, null, 32, 32) != OK) return error.SkipZigTest;
        _ = charttable_resize(h, 32, 32);
        try testing.expectEqual(OK, charttable_set_style_json(h, red_style.ptr, red_style.len));
        var px: [32 * 32 * 4]u8 = undefined;
        try testing.expectEqual(OK, charttable_snapshot_rgba(h, &px, px.len));
        try testing.expectEqualSlices(u8, &.{ 255, 0, 0, 255 }, px[0..4]);
    }
}

test "capi: a bad style is refused and the old one stands" {
    const h = charttable_open(null) orelse return error.OpenFailed;
    defer charttable_close(h);
    try testing.expectEqual(OK, charttable_set_style_json(h, smoke_style.ptr, smoke_style.len));
    const bad = "{\"version\": 7}";
    try testing.expectEqual(ERR_STYLE, charttable_set_style_json(h, bad.ptr, bad.len));
    // Still usable: the rejected style never replaced the good one.
    try testing.expectEqual(OK, charttable_tick(h, 0));
}

test "capi: an archive binds by name and the map loads through it" {
    if (!gpu.renders) return error.SkipZigTest;
    const ct_build = @import("ct_build");
    const io = std.Io.Threaded.global_single_threaded.io();
    const chart_env = std.c.getenv("CHARTTABLE_TEST_CHART") orelse return error.SkipZigTest;

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const style_json = try std.Io.Dir.cwd().readFileAlloc(
        io,
        try std.fmt.allocPrint(a, "{s}/chart-day-style.json", .{ct_build.assets_dir}),
        a,
        .limited(4 * 1024 * 1024),
    );

    const h = charttable_open(&.{ .workers = 2 }) orelse return error.OpenFailed;
    defer charttable_close(h);
    try testing.expectEqual(OK, charttable_set_style_json(h, style_json.ptr, style_json.len));

    const path = try a.dupeSentinel(u8, std.mem.span(chart_env), 0);
    try testing.expectEqual(OK, charttable_add_source_pmtiles(h, "chart", path.ptr));
    try testing.expectEqual(ERR_SOURCE, charttable_add_source_pmtiles(h, "chart", "/nope/missing.pmtiles"));

    try testing.expectEqual(OK, charttable_resize(h, 512, 512));
    var v = View{ .lon = -76.4767, .lat = 38.9763, .zoom = 14 };
    charttable_set_view(h, &v);

    // Tick until the map says it is finished, then trust it.
    var spins: usize = 0;
    while (spins < 2000 and charttable_idle(h) == 0) : (spins += 1) {
        _ = charttable_tick(h, 16);
        @import("util/lock.zig").sleepMs(1);
    }
    try testing.expectEqual(@as(c_int, 1), charttable_idle(h));
    try testing.expectEqual(@as(u32, 0), charttable_pending_tiles(h));
    // Complete, but a frame is still OWED: nothing has drawn this camera
    // yet. The two questions are deliberately different.
    try testing.expectEqual(@as(c_int, 1), charttable_needs_redraw(h));

    // Offscreen render through the ABI: a snapshot with the chart's own
    // shallow-water blue in it.
    const n = 512 * 512 * 4;
    const dst = try a.alloc(u8, n);
    try testing.expectEqual(ERR_SURFACE, charttable_snapshot_rgba(h, dst.ptr, n));
    try testing.expectEqual(OK, charttable_attach_surface(h, 0, null, 512, 512));
    try testing.expectEqual(ERR_ARG, charttable_snapshot_rgba(h, dst.ptr, 4));
    try testing.expectEqual(OK, charttable_snapshot_rgba(h, dst.ptr, n));
    // Drawn: now there is nothing to do at all.
    try testing.expectEqual(@as(c_int, 0), charttable_needs_redraw(h));
    // ...until the camera moves, which is damage even though the tiles and
    // the scene are untouched.
    charttable_pan(h, 3, 0);
    try testing.expectEqual(@as(c_int, 1), charttable_needs_redraw(h));
    try testing.expectEqual(@as(c_int, 1), charttable_idle(h));
    var water: usize = 0;
    var i: usize = 0;
    while (i < n) : (i += 4) {
        if (dst[i] == 130 and dst[i + 1] == 202 and dst[i + 2] == 255) water += 1;
    }
    try testing.expect(water > (512 * 512) / 20);
}

/// A map with one source `s`. Each tile has a polygon over its west half in
/// the layer `a`, and a point in the layer `p`.
const Picture = struct {
    h: *anyopaque,
    w: u32,
    px: []u8,

    var map_handle: ?*anyopaque = null;
    var names: [4][16]u8 = undefined;
    var n_names: usize = 0;

    const tile = blk: {
        const area = [_]u8{ (1 << 3) | 1, 0, 0, (3 << 3) | 2, 0x80, 0x20, 0, 0, 0x80, 0x40, 0xFF, 0x1F, 0, (1 << 3) | 7 };
        const point = [_]u8{ (1 << 3) | 1, 0x80, 0x10, 0x80, 0x20 };
        break :blk layer("a", 3, &area) ++ layer("p", 1, &point);
    };

    fn layer(comptime name: []const u8, comptime kind: u8, comptime geom: []const u8) []const u8 {
        const feature = [_]u8{ 3 << 3 | 0, kind, 4 << 3 | 2, geom.len } ++ geom[0..geom.len].*;
        const body = [_]u8{ 15 << 3 | 0, 2, 1 << 3 | 2, name.len } ++ name[0..name.len].* ++
            [_]u8{ 2 << 3 | 2, feature.len } ++ feature ++ [_]u8{ 5 << 3 | 0, 0x80, 0x20 };
        return &([_]u8{ 3 << 3 | 2, body.len } ++ body);
    }

    fn onResource(req_id: u64, _: [*:0]const u8, _: u32, _: u32, _: u32, _: ?*anyopaque) callconv(.c) void {
        charttable_resource_respond(map_handle, req_id, tile.ptr, tile.len, 0);
    }

    fn onMissing(name: [*:0]const u8, _: ?*anyopaque) callconv(.c) void {
        const n = std.mem.span(name);
        if (n_names < names.len) {
            names[n_names] = @splat(0);
            @memcpy(names[n_names][0..@min(n.len, 15)], n[0..@min(n.len, 15)]);
        }
        n_names += 1;
    }

    fn init(layers: []const u8, w: u32, height: u32, view: ?View) !Picture {
        if (!gpu.renders) return error.SkipZigTest;
        const a = testing.allocator;
        const style = try std.fmt.allocPrint(a,
            \\{{"version": 8, "sources": {{"s": {{"type": "vector", "tiles": ["x/{{z}}/{{x}}/{{y}}"], "maxzoom": 14}}}},
            \\ "layers": [{{"id": "bg", "type": "background", "paint": {{"background-color": "#ffffff"}}}}, {s}]}}
        , .{layers});
        defer a.free(style);
        const h = charttable_open(&.{ .workers = 1 }) orelse return error.OpenFailed;
        errdefer charttable_close(h);
        map_handle = h;
        n_names = 0;
        try testing.expectEqual(OK, charttable_set_style_json(h, style.ptr, style.len));
        charttable_set_resource_provider(h, onResource, null);
        charttable_set_missing_image_callback(h, onMissing, null);
        try testing.expectEqual(OK, charttable_add_source_provided(h, "s"));
        if (charttable_attach_surface(h, 0, null, w, height) != OK) return error.SkipZigTest;
        try testing.expectEqual(OK, charttable_resize(h, w, height));
        if (view) |v| charttable_set_view(h, &v);
        return .{ .h = h, .w = w, .px = try a.alloc(u8, w * height * 4) };
    }

    fn deinit(self: *Picture) void {
        testing.allocator.free(self.px);
        charttable_close(self.h);
    }

    fn settle(self: *Picture) !void {
        var spins: usize = 0;
        while (spins < 2000 and (spins < 3 or charttable_idle(self.h) == 0)) : (spins += 1) {
            _ = charttable_tick(self.h, 16);
            @import("util/lock.zig").sleepMs(1);
        }
        try testing.expectEqual(@as(c_int, 1), charttable_idle(self.h));
    }

    fn draw(self: *Picture) !void {
        try testing.expectEqual(OK, charttable_snapshot_rgba(self.h, self.px.ptr, self.px.len));
    }

    /// Each channel within 2 of `want`.
    fn expectAt(self: *const Picture, x: usize, y: usize, want: [3]u8) !void {
        const got = self.px[(y * self.w + x) * 4 ..][0..3];
        for (got, want) |g, c| {
            if (@max(g, c) - @min(g, c) > 2) {
                std.debug.print("at {d},{d}: {any}, not {any}\n", .{ x, y, got, want });
                return error.WrongColor;
            }
        }
    }

    fn set(self: *Picture, id: [*:0]const u8, name: [*:0]const u8, value: []const u8) c_int {
        return charttable_set_paint_property(self.h, id, name, value.ptr, value.len);
    }
};

const green = [3]u8{ 0, 255, 0 };
const white = [3]u8{ 255, 255, 255 };
const red = [3]u8{ 255, 0, 0 };

test "capi: the tile 0/0/0 draws at its place" {
    var p = try Picture.init(
        \\{"id": "f", "type": "fill", "source": "s", "source-layer": "a", "paint": {"fill-color": "#00ff00"}}
    , 512, 512, null);
    defer p.deinit();
    try p.settle();
    try p.draw();
    try p.expectAt(100, 200, green);
    try p.expectAt(400, 200, white);
}

test "capi: with east up, the west is at the bottom, in the picture and in the answers" {
    var p = try Picture.init(
        \\{"id": "f", "type": "fill", "source": "s", "source-layer": "a", "paint": {"fill-color": "#00ff00"}}
    , 256, 256, null);
    defer p.deinit();
    // The west half of the tile 0/0/0 is green.
    try testing.expectEqual(OK, charttable_set_view_up(p.h, 0, 40, 0, 90));
    try p.settle();
    try p.draw();
    try p.expectAt(128, 40, white);
    try p.expectAt(128, 216, green);
    try testing.expectEqual(@as(f64, 90), charttable_get_view_up(p.h));

    var x: f32 = 0;
    var y: f32 = 0;
    charttable_geo_to_screen(p.h, 20, 40, &x, &y);
    try testing.expectApproxEqAbs(@as(f32, 128), x, 0.01);
    try testing.expect(y < 120);
    var lon: f64 = 0;
    charttable_screen_to_geo(p.h, 128, 216, &lon, null);
    try testing.expect(lon < -20);
    // The bearing of the old call is the same turn with the other sign.
    var v = View{};
    charttable_get_view(p.h, &v);
    try testing.expectApproxEqAbs(@as(f64, -90), v.bearing_deg, 1e-9);
}

test "capi: the direction that is up stays between 0 and 360" {
    const h = charttable_open(null) orelse return error.OpenFailed;
    defer charttable_close(h);
    for ([_][2]f64{ .{ 0, 0 }, .{ 360, 0 }, .{ -90, 270 }, .{ 725, 5 } }) |c| {
        try testing.expectEqual(OK, charttable_set_view_up(h, 0, 0, 3, c[0]));
        try testing.expectApproxEqAbs(c[1], charttable_get_view_up(h), 1e-9);
    }
    var v = View{ .zoom = 3, .bearing_deg = 1e-16 };
    charttable_set_view(h, &v);
    try testing.expectEqual(@as(f64, 0), charttable_get_view_up(h));
    try testing.expectEqual(ERR_ARG, charttable_set_view_up(h, 10, 0, 3, std.math.nan(f64)));
    charttable_get_view(h, &v);
    try testing.expectApproxEqAbs(@as(f64, 0), v.lon, 1e-9);
}

test "capi: a wide window draws each copy of the world one time" {
    for ([_]f64{ 0, 1 }) |zoom| {
        var p = try Picture.init(
            \\{"id": "f", "type": "fill", "source": "s", "source-layer": "a",
            \\ "paint": {"fill-color": "#00ff00", "fill-opacity": 0.5, "fill-antialias": false}}
        , 1536, 256, .{ .lon = 0, .lat = 0, .zoom = zoom });
        defer p.deinit();
        try p.settle();
        try p.draw();
        // The middle of the window is the longitude 0, where a tile starts
        // at the zoom 1, and the middle of the tile at the zoom 0.
        const first: usize = if (zoom == 0) 0 else 256;
        for (0..3) |i| {
            if (zoom == 1 and i == 2) break;
            try p.expectAt(first + i * 512 + 128, 60, .{ 128, 255, 128 });
            try p.expectAt(first + i * 512 + 384, 60, white);
        }
    }
}

test "capi: a layer draws past the deepest tile of its source" {
    var p = try Picture.init(
        \\{"id": "f", "type": "fill", "source": "s", "source-layer": "a", "minzoom": 16, "paint": {"fill-color": "#00ff00"}}
    , 256, 256, .{ .lon = -180.0 + 360.0 / 16384.0 / 4.0, .lat = -0.005, .zoom = 17 });
    defer p.deinit();
    try p.settle();
    try p.draw();
    try p.expectAt(128, 128, green);
}

test "capi: a feature with no color has the default color" {
    var p = try Picture.init(
        \\{"id": "f", "type": "fill", "source": "s", "source-layer": "a", "paint": {"fill-color": ["to-color", ["get", "color"]]}},
        \\{"id": "l", "type": "line", "source": "s", "source-layer": "a", "paint": {"line-color": ["get", "color"], "line-width": 20}}
    , 512, 512, null);
    defer p.deinit();
    try p.settle();
    try p.draw();
    try p.expectAt(100, 200, .{ 0, 0, 0 });
    // The line reaches 10 points over the edge of the area.
    try p.expectAt(262, 200, .{ 0, 0, 0 });
    try p.expectAt(400, 200, white);
}

test "capi: a new paint value stays, and 1 says that it is on the screen" {
    const layers =
        \\{"id": "under", "type": "fill", "source": "s", "source-layer": "a", "paint": {"fill-color": "#ff0000"}},
        \\{"id": "f", "type": "fill", "source": "s", "source-layer": "a", "paint": {"fill-color": "#00ff00"}},
        \\{"id": "l", "type": "line", "source": "s", "source-layer": "a", "paint": {"line-color": "#0000ff", "line-width": 2}}
    ;
    var p = try Picture.init(layers, 512, 512, .{ .lon = -90, .lat = 66.51326, .zoom = 1 });
    defer p.deinit();
    try p.settle();
    try p.draw();
    try p.expectAt(100, 200, green);

    // The color is on the screen at once, and also after the next build.
    try testing.expectEqual(@as(c_int, 1), p.set("f", "fill-color", "\"#ff0000\""));
    try p.draw();
    try p.expectAt(100, 200, red);
    charttable_pan(p.h, 700, 0);
    try p.settle();
    charttable_pan(p.h, -700, 0);
    try p.settle();
    try p.draw();
    try p.expectAt(100, 200, red);

    // Not a color: the scene builds again, and 0 says so.
    try testing.expectEqual(@as(c_int, 0), p.set("l", "line-width", "40"));
    try p.settle();
    try p.draw();
    try p.expectAt(270, 200, .{ 0, 0, 255 });
    try testing.expectEqual(@as(c_int, 0), p.set("l", "line-dasharray", "[1, 1]"));
    try p.settle();

    // A fill that is not opaque any more shows the fill below it.
    try testing.expectEqual(@as(c_int, 1), p.set("f", "fill-color", "\"#00ff00\""));
    try testing.expectEqual(@as(c_int, 0), p.set("f", "fill-opacity", "0.5"));
    try p.settle();
    try p.draw();
    try p.expectAt(100, 200, .{ 128, 128, 0 });
}

test "capi: the missing-image callback gets the names in a map with no image" {
    var p = try Picture.init(
        \\{"id": "f", "type": "fill", "source": "s", "source-layer": "a", "paint": {"fill-pattern": "dots"}},
        \\{"id": "p", "type": "symbol", "source": "s", "source-layer": "p", "layout": {"icon-image": "buoy"}}
    , 512, 512, null);
    defer p.deinit();
    try p.settle();
    try testing.expectEqual(@as(usize, 2), Picture.n_names);
    var seen: [2]bool = .{ false, false };
    for (Picture.names[0..2]) |*n| {
        const name = std.mem.sliceTo(n, 0);
        if (std.mem.eql(u8, name, "dots")) seen[0] = true;
        if (std.mem.eql(u8, name, "buoy")) seen[1] = true;
    }
    try testing.expect(seen[0] and seen[1]);
}

test "capi: a pattern moves with the map, also over a new build" {
    var p = try Picture.init(
        \\{"id": "f", "type": "fill", "source": "s", "source-layer": "a", "paint": {"fill-pattern": "dots"}}
    , 256, 256, .{ .lon = -90, .lat = 40, .zoom = 3 });
    defer p.deinit();
    // One red pixel in each cell.
    var cell: [16 * 16 * 4]u8 = @splat(0);
    cell[0..4].* = .{ 255, 0, 0, 255 };
    try testing.expectEqual(OK, charttable_add_image(p.h, "dots", &cell, 16, 16, 1.0));
    var first: [2]usize = undefined;
    for (0..12) |step| {
        try p.settle();
        try p.draw();
        const at = for (0..256 * 256) |i| {
            if (std.meta.eql(p.px[i * 4 ..][0..3].*, red)) break [2]usize{ i % 16, i / 256 };
        } else return error.NoPattern;
        if (step == 0) first = at;
        try testing.expectEqual([2]usize{ (first[0] + step * 21) % 16, (first[1] + step * 3) % 16 }, at);
        charttable_pan(p.h, 21, 3);
    }
}

test "capi: the pattern of a background lies on the whole view, under the other layers" {
    var p = try Picture.init(
        \\{"id": "g", "type": "background", "paint": {"background-color": "#0000ff", "background-pattern": "dots"}},
        \\{"id": "f", "type": "fill", "source": "s", "source-layer": "a", "paint": {"fill-color": "#00ff00"}}
    , 256, 256, null);
    defer p.deinit();
    try p.settle();
    try testing.expectEqualStrings("dots", std.mem.sliceTo(&Picture.names[0], 0));
    // The left half of the cell is red, and the right half has holes. The
    // white below comes from the first background, and the blue draws nowhere.
    const cell = [4 * 4]u8{ 255, 0, 0, 255, 255, 0, 0, 255, 0, 0, 0, 0, 0, 0, 0, 0 };
    try testing.expectEqual(OK, charttable_add_image(p.h, "dots", &cell, 4, 1, 1.0));

    // The west half of the tile 0/0/0 is green. The other views have no fill.
    const views = [_]struct { View, f64 }{
        .{ .{ .lon = 0, .lat = 0, .zoom = 0 }, 0.5 },
        .{ .{ .lon = 0, .lat = 0, .zoom = 0, .bearing_deg = 45 }, 0.5 },
        .{ .{ .lon = 90.3, .lat = 40, .zoom = 14 }, 0 },
        .{ .{ .lon = 90.3, .lat = 40, .zoom = 22, .bearing_deg = 30 }, 0 },
    };
    for (views) |v| {
        if (v[1] == 0) _ = charttable_set_layer_visibility(p.h, "f", 0);
        charttable_set_view(p.h, &v[0]);
        try p.settle();
        try p.draw();
        var n = [3]f64{ 0, 0, 0 };
        for (0..256 * 256) |i| {
            for ([_][3]u8{ red, white, green }, &n) |want, *k| {
                if (std.meta.eql(p.px[i * 4 ..][0..3].*, want)) k.* += 1.0 / (256.0 * 256.0);
            }
        }
        const half = (1 - v[1]) / 2;
        for ([_]f64{ half, half, v[1] }, n) |want, got| try testing.expectApproxEqAbs(want, got, 0.01);
    }
}

test "capi: a layout property waits for the build" {
    const h = charttable_open(&.{ .workers = 1 }) orelse return error.OpenFailed;
    defer charttable_close(h);
    try testing.expectEqual(OK, charttable_resize(h, 256, 256));
    try testing.expectEqual(OK, charttable_set_style_json(h, smoke_style.ptr, smoke_style.len));
    try testing.expectEqual(OK, charttable_tick(h, 16));
    try testing.expect(handle(h).?.m.building);
    const none = "\"none\"";
    _ = charttable_set_layout_property(h, "bg", "visibility", none, none.len);
    try testing.expect(!handle(h).?.m.building);
}

/// Records every ask without answering, so a test can answer them by hand.
const TwoSourceProbe = struct {
    var ids: [32]u64 = @splat(0);
    var names: [32][24]u8 = @splat(@splat(0));
    var seen: usize = 0;

    /// Whether both sources have raised at least one ask.
    fn sawBoth() bool {
        var a = false;
        var b = false;
        for (names[0..seen]) |n| {
            if (n[0] == 'a') a = true;
            if (n[0] == 'b') b = true;
        }
        return a and b;
    }

    fn onResource(req_id: u64, source: [*:0]const u8, z: u32, x: u32, y: u32, user: ?*anyopaque) callconv(.c) void {
        _ = .{ user, z, x, y };
        if (seen >= ids.len) return;
        const name = std.mem.span(source);
        ids[seen] = req_id;
        @memcpy(names[seen][0..@min(name.len, 24)], name[0..@min(name.len, 24)]);
        seen += 1;
    }
};

test "capi: two provided sources do not answer each other's requests" {
    const style =
        \\{"version": 8,
        \\ "sources": {"a": {"type": "vector", "tiles": ["https://a/{z}/{x}/{y}"], "maxzoom": 14},
        \\             "b": {"type": "vector", "tiles": ["https://b/{z}/{x}/{y}"], "maxzoom": 14}},
        \\ "layers": [{"id": "bg", "type": "background",
        \\   "paint": {"background-color": "#000000"}}]}
    ;
    const h = charttable_open(&.{ .workers = 2 }) orelse return error.OpenFailed;
    defer charttable_close(h);
    TwoSourceProbe.seen = 0;
    try testing.expectEqual(OK, charttable_set_style_json(h, style.ptr, style.len));
    charttable_set_resource_provider(h, TwoSourceProbe.onResource, null);
    try testing.expectEqual(OK, charttable_add_source_provided(h, "a"));
    try testing.expectEqual(OK, charttable_add_source_provided(h, "b"));
    try testing.expectEqual(OK, charttable_resize(h, 512, 512));
    var v = View{ .lon = -76.4767, .lat = 38.9763, .zoom = 14 };
    charttable_set_view(h, &v);

    // Asks are raised by cache workers, so this waits on thread scheduling.
    // Wait for the CONDITION being tested -- one ask from each source --
    // rather than for a count, which arrives in whatever order the workers
    // happen to run in.
    var spins: usize = 0;
    while (spins < 3000) : (spins += 1) {
        _ = charttable_tick(h, 16);
        if (TwoSourceProbe.sawBoth()) break;
        @import("util/lock.zig").sleepMs(1);
    }
    if (!TwoSourceProbe.sawBoth()) {
        std.debug.print("\nonly saw {d} asks: ", .{TwoSourceProbe.seen});
        for (TwoSourceProbe.names[0..TwoSourceProbe.seen]) |n| std.debug.print("{s} ", .{n[0..1]});
        std.debug.print("\n", .{});
        return error.NotEnoughAsks;
    }

    // Every id is distinct. They used to be numbered from 1 per provider, so
    // source b's first request had the same id as source a's -- and respond()
    // handed the answer to both.
    for (TwoSourceProbe.ids[0..TwoSourceProbe.seen], 0..) |id, i| {
        for (TwoSourceProbe.ids[0..TwoSourceProbe.seen], 0..) |other, j| {
            if (i == j) continue;
            try testing.expect(id != other);
        }
    }
}

// ---- input-ceiling regressions ---------------------------------------------

/// The resource callback ADDS a source while pumpResources is walking the
/// provider list. That is legal: the pump drops the lock around the callback
/// precisely so the host may call back in.
///
/// Reaching the reallocation this guards against takes 18 providers, because
/// std.ArrayList sizes its first allocation to a cache line — 17 pointers —
/// and the source ceiling is 8. So this test exercises the reentrancy, not
/// the move; the index walk in pumpResources is what keeps the two facts
/// independent, and the ceiling test below is what keeps the count at 8.
const GrowProbe = struct {
    var map_handle: ?*anyopaque = null;
    var seen: usize = 0;
    var grown: usize = 0;
    var extra_names: [4][8:0]u8 = @splat(@splat(0));

    fn onResource(req_id: u64, source: [*:0]const u8, z: u32, x: u32, y: u32, user: ?*anyopaque) callconv(.c) void {
        _ = .{ source, z, x, y, user };
        seen += 1;
        // Grow the list from inside the callback, exactly when the caller is
        // iterating it. Several appends, so at least one crosses a capacity
        // boundary whatever the starting capacity is.
        if (grown < GrowProbe.extra_names.len) {
            const slot = &GrowProbe.extra_names[grown];
            slot.* = @splat(0);
            _ = std.fmt.bufPrint(slot, "grow{d}", .{grown}) catch {};
            grown += 1;
            _ = charttable_add_source_provided(map_handle, @ptrCast(slot));
        }
        charttable_resource_respond(map_handle, req_id, null, 0, 1);
    }
};

test "capi: a callback may add a source while the pump is walking the list" {
    const style =
        \\{"version": 8,
        \\ "sources": {
        \\   "a": {"type": "vector", "tiles": ["https://x/a/{z}/{x}/{y}"], "maxzoom": 14},
        \\   "b": {"type": "vector", "tiles": ["https://x/b/{z}/{x}/{y}"], "maxzoom": 14},
        \\   "c": {"type": "vector", "tiles": ["https://x/c/{z}/{x}/{y}"], "maxzoom": 14},
        \\   "d": {"type": "vector", "tiles": ["https://x/d/{z}/{x}/{y}"], "maxzoom": 14}},
        \\ "layers": [{"id": "bg", "type": "background",
        \\   "paint": {"background-color": "#000000"}}]}
    ;
    const h = charttable_open(&.{ .workers = 1 }) orelse return error.OpenFailed;
    defer charttable_close(h);
    GrowProbe.map_handle = h;
    GrowProbe.seen = 0;
    GrowProbe.grown = 0;

    try testing.expectEqual(OK, charttable_set_style_json(h, style.ptr, style.len));
    charttable_set_resource_provider(h, GrowProbe.onResource, null);
    for ([_][*:0]const u8{ "a", "b", "c", "d" }) |n| {
        try testing.expectEqual(OK, charttable_add_source_provided(h, n));
    }
    try testing.expectEqual(OK, charttable_resize(h, 512, 512));
    var v = View{ .lon = -76.4767, .lat = 38.9763, .zoom = 14 };
    charttable_set_view(h, &v);

    var spins: usize = 0;
    while (spins < 2000 and charttable_idle(h) == 0) : (spins += 1) {
        _ = charttable_tick(h, 16);
        @import("util/lock.zig").sleepMs(1);
    }
    // Every provider in the list was still served after the list grew.
    try testing.expect(GrowProbe.seen > 0);
    try testing.expect(GrowProbe.grown > 0);
    try testing.expectEqual(OK, charttable_tick(h, 16));
}

test "capi: a body over the resource ceiling is refused without reading it" {
    const h = charttable_open(&.{ .workers = 1 }) orelse return error.OpenFailed;
    defer charttable_close(h);
    try testing.expectEqual(OK, charttable_set_style_json(h, smoke_style.ptr, smoke_style.len));

    // A one-byte buffer with a length past the ceiling. The check runs before
    // the slice is formed, so nothing dereferences past the byte that exists.
    var one: [1]u8 = .{0};
    charttable_resource_respond(h, 1, &one, max_resource_bytes + 1, 0);
    charttable_resource_respond(h, 1, &one, std.math.maxInt(usize), 0);
    try testing.expectEqual(OK, charttable_tick(h, 16));
}

test "capi: image dimensions that would overflow w*h*4 are rejected" {
    const h = charttable_open(&.{ .workers = 1 }) orelse return error.OpenFailed;
    defer charttable_close(h);
    try testing.expectEqual(OK, charttable_set_style_json(h, smoke_style.ptr, smoke_style.len));

    var px: [4]u8 = .{ 255, 0, 0, 255 };
    // 2^31 x 2^31 x 4 does not fit in a usize. Neither operand is read.
    try testing.expectEqual(ERR_ARG, charttable_add_image(h, "big", &px, 1 << 31, 1 << 31, 1.0));
    try testing.expectEqual(ERR_ARG, charttable_add_image(h, "big", &px, max_image_dim + 1, 1, 1.0));
    try testing.expectEqual(ERR_ARG, charttable_add_image(h, "big", &px, 1, max_image_dim + 1, 1.0));
    // Each side is allowed, and the pixels of both together are too many.
    try testing.expectEqual(ERR_ARG, charttable_add_image(h, "big", &px, max_image_dim, 4097, 1.0));
    try testing.expectEqual(ERR_ARG, charttable_set_glyph_sheet(h, "{}", 2, &px, max_image_dim, 4097));
    // A sprite, a sprite sheet, or glyphs with a length over the limit:
    // refused before a byte is read.
    try testing.expectEqual(ERR_ARG, charttable_set_sprite(h, "{}", max_index_bytes + 1, &px, 4));
    try testing.expectEqual(ERR_ARG, charttable_set_sprite(h, "{}", 2, &px, max_asset_bytes + 1));
    try testing.expectEqual(ERR_ARG, charttable_add_sprite_sheet(h, "a", "{}", max_index_bytes + 1, &px, 4));
    try testing.expectEqual(ERR_ARG, charttable_add_sprite_sheet(h, "a", "{}", 2, &px, std.math.maxInt(usize)));
    try testing.expectEqual(ERR_ARG, charttable_set_glyph_sheet(h, "{}", max_index_bytes + 1, &px, 1, 1));
    try testing.expectEqual(ERR_ARG, charttable_add_glyphs(h, &px, max_asset_bytes + 1));
    // A 1x1 image is still accepted.
    try testing.expectEqual(OK, charttable_add_image(h, "ok", &px, 1, 1, 1.0));

    var idx: [2]u8 = .{ '{', '}' };
    try testing.expectEqual(ERR_ARG, charttable_set_glyph_sheet(h, &idx, idx.len, &px, 1 << 31, 1 << 31));
    try testing.expectEqual(ERR_ARG, charttable_set_glyph_sheet(h, &idx, idx.len, &px, 0, 0));
}

test "capi: deeply nested JSON is refused instead of overflowing the stack" {
    const a = testing.allocator;
    const h = charttable_open(&.{ .workers = 1 }) orelse return error.OpenFailed;
    defer charttable_close(h);
    try testing.expectEqual(OK, charttable_set_style_json(h, smoke_style.ptr, smoke_style.len));

    // 100k open brackets. std.json builds its value tree by recursion, so
    // without the pre-scan this kills the process rather than erroring.
    const deep = try a.alloc(u8, 100_000);
    defer a.free(deep);
    @memset(deep, '[');
    try testing.expectEqual(ERR_STYLE, charttable_set_style_json(h, deep.ptr, deep.len));
    try testing.expectEqual(ERR_ARG, charttable_set_paint_property(h, "bg", "background-color", deep.ptr, deep.len));
    try testing.expectEqual(ERR_ARG, charttable_set_layout_property(h, "bg", "visibility", deep.ptr, deep.len));
    try testing.expectEqual(ERR_ARG, charttable_set_filter(h, "bg", deep.ptr, deep.len));

    // The handle is still usable afterwards.
    try testing.expectEqual(OK, charttable_set_style_json(h, smoke_style.ptr, smoke_style.len));
}

test "capi: one source too many is refused, not aliased onto the first" {
    const h = charttable_open(&.{ .workers = 1 }) orelse return error.OpenFailed;
    defer charttable_close(h);
    try testing.expectEqual(OK, charttable_set_style_json(h, smoke_style.ptr, smoke_style.len));

    // In the fast mode a cut index shared every cache key with source 0.
    var name: [8:0]u8 = @splat(0);
    for (0..caches.max_sources) |i| {
        name = @splat(0);
        _ = try std.fmt.bufPrint(&name, "s{d}", .{i});
        try testing.expectEqual(OK, charttable_add_source_provided(h, &name));
    }
    name = @splat(0);
    _ = try std.fmt.bufPrint(&name, "s{d}", .{caches.max_sources});
    try testing.expectEqual(ERR_SOURCE, charttable_add_source_provided(h, &name));

    // A source that goes gives its place back, as often as you like.
    for (0..3) |_| {
        try testing.expectEqual(OK, charttable_remove_source(h, "s3"));
        try testing.expectEqual(OK, charttable_add_source_provided(h, &name));
        try testing.expectEqual(ERR_SOURCE, charttable_add_source_provided(h, "s3"));
        try testing.expectEqual(OK, charttable_remove_source(h, &name));
        try testing.expectEqual(OK, charttable_add_source_provided(h, "s3"));
    }
    try testing.expectEqual(OK, charttable_remove_source(h, "nobody"));

    // Re-binding a name already present still works: it replaces, and takes
    // no new slot.
    try testing.expectEqual(OK, charttable_add_source_provided(h, "s0"));
    try testing.expectEqual(OK, charttable_tick(h, 16));
}
