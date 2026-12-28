//! Bytes from a stranger: tiles, archives, sprites, glyphs, and styles that
//! are broken by accident or by intent.
//!
//! What must be true of each input here: the reader returns a result or an
//! error. It does not stop the process, it ends within `case_ms`, and it asks
//! for at most the memory of its case. A result that it returns is whole: each
//! index of a scene points at a vertex, and each range lies in its buffer.
//!
//! Three tests check that:
//!   - `worst` builds inputs by hand: at the edge of a number, or of a size at
//!     which a reader without a limit takes seconds or gigabytes.
//!   - "small true examples" says that the seeds below are good inputs. A
//!     mutation of an input that never decoded tests nothing.
//!   - "random changes" changes those seeds with a fixed seed of the random
//!     generator, so a failure repeats. It prints the seed and the round.

const std = @import("std");
const Allocator = std.mem.Allocator;
const map = @import("map.zig");
const query = @import("query.zig");
const styles = @import("style/style.zig");
const mvt = @import("source/mvt.zig");
const mlt = @import("source/mlt.zig");
const pmtiles = @import("source/pmtiles.zig");
const caches = @import("source/cache.zig");
const coord = @import("source/coord.zig");
const sprites = @import("symbol/sprite.zig");
const glyphs = @import("symbol/glyphs.zig");
const png = @import("util/png.zig");
const libpng = @import("util/libpng.zig");
const webp = @import("util/webp.zig");
const clock = @import("util/clock.zig");
const sleepMs = @import("util/lock.zig").sleepMs;

/// For the making of an input. The limit of a case does not count it.
const outside = std.heap.page_allocator;

// ---- the memory of a case ----------------------------------------------------

/// An allocator that gives at most `cap` live bytes. A reader that asks for
/// more gets error.OutOfMemory, and `refused` remembers it.
const Limit = struct {
    child: Allocator,
    cap: usize,
    live: usize = 0,
    peak: usize = 0,
    refused: bool = false,

    pub fn allocator(self: *Limit) Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn admit(self: *Limit, more: usize) bool {
        if (more > self.cap - self.live) {
            self.refused = true;
            return false;
        }
        return true;
    }

    fn count(self: *Limit, old: usize, new: usize) void {
        self.live = self.live - old + new;
        self.peak = @max(self.peak, self.live);
    }

    fn alloc(p: *anyopaque, len: usize, al: std.mem.Alignment, ra: usize) ?[*]u8 {
        const self: *Limit = @ptrCast(@alignCast(p));
        if (!self.admit(len)) return null;
        const m = self.child.rawAlloc(len, al, ra) orelse return null;
        self.count(0, len);
        return m;
    }

    fn resize(p: *anyopaque, m: []u8, al: std.mem.Alignment, new: usize, ra: usize) bool {
        const self: *Limit = @ptrCast(@alignCast(p));
        if (new > m.len and !self.admit(new - m.len)) return false;
        if (!self.child.rawResize(m, al, new, ra)) return false;
        self.count(m.len, new);
        return true;
    }

    fn remap(p: *anyopaque, m: []u8, al: std.mem.Alignment, new: usize, ra: usize) ?[*]u8 {
        const self: *Limit = @ptrCast(@alignCast(p));
        if (new > m.len and !self.admit(new - m.len)) return null;
        const r = self.child.rawRemap(m, al, new, ra) orelse return null;
        self.count(m.len, new);
        return r;
    }

    fn free(p: *anyopaque, m: []u8, al: std.mem.Alignment, ra: usize) void {
        const self: *Limit = @ptrCast(@alignCast(p));
        self.child.rawFree(m, al, ra);
        self.count(m.len, 0);
    }
};

// ---- small true examples ------------------------------------------------------

/// Writes the wire format of protobuf: the tiles and the glyphs use it.
const Pb = struct {
    a: Allocator,
    out: std.ArrayList(u8) = .empty,

    fn varint(p: *Pb, value: u64) !void {
        var v = value;
        while (v >= 0x80) : (v >>= 7) try p.out.append(p.a, @intCast((v & 0x7F) | 0x80));
        try p.out.append(p.a, @intCast(v));
    }
    fn int(p: *Pb, field: u64, value: u64) !void {
        try p.varint(field << 3);
        try p.varint(value);
    }
    fn bytes(p: *Pb, field: u64, data: []const u8) !void {
        try p.varint(field << 3 | 2);
        try p.varint(data.len);
        try p.out.appendSlice(p.a, data);
    }
};

fn zz(v: i64) u64 {
    return @bitCast((v << 1) ^ (v >> 63));
}

fn delta(from: i32, to: i32) u64 {
    return @as(u32, @truncate(zz(to -% from)));
}

const Feat = struct {
    kind: mvt.GeomType,
    parts: []const []const [2]i32,
    tags: []const u32 = &.{},
};

fn feature(a: Allocator, f: Feat) ![]const u8 {
    var geom = Pb{ .a = a };
    var x: i32 = 0;
    var y: i32 = 0;
    for (f.parts) |part| for (part, 0..) |p, i| {
        if (i == 0) try geom.varint(@as(u64, if (f.kind == .point) part.len else 1) << 3 | 1);
        if (i == 1 and f.kind != .point) try geom.varint(@as(u64, part.len - 1) << 3 | 2);
        try geom.varint(delta(x, p[0]));
        try geom.varint(delta(y, p[1]));
        x = p[0];
        y = p[1];
        if (i + 1 == part.len and f.kind == .polygon) try geom.varint(1 << 3 | 7);
    };
    var tags = Pb{ .a = a };
    for (f.tags) |t| try tags.varint(t);
    var out = Pb{ .a = a };
    try out.int(1, 7);
    if (f.tags.len > 0) try out.bytes(2, tags.out.items);
    try out.int(3, @backingInt(f.kind));
    try out.bytes(4, geom.out.items);
    return out.out.items;
}

const Lay = struct {
    name: []const u8 = "x",
    extent: u32 = 4096,
    keys: []const []const u8 = &.{},
    strings: []const []const u8 = &.{},
    features: []const Feat,
};

fn tileOf(a: Allocator, layers: []const Lay) ![]const u8 {
    var tile = Pb{ .a = a };
    for (layers) |l| {
        var lay = Pb{ .a = a };
        try lay.bytes(1, l.name);
        for (l.features) |f| try lay.bytes(2, try feature(a, f));
        for (l.keys) |k| try lay.bytes(3, k);
        for (l.strings) |s| {
            var v = Pb{ .a = a };
            try v.bytes(1, s);
            try lay.bytes(4, v.out.items);
        }
        try lay.int(5, l.extent);
        try lay.int(15, 2);
        try tile.bytes(3, lay.out.items);
    }
    return tile.out.items;
}

const square = [_][2]i32{ .{ 0, 0 }, .{ 4000, 0 }, .{ 4000, 4000 }, .{ 0, 4000 } };
const hole = [_][2]i32{ .{ 100, 100 }, .{ 100, 900 }, .{ 900, 900 }, .{ 900, 100 } };
const bowtie = [_][2]i32{ .{ 0, 0 }, .{ 900, 900 }, .{ 900, 0 }, .{ 0, 700 } };
const zigzag = [_][2]i32{ .{ 0, 0 }, .{ 2000, 1000 }, .{ 100, 1800 }, .{ 4096, 4096 } };

/// One layer "x" with each kind of geometry, and text.
fn seedMvt(a: Allocator) ![]const u8 {
    return tileOf(a, &.{.{
        .keys = &.{ "t", "n" },
        .strings = &.{ "abc a", "pat", "\xc3\xa9a" },
        .features = &.{
            .{ .kind = .polygon, .parts = &.{ &square, &hole }, .tags = &.{ 0, 0, 1, 1 } },
            .{ .kind = .polygon, .parts = &.{&bowtie}, .tags = &.{ 0, 1 } },
            .{ .kind = .linestring, .parts = &.{ &zigzag, &hole }, .tags = &.{ 0, 0 } },
            .{ .kind = .point, .parts = &.{&.{ .{ 2048, 2048 }, .{ 10, 4000 } }}, .tags = &.{ 0, 2, 1, 1 } },
        },
    }});
}

