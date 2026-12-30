//! Signs and names of a style from outside, through the whole way of a scene:
//! the JSON of the layer in, the vertices of the signs and letters out.

const std = @import("std");
const map = @import("map.zig");
const mvt = @import("source/mvt.zig");
const styles = @import("style/style.zig");
const sprites = @import("symbol/sprite.zig");
const glyphs = @import("symbol/glyphs.zig");
const coord = @import("source/coord.zig");
const types = @import("scene/types.zig");
const png = @import("util/png.zig");
const symbol = @import("layout/symbol.zig");

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectApprox = std.testing.expectApproxEqAbs;

/// Two images of 8 by 8 points, side by side in the sheet: `can` and `cone`.
/// They have a different place, so a vertex tells which one it draws.
const sprite_json =
    \\{"can": {"x": 0, "y": 0, "width": 8, "height": 8, "pixelRatio": 1},
    \\ "cone": {"x": 8, "y": 0, "width": 8, "height": 8, "pixelRatio": 1}}
;

/// The digits 0 to 9 and "m". Each one has 12 by 18 points of ink at 24
/// points for an em, stands on the baseline, and moves the pen by 15 points.
const sheet_json = blk: {
    var s: []const u8 = "{\"em_px\": 24, \"glyphs\": {";
    for ("0123456789m", 0..) |c, i| {
        s = s ++ (if (i == 0) "" else ", ") ++ std.fmt.comptimePrint("\"{d}\": [0, 0, 1, 1, 0, -0.75, 0.5, 0.75, 0.625]", .{c});
    }
    break :blk s ++ "}}";
};

/// With a `depth`, this number is the kind.
const Mark = struct { x: i32, y: i32, kind: []const u8 = "", depth: ?f64 = null };

const Drawn = struct {
    built: map.Built,

    fn signs(self: Drawn) []const types.Quad {
        return self.of(.symbol);
    }
    fn letters(self: Drawn) []const types.Quad {
        return self.of(.text);
    }
    fn of(self: Drawn, kind: anytype) []const types.Quad {
        for (self.built.ranges) |r| {
            if (r.kind == kind) return self.built.quads[r.first..][0..r.count];
        }
        return &.{};
    }
    fn letterColor(self: Drawn, i: usize) [4]u8 {
        for (self.built.ranges) |r| {
            if (r.kind == .text) return self.built.quad_paint[r.first + i * 6].color;
        }
        unreachable;
    }
};

const Edges = struct { x0: f32, y0: f32, x1: f32, y1: f32 };

/// The box of the quad `i` around its point.
fn edges(quads: []const types.Quad, i: usize) Edges {
    var e = Edges{ .x0 = 1e9, .y0 = 1e9, .x1 = -1e9, .y1 = -1e9 };
    for (quads[i * 6 ..][0..6]) |q| {
        e.x0 = @min(e.x0, q.ox);
        e.y0 = @min(e.y0, q.oy);
        e.x1 = @max(e.x1, q.ox);
        e.y1 = @max(e.y1, q.oy);
    }
    return e;
}

fn noteOf(a: std.mem.Allocator, layout: []const u8) ![]const styles.Diagnostic {
    const json = try std.mem.concat(a, u8, &.{
        \\{"version": 8, "sources": {"s": {"type": "vector", "tiles": ["a"]}},
        \\ "layers": [{"id": "l", "type": "symbol", "source": "s", "source-layer": "marks", "layout": {
        ,
        layout,
        "}}]}",
    });
    return (try styles.parse(a, json)).diagnostics;
}

/// Draws the points `marks` with the layout and paint of `body`.
fn draw(a: std.mem.Allocator, body: []const u8, marks: []const Mark) !Drawn {
    return drawKind(a, "symbol", body, marks);
}

/// Draws `marks` with a layer of the type `kind`. For "way" it is a symbol
/// layer, and each mark a line with a corner.
fn drawKind(a: std.mem.Allocator, kind: []const u8, body: []const u8, marks: []const Mark) !Drawn {
    return drawWith(a, false, kind, body, marks);
}

/// The same, with `Assets.old_layout` for `old`.
fn drawWith(a: std.mem.Allocator, old: bool, kind: []const u8, body: []const u8, marks: []const Mark) !Drawn {
    return drawSplit(a, old, kind, body, marks, marks.len);
}

/// The same, with the marks from `split` in the next tile to the east.
fn drawSplit(a: std.mem.Allocator, old: bool, kind: []const u8, body: []const u8, marks: []const Mark, split: usize) !Drawn {
    const px = try a.alloc(u8, 16 * 8 * 4);
    @memset(px, 255);
    const ink = try a.alloc(u8, 18 * 24 * 4);
    @memset(ink, 255);
    const sprite = try a.create(sprites.Sprite);
    sprite.* = try sprites.Sprite.load(a, sprite_json, try png.encode(a, px, 16, 8));
    const atlas = try a.create(glyphs.GlyphAtlas);
    atlas.* = try glyphs.GlyphAtlas.init(a, glyphs.default_width);
    try expectEqual(@as(usize, 11), try atlas.addSdfSheet(sheet_json, ink, 18, 24));

    const values = try a.alloc(mvt.Value, marks.len);
    const features = try a.alloc(mvt.Feature, marks.len);
    const way = std.mem.eql(u8, kind, "way");
    const line = way or std.mem.eql(u8, kind, "line");
    for (marks, 0..) |m, i| {
        values[i] = if (m.depth) |d| .{ .double = d } else .{ .string = m.kind };
        // A line goes 800 units to the east from its mark: 100 px.
        const pts = [_]mvt.Point{ .{ .x = m.x, .y = m.y }, .{ .x = m.x + 800, .y = m.y }, .{ .x = m.x + 800, .y = m.y + 400 } };
        features[i] = .{
            .geom_type = if (line) .linestring else .point,
            .parts = try a.dupe([]const mvt.Point, &.{try a.dupe(mvt.Point, pts[0..if (way) 3 else if (line) 2 else 1])}),
            .tags = try a.dupe(u32, &.{ 0, @intCast(i) }),
        };
    }
    var tiles: [2]mvt.Tile = undefined;
    for (&tiles, [_][]mvt.Feature{ features[0..split], features[split..] }) |*t, some| t.* = .{ .layers = try a.dupe(mvt.Layer, &.{.{
        .name = "marks",
        .keys = &.{"kind"},
        .values = values,
        .features = some,
    }}) };
    const json = try std.mem.concat(a, u8, &.{
        \\{"version": 8, "sources": {"s": {"type": "vector", "tiles": ["a"]}},
        \\ "layers": [{"id": "l", "source": "s", "source-layer": "marks", "type": "
        ,
        if (way) "symbol" else kind,
        "\", ",
        body,
        "}]}",
    });
    const style = try a.create(styles.Style);
    style.* = try styles.parse(a, json);
    for (style.diagnostics) |d| {
        std.debug.print("note of the style: {s}: {s}\n", .{ d.property, d.message });
        return error.StyleHasANote;
    }
    const id = coord.TileId{ .z = 10, .x = 300, .y = 400 };
    const rect = id.worldRect();
    return .{ .built = try map.buildScene(a, style, &.{ .{ .id = id, .tile = &tiles[0] }, .{ .id = .{ .z = id.z, .x = id.x + 1, .y = id.y }, .tile = &tiles[1] } }, .{
        .zoom = 10,
        .origin = .{ .x = rect.x0, .y = rect.y0 },
    }, .{ .sprite = sprite, .glyph_atlas = atlas, .old_layout = old }) };
}

const one = [_]Mark{.{ .x = 1000, .y = 1000, .kind = "can" }};

test "a sign draws the image that an expression names" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const d = try draw(a,
        \\"layout": {"icon-image": ["image", ["get", "kind"]]}
    , &.{ .{ .x = 1000, .y = 1000, .kind = "can" }, .{ .x = 3000, .y = 1000, .kind = "cone" } });
    try expectEqual(@as(usize, 12), d.signs().len);
    try expectEqual(@as(f32, 0), d.signs()[0].u);
    try expectEqual(@as(f32, 0.5), d.signs()[6].u);

    // In a branch, beside a plain name.
    const b = try draw(a,
        \\"layout": {"icon-image": ["match", ["get", "kind"], "can", ["image", "cone"], "can"]}
    , &one);
    try expectEqual(@as(f32, 0.5), b.signs()[0].u);
}

test "a sign takes the first image of a list that the sprite has" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const d = try draw(a,
        \\"layout": {"icon-image": ["coalesce", ["image", "none"], ["image", "cone"], ["image", "can"]]}
    , &one);
    try expectEqual(@as(usize, 6), d.signs().len);
    try expectEqual(@as(f32, 0.5), d.signs()[0].u);

    // With none of them at hand, the host learns the name of the first one.
    const n = try draw(a,
        \\"layout": {"icon-image": ["coalesce", ["image", "no"], ["image", "none"]]}
    , &one);
    try expectEqual(@as(usize, 0), n.signs().len);
    try expectEqual(@as(usize, 1), n.built.missing_images.len);
    try std.testing.expectEqualStrings("no", n.built.missing_images[0]);
}

test "a formatted name draws each part with its own size, height, and color" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const plain = try draw(a,
        \\"layout": {"text-field": "48", "text-size": 20}
    , &one);
    const whole = try draw(a,
        \\"layout": {"text-field": ["format", "4", "8"], "text-size": 20}
    , &one);
    try expectEqual(@as(usize, 12), plain.letters().len);
    try std.testing.expectEqualSlices(types.Quad, plain.letters(), whole.letters());

    const d = try draw(a,
        \\"layout": {"text-field": ["format", "4", {}, "8", {"font-scale": 0.5, "text-color": "#ff0000"}],
        \\           "text-size": 20, "text-anchor": "left"},
        \\"paint": {"text-color": "#00ff00"}
    , &one);
    const big = edges(d.letters(), 0);
    const small = edges(d.letters(), 1);
    try expectApprox((big.y1 - big.y0) * 0.5, small.y1 - small.y0, 1e-3);
    // The pen went on by the whole width of the first digit: 15 of 24 points, at 20 px.
    // The cell of the letter has a border, and it is half as wide here.
    const border = 3.0 * 20.0 / 24.0;
    try expectApprox(@as(f32, 12.5), (small.x0 + border * 0.5) - (big.x0 + border), 1e-3);
    // Both stand on one baseline.
    try expectApprox(big.y1 - border, small.y1 - border * 0.5, 1e-3);
    try expectEqual([4]u8{ 0, 255, 0, 255 }, d.letterColor(0));
    try expectEqual([4]u8{ 255, 0, 0, 255 }, d.letterColor(1));

    const top = try draw(a,
        \\"layout": {"text-field": ["format", "4", {}, "8", {"font-scale": 0.5, "vertical-align": "top"}],
        \\           "text-size": 20, "text-anchor": "left"}
    , &one);
    try expect(edges(top.letters(), 1).y1 < small.y1 - 6);
}

test "a line of a formatted name is as high as its largest part" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const d = try draw(a,
        \\"layout": {"text-field": ["format", "4", {}, "\n", {}, "8", {"font-scale": 0.5}],
        \\           "text-size": 20, "text-anchor": "top"}
    , &one);
    // The second line has the small digit alone. The lines are 24 px and 12 px
    // high, with the digits in their middle: 18 px less half of 7.2 px apart.
    const border = 3.0 * 20.0 / 24.0;
    const first = edges(d.letters(), 0).y1 - border;
    try expectApprox(@as(f32, 14.4), edges(d.letters(), 1).y1 - border * 0.5 - first, 1e-3);
}

test "a style learns that an image inside a formatted name does not draw" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    try expectEqual(@as(usize, 1), (try noteOf(a,
        \\"text-field": ["format", "4", {}, ["image", "can"], {}]
    )).len);
    try expectEqual(@as(usize, 0), (try noteOf(a,
        \\"text-field": ["format", "4", {}], "icon-image": ["image", "can"]
    )).len);
}

test "an expression that names an image gives its name to a tap" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const query = @import("query.zig");

    var style = try styles.parse(a,
        \\{"version": 8, "sources": {"s": {"type": "vector", "tiles": ["a"]}},
        \\ "layers": [{"id": "l", "type": "symbol", "source": "s", "source-layer": "marks", "layout":
        \\  {"icon-image": ["coalesce", ["image", "can"], ["image", "cone"]], "text-field": ["format", "4", {}, "8", {"font-scale": 0.5}]}}]}
    );
    const tile = mvt.Tile{ .layers = &.{.{ .name = "marks", .features = &.{.{ .geom_type = .point, .parts = &.{&.{.{ .x = 2048, .y = 2048 }}} }} }} };
    const id = coord.TileId{ .z = 0, .x = 0, .y = 0 };
    const hits = try query.run(a, &style, &.{.{ .id = id, .tile = &tile, .source = "s" }}, 0, 0, 0, .{});
    try expectEqual(@as(usize, 1), hits.len);
    try std.testing.expectEqualStrings("can", hits[0].get("icon-image").?.string);
    try std.testing.expectEqualStrings("48", hits[0].get("text-field").?.string);
}

test "a depth keeps its small low digit when the letters have none" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // Four and eight tenths: a normal 4 and a low 8.
    const d = try draw(a,
        \\"layout": {"text-field": "4\u2088", "text-size": 20, "text-anchor": "left"}
    , &one);
    try expectEqual(@as(usize, 12), d.letters().len);
    try expectEqual(@as(usize, 0), d.built.missing_glyphs.len);
    const big = edges(d.letters(), 0);
    const low = edges(d.letters(), 1);
    try expectApprox((big.y1 - big.y0) * 0.6, low.y1 - low.y0, 1e-3);
    // It begins where the pen of the 4 ends, and hangs below the baseline.
    const border = 3.0 * 20.0 / 24.0;
    try expectApprox(@as(f32, 12.5), (low.x0 + border * 0.6) - (big.x0 + border), 1e-3);
    try expectApprox(@as(f32, 2.8), (low.y1 - border * 0.6) - (big.y1 - border), 1e-3);

    // A small high digit stands above it.
    const h = try draw(a,
        \\"layout": {"text-field": "4\u2074\u00b2", "text-size": 20, "text-anchor": "left"}
    , &one);
    try expectEqual(@as(usize, 18), h.letters().len);
    try expect(edges(h.letters(), 1).y1 < edges(h.letters(), 0).y1 - 5);

    // A letter that nobody can make is still asked for.
    const x = try draw(a,
        \\"layout": {"text-field": "4\u2099"}
    , &one);
    try expectEqual(@as(usize, 1), x.built.missing_glyphs.len);
}