/// The same kinds of geometry as MLT: a string column "t" with a dictionary
/// and absent values, and a column "n" of 32-bit numbers. The bytes follow the
/// head of source/mlt.zig.
fn seedMlt(a: Allocator) ![]const u8 {
    var b = Pb{ .a = a };
    try b.varint(1); // the tag of a layer
    try b.varint(1);
    try b.out.append(a, 'x');
    try b.varint(4096);
    try b.varint(3);
    try b.out.append(a, 4); // geometry
    try b.out.appendSlice(a, &.{ 10 + 9 * 2 + 1, 1, 't' }); // a string or nothing
    try b.out.appendSlice(a, &.{ 10 + 3 * 2, 1, 'n' }); // int32
    try b.varint(5);
    try stream(&b, 0x10, 3, &.{ 2, 4, 0 }); // a polygon, a multi-line, a point
    try stream(&b, 0x31, 1, &.{1}); // one line
    try stream(&b, 0x32, 2, &.{ 2, 3 }); // two rings, three points
    try stream(&b, 0x33, 2, &.{ 5, 4 }); // points of each ring
    var v = Pb{ .a = a };
    var last = [2]i32{ 0, 0 };
    const pts = [_][2]i32{
        .{ 0, 0 },     .{ 4000, 0 },  .{ 4000, 4000 }, .{ 0, 4000 },  .{ 0, 0 },
        .{ 100, 100 }, .{ 100, 900 }, .{ 900, 900 },   .{ 100, 100 }, .{ 0, 0 },
        .{ 900, 900 }, .{ 50, 3000 }, .{ 2048, 2048 },
    };
    for (pts) |p| {
        for (0..2) |i| {
            try v.varint(delta(last[i], p[i]));
            last[i] = p[i];
        }
    }
    try stream(&b, 0x13, pts.len * 2, v.out.items);
    try b.varint(4); // the string column: present, lengths, bytes, offsets
    try stream(&b, 0x00, 3, &.{ 255, 0b101 });
    try stream(&b, 0x36, 1, &.{3});
    try stream(&b, 0x11, 3, "abc");
    try stream(&b, 0x22, 2, &.{ 0, 0 });
    try stream(&b, 0x10, 3, &.{ 2, 4, 1 }); // the numbers
    var out = Pb{ .a = a };
    try out.varint(b.out.items.len);
    try out.out.appendSlice(a, b.out.items);
    return out.out.items;
}

fn stream(p: *Pb, head: u8, n: u64, data: []const u8) !void {
    try p.out.appendSlice(p.a, &.{ head, 0 });
    try p.varint(n);
    try p.varint(data.len);
    try p.out.appendSlice(p.a, data);
}

const Dir = struct { id: u64 = 0, run: u64 = 1, len: u64, off: u64 };

fn dirOf(a: Allocator, es: []const Dir) ![]const u8 {
    var p = Pb{ .a = a };
    try p.varint(es.len);
    var last: u64 = 0;
    for (es) |e| {
        try p.varint(e.id -% last);
        last = e.id;
    }
    for (es) |e| try p.varint(e.run);
    for (es) |e| try p.varint(e.len);
    for (es) |e| try p.varint(e.off +% 1);
    return p.out.items;
}

const Arch = struct {
    root: []const u8,
    leaf: []const u8 = "",
    data: []const u8 = "",
    leaf_off: ?u64 = null,
    data_off: ?u64 = null,
    dir_gzip: bool = false,
    tile_gzip: bool = false,
    kind: u8 = 1,
    zooms: [2]u8 = .{ 0, 4 },
};

fn archive(a: Allocator, r: Arch) ![]u8 {
    const h = pmtiles.HEADER_LEN;
    const out = try a.alloc(u8, h + r.root.len + r.leaf.len + r.data.len);
    @memset(out[0..h], 0);
    @memcpy(out[0..7], "PMTiles");
    out[7] = 3;
    const leaf_at = h + r.root.len;
    const data_at = leaf_at + r.leaf.len;
    const nums = [_]u64{ h, r.root.len, 0, 0, r.leaf_off orelse leaf_at, r.leaf.len, r.data_off orelse data_at, r.data.len };
    for (nums, 0..) |v, i| std.mem.writeInt(u64, out[8 + i * 8 ..][0..8], v, .little);
    out[96] = 1;
    out[97] = if (r.dir_gzip) 2 else 1;
    out[98] = if (r.tile_gzip) 2 else 1;
    out[99] = r.kind;
    out[100] = r.zooms[0];
    out[101] = r.zooms[1];
    @memcpy(out[h..][0..r.root.len], r.root);
    @memcpy(out[leaf_at..][0..r.leaf.len], r.leaf);
    @memcpy(out[data_at..][0..r.data.len], r.data);
    return out;
}

fn gzip(a: Allocator, data: []const u8) ![]const u8 {
    var out = try std.Io.Writer.Allocating.initCapacity(a, 64);
    const work = try a.alloc(u8, std.compress.flate.max_window_len);
    var c = try std.compress.flate.Compress.init(&out.writer, work, .gzip, .default);
    try c.writer.writeAll(data);
    try c.finish();
    return out.written();
}

/// A root with one leaf, and the leaf has the tile 0/0/0 as gzip.
fn seedArchive(a: Allocator) ![]const u8 {
    const data = try gzip(a, try seedMvt(a));
    const leaf = try gzip(a, try dirOf(a, &.{.{ .len = data.len, .off = 0 }}));
    return archive(a, .{
        .root = try gzip(a, try dirOf(a, &.{.{ .run = 0, .len = leaf.len, .off = 0 }})),
        .leaf = leaf,
        .data = data,
        .dir_gzip = true,
        .tile_gzip = true,
    });
}

fn seedGlyphs(a: Allocator) ![]const u8 {
    var stack = Pb{ .a = a };
    try stack.bytes(1, "Sans");
    try stack.bytes(2, "0-255");
    for ("abc ", 0..) |c, i| {
        var g = Pb{ .a = a };
        try g.int(1, c);
        if (c != ' ') {
            try g.bytes(2, &(@as([7 * 8]u8, @splat(200))));
            try g.int(3, 1);
            try g.int(4, 2);
        }
        try g.int(5, zz(-@as(i64, @intCast(i))));
        try g.int(6, zz(5));
        try g.int(7, 6);
        try stack.bytes(3, g.out.items);
    }
    var out = Pb{ .a = a };
    try out.bytes(1, stack.out.items);
    return out.out.items;
}

fn seedPng(a: Allocator) ![]const u8 {
    var px: [8 * 8 * 4]u8 = undefined;
    for (&px, 0..) |*v, i| v.* = @truncate(i * 7);
    return png.encode(a, &px, 8, 8);
}

/// 8 by 8 pixels, from WebPEncodeLosslessRGBA of libwebp 1.3.2.
const seed_webp = "\x52\x49\x46\x46\x34\x00\x00\x00\x57\x45\x42\x50\x56\x50\x38\x4c\x27\x00\x00\x00\x2f\x07\xc0\x01\x10\xcd\x64\x44\xff\x03\x64\xd9\x48\xe3\x49\x9c\x3f\xd7\xc1\xfc\xf6\x02\x93\x3f\x07\x62\xc1\xc4\x62\x57\xfe\x5c\xa1\x4c\x00\x93\x76\x7c\x03\x00";

const seed_sprite =
    \\{"pat": {"x": 0, "y": 0, "width": 8, "height": 8, "pixelRatio": 1},
    \\ "ico": {"x": 2, "y": 2, "width": 4, "height": 4, "pixelRatio": 2}}
;

const seed_sheet =
    \\{"em_px": 32, "glyphs": {"65": [0, 0, 1, 1, 0.1, -0.5, 1, 1, 0.6], "32": [0, 0, 0, 0, 0, 0, 0, 0, 0.3]}}
;

/// A style that draws each kind of layer from the source "s", with most of the
/// operators, and GeoJSON in two of them.
const seed_style =
    \\{"version": 8, "sprite": [{"id": "default", "url": "a"}, {"id": "b", "url": "c"}], "glyphs": "{fontstack}/{range}",
    \\ "sources": {"s": {"type": "vector", "tiles": ["a"], "maxzoom": 14}, "r": {"type": "raster-dem", "tileSize": 256}},
    \\ "layers": [
    \\  {"id": "b", "type": "background", "paint": {"background-color": "hsl(200, 50%, 40%)"}},
    \\  {"id": "f", "type": "fill", "source": "s", "source-layer": "x", "filter": ["!=", ["get", "n"], 5],
    \\   "layout": {"fill-sort-key": ["length", ["to-string", ["get", "t"]]]},
    \\   "paint": {"fill-color": ["interpolate-hcl", ["linear"], ["zoom"], 0, "#fff", 10, "rgb(1,2,3)"],
    \\             "fill-opacity": ["case", ["has", "t"], 1, 0.5]}},
    \\  {"id": "p", "type": "fill", "source": "s", "source-layer": "x", "paint": {"fill-pattern": "pat"}},
    \\  {"id": "l", "type": "line", "source": "s", "source-layer": "x", "layout": {"line-cap": "round", "line-join": "round"},
    \\   "paint": {"line-width": ["interpolate", ["exponential", 1.5], ["zoom"], 1, 1, 9, ["match", ["get", "t"], ["pat", "q"], 3, 4]],
    \\             "line-color": ["step", ["%", ["length", ["get", "t"]], 3], "red", 1, "#0f0", 2, ["rgba", 1, 2, 3, 0.5]],
    \\             "line-dasharray": [2, 1, 0, 3]}},
    \\  {"id": "i", "type": "symbol", "source": "s", "source-layer": "x",
    \\   "layout": {"icon-image": ["coalesce", ["image", ["get", "t"]], ["image", "ico"]], "icon-rotate": ["*", 3, ["zoom"]], "text-field": ["let", "v", ["get", "t"],
    \\              ["concat", ["upcase", ["var", "v"]], ["slice", ["var", "v"], 0, 2], ["number-format", 12.345, {"max-fraction-digits": 1}]]],
    \\              "text-size": 12, "text-offset": [0, 1], "text-max-width": 2}},
    \\  {"id": "j", "type": "symbol", "source": "s", "source-layer": "x",
    \\   "filter": ["any", ["in", "a", ["coalesce", ["get", "t"], ""]], ["within", {"type": "Polygon", "coordinates": [[[0, 0], [9, 0], [9, 9], [0, 0]]]}],
    \\              ["<", ["distance", {"type": "MultiPoint", "coordinates": [[0, 0], [1, 1]]}], 5]],
    \\   "layout": {"symbol-placement": "line", "text-field": ["format", ["get", "t"], {}, "a", {"font-scale": 0.5, "vertical-align": "top", "text-color": "red"}],
    \\              "symbol-spacing": 100}},
    \\  {"id": "k", "type": "symbol", "source": "s", "source-layer": "x",
    \\   "layout": {"icon-image": "a", "icon-padding": [1, 2, 3, 4], "icon-optional": true, "text-field": "A\u200a\u2088\nA",
    \\              "text-justify": "right", "text-line-height": 1.5, "text-variable-anchor-offset":
    \\              ["interpolate", ["linear"], ["zoom"], 0, ["literal", ["left", [0, 1]]], 20, ["literal", ["left", [2, 1]]]]}},
    \\  {"id": "m", "type": "circle", "source": "s", "source-layer": "x",
    \\   "paint": {"circle-radius": ["get", "n"], "circle-color": "red", "circle-stroke-width": 2, "circle-stroke-color": "blue"}},
    \\  {"id": "n", "type": "line", "source": "s", "source-layer": "x", "paint": {"line-pattern": "a", "line-width": ["get", "n"]}},
    \\  {"id": "h", "type": "hillshade", "source": "r"},
    \\  {"id": "e", "type": "color-relief", "source": "r",
    \\   "paint": {"color-relief-color": ["interpolate", ["linear"], ["elevation"], 0, "blue", 100, "white"]}}
    \\ ]}
;

// ---- the whole way of an input ------------------------------------------------

const View = struct { zoom: f64 = 2, z: u8 = 0 };

/// Tile and style, to a scene and to a query. Checks the scene.
fn draw(gpa: Allocator, style_json: []const u8, tile: mvt.Tile, v: View) !void {
    var style = try styles.parse(gpa, style_json);
    defer style.deinit();
    const sheet = try seedPng(gpa);
    defer gpa.free(sheet);
    var sprite = try sprites.Sprite.load(gpa, seed_sprite, sheet);
    defer sprite.deinit();
    try drawWith(gpa, &style, tile, v, &sprite);
}

fn drawWith(gpa: Allocator, style: *const styles.Style, tile: mvt.Tile, v: View, sprite: *const sprites.Sprite) !void {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var atlas = try glyphs.GlyphAtlas.init(gpa, glyphs.default_width);
    defer atlas.deinit();
    _ = try atlas.addRange(try seedGlyphs(a));

    const id = coord.TileId{ .z = v.z, .x = 0, .y = 0 };
    const dem_px: [4 * 4 * 4]u8 = @splat(90);
    for ([_]bool{ true, false }) |compiled| {
        const b = try map.buildSceneWithRasters(a, style, &.{.{ .id = id, .tile = &tile, .source = "s" }}, &.{
            .{ .id = id, .source = "r", .w = 4, .h = 4, .rgba = &dem_px },
        }, .{
            .zoom = v.zoom,
            .origin = .{ .x = 0.5, .y = 0.5 },
            .compiled = compiled,
        }, .{ .sprite = sprite, .glyph_atlas = &atlas });
        try checkScene(b);
        _ = arena.reset(.free_all);
    }
    const hits = try query.run(a, style, &.{.{ .id = id, .tile = &tile, .source = "s" }}, 0, 0, v.zoom, .{ .tolerance_px = 9 });
    _ = try query.toJson(a, hits);
}

fn checkScene(b: map.Built) !void {
    try std.testing.expectEqual(b.vertices.len, b.paint.len);
    try std.testing.expectEqual(b.quads.len, b.quad_paint.len);
    for (b.indices) |i| if (i >= b.vertices.len) return error.IndexOutsideOfVertices;
    for (b.ranges) |r| {
        const n = switch (r.prim) {
            .triangles => b.indices.len,
            .quads => b.quads.len,
        };
        if (@as(usize, r.first) + r.count > n) return error.RangeOutsideOfScene;
    }
}

fn readArchive(gpa: Allocator, bytes: []const u8) !void {
    var r = try pmtiles.Reader.init(gpa, bytes);
    defer r.deinit();
    var one = caches.PmtilesSource{ .reader = &r };
    for ([_]caches.Source{ one.source(.mvt, 22), one.rasterSource(22) }) |s| {
        if (s.minzoom > s.maxzoom) return error.ZoomsUpsideDown;
        if (query.tileZoom(3, s.zoomOffset(), s.minzoom, s.maxzoom) > coord.MAX_ZOOM) return error.ZoomTooDeep;
    }
    var lib = caches.PmtilesLibrary.init(gpa);
    defer lib.deinit();
    try lib.add(&r);
    if (r.metadata(gpa)) |m| gpa.free(m) else |_| {}
    for ([_][3]u32{ .{ 0, 0, 0 }, .{ 1, 1, 0 }, .{ 4, 9, 3 }, .{ 31, 0, 1 << 30 } }) |t| {
        const id = coord.TileId{ .z = @intCast(t[0]), .x = t[1], .y = t[2] };
        const src = lib.source();
        switch (src.fetch(src.ptr, gpa, id)) {
            .bytes => |b| gpa.free(b),
            else => {},
        }
        if (r.getTile(gpa, id.z, id.x, id.y)) |got| {
            if (got) |b| gpa.free(b);
        } else |_| {}
    }
}

/// Run an input as the reader of its kind does. An error of the reader is a
/// good end. error.OutOfMemory is not.
const Kind = enum { mvt, mlt, archive, glyphs, png, webp, sprite, sheet, style };

fn take(a: Allocator, gpa: Allocator, kind: Kind, bytes: []const u8) !void {
    switch (kind) {
        .mvt => try draw(gpa, seed_style, try mvt.decode(a, bytes), .{}),
        .mlt => try draw(gpa, seed_style, try mlt.decode(a, bytes), .{}),
        .archive => try readArchive(gpa, bytes),
        .glyphs => {
            var at = try glyphs.GlyphAtlas.init(gpa, glyphs.default_width);
            defer at.deinit();
            _ = try at.addRange(bytes);
            _ = try at.toRgba(a);
        },
        .png => {
            if (png.read(a, bytes)) |i| try std.testing.expectEqual(@as(usize, i.w) * i.h * 4, i.rgba.len) else |_| {}
            const i = try libpng.decode(a, bytes);
            try std.testing.expectEqual(@as(usize, i.w) * i.h * 4, i.rgba.len);
        },
        .webp => {
            const i = try webp.decode(a, bytes);
            try std.testing.expectEqual(@as(usize, i.w) * i.h * 4, i.rgba.len);
        },
        .sprite => {
            const sheet = try seedPng(a);
            var s = try sprites.Sprite.load(gpa, bytes, sheet);
            defer s.deinit();
            s.addSheet("two", bytes, sheet) catch |e| if (e == error.OutOfMemory) return e;
            var style = try styles.parse(gpa, seed_style);
            defer style.deinit();
            try drawWith(gpa, &style, try mvt.decode(a, try seedMvt(a)), .{}, &s);
        },
        .sheet => {
            var at = try glyphs.GlyphAtlas.init(gpa, glyphs.default_width);
            defer at.deinit();
            const px: [16 * 16 * 4]u8 = @splat(77);
            _ = try at.addSdfSheet(bytes, &px, 16, 16);
        },
        .style => try draw(gpa, bytes, try mvt.decode(a, try seedMvt(a)), .{}),
    }
}