/// Two signs whose boxes overlap: 8 px each, 4 px apart at zoom 10, where a
/// tile of 4096 units has 512 px.
const near = [_]Mark{ .{ .x = 1000, .y = 1000, .kind = "can" }, .{ .x = 1032, .y = 1000, .kind = "cone" } };

test "icon-overlap decides if signs may lie over each other" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const image = "\"layout\": {\"icon-image\": [\"get\", \"kind\"], ";

    try expectEqual(@as(usize, 6), (try draw(a, image ++ "\"icon-size\": 1}", &near)).signs().len);
    try expectEqual(@as(usize, 6), (try draw(a, image ++ "\"icon-overlap\": \"never\"}", &near)).signs().len);
    try expectEqual(@as(usize, 12), (try draw(a, image ++ "\"icon-overlap\": \"always\"}", &near)).signs().len);
    try expectEqual(@as(usize, 12), (try draw(a, image ++ "\"icon-overlap\": \"cooperative\"}", &near)).signs().len);
    // The older property holds only while the new one is not there.
    try expectEqual(@as(usize, 12), (try draw(a, image ++ "\"icon-allow-overlap\": true}", &near)).signs().len);
    try expectEqual(@as(usize, 6), (try draw(a, image ++ "\"icon-overlap\": \"never\", \"icon-allow-overlap\": true}", &near)).signs().len);
}