fn seedOf(a: Allocator, kind: Kind) ![]const u8 {
    return switch (kind) {
        .mvt => seedMvt(a),
        .mlt => seedMlt(a),
        .archive => seedArchive(a),
        .glyphs => seedGlyphs(a),
        .png => seedPng(a),
        .webp => seed_webp,
        .sprite => seed_sprite,
        .sheet => seed_sheet,
        .style => seed_style,
    };
}

// ---- the worst ones, by hand ---------------------------------------------------

const Worst = struct {
    name: []const u8,
    /// The most that the case may hold at one time, its input included.
    mb: usize = 64,
    run: *const fn (a: Allocator, gpa: Allocator) anyerror!void,
};

/// A style of one layer from the source "s".
fn styleOf(a: Allocator, layer: []const u8) ![]const u8 {
    return std.fmt.allocPrint(a,
        \\{{"version":8,"sources":{{"s":{{"type":"vector","tiles":["a"]}}}},"layers":[{{"id":"a","source":"s","source-layer":"x",{s}}}]}}
    , .{layer});
}

fn drawLayer(a: Allocator, gpa: Allocator, layer: []const u8, tile: []const u8, v: View) !void {
    try draw(gpa, try styleOf(a, layer), try mvt.decode(a, tile), v);
}

/// The same text N times, for a long list.
const Text = struct {
    a: Allocator,
    out: std.ArrayList(u8) = .empty,

    fn add(t: *Text, comptime fmt: []const u8, args: anytype) !void {
        var buf: [256]u8 = undefined;
        try t.out.appendSlice(t.a, try std.fmt.bufPrint(&buf, fmt, args));
    }
};

const a_point = Feat{ .kind = .point, .parts = &.{&.{.{ 2048, 2048 }}} };
const a_line = Feat{ .kind = .linestring, .parts = &.{&zigzag} };
const lo = std.math.minInt(i32);
const hi = std.math.maxInt(i32);

fn mustFail(r: anytype) !void {
    if (r) |_| return error.ReadABrokenInput else |e| if (e == error.OutOfMemory) return e;
}

const worst = [_]Worst{
    .{
        .name = "mvt: lengths and counts past the end",
        .run = struct {
            fn run(a: Allocator, _: Allocator) !void {
                const four_billion = "\xff\xff\xff\xff\x0f";
                for ([_][]const u8{
                    "\x1a" ++ four_billion, // a layer
                    "\x1a\x06\x12" ++ four_billion, // a feature
                    "\x1a\x0a\x12\x08\x18\x02\x22\x04\x0a\x00\x00\xfa", // a geometry with an open number
                    "\x1a\x0b\x12\x09\x18\x02\x22\x05\xfa\xff\xff\xff\x0f", // LineTo, 536,870,911 times
                    "\x1a\x04\x12\x02\x12" ++ four_billion,
                    "\x1a\x80\x80\x80\x80\x80\x80\x80\x80\x80\x80\x01", // a number of 11 bytes
                    "\x1a\xff\xff\xff\xff\xff\xff\xff\xff\xff\x01", // 2^64 - 1
                }) |b| try mustFail(mvt.decode(a, b));
            }
        }.run,
    },
    .{ .name = "mvt: rings with one point, no area, and crossings", .run = struct {
        fn run(a: Allocator, gpa: Allocator) !void {
            const same: [5][2]i32 = @splat(.{ 7, 7 });
            const flat = [_][2]i32{ .{ 0, 0 }, .{ 9, 0 }, .{ 5, 0 }, .{ 0, 0 } };
            const f = Feat{ .kind = .polygon, .parts = &.{ &.{.{ 1, 1 }}, &square, &.{.{ 1, 1 }}, &same, &flat, &bowtie, &hole, &hole } };
            for ([_]u32{ 0, 1, 4096, hi, std.math.maxInt(u32) }) |extent| {
                const t = try tileOf(a, &.{.{ .extent = extent, .features = &.{ f, a_line, a_point } }});
                try draw(gpa, seed_style, try mvt.decode(a, t), .{});
            }
        }
    }.run },
    .{ .name = "mvt: a ring around the whole range of 32 bits", .run = struct {
        fn run(a: Allocator, gpa: Allocator) !void {
            const ring = [_][2]i32{ .{ lo, lo }, .{ hi, lo }, .{ hi, hi }, .{ lo, hi } };
            try std.testing.expect(mvt.ringArea2(&.{
                .{ .x = lo, .y = lo }, .{ .x = hi, .y = lo }, .{ .x = hi, .y = hi }, .{ .x = lo, .y = hi },
            }) > 0);
            const t = try tileOf(a, &.{.{ .features = &.{.{ .kind = .polygon, .parts = &.{&ring} }} }});
            try drawLayer(a, gpa, "\"type\":\"fill\"", t, .{});
        }
    }.run },
    .{ .name = "mvt: a comb and a star of 10,000 points", .mb = 256, .run = struct {
        fn run(a: Allocator, gpa: Allocator) !void {
            const n = 10_000;
            const comb = try a.alloc([2]i32, n);
            const star = try a.alloc([2]i32, n);
            for (comb, star, 0..) |*c, *s, i| {
                const k: i32 = @intCast(i);
                c.* = if (i % 2 == 0) .{ k, 0 } else .{ k, 4000 - @mod(k, 7) };
                s.* = .{ @mod(k *% 7919, 4096), @mod(k *% 104_729, 4096) };
            }
            const t = try tileOf(a, &.{.{ .features = &.{.{ .kind = .polygon, .parts = &.{ comb, star } }} }});
            try drawLayer(a, gpa, "\"type\":\"fill\"", t, .{});
        }
    }.run },
    .{ .name = "mvt: 100,000 features and 100,000 keys", .mb = 512, .run = struct {
        fn run(a: Allocator, gpa: Allocator) !void {
            const n = 100_000;
            const fs = try a.alloc(Feat, n);
            @memset(fs, .{ .kind = .point, .parts = &.{&.{.{ 9999, 0 }}} });
            const keys = try a.alloc([]const u8, n);
            for (keys, 0..) |*k, i| k.* = try std.fmt.allocPrint(a, "{d:0>6}", .{i});
            const t = try tileOf(a, &.{.{ .keys = keys, .features = fs }});
            try drawLayer(a, gpa, "\"type\":\"symbol\",\"layout\":{\"symbol-sort-key\":[\"get\",\"99999x\"]}", t, .{});
        }
    }.run },
    .{ .name = "text: bytes that are not UTF-8", .run = struct {
        fn run(a: Allocator, gpa: Allocator) !void {
            const t = try tileOf(a, &.{.{
                .keys = &.{"t"},
                .strings = &.{ "\xff", "a\xc3", "\xe2\x82", "\xf0\x9f\x98", "\x80a", "\xed\xa0\x80", "\xc0\x80", "\xf7\xbf\xbf\xbf" },
                .features = &.{
                    .{ .kind = .point, .parts = a_point.parts, .tags = &.{ 0, 0 } },
                    .{ .kind = .point, .parts = a_point.parts, .tags = &.{ 0, 1 } },
                    .{ .kind = .point, .parts = a_point.parts, .tags = &.{ 0, 2 } },
                    .{ .kind = .point, .parts = a_point.parts, .tags = &.{ 0, 3 } },
                    .{ .kind = .point, .parts = a_point.parts, .tags = &.{ 0, 4 } },
                    .{ .kind = .point, .parts = a_point.parts, .tags = &.{ 0, 5 } },
                    .{ .kind = .point, .parts = a_point.parts, .tags = &.{ 0, 6 } },
                    .{ .kind = .point, .parts = a_point.parts, .tags = &.{ 0, 7 } },
                },
            }});
            try draw(gpa, seed_style, try mvt.decode(a, t), .{});
            try drawLayer(a, gpa, "\"type\":\"symbol\",\"layout\":{\"text-field\":[\"get\",\"t\"]}", t, .{});
        }
    }.run },
    .{ .name = "text: 100,000 words on a line with no end", .mb = 256, .run = struct {
        fn run(a: Allocator, gpa: Allocator) !void {
            const words = try a.alloc(u8, 200_000);
            for (words, 0..) |*c, i| c.* = if (i % 2 == 0) 'a' else ' ';
            const t = try tileOf(a, &.{.{ .keys = &.{"t"}, .strings = &.{words}, .features = &.{
                .{ .kind = .point, .parts = a_point.parts, .tags = &.{ 0, 0 } },
            } }});
            try drawLayer(a, gpa, "\"type\":\"symbol\",\"layout\":{\"text-field\":[\"get\",\"t\"],\"text-max-width\":1e30}", t, .{});
        }
    }.run },
    .{ .name = "symbols: labels along a line of the whole range of 32 bits", .run = struct {
        fn run(a: Allocator, gpa: Allocator) !void {
            const t = try tileOf(a, &.{.{ .extent = 1, .features = &.{
                .{ .kind = .linestring, .parts = &.{&.{ .{ lo, 0 }, .{ hi, 1 }, .{ lo, 2 } }} },
            } }});
            try drawLayer(a, gpa, "\"type\":\"symbol\",\"layout\":{\"symbol-placement\":\"line\",\"text-field\":\"a\"}", t, .{});
        }
    }.run },
    .{ .name = "symbols: 100 icons of 800,000 pixels", .run = struct {
        fn run(a: Allocator, gpa: Allocator) !void {
            const pts: [100][2]i32 = @splat(.{ 2048, 2048 });
            const t = try tileOf(a, &.{.{ .features = &.{.{ .kind = .point, .parts = &.{&pts} }} }});
            try drawLayer(a, gpa, "\"type\":\"symbol\",\"layout\":{\"icon-image\":\"pat\",\"icon-size\":100000,\"icon-allow-overlap\":true}", t, .{});
        }
    }.run },
    .{ .name = "line: 100,000 dashes in a pattern", .mb = 256, .run = struct {
        fn run(a: Allocator, gpa: Allocator) !void {
            var s = Text{ .a = a };
            try s.add("\"type\":\"line\",\"paint\":{{\"line-dasharray\":[0.001", .{});
            for (0..99_999) |_| try s.add(",0.001", .{});
            try s.add("]}}", .{});
            const t = try tileOf(a, &.{.{ .extent = 1, .features = &.{.{ .kind = .linestring, .parts = &.{&.{ .{ 0, 0 }, .{ 100, 0 } }} }} }});
            try drawLayer(a, gpa, s.out.items, t, .{});
        }
    }.run },
    .{
        .name = "mlt: lengths and counts past the end",
        .run = struct {
            fn run(a: Allocator, _: Allocator) !void {
                const four_billion = "\xff\xff\xff\xff\x0f";
                for ([_][]const u8{
                    four_billion ++ "\x01", // a layer
                    "\x07\x01" ++ four_billion ++ "x", // a name
                    "\x0e\x01\x00\x00\x01\x04\x01\x10\x00" ++ four_billion ++ "\x00", // 4 billion features
                    "\x0a\x01\x00\x00" ++ four_billion ++ "\x04\x01", // 4 billion columns
                }) |b| try mustFail(mlt.decode(a, b));
            }
        }.run,
    },
    .{
        .name = "mlt: 4,000 columns with a bit for each of 100,000 features",
        .run = struct {
            fn run(a: Allocator, _: Allocator) !void {
                const n = 100_000;
                const cols = 4_000;
                var b = Pb{ .a = a };
                try b.varint(1);
                try b.varint(0);
                try b.varint(4096);
                try b.varint(1 + cols);
                try b.out.append(a, 4);
                for (0..cols) |_| try b.out.appendSlice(a, &.{ 10 + 3 * 2 + 1, 0 });
                const zeros = try a.alloc(u8, n);
                @memset(zeros, 0);
                const poly = try a.alloc(u8, n);
                @memset(poly, 2);
                try b.varint(2);
                try stream(&b, 0x10, n, poly); // polygons
                try stream(&b, 0x32, n, zeros); // of no ring
                const bits = try a.alloc(u8, (n / 8 / 130 + 1) * 2);
                for (bits, 0..) |*v, i| v.* = if (i % 2 == 0) 127 else 0;
                for (0..cols) |_| {
                    try stream(&b, 0x00, n, bits);
                    try stream(&b, 0x10, 0, "");
                }
                var out = Pb{ .a = a };
                try out.varint(b.out.items.len);
                try out.out.appendSlice(a, b.out.items);
                _ = mlt.decode(a, out.out.items) catch |e| if (e == error.OutOfMemory) return e;
            }
        }.run,
    },
    .{
        .name = "archive: offsets at the edge of 64 bits",
        .run = struct {
            fn run(a: Allocator, gpa: Allocator) !void {
                const top = std.math.maxInt(u64);
                // The next entry follows the end of the one before it.
                var dir = Pb{ .a = a };
                for ([_]u64{ 2, 0, 1, 1, 1, 9, 9, top, 0 }) |v| try dir.varint(v);
                try readArchive(gpa, try archive(a, .{ .root = dir.out.items }));
                const one = try dirOf(a, &.{.{ .len = 4, .off = 9 }});
                try readArchive(gpa, try archive(a, .{ .root = one, .data_off = top }));
                const ptr = try dirOf(a, &.{.{ .run = 0, .len = 4, .off = 9 }});
                try readArchive(gpa, try archive(a, .{ .root = ptr, .leaf_off = top }));
                const far = try dirOf(a, &.{ .{ .len = 4, .off = 9 }, .{ .id = top, .run = 0xFFFF_FFFF, .len = 4, .off = 9 } });
                try readArchive(gpa, try archive(a, .{ .root = far }));
            }
        }.run,
    },
    .{ .name = "archive: a lowest zoom above the highest", .run = struct {
        fn run(a: Allocator, gpa: Allocator) !void {
            const root = try dirOf(a, &.{.{ .len = 0, .off = 0 }});
            for ([_][2]u8{ .{ 5, 2 }, .{ 255, 0 }, .{ 255, 255 }, .{ 0, 255 } }) |z|
                try readArchive(gpa, try archive(a, .{ .root = root, .zooms = z }));
        }
    }.run },
    .{ .name = "archive: a leaf that points at itself", .run = struct {
        fn run(a: Allocator, gpa: Allocator) !void {
            const leaf = try dirOf(a, &.{.{ .run = 0, .len = 5, .off = 0 }});
            try readArchive(gpa, try archive(a, .{ .root = leaf, .leaf = leaf }));
        }
    }.run },
    .{
        .name = "archive: 24 leaves of 2 MB in 0.1 MB",
        .mb = 192,
        .run = struct {
            fn run(a: Allocator, gpa: Allocator) !void {
                var es: [24]Dir = undefined;
                const n = 1 << 19;
                var data: std.ArrayList(u8) = .empty;
                var leaf = Pb{ .a = a };
                try leaf.varint(n);
                const plain = try outside.alloc(u8, leaf.out.items.len + n * 4);
                defer outside.free(plain);
                @memset(plain, 0);
                @memcpy(plain[0..leaf.out.items.len], leaf.out.items);
                plain[leaf.out.items.len + 3 * n] = 1; // the offset of the first
                const small = try gzip(a, plain);
                for (&es, 0..) |*e, i| {
                    e.* = .{ .id = i, .run = 0, .len = small.len, .off = data.items.len };
                    try data.appendSlice(a, small);
                }
                const root = try gzip(a, try dirOf(a, &es));
                const bytes = try archive(a, .{ .root = root, .leaf = data.items, .dir_gzip = true });
                var r = try pmtiles.Reader.init(gpa, bytes);
                defer r.deinit();
                for (0..es.len) |i| {
                    const z: u8, const x: u32, const y: u32 = for (0..4) |zz_| {
                        const side = @as(u32, 1) << @intCast(zz_);
                        const hit = for (0..side * side) |k| {
                            const x: u32 = @intCast(k % side);
                            const y: u32 = @intCast(k / side);
                            if (coord.zxyToTileId(@intCast(zz_), x, y) == i) break .{ @as(u8, @intCast(zz_)), x, y };
                        } else continue;
                        break hit;
                    } else unreachable;
                    if (r.getCompressed(z, x, y)) |_| {} else |e| if (e == error.OutOfMemory) return e;
                }
            }
        }.run,
    },
    .{ .name = "raster: 8,192 by 8,192 pixels in 8 KB", .mb = 128, .run = struct {
        fn run(a: Allocator, gpa: Allocator) !void {
            const bytes = try hugePng(a, 8_192);
            var c = caches.Cache.init(gpa, .{ .workers = 1 });
            defer c.deinit();
            const One = struct {
                fn fetch(p: ?*anyopaque, mem: Allocator, _: coord.TileId) caches.Fetch {
                    const b: *const []const u8 = @ptrCast(@alignCast(p.?));
                    return .{ .bytes = mem.dupe(u8, b.*) catch return .failed };
                }
            };
            var b = bytes;
            _ = try c.addSource(.{ .ptr = @ptrCast(&b), .fetch = One.fetch, .kind = .raster });
            const key = caches.Key.of(0, .{ .z = 0, .x = 0, .y = 0 });
            while (c.want(key) == .loading) {
                _ = c.tick();
                sleepMs(1);
            }
        }
    }.run },
    .{ .name = "sprite: a pattern of 1/16 pixel ratio", .mb = 300, .run = struct {
        fn run(a: Allocator, gpa: Allocator) !void {
            const side = 2048;
            const sheet = try hugePng(a, side);
            var names = Text{ .a = a };
            var match = Text{ .a = a };
            try names.add("{{", .{});
            try match.add("\"type\":\"fill\",\"paint\":{{\"fill-pattern\":[\"match\",[\"get\",\"t\"],", .{});
            const fs = try a.alloc(Feat, 8);
            const tags = try a.alloc([2]u32, 8);
            const strs = try a.alloc([]const u8, 8);
            for (fs, tags, strs, 0..) |*f, *t, *s, i| {
                t.* = .{ 0, @intCast(i) };
                s.* = try std.fmt.allocPrint(a, "p{d}", .{i});
                f.* = .{ .kind = .polygon, .parts = &.{&square}, .tags = t };
                try names.add("{s}\"p{d}\":{{\"x\":0,\"y\":0,\"width\":{d},\"height\":{d},\"pixelRatio\":0.0625}}", .{ if (i == 0) "" else ",", i, side, side });
                try match.add("\"p{d}\",\"p{d}\",", .{ i, i });
            }
            try names.add("}}", .{});
            try match.add("\"\"]}}", .{});
            var sp = try sprites.Sprite.load(gpa, names.out.items, sheet);
            defer sp.deinit();
            const t = try tileOf(a, &.{.{ .keys = &.{"t"}, .strings = strs, .features = fs }});
            var style = try styles.parse(gpa, try styleOf(a, match.out.items));
            defer style.deinit();
            try drawWith(gpa, &style, try mvt.decode(a, t), .{}, &sp);
        }
    }.run },
    .{ .name = "style: numbers that are not numbers", .run = struct {
        fn run(a: Allocator, gpa: Allocator) !void {
            const t = try tileOf(a, &.{.{ .keys = &.{"t"}, .strings = &.{"-1"}, .features = &.{
                .{ .kind = .linestring, .parts = &.{&zigzag}, .tags = &.{ 0, 0 } },
                .{ .kind = .point, .parts = a_point.parts, .tags = &.{ 0, 0 } },
            } }});
            const nan = "[\"sqrt\",[\"to-number\",[\"get\",\"t\"]]]";
            inline for (.{ nan, "[\"/\",[\"to-number\",[\"get\",\"t\"]],0]", "1e999", "-1e999", "1e308", "1e-320", "[\"%\",[\"to-number\",[\"get\",\"t\"]],0]", "[\"sqrt\",-1]" }) |bad| {
                try drawLayer(a, gpa, "\"type\":\"line\",\"paint\":{\"line-width\":" ++ bad ++ ",\"line-opacity\":" ++ bad ++ ",\"line-dasharray\":[1," ++ "1e38" ++ "]},\"layout\":{\"line-sort-key\":" ++ bad ++ "}", t, .{});
                try drawLayer(a, gpa, "\"type\":\"line\",\"paint\":{\"line-width\":[\"interpolate\",[\"linear\"],[\"+\",[\"zoom\"],0],0,1,9," ++ bad ++ "]}", t, .{});
                try drawLayer(a, gpa, "\"type\":\"line\",\"paint\":{\"line-width\":[\"interpolate\",[\"linear\"],[\"zoom\"],0," ++ bad ++ ",9,1]}", t, .{});
                try drawLayer(a, gpa, "\"type\":\"line\",\"paint\":{\"line-width\":[\"interpolate\",[\"linear\"]," ++ bad ++ ",0,1,9,2]}", t, .{});
                try drawLayer(a, gpa, "\"type\":\"line\",\"paint\":{\"line-width\":[\"step\"," ++ bad ++ ",0,1,9]}", t, .{});
                try drawLayer(a, gpa, "\"type\":\"line\",\"paint\":{\"line-width\":[\"at\"," ++ bad ++ ",[\"literal\",[1,2]]]}", t, .{});
                try drawLayer(a, gpa, "\"type\":\"symbol\",\"layout\":{\"text-field\":[\"slice\",\"abc\"," ++ bad ++ "],\"text-size\":" ++ bad ++ ",\"text-max-width\":" ++ bad ++ ",\"icon-image\":\"ico\",\"icon-size\":" ++ bad ++ ",\"icon-rotate\":" ++ bad ++ ",\"symbol-sort-key\":" ++ bad ++ ",\"icon-allow-overlap\":true}", t, .{});
                try drawLayer(a, gpa, "\"type\":\"symbol\",\"layout\":{\"symbol-placement\":\"line\",\"symbol-spacing\":" ++ (if (comptime std.mem.indexOf(u8, bad, "get") != null) "0" else bad) ++ ",\"text-field\":\"a\"}", t, .{});
            }
        }
    }.run },
    .{ .name = "style: interpolate with one stop, at a number that is none", .run = struct {
        fn run(a: Allocator, gpa: Allocator) !void {
            const t = try tileOf(a, &.{.{ .features = &.{a_line} }});
            try drawLayer(a, gpa, "\"type\":\"line\",\"paint\":{\"line-width\":[\"interpolate\",[\"linear\"],[\"sqrt\",-1],0,1]}", t, .{});
            try drawLayer(a, gpa, "\"type\":\"line\",\"paint\":{\"line-width\":[\"interpolate\",[\"linear\"],[\"sqrt\",[\"-\",[\"to-number\",[\"id\"]]]],0,1]}", t, .{});
        }
    }.run },
    .{ .name = "style: a string that doubles 40 times", .run = struct {
        fn run(a: Allocator, gpa: Allocator) !void {
            const t = try tileOf(a, &.{.{ .keys = &.{"t"}, .strings = &.{"abcdefgh"}, .features = &.{ .{ .kind = .point, .parts = a_point.parts, .tags = &.{ 0, 0 } }, .{ .kind = .linestring, .parts = &.{&zigzag}, .tags = &.{ 0, 0 } } } }});
            const ways = [_][]const u8{
                "[\"concat\",[\"var\",\"v\"],[\"var\",\"v\"]]",
                "[\"join\",[\"semiliteral\",[[\"var\",\"v\"],[\"var\",\"v\"]]],\"\"]",
                "[\"to-string\",[\"semiliteral\",[[\"var\",\"v\"],[\"var\",\"v\"]]]]",
                "[\"semiliteral\",[[\"var\",\"v\"],[\"var\",\"v\"]]]",
            };
            for ([_][]const u8{ "\"abcdefgh\"", "[\"get\",\"t\"]" }) |first| for (ways) |way| {
                var s = Text{ .a = a };
                try s.add("[\"let\",\"v\",{s},", .{first});
                for (0..40) |_| try s.add("[\"let\",\"v\",{s},", .{way});
                try s.add("[\"to-string\",[\"var\",\"v\"]]", .{});
                for (0..41) |_| try s.add("]", .{});
                try drawLayer(a, gpa, try std.mem.concat(a, u8, &.{ "\"type\":\"symbol\",\"layout\":{\"text-field\":", s.out.items, "}" }), t, .{});
                try drawLayer(a, gpa, try std.mem.concat(a, u8, &.{ "\"type\":\"line\",\"filter\":[\"==\",", s.out.items, ",\"b\"]" }), t, .{});
            };
        }
    }.run },
    .{ .name = "style: 100 levels around one zoom", .run = struct {
        fn run(a: Allocator, gpa: Allocator) !void {
            const t = try tileOf(a, &.{.{ .features = &.{a_line} }});
            for ([_][2][]const u8{ .{ "[\"let\",\"v\",1,", "]" }, .{ "[\"coalesce\",", "]" } }) |way| {
                var s = Text{ .a = a };
                try s.add("\"type\":\"line\",\"paint\":{{\"line-width\":", .{});
                for (0..100) |_| try s.add("{s}", .{way[0]});
                try s.add("[\"step\",[\"zoom\"],1,2,3]", .{});
                for (0..100) |_| try s.add("{s}", .{way[1]});
                try s.add("}}", .{});
                try drawLayer(a, gpa, s.out.items, t, .{});
            }
        }
    }.run },
    .{ .name = "style: 100,000 arrays inside each other", .run = struct {
        fn run(a: Allocator, gpa: Allocator) !void {
            const deep = try a.alloc(u8, 100_000);
            @memset(deep, '[');
            try mustFail(styles.parse(gpa, deep));
            try mustFail(sprites.Sprite.load(gpa, deep, try seedPng(a)));
        }
    }.run },
    .{ .name = "style: within a polygon with an empty ring", .run = struct {
        fn run(a: Allocator, _: Allocator) !void {
            const geo = @import("style/geojson.zig");
            const ring = [_]geo.Point{ .{ 0, 0 }, .{ 0, 5 }, .{ 5, 5 }, .{ 5, 0 } };
            const inside = [_]geo.Point{ .{ 3, 3 }, .{ 4, 1 } };
            const p = [_]geo.Polygon{ .{ .rings = &.{ &ring, &.{} } }, .{ .rings = &.{} }, .{ .rings = &.{&.{}} } };
            const g = geo.Geometry{ .kind = .line, .parts = &.{ &inside, &.{} } };
            _ = try geo.within(a, g, &p);
            _ = geo.distance(g, .{ .polygons = &p, .lines = &.{&.{}} });
        }
    }.run },
    .{ .name = "style: 100,000 stops in one expression", .mb = 256, .run = struct {
        fn run(a: Allocator, gpa: Allocator) !void {
            const t = try tileOf(a, &.{.{ .features = &.{a_line} }});
            const heads = [_][]const u8{ "[\"interpolate\",[\"linear\"],[\"zoom\"]", "[\"step\",[\"zoom\"],1" };
            for (heads) |head| {
                var s = Text{ .a = a };
                try s.add("\"type\":\"line\",\"paint\":{{\"line-width\":{s}", .{head});
                for (0..100_000) |i| try s.add(",{d},1", .{i});
                try s.add("]}}", .{});
                try drawLayer(a, gpa, s.out.items, t, .{});
            }
        }
    }.run },
    .{ .name = "style: 100,000 labels in one match", .mb = 256, .run = struct {
        fn run(a: Allocator, gpa: Allocator) !void {
            const t = try tileOf(a, &.{.{ .features = &.{a_line} }});
            for ([_][]const u8{ "{d}", "\"{d}\"" }, 0..) |_, k| {
                var s = Text{ .a = a };
                try s.add("\"type\":\"line\",\"paint\":{{\"line-width\":[\"match\",[\"get\",\"a\"]", .{});
                for (0..100_000) |i| if (k == 0) try s.add(",{d},1", .{100_000 + i}) else try s.add(",\"{d}\",1", .{100_000 + i});
                try s.add(",2]}}", .{});
                try drawLayer(a, gpa, s.out.items, t, .{});
            }
        }
    }.run },
    .{ .name = "style: 100,000 names of properties", .mb = 256, .run = struct {
        fn run(a: Allocator, gpa: Allocator) !void {
            const t = try tileOf(a, &.{.{ .features = &.{a_line} }});
            var s = Text{ .a = a };
            try s.add("\"type\":\"line\",\"filter\":[\"any\"", .{});
            for (0..100_000) |i| try s.add(",[\"has\",\"{d}\"]", .{100_000 + i});
            try s.add("]", .{});
            try drawLayer(a, gpa, s.out.items, t, .{});
        }
    }.run },
    .{ .name = "style: 100,000 sprites and 100,000 variables", .mb = 384, .run = struct {
        fn run(a: Allocator, gpa: Allocator) !void {
            var s = Text{ .a = a };
            try s.add("{{\"version\":8,\"sources\":{{}},\"layers\":[],\"sprite\":[{{}}", .{});
            for (0..100_000) |i| try s.add(",{{\"id\":\"{d}\",\"url\":\"\"}}", .{100_000 + i});
            try s.add("]}}", .{});
            var st = try styles.parse(gpa, s.out.items);
            st.deinit();
            var v = Text{ .a = a };
            try v.add("\"type\":\"line\",\"filter\":[\"let\"", .{});
            for (0..100_000) |i| try v.add(",\"v{d}\",1", .{100_000 + i});
            try v.add(",[\"any\"", .{});
            for (0..100_000) |i| try v.add(",[\"==\",1,[\"var\",\"v{d}\"]]", .{100_000 + i});
            try v.add("]]", .{});
            const t = try tileOf(a, &.{.{ .features = &.{a_line} }});
            try drawLayer(a, gpa, v.out.items, t, .{});
        }
    }.run },
};