test "a sign stands on its foot where icon-anchor and icon-offset put it" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const foot = edges((try draw(a,
        \\"layout": {"icon-image": "can", "icon-anchor": "bottom"}
    , &one)).signs(), 0);
    try expectEqual(Edges{ .x0 = -4, .y0 = -8, .x1 = 4, .y1 = 0 }, foot);

    // The offset is in px of the image, so the size scales it.
    const off = edges((try draw(a,
        \\"layout": {"icon-image": "can", "icon-size": 2, "icon-offset": [3, -5]}
    , &one)).signs(), 0);
    try expectEqual(Edges{ .x0 = -2, .y0 = -18, .x1 = 14, .y1 = -2 }, off);

    // Turned by a quarter, the sign goes around its point.
    const turned = edges((try draw(a,
        \\"layout": {"icon-image": "can", "icon-anchor": "bottom", "icon-rotate": 90}
    , &one)).signs(), 0);
    try expectApprox(@as(f32, 0), turned.x0, 1e-3);
    try expectApprox(@as(f32, 8), turned.x1, 1e-3);
}

test "two signs of one point that stand apart both draw" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const both = [_]Mark{ .{ .x = 1000, .y = 1000, .kind = "can" }, .{ .x = 1000, .y = 1000, .kind = "cone" } };

    // One stands above the point and one is turned to its right.
    const d = try draw(a,
        \\"layout": {"icon-image": ["get", "kind"], "icon-anchor": "bottom", "icon-offset": [0, -5], "icon-padding": 0,
        \\           "icon-rotate": ["match", ["get", "kind"], "cone", 90, 0]}
    , &both);
    try expectEqual(@as(usize, 12), d.signs().len);
}

test "a sign stands in the middle of a line that turns" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const d = try drawKind(arena.allocator(), "way",
        \\"layout": {"symbol-placement": "line-center", "icon-image": "can"}
    , &one);
    try expectEqual(@as(usize, 6), d.signs().len);
    // A name has letters that would bend there, so it does not draw.
    const name = try drawKind(arena.allocator(), "way",
        \\"layout": {"symbol-placement": "line-center", "text-field": "4"}
    , &one);
    try expectEqual(@as(usize, 0), name.letters().len);
}

test "signs and names take their opacity" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const d = try draw(a,
        \\"layout": {"icon-image": "can", "icon-overlap": "always", "text-field": "4", "text-overlap": "always"},
        \\"paint": {"icon-opacity": 0.4, "text-opacity": 0.5, "text-color": "rgba(255, 0, 0, 0.5)"}
    , &one);
    try expectEqual([4]u8{ 255, 0, 0, 64 }, d.letterColor(0));
    for (d.built.ranges) |r| if (r.kind == .symbol) {
        try expectEqual([4]u8{ 255, 255, 255, 102 }, d.built.quad_paint[r.first].color);
    };
}

test "a name draws beside its own sign, also where their boxes touch" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const d = try draw(a,
        \\"layout": {"icon-image": "can", "text-field": "4"}
    , &one);
    try expectEqual(@as(usize, 6), d.signs().len);
    try expectEqual(@as(usize, 6), d.letters().len);
    // The sign of another place still keeps the name away.
    const two = try draw(a,
        \\"layout": {"icon-image": ["case", ["==", ["get", "kind"], "can"], "can", ""],
        \\           "text-field": ["case", ["==", ["get", "kind"], "can"], "", "4"]}
    , &near);
    try expectEqual(@as(usize, 6), two.signs().len);
    try expectEqual(@as(usize, 0), two.letters().len);
}

test "a name goes to the first free side of its point" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // The second point is 20 px to the right of the first one.
    const row = [_]Mark{ .{ .x = 1160, .y = 1000, .kind = "can" }, .{ .x = 1000, .y = 1000 } };

    const d = try draw(a,
        \\"layout": {"text-field": "48", "text-size": 24, "text-overlap": "never",
        \\           "text-variable-anchor": ["left", "right"], "text-radial-offset": 0.5}
    , &row);
    try expectEqual(@as(usize, 24), d.letters().len);
    try expect(edges(d.letters(), 0).x0 > 0);
    try expect(edges(d.letters(), 3).x1 < 0);

    // With the offset of each side, and by a feature.
    const o = try draw(a,
        \\"layout": {"text-field": "48", "text-size": 24,
        \\           "text-variable-anchor-offset": ["case", ["==", ["get", "kind"], "can"],
        \\             ["literal", ["left", [1, 0]]], ["literal", ["left", [1, 0], "right", [-2, 0]]]]}
    , &row);
    try expectEqual(@as(usize, 24), o.letters().len);
    // One em is 24 px, and the cell of a letter begins 3 px before its ink.
    try expectApprox(@as(f32, 21), edges(o.letters(), 0).x0, 1e-3);
    try expectApprox(@as(f32, -48 - 30 - 3), edges(o.letters(), 2).x0, 1e-3);
}

test "the places of a name change with the zoom" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const d = try draw(a,
        \\"layout": {"text-field": "4", "text-size": 24, "text-variable-anchor-offset":
        \\  ["interpolate", ["linear"], ["zoom"], 0, ["literal", ["left", [0, 0], "right", [0, 0]]],
        \\                                      20, ["literal", ["left", [5, 0], "right", [-5, 0]]]]}
    , &one);
    try expectApprox(@as(f32, @floatCast(10.0 / 20.0 * 5 * 24 - 3)), edges(d.letters(), 0).x0, 1e-3);
    // Two ends with other places have no middle, so the name stays on its point.
    const other = try draw(a,
        \\"layout": {"text-field": "4", "text-size": 24, "text-variable-anchor-offset":
        \\  ["interpolate", ["linear"], ["zoom"], 0, ["literal", ["left", [0, 0]]], 20, ["literal", ["top", [5, 0]]]]}
    , &one);
    try expectApprox(@as(f32, 0), edges(other.letters(), 0).x0 + edges(other.letters(), 0).x1 + 3, 1e-3);
}