/// A square PNG of black pixels: 1 bit for each, and small as a file.
fn hugePng(a: Allocator, side: u32) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, "\x89PNG\r\n\x1a\n");
    var head: [13]u8 = @splat(0);
    std.mem.writeInt(u32, head[0..4], side, .big);
    std.mem.writeInt(u32, head[4..8], side, .big);
    head[8] = 1;
    head[9] = 3;
    try pngChunk(a, &out, "IHDR", &head);
    try pngChunk(a, &out, "PLTE", &.{ 0, 0, 0 });
    const rows = try a.alloc(u8, side * (1 + side / 8));
    defer a.free(rows);
    @memset(rows, 0);
    var z = try std.Io.Writer.Allocating.initCapacity(a, 1024);
    const work = try a.alloc(u8, std.compress.flate.max_window_len);
    var c = try std.compress.flate.Compress.init(&z.writer, work, .zlib, .default);
    try c.writer.writeAll(rows);
    try c.finish();
    try pngChunk(a, &out, "IDAT", z.written());
    try pngChunk(a, &out, "IEND", "");
    return out.items;
}

fn pngChunk(a: Allocator, out: *std.ArrayList(u8), kind: *const [4]u8, data: []const u8) !void {
    var n: [4]u8 = undefined;
    std.mem.writeInt(u32, &n, @intCast(data.len), .big);
    try out.appendSlice(a, &n);
    const from = out.items.len;
    try out.appendSlice(a, kind);
    try out.appendSlice(a, data);
    std.mem.writeInt(u32, &n, std.hash.Crc32.hash(out.items[from..]), .big);
    try out.appendSlice(a, &n);
}