test "a name has the size of the style, whatever size its sheet has" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const ink = try a.alloc(u8, 32 * 32 * 4);
    @memset(ink, 255);
    // One digit as wide as the em and as high, at 32 px for the em.
    var atlas = try glyphs.GlyphAtlas.init(a, glyphs.default_width);
    _ = try atlas.addSdfSheet(
        \\{"em_px": 32, "glyphs": {"52": [0, 0, 1, 1, 0, -1, 1, 1, 1]}}
    , ink, 32, 32);
    for ([_]bool{ false, true }, [_]f32{ 40, 40.0 * 32.0 / 24.0 }) |old, want| {
        var quads: std.ArrayList(types.Quad) = .empty;
        const box = (try symbol.layoutText(a, "44", &atlas, .{ .size_px = 40, .anchor = .left, .old = old }, .{ .x = 0, .y = 0 }, &quads, null)).?;
        try expectApprox(want * 2, box.x1 - box.x0, 1e-3);
        try expectApprox(want, edges(quads.items, 0).x1 - edges(quads.items, 0).x0, 1e-3);
    }
}

test "a thin space that the letters do not have stays thin" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const thin = try draw(a,
        \\"layout": {"text-field": "4\u200a8", "text-size": 24, "text-anchor": "left"}
    , &one);
    // The digit moves the pen by 15 px, and the space by a tenth of 24 px.
    try expectApprox(@as(f32, 15 + 2.4), edges(thin.letters(), 1).x0 - edges(thin.letters(), 0).x0, 1e-3);
    try expectEqual(@as(usize, 0), thin.built.missing_glyphs.len);
}

test "text-justify and text-line-height put the lines of a name" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const Case = struct { layout: []const u8, second: f32 };
    // Two digits over one: 30 px and 15 px wide.
    for ([_]Case{
        .{ .layout = "\"text-anchor\": \"left\"", .second = 0 },
        .{ .layout = "\"text-anchor\": \"left\", \"text-justify\": \"center\"", .second = 7.5 },
        .{ .layout = "\"text-anchor\": \"left\", \"text-justify\": \"right\"", .second = 15 },
        .{ .layout = "\"text-anchor\": \"right\", \"text-justify\": \"left\"", .second = 0 },
        .{ .layout = "\"text-justify\": \"auto\"", .second = 7.5 },
    }) |c| {
        const body = try std.mem.concat(a, u8, &.{ "\"layout\": {\"text-field\": \"48\\n4\", \"text-size\": 24, \"text-line-height\": 2.5, ", c.layout, "}" });
        const d = try draw(a, body, &one);
        try expectApprox(c.second, edges(d.letters(), 2).x0 - edges(d.letters(), 0).x0, 1e-3);
        try expectApprox(@as(f32, 60), edges(d.letters(), 2).y0 - edges(d.letters(), 0).y0, 1e-3);
    }
}

test "icon-padding keeps signs apart, and icon-optional keeps a name with no sign" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // The signs are 8 px wide, and 10 px stand between their points.
    const row = [_]Mark{ .{ .x = 1000, .y = 1000 }, .{ .x = 1080, .y = 1000 } };
    const Case = struct { padding: []const u8, signs: usize };
    for ([_]Case{
        .{ .padding = "", .signs = 1 },
        .{ .padding = ", \"icon-padding\": 0", .signs = 2 },
        .{ .padding = ", \"icon-padding\": [30, 0.5]", .signs = 2 },
        .{ .padding = ", \"icon-padding\": [0, 3, 0, 0]", .signs = 1 },
    }) |c| {
        const d = try draw(a, try std.mem.concat(a, u8, &.{ "\"layout\": {\"icon-image\": \"can\"", c.padding, "}" }), &row);
        try expectEqual(c.signs * 6, d.signs().len);
    }
    const with = try draw(a,
        \\"layout": {"icon-image": "can", "text-field": "4", "text-overlap": "always"}
    , &row);
    try expectEqual(@as(usize, 6), with.signs().len);
    try expectEqual(@as(usize, 6), with.letters().len);
    const alone = try draw(a,
        \\"layout": {"icon-image": "can", "icon-optional": true, "text-field": "4", "text-overlap": "always"}
    , &row);
    try expectEqual(@as(usize, 6), alone.signs().len);
    try expectEqual(@as(usize, 12), alone.letters().len);
}

test "text-padding keeps the next name further away" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // 40 px apart; each name is 30 px wide.
    const row = [_]Mark{ .{ .x = 1000, .y = 1000 }, .{ .x = 1320, .y = 1000 } };
    const name = "\"layout\": {\"text-size\": 24, \"text-field\": \"48\"";

    try expectEqual(@as(usize, 24), (try draw(a, name ++ "}", &row)).letters().len);
    try expectEqual(@as(usize, 24), (try draw(a, name ++ ", \"text-padding\": 4}", &row)).letters().len);
    try expectEqual(@as(usize, 12), (try draw(a, name ++ ", \"text-padding\": 6}", &row)).letters().len);

    // 33 px apart: with no value it is 2 px, and in the old layout none.
    const close = [_]Mark{ .{ .x = 1000, .y = 1000 }, .{ .x = 1264, .y = 1000 } };
    try expectEqual(@as(usize, 12), (try draw(a, name ++ "}", &close)).letters().len);
    try expectEqual(@as(usize, 24), (try drawWith(a, true, "symbol", name ++ "}", &close)).letters().len);
}