// ---- random changes ------------------------------------------------------------

/// Change `seed` in one to four places, as a broken file or a stranger does.
fn mutate(a: Allocator, r: std.Random, seed: []const u8, text: bool) ![]u8 {
    var b: std.ArrayList(u8) = .empty;
    try b.appendSlice(a, seed);
    const odd = [_][]const u8{
        "\xff\xff\xff\xff\x0f", "\xff\xff\xff\xff\xff\xff\xff\xff\xff\x01", "\x80\x80\x80\x80\x08", "\x00", "\xff\xff\xff\xff", "\x7f\xff\xff\xff", "\x80",
    };
    const words = [_][]const u8{
        "1e999", "-1", "0", "null", "[]", "{}", "\"\"", "true", "1e-320", "4294967296", "[\"zoom\"]", "[\"get\",\"t\"]", "\"\\ud800\"", "\"\xff\"", "[\"sqrt\",-1]", "9007199254740993",
    };
    // Most changes keep the lengths and the brackets. A file that breaks at its
    // first length never comes to the code behind the reader.
    const rough = r.uintLessThan(u8, 6) == 0;
    for (0..r.intRangeAtMost(usize, 1, 3)) |_| {
        if (b.items.len == 0) break;
        const at = r.uintLessThan(usize, b.items.len);
        const n = @min(r.intRangeAtMost(usize, 1, 16), b.items.len - at);
        if (rough) switch (r.uintLessThan(u8, 4)) {
            0 => b.shrinkRetainingCapacity(at),
            1 => try b.replaceRange(a, at, n, ""),
            2 => {
                const part = try a.dupe(u8, b.items[at..][0..n]);
                try b.insertSlice(a, r.uintAtMost(usize, b.items.len), part);
            },
            else => for (b.items[at..][0..n]) |*c| {
                c.* = r.int(u8);
            },
        } else if (text) {
            // A word, or another value of the document, in the place of a value.
            const to = valueAt(b.items, at) orelse continue;
            const from = valueAt(b.items, r.uintLessThan(usize, b.items.len)) orelse continue;
            const new = if (r.boolean()) words[r.uintLessThan(usize, words.len)] else try a.dupe(u8, b.items[from[0]..from[1]]);
            try b.replaceRange(a, to[0], to[1] - to[0], new);
        } else switch (r.uintLessThan(u8, 4)) {
            0 => b.items[at] ^= @as(u8, 1) << r.int(u3),
            1 => b.items[at] = r.int(u8),
            2 => b.items[at] +%= if (r.boolean()) 1 else 255,
            else => {
                const o = odd[r.uintLessThan(usize, odd.len)];
                const m = @min(o.len, b.items.len - at);
                @memcpy(b.items[at..][0..m], o[0..m]);
            },
        }
    }
    return b.items;
}