test "text-letter-spacing and text-transform change the letters" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const d = try draw(a,
        \\"layout": {"text-size": 24, "text-field": "48", "text-letter-spacing": 0.25}
    , &one);
    try expectApprox(@as(f32, 15 + 6), edges(d.letters(), 1).x0 - edges(d.letters(), 0).x0, 1e-3);

    const m = try draw(a,
        \\"layout": {"text-field": "M", "text-transform": "lowercase"}
    , &one);
    try expectEqual(@as(usize, 6), m.letters().len);

    var word = "s\u{e3}o \u{17c}\u{f3}\u{142}w \u{431} \u{3b2} \u{df}\u{f7}\u{ff} \u{20ac}".*;
    @import("layout/symbol.zig").changeCase(&word, true);
    try std.testing.expectEqualStrings("S\u{c3}O \u{17b}\u{d3}\u{141}W \u{411} \u{392} \u{df}\u{f7}\u{ff} \u{20ac}", &word);
    @import("layout/symbol.zig").changeCase(&word, false);
    try std.testing.expectEqualStrings("s\u{e3}o \u{17c}\u{f3}\u{142}w \u{431} \u{3b2} \u{df}\u{f7}\u{ff} \u{20ac}", &word);
}

/// The reach of the triangles of `color` around their point, px.
fn reach(b: map.Built, color: [4]u8) struct { least: f32, most: f32, count: usize } {
    var least: f32 = 1e9;
    var most: f32 = 0;
    var count: usize = 0;
    for (b.vertices, b.paint) |v, p| {
        if (!std.mem.eql(u8, &p.color, &color)) continue;
        least = @min(least, std.math.hypot(v.ox, v.oy));
        most = @max(most, std.math.hypot(v.ox, v.oy));
        count += 1;
    }
    return .{ .least = least, .most = most, .count = count };
}

test "a circle layer draws a disc and its stroke on each point" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const d = try drawKind(a, "circle",
        \\"paint": {"circle-radius": ["match", ["get", "kind"], "can", 6, 3], "circle-color": "#ff0000", "circle-opacity": 0.4,
        \\          "circle-stroke-width": 2, "circle-stroke-color": "#0000ff"}
    , &one);
    const disc = reach(d.built, .{ 255, 0, 0, 102 });
    try expectApprox(@as(f32, 6), disc.most, 1e-3);
    try expectApprox(@as(f32, 0), disc.least, 1e-3);
    const ring = reach(d.built, .{ 0, 0, 255, 255 });
    try expectApprox(@as(f32, 6), ring.least, 1e-3);
    try expectApprox(@as(f32, 8), ring.most, 1e-3);
    try expectEqual(d.built.vertices.len, disc.count + ring.count);
    try expectEqual(d.built.vertices.len, d.built.paint.len);
    try expectEqual(@as(usize, 1), d.built.ranges.len);
    // The point is its place, and the edge of the tile cuts nothing off.
    for (d.built.vertices) |v| try expectEqual(d.built.vertices[0].x, v.x);
    try std.testing.expectEqualSlices(f32, &types.CLIP_NONE, &d.built.ranges[0].clip);

    // The point of a neighbor draws from the tile of the neighbor alone.
    const out = try drawKind(a, "circle", "\"paint\": {}", &.{ .{ .x = -8, .y = 1000 }, .{ .x = 4096, .y = 1000 }, .{ .x = 0, .y = 1000 } });
    const in = try drawKind(a, "circle", "\"paint\": {}", &one);
    try expectEqual(in.built.vertices.len, out.built.vertices.len);
}

test "a line with a pattern draws its image, and no plain line" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const d = try drawKind(a, "line",
        \\"paint": {"line-pattern": ["image", ["get", "kind"]], "line-width": 10, "line-opacity": 0.4}
    , &.{.{ .x = 1000, .y = 1000, .kind = "cone" }});
    try expectEqual(@as(usize, 0), d.built.vertices.len);
    // The image is square, so 100 px have ten pieces of 10 px, and each has three quads.
    const pieces = d.of(.line);
    try expectEqual(@as(usize, 180), pieces.len);
    for (pieces) |q| try expect(q.u > 0.5 and q.u < 1);
    for (d.built.quad_paint) |p| try expectEqual([4]u8{ 255, 255, 255, 102 }, p.color);
    try expectEqual(types.Atlas.sprite, d.built.ranges[0].atlas);

    // Without the image nothing draws, and the host learns its name.
    const n = try drawKind(a, "line", "\"paint\": {\"line-pattern\": \"teeth\"}", &one);
    try expectEqual(@as(usize, 0), n.built.ranges.len);
    try std.testing.expectEqualStrings("teeth", n.built.missing_images[0]);
}

test "a line that lets light through has no piece over another" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const full = try drawKind(a, "line", "\"paint\": {\"line-width\": 8}", &one);
    try expect(full.built.paint_spans[0].solid);
    for ([_][]const u8{ "0.5", "[\"interpolate\", [\"linear\"], [\"zoom\"], 0, 1, 20, 1]" }) |opacity| {
        const pale = try drawKind(a, "line", try std.fmt.allocPrint(a, "\"paint\": {{\"line-width\": 8, \"line-opacity\": {s}}}", .{opacity}), &one);
        try expect(!pale.built.paint_spans[0].solid);
        // Two bands, one at each side of the way
        try expectEqual(2 * full.built.indices.len, pale.built.indices.len);
    }
    const thin = try drawKind(a, "line", "\"paint\": {\"line-width\": 0.5}", &one);
    try expectEqual(full.built.indices.len, thin.built.indices.len);
}

test "a line lies beside its way, has a gap, soft edges, and a place of its own" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const d = try drawKind(a, "line",
        \\"layout": {"line-round-limit": 1.5},
        \\"paint": {"line-width": 4, "line-offset": 10, "line-gap-width": 6, "line-blur": 1,
        \\          "line-translate": [12, -24], "line-translate-anchor": "viewport"}
    , &one);
    try expectEqual(@as(usize, 0), d.built.eval_errors);
    var least: f32 = 1e9;
    var most: f32 = -1e9;
    for (d.built.vertices) |v| {
        const r = std.math.hypot(v.ox, v.oy);
        least = @min(least, r);
        most = @max(most, r);
        // Nothing is left at the four edges of the two lines.
        const at_edge = for ([_]f32{ 3, 7, 13, 17 }) |e| {
            if (@abs(r - e) < 1e-3) break true;
        } else false;
        try expectEqual(@as(u8, if (at_edge) 255 else 0), v.fade_q);
    }
    try expectApprox(@as(f32, 3), least, 1e-3);
    try expectApprox(@as(f32, 17), most, 1e-3);
    try expectEqual([2]f32{ 12, -24 }, d.built.ranges[0].shift);
    try expect(d.built.ranges[0].flags & types.Range.FLAG_SHIFT_SCREEN != 0);
    try expect(d.built.ranges[0].flags & types.Range.FLAG_OPAQUE == 0);

    // The gap follows the zoom between two builds.
    const z = try drawKind(a, "line",
        \\"paint": {"line-width": 2, "line-gap-width": ["interpolate", ["exponential", 2], ["zoom"], 0, 1, 20, 1048576]}
    , &one);
    try expect(z.built.width_zoom);
    for (z.built.vertices) |v| try expect(v.wscale_q > types.WSCALE_FLAT);

    // Half a pixel is a pixel that is half as strong.
    const t = try drawKind(a, "line", "\"paint\": {\"line-width\": 0.5}", &one);
    var side: f32 = 0;
    for (t.built.vertices) |v| {
        side = @max(side, std.math.hypot(v.ox, v.oy));
        try expectEqual(@as(u8, 128), v.fade_q);
    }
    try expectApprox(@as(f32, 0.5), side, 1e-3);
}

test "a line with a pattern that cannot be read does not draw as a plain line" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const style = try styles.parse(arena.allocator(),
        \\{"version": 8, "sources": {}, "layers": [{"id": "l", "type": "line", "source": "s", "paint": {"line-pattern": ["nonsense", 1]}}]}
    );
    try expectEqual(@as(usize, 0), style.layers.len);
    try expect(style.diagnostics.len > 0);
}

/// Two layers on the same points: the layout of the lower and the upper one.
fn pair(comptime low: []const u8, comptime up: []const u8) []const u8 {
    return "\"layout\": {" ++ low ++ "}}, {\"id\": \"up\", \"type\": \"symbol\", \"source\": \"s\", \"source-layer\": \"marks\", \"layout\": {" ++ up ++ "}";
}

test "the topmost layer gets its space first" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // Only one of the two names has room: the upper one, with two letters.
    const names = pair("\"text-field\": \"4\"", "\"text-field\": \"48\"");
    try expectEqual(@as(usize, 12), (try draw(a, names, &one)).letters().len);
    // The old layout does the same: the height of a bridge is in the topmost layer
    // of a chart, and the name of a fog signal is in a lower one.
    const old = try drawWith(a, true, "symbol", names, &one);
    try expectEqual(@as(usize, 12), old.letters().len);

    // A name gets its room before a sign under it, which goes...
    const d = try draw(a, pair("\"icon-image\": \"can\"", "\"text-field\": \"48\""), &one);
    try expectEqual(@as(usize, 0), d.signs().len);
    try expectEqual(@as(usize, 12), d.letters().len);

    // ...or draws anyway, when it may overlap, and still under the name.
    const both = try draw(a, pair("\"icon-image\": \"can\", \"icon-overlap\": \"always\"", "\"text-field\": \"48\""), &one);
    try expectEqual(@as(usize, 2), both.built.ranges.len);
    try expectEqual(types.Kind.symbol, both.built.ranges[0].kind);
    try expectEqual(types.Kind.text, both.built.ranges[1].kind);
    try expect(both.signs()[0].depth > both.letters()[0].depth);
}

test "the lower sort key gets its space first, also in the next tile" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const body = "\"layout\": {\"text-field\": [\"to-string\", [\"get\", \"kind\"]], \"symbol-sort-key\": [\"get\", \"kind\"]}";
    // Two places 11 px apart, with the edge of the tiles between them, and one far away.
    const west = Mark{ .x = 4050, .y = 1000 };
    const east = Mark{ .x = 40, .y = 1000 };
    const at = [_]f64{ 4050, 4096 + 40 };
    for ([_][2]f64{ .{ 17, 55 }, .{ 55, 17 } }, 0..) |heights, low| {
        for ([_]bool{ false, true }) |old| {
            var marks = [_]Mark{ .{ .x = 1000, .y = 3000, .depth = 30 }, west, east };
            marks[1].depth = heights[0];
            marks[2].depth = heights[1];
            const d = try drawSplit(a, old, "symbol", body, &marks, 2);
            // The low one, and the far one after it, in one range.
            try expectEqual(@as(usize, 24), d.letters().len);
            try expectEqual(@as(usize, 1), d.built.ranges.len);
            const unit = 1.0 / (1024.0 * 4096.0);
            try expectApprox(@as(f32, @floatCast(at[low] * unit)), d.letters()[0].x, 1e-7);
            try expectApprox(@as(f32, @floatCast(1000 * unit)), d.letters()[12].x, 1e-7);
        }
    }
}