/// The place of the JSON value that begins after `at`: from and to.
fn valueAt(s: []const u8, at: usize) ?[2]usize {
    var i = (std.mem.indexOfAnyPos(u8, s, at, ",[:") orelse return null) + 1;
    while (i < s.len and (s[i] == ' ' or s[i] == '\n')) i += 1;
    const from = i;
    var depth: usize = 0;
    var quoted = false;
    while (i < s.len) : (i += 1) {
        switch (s[i]) {
            '"' => quoted = !quoted,
            '[', '{' => if (!quoted) {
                depth += 1;
            },
            ',', ']', '}' => if (!quoted) {
                if (depth == 0) break;
                if (s[i] != ',') depth -= 1;
                if (depth == 0 and s[i] != ',') {
                    i += 1;
                    break;
                }
            },
            else => {},
        }
    }
    return if (i > from) .{ from, i } else null;
}

/// Repair the checksum of each chunk of a PNG, so that a change of its data
/// comes to the code behind the check.
fn fixPng(b: []u8) void {
    var at: usize = 8;
    while (at + 12 <= b.len) {
        const n = std.mem.readInt(u32, b[at..][0..4], .big);
        if (n > b.len - at - 12) return;
        std.mem.writeInt(u32, b[at + 8 + n ..][0..4], std.hash.Crc32.hash(b[at + 4 ..][0 .. 4 + n]), .big);
        at += 12 + n;
    }
}

/// The faults of a result that a reader gave. Each other error is its answer
/// to a broken input.
fn isFault(e: anyerror) bool {
    return switch (e) {
        error.TestExpectedEqual, error.IndexOutsideOfVertices, error.RangeOutsideOfScene, error.ZoomsUpsideDown, error.ZoomTooDeep => true,
        else => false,
    };
}

/// Change the seed of `kind` `rounds` times, and read each one. Gives how many
/// of them read well.
fn fuzz(gpa: Allocator, kind: Kind, seed: u64, rounds: usize, done: *std.atomic.Value(usize)) anyerror!usize {
    var keep = std.heap.ArenaAllocator.init(gpa);
    defer keep.deinit();
    const base = try seedOf(keep.allocator(), kind);
    var rng = std.Random.DefaultPrng.init(seed);
    const r = rng.random();
    var read: usize = 0;
    for (0..rounds) |i| {
        done.store(i, .monotonic);
        var lim = Limit{ .child = gpa, .cap = 256 << 20 };
        var arena = std.heap.ArenaAllocator.init(lim.allocator());
        const a = arena.allocator();
        const bytes = try mutate(a, r, base, kind == .style or kind == .sprite or kind == .sheet);
        if (kind == .png) fixPng(bytes);
        const end = take(a, lim.allocator(), kind, bytes);
        arena.deinit();
        if (end) |_| {
            read += 1;
        } else |e| {
            if (isFault(e)) return e;
        }
        if (lim.refused) return error.TooMuchMemory;
        if (lim.live != 0) return error.LeakedMemory;
    }
    return read;
}

/// Run one of `worst` under its limit of memory.
fn runWorst(gpa: Allocator, w: Worst, cap: usize) anyerror!usize {
    var lim = Limit{ .child = gpa, .cap = cap };
    var arena = std.heap.ArenaAllocator.init(lim.allocator());
    const end = w.run(arena.allocator(), lim.allocator());
    arena.deinit();
    try end;
    if (lim.refused) return error.TooMuchMemory;
    if (lim.live != 0) return error.LeakedMemory;
    return lim.peak;
}

// ---- the tests -----------------------------------------------------------------

/// The longest that one input, or 100 changes of one seed, may run. The
/// slowest one takes under a second in a debug build, so a slow machine has
/// room.
const case_ms = 15_000;

/// Stops the process when a case has no end. A test that waits for ever says
/// nothing about its input.
const Watch = struct {
    until: std.atomic.Value(i64) = .init(std.math.maxInt(i64)),
    stop: std.atomic.Value(bool) = .init(false),
    /// The input that runs, for the message.
    what: std.atomic.Value(usize) = .init(0),
    round: std.atomic.Value(usize) = .init(0),
    name: *const fn (usize) []const u8,

    fn begin(w: *Watch, what: usize) void {
        w.what.store(what, .monotonic);
        w.until.store(clock.ticksUs() + case_ms * 1000, .release);
    }

    fn loop(w: *Watch) void {
        while (!w.stop.load(.acquire)) {
            if (clock.ticksUs() > w.until.load(.acquire))
                std.debug.panic("{s}: no end after {d} ms, round {d}", .{ w.name(w.what.load(.monotonic)), case_ms, w.round.load(.monotonic) });
            sleepMs(20);
        }
    }
};

fn worstName(i: usize) []const u8 {
    return worst[i].name;
}

test "the worst inputs end, and stay in their memory" {
    var watch = Watch{ .name = worstName };
    const t = try std.Thread.spawn(.{}, Watch.loop, .{&watch});
    defer t.join();
    defer watch.stop.store(true, .release);
    for (worst, 0..) |w, i| {
        watch.begin(i);
        _ = runWorst(std.heap.c_allocator, w, w.mb << 20) catch |e| {
            std.debug.print("{s}: {t}\n", .{ w.name, e });
            return e;
        };
    }
}

fn kindName(i: usize) []const u8 {
    return @tagName(@as(Kind, @fromBackingInt(@intCast(i))));
}

test "the small true examples read" {
    for (std.enums.values(Kind)) |kind| {
        if (kind == .webp and !webp.have or kind == .png and !libpng.have) continue;
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        take(a, std.testing.allocator, kind, try seedOf(a, kind)) catch |e| {
            std.debug.print("{t}: {t}\n", .{ kind, e });
            return e;
        };
    }
}

test "random changes of true examples give a result or an error" {
    var watch = Watch{ .name = kindName };
    const t = try std.Thread.spawn(.{}, Watch.loop, .{&watch});
    defer t.join();
    defer watch.stop.store(true, .release);
    for (std.enums.values(Kind)) |kind| {
        if (kind == .webp and !webp.have or kind == .png and !libpng.have) continue;
        // A scene for each change is 100 times the work of a decoder alone.
        const seeds: u64 = switch (kind) {
            .mvt, .mlt, .sprite => 3,
            .style => 2,
            else => 20,
        };
        var read: usize = 0;
        for (0..seeds) |seed| {
            watch.begin(@backingInt(kind));
            read += fuzz(std.heap.c_allocator, kind, seed, 100, &watch.round) catch |e| {
                std.debug.print("{t}: seed {d}, round {d}: {t}\n", .{ kind, seed, watch.round.load(.monotonic), e });
                return e;
            };
        }
        // When all changes fail at the first byte, the test sees nothing.
        try std.testing.expect(read > 0);
    }
}