test "names that may overlap leave the rule of the signs as it is" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const body = "\"layout\": {\"icon-image\": \"can\", \"text-allow-overlap\": true}";
    try expectEqual(@as(usize, 6), (try draw(a, body, &near)).signs().len);
    try expectEqual(@as(usize, 12), (try drawWith(a, true, "symbol", body, &near)).signs().len);
}

test "a name in braces is the value of the feature" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const number = [_]Mark{.{ .x = 1000, .y = 1000, .kind = "48" }};

    try expectEqual(@as(usize, 12), (try draw(a, "\"layout\": {\"text-field\": \"{kind}\"}", &number)).letters().len);
    // No value is no letter, and a brace that does not close is a brace.
    try expectEqual(@as(usize, 6), (try draw(a, "\"layout\": {\"text-field\": \"1{none}\"}", &number)).letters().len);
    try expectEqual(@as(usize, 6), (try draw(a, "\"layout\": {\"text-field\": \"1{\"}", &number)).letters().len);
    try expectEqual(@as(usize, 6), (try draw(a, "\"layout\": {\"icon-image\": \"{kind}\"}", &one)).signs().len);
    // A number of the data is a text too.
    const depth = [_]Mark{.{ .x = 1000, .y = 1000, .depth = 48 }};
    try expectEqual(@as(usize, 12), (try draw(a, "\"layout\": {\"text-field\": [\"get\", \"kind\"]}", &depth)).letters().len);
    try expectEqual(@as(usize, 12), (try draw(a, "\"layout\": {\"text-field\": \"{kind}\"}", &depth)).letters().len);
    // An expression is not the old form.
    const built = try draw(a, "\"layout\": {\"text-field\": [\"concat\", \"{\", [\"get\", \"kind\"], \"}\"]}", &number);
    try expectEqual(@as(usize, 12), built.letters().len);
}

test "a name stands by its lines, and not by its ink" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // 24 px: a line has 28.8 px, and the capital of 17.28 px is in its middle.
    // The digit has 18 px of ink over the baseline.
    const foot: f32 = 0.5 * (28.8 + 17.28) - 28.8;
    const size = "\"layout\": {\"text-size\": 24, \"text-field\": \"4\"";
    try expectApprox(foot, edges((try draw(a, size ++ ", \"text-anchor\": \"bottom\"}", &one)).letters(), 0).y1 - glyphs.buffer_px, 1e-3);
    try expectApprox(foot + 14.4, edges((try draw(a, size ++ "}", &one)).letters(), 0).y1 - glyphs.buffer_px, 1e-3);
    try expectApprox(foot + 28.8, edges((try draw(a, size ++ ", \"text-anchor\": \"top\"}", &one)).letters(), 0).y1 - glyphs.buffer_px, 1e-3);

    // The space between the letters is not after the last one.
    const e = (try draw(a, "\"layout\": {\"text-size\": 24, \"text-field\": \"48\", \"text-letter-spacing\": 1}", &one)).letters();
    try expectApprox(@as(f32, -(15 + 24 + 15) / 2.0), edges(e, 0).x0 + glyphs.buffer_px, 1e-3);
}

test "the letters of a font file stand on the baseline" {
    // The file counts from the ascender: a capital has 17 px of ink at 24 px,
    // and its top is 8 px under that line.
    const g = glyphs.Glyph{ .id = 'E', .bitmap = &.{}, .width = 10, .height = 17, .left = 0, .top = -8, .advance = 12 };
    const top = @as(f32, @floatFromInt(g.top)) + g.rise;
    try expectApprox(@as(f32, 17), top, 1);
}

test "the halo of a name covers none of its letters" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const name = "\"layout\": {\"text-size\": 24, \"text-field\": \"48\"}, \"paint\": {\"text-color\": \"#ff0000\", \"text-halo-width\": 2";

    // Both halos, then both letters.
    const d = try draw(a, name ++ ", \"text-halo-color\": \"rgba(0, 0, 255, 0.5)\", \"text-opacity\": 0.5}", &one);
    try expectEqual(@as(usize, 24), d.letters().len);
    for (0..4) |i| {
        try expectEqual(i < 2, d.letters()[i * 6].weight > 0);
        try expectEqual(if (i < 2) [4]u8{ 0, 0, 255, 64 } else [4]u8{ 255, 0, 0, 128 }, d.letterColor(i));
        try expectEqual(edges(d.letters(), i % 2), edges(d.letters(), i));
    }
    // No color is no halo. The old layout has one, in the color of the ground.
    const none = try draw(a, name ++ "}", &one);
    try expectEqual(@as(usize, 12), none.letters().len);
    try expectEqual(@as(f32, 0), none.letters()[0].weight);
    const old = try drawWith(a, true, "symbol", name ++ "}", &one);
    try expectEqual(@as(usize, 12), old.letters().len);
    try expect(old.letters()[0].weight > 0);
}
