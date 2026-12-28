//! The query: what the style draws at one point, with no GPU and no window.
//!
//! A host gives a lon/lat, a zoom and a tolerance. The query walks the style
//! layers in drawing order and tests each feature of the tiles under the
//! point. For each feature that the layer draws there, it returns the layer,
//! the feature, and the evaluated draw properties.
//!
//! The rules follow the scene build in map.zig, so the query and the picture
//! agree:
//!   - A layer is skipped outside its minzoom/maxzoom, when its visibility is
//!     "none", or when its filter rejects the feature.
//!   - Expressions see the FRACTIONAL zoom. Tiles come from floor(zoom),
//!     clamped into the source's zoom band (overzoom past maxzoom).
//!   - A fill layer hits when a polygon contains the point. A line layer hits
//!     when a line or a polygon ring is within the tolerance. A symbol layer
//!     hits when its anchor geometry is within the tolerance: points for
//!     point placement, lines for line placement.
//!   - Hits come back in drawing order: style layer order, then the layer's
//!     sort key, then the tile's feature order.
//!
//! There is no symbol placement and no collision. A symbol that the renderer
//! would hide behind another label is still a hit, and the tolerance is
//! measured from the anchor geometry, not from the drawn icon or text box.

const std = @import("std");
const Allocator = std.mem.Allocator;
const styles = @import("style/style.zig");
const properties = @import("style/properties.zig");
const eval_mod = @import("style/eval.zig");
const vals = @import("style/value.zig");
const color_mod = @import("style/color.zig");
const mvt = @import("source/mvt.zig");
const coord = @import("source/coord.zig");
const cameras = @import("camera.zig");

const Value = vals.Value;
const Color = vals.Color;

/// How a feature met the query point.
pub const Kind = enum {
    /// A point feature within the tolerance.
    point,
    /// A line, or a polygon ring drawn as a line, within the tolerance.
    line,
    /// A polygon that contains the point.
    polygon,
};

pub const Options = struct {
    /// The hit distance for points and lines, in px at the query zoom
    /// (512 px per tile at z0).
    tolerance_px: f64 = 0,
    /// Only these layer ids, or null for every layer.
    layers: ?[]const []const u8 = null,
};

/// One evaluated property: its spec name and its value. Colors are always
/// `.color`.
pub const Evaluated = struct {
    name: []const u8,
    value: Value,
};

/// One layer that draws one feature at the point.
pub const Hit = struct {
    layer_id: []const u8,
    layer_type: properties.LayerType,
    /// The layer's index in the style's layer list.
    layer_index: usize,
    source_layer: []const u8,
    feature_id: ?u64,
    properties: []const mvt.Prop,
    kind: Kind,
    /// The evaluated draw properties that apply to this layer type. A
    /// property the layer type does not have is absent.
    values: []const Evaluated,

    /// The evaluated value of `name`, or null when the hit has none.
    pub fn get(self: Hit, name: []const u8) ?Value {
        for (self.values) |e| {
            if (std.mem.eql(u8, e.name, name)) return e.value;
        }
        return null;
    }
};

/// One decoded tile that the query may test. `source` is the style source
/// name; empty matches every layer.
pub const Tile = struct {
    id: coord.TileId,
    tile: *const mvt.Tile,
    source: []const u8 = "",
};

/// The properties the query reports, by layer type.
const fill_props = [_][]const u8{ "fill-color", "fill-opacity", "fill-pattern", "fill-sort-key" };
const line_props = [_][]const u8{ "line-color", "line-width", "line-dasharray", "line-pattern", "line-sort-key" };
const circle_props = [_][]const u8{ "circle-color", "circle-opacity", "circle-radius", "circle-sort-key" };
const symbol_props = [_][]const u8{
    "icon-image", "icon-rotate", "icon-size",       "text-field",
    "text-color", "text-size",   "symbol-sort-key",
};

/// True when the query evaluates `layer` at all: the layer types that draw
/// features, inside the layer list, if there is one.
fn wanted(layer: *const styles.Layer, opts: Options) bool {
    switch (layer.kind) {
        .fill, .line, .symbol, .circle => {},
        else => return false,
    }
    const ids = opts.layers orelse return true;
    for (ids) |id| {
        if (std.mem.eql(u8, id, layer.id)) return true;
    }
    return false;
}

/// The style sources that the query reads for these options. The caller
/// fetches one tile from each.
pub fn sourcesFor(a: Allocator, style: *const styles.Style, opts: Options) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (style.layers) |*l| {
        if (!wanted(l, opts)) continue;
        const s = l.source orelse continue;
        for (out.items) |have| {
            if (std.mem.eql(u8, have, s)) break;
        } else try out.append(a, s);
    }
    return out.items;
}

/// The tile zoom that the query reads for one source: floor(zoom) plus the
/// source's tile-size offset, clamped into [minzoom, maxzoom].
pub fn tileZoom(zoom: f64, offset: i32, minzoom: u8, maxzoom: u8) u8 {
    const z = @as(f64, @floor(zoom)) + @as(f64, @floatFromInt(offset));
    const lo: f64 = @floatFromInt(minzoom);
    const hi: f64 = @floatFromInt(@max(minzoom, maxzoom));
    return @intFromFloat(std.math.clamp(z, lo, @min(hi, @as(f64, coord.MAX_ZOOM))));
}

/// The world point for lon/lat, with x wrapped into [0, 1).
pub fn worldPoint(lon: f64, lat: f64) [2]f64 {
    const w = coord.lonLatToWorld(lon, lat);
    return .{ cameras.wrapX(w[0]), w[1] };
}

/// Evaluate the style at one point against the given tiles. Every slice in
/// the result lives in `a`, or borrows from the style and the tiles.
pub fn run(
    a: Allocator,
    style: *const styles.Style,
    tiles: []const Tile,
    lon: f64,
    lat: f64,
    zoom: f64,
    opts: Options,
) ![]Hit {
    const w = worldPoint(lon, lat);
    var hits: std.ArrayList(Hit) = .empty;
    var ctx = eval_mod.Context{ .zoom = zoom };

    for (style.layers, 0..) |*sl, layer_i| {
        if (!wanted(sl, opts)) continue;
        if (sl.minzoom) |mz| if (zoom < mz) continue;
        if (sl.maxzoom) |mz| if (zoom >= mz) continue;
        ctx.feature = .{};
        if (sl.resolved("visibility")) |vis| {
            const v = evalValue(a, vis, &ctx, .{ .string = "visible" });
            if (v == .string and std.mem.eql(u8, v.string, "none")) continue;
        }
        const source_layer = sl.source_layer orelse continue;

        var placement_line = false;
        if (sl.kind == .symbol) {
            if (sl.resolved("symbol-placement")) |pv| {
                const v = evalValue(a, pv, &ctx, .null);
                if (v == .string) placement_line = !std.mem.eql(u8, v.string, "point");
            }
        }
        const sort_name: []const u8 = switch (sl.kind) {
            .fill => "fill-sort-key",
            .line => "line-sort-key",
            .circle => "circle-sort-key",
            else => "symbol-sort-key",
        };
        const names: []const []const u8 = switch (sl.kind) {
            .fill => &fill_props,
            .line => &line_props,
            .circle => &circle_props,
            else => &symbol_props,
        };

        const first_hit = hits.items.len;
        var keys: std.ArrayList(f64) = .empty;
        for (tiles) |t| {
            if (sl.source) |want| {
                if (t.source.len > 0 and !std.mem.eql(u8, want, t.source)) continue;
            }
            const tl = t.tile.layer(source_layer) orelse continue;
            const rect = t.id.worldRect();
            const span = rect.x1 - rect.x0;
            const ext: f64 = @floatFromInt(tl.extent);
            // The query point and the tolerance in tile units.
            const p = [2]f64{ (w[0] - rect.x0) / span * ext, (w[1] - rect.y0) / span * ext };
            const tile_px = 512.0 * std.math.pow(f64, 2.0, zoom - @as(f64, @floatFromInt(t.id.z)));
            const tol = opts.tolerance_px * ext / tile_px;

            for (tl.features) |*f| {
                const kind: Kind = switch (sl.kind) {
                    .fill => if (f.geom_type == .polygon and containsPoint(f.parts, p)) .polygon else continue,
                    .line => switch (f.geom_type) {
                        .linestring, .polygon => if (nearLine(f.parts, p, tol, f.geom_type == .polygon)) .line else continue,
                        else => continue,
                    },
                    .circle => if (f.geom_type == .point and nearPoint(f.parts, p, tol)) .point else continue,
                    .symbol => if (placement_line) switch (f.geom_type) {
                        .linestring, .polygon => if (nearLine(f.parts, p, tol, f.geom_type == .polygon)) .line else continue,
                        else => continue,
                    } else if (f.geom_type == .point and nearPoint(f.parts, p, tol)) .point else continue,
                    else => unreachable,
                };
                var mf = FeatureRef{ .layer = tl, .feature = f };
                ctx.feature = mf.ref();
                if (sl.filter) |flt| {
                    if (!eval_mod.evalFilter(a, flt.root, &ctx)) continue;
                }
                var values: std.ArrayList(Evaluated) = .empty;
                for (names) |name| {
                    const v = evalProperty(a, sl, name, &ctx) orelse continue;
                    try values.append(a, .{ .name = name, .value = v });
                }
                const props = try a.alloc(mvt.Prop, f.propCount());
                for (props, 0..) |*pr, i| pr.* = tl.prop(f, i);
                var key: f64 = 0;
                if (evalProperty(a, sl, sort_name, &ctx)) |kv| {
                    if (kv == .number) key = kv.number;
                }
                try keys.append(a, key);
                try hits.append(a, .{
                    .layer_id = sl.id,
                    .layer_type = sl.kind,
                    .layer_index = layer_i,
                    .source_layer = source_layer,
                    .feature_id = f.id,
                    .properties = props,
                    .kind = kind,
                    .values = values.items,
                });
            }
        }
        // Inside one layer, the renderer draws in ascending sort key, and the
        // feature order breaks ties. The sort is stable, so that order holds.
        sortLayer(hits.items[first_hit..], keys.items);
    }
    return hits.items;
}

fn sortLayer(hits: []Hit, keys: []f64) void {
    // Insertion sort: stable, and a query hits a handful of features.
    var i: usize = 1;
    while (i < hits.len) : (i += 1) {
        var j = i;
        while (j > 0 and keys[j - 1] > keys[j]) : (j -= 1) {
            std.mem.swap(Hit, &hits[j - 1], &hits[j]);
            std.mem.swap(f64, &keys[j - 1], &keys[j]);
        }
    }
}

/// The value of `name` for the current feature, or null when the layer type
/// has no such property. An evaluation error or a null result gives the spec
/// default, as in the scene build. Colors come back as `.color`.
fn evalProperty(a: Allocator, sl: *const styles.Layer, name: []const u8, ctx: *eval_mod.Context) ?Value {
    const pv = sl.resolved(name) orelse return null;
    const default: Value = if (properties.find(sl.kind, name)) |p| p.default else .null;
    var v = evalValue(a, pv, ctx, default);
    const prop = properties.find(sl.kind, name);
    if (prop != null and prop.?.value_type == .color) {
        v = switch (v) {
            .string => |s| if (color_mod.parse(s)) |c| .{ .color = c } else .null,
            else => v,
        };
    }
    // An image is its name, and a formatted text its letters.
    if (prop != null and prop.?.value_type == .image) {
        v = if (eval_mod.imageName(v)) |n| .{ .string = n } else .null;
    }
    if (prop != null and prop.?.value_type == .formatted and v == .object) {
        v = if (eval_mod.plainText(a, v) catch null) |t| .{ .string = t } else .null;
    }
    // A number of text-field resolves to its text.
    if (std.mem.eql(u8, name, "text-field") and v == .number) {
        v = .{ .string = std.fmt.allocPrint(a, "{d}", .{v.number}) catch return .null };
    }
    return v;
}

fn evalValue(a: Allocator, pv: styles.PropValue, ctx: *eval_mod.Context, default: Value) Value {
    return switch (pv) {
        .constant => |v| v,
        .expression => |p| blk: {
            const v = eval_mod.eval(a, p.root, ctx) catch break :blk default;
            break :blk if (v == .null) default else v;
        },
    };
}

/// An MVT feature seen through the evaluator's Feature interface.
const FeatureRef = struct {
    layer: *const mvt.Layer,
    feature: *const mvt.Feature,

    fn toValue(v: mvt.Value) Value {
        return switch (v) {
            .string => |s| .{ .string = s },
            .double => |d| .{ .number = d },
            .int => |i| .{ .number = @floatFromInt(i) },
            .uint => |u| .{ .number = @floatFromInt(u) },
            .boolean => |b| .{ .boolean = b },
        };
    }

    fn get(ptr: ?*const anyopaque, key: []const u8) Value {
        const self: *const FeatureRef = @ptrCast(@alignCast(ptr.?));
        const ki = self.layer.keyIndex(key) orelse return .null;
        const v = self.layer.property(self.feature, ki) orelse return .null;
        return toValue(v);
    }

    fn ref(self: *const FeatureRef) eval_mod.Feature {
        return .{
            .ptr = self,
            .get_fn = get,
            .geom = switch (self.feature.geom_type) {
                .point => .point,
                .linestring => .line,
                .polygon => .polygon,
                .unknown => .unknown,
            },
            .id = if (self.feature.id) |id| .{ .number = @floatFromInt(id) } else .null,
        };
    }
};

// ---- geometry ---------------------------------------------------------------

fn nearPoint(parts: []const []const mvt.Point, p: [2]f64, tol: f64) bool {
    for (parts) |part| for (part) |q| {
        const dx = @as(f64, @floatFromInt(q.x)) - p[0];
        const dy = @as(f64, @floatFromInt(q.y)) - p[1];
        if (dx * dx + dy * dy <= tol * tol) return true;
    };
    return false;
}

/// True when any segment is within `tol`. A ring closes back to its first
/// vertex.
fn nearLine(parts: []const []const mvt.Point, p: [2]f64, tol: f64, closed: bool) bool {
    for (parts) |part| {
        if (part.len == 1) {
            if (nearPoint(&.{part}, p, tol)) return true;
            continue;
        }
        var i: usize = 1;
        const n = if (closed and part.len > 2) part.len + 1 else part.len;
        while (i < n) : (i += 1) {
            const s0 = part[i - 1];
            const s1 = part[i % part.len];
            if (segDist2(s0, s1, p) <= tol * tol) return true;
        }
    }
    return false;
}

fn segDist2(s0: mvt.Point, s1: mvt.Point, p: [2]f64) f64 {
    const ax: f64 = @floatFromInt(s0.x);
    const ay: f64 = @floatFromInt(s0.y);
    const dx = @as(f64, @floatFromInt(s1.x)) - ax;
    const dy = @as(f64, @floatFromInt(s1.y)) - ay;
    const len2 = dx * dx + dy * dy;
    var t: f64 = 0;
    if (len2 > 0) t = std.math.clamp(((p[0] - ax) * dx + (p[1] - ay) * dy) / len2, 0, 1);
    const ex = ax + t * dx - p[0];
    const ey = ay + t * dy - p[1];
    return ex * ex + ey * ey;
}

/// Even-odd containment over every ring. MVT holes wind against their
/// exterior, and a multipolygon's exteriors do not overlap, so the even-odd
/// count gives the same answer as the nonzero rule here.
fn containsPoint(rings: []const []const mvt.Point, p: [2]f64) bool {
    var inside = false;
    for (rings) |ring| {
        if (ring.len < 3) continue;
        var j = ring.len - 1;
        for (ring, 0..) |a, i| {
            const b = ring[j];
            const ay: f64 = @floatFromInt(a.y);
            const by: f64 = @floatFromInt(b.y);
            if ((ay > p[1]) != (by > p[1])) {
                const ax: f64 = @floatFromInt(a.x);
                const bx: f64 = @floatFromInt(b.x);
                const x = ax + (p[1] - ay) / (by - ay) * (bx - ax);
                if (p[0] < x) inside = !inside;
            }
            j = i;
        }
    }
    return inside;
}

// ---- JSON -------------------------------------------------------------------

/// The hits as one JSON array, in `a`. Each hit is an object:
///
///   {"layer": "id", "type": "fill", "index": 3, "source-layer": "areas",
///    "id": 7, "kind": "polygon", "properties": {...}, "values": {...}}
///
/// "id" is null for a feature with no id. A color value is "#rrggbb", or
/// "#rrggbbaa" when it is not opaque.
pub fn toJson(a: Allocator, hits: []const Hit) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(a);
    var s: std.json.Stringify = .{ .writer = &out.writer };
    writeHits(&s, hits) catch return error.OutOfMemory;
    return out.toOwnedSlice();
}

fn writeHits(s: *std.json.Stringify, hits: []const Hit) !void {
    try s.beginArray();
    for (hits) |h| {
        try s.beginObject();
        try s.objectField("layer");
        try s.write(h.layer_id);
        try s.objectField("type");
        try s.write(if (h.layer_type == .color_relief) "color-relief" else @tagName(h.layer_type));
        try s.objectField("index");
        try s.write(h.layer_index);
        try s.objectField("source-layer");
        try s.write(h.source_layer);
        try s.objectField("id");
        try s.write(h.feature_id);
        try s.objectField("kind");
        try s.write(@tagName(h.kind));
        try s.objectField("properties");
        try s.beginObject();
        for (h.properties) |p| {
            try s.objectField(p.key);
            switch (p.value) {
                .string => |v| try s.write(v),
                .double => |v| try s.write(v),
                .int => |v| try s.write(v),
                .uint => |v| try s.write(v),
                .boolean => |v| try s.write(v),
            }
        }
        try s.endObject();
        try s.objectField("values");
        try s.beginObject();
        for (h.values) |e| {
            try s.objectField(e.name);
            try writeValue(s, e.value);
        }
        try s.endObject();
        try s.endObject();
    }
    try s.endArray();
}

fn writeValue(s: *std.json.Stringify, v: Value) !void {
    switch (v) {
        .null => try s.write(null),
        .boolean => |b| try s.write(b),
        .number => |n| try s.write(n),
        .string => |t| try s.write(t),
        .color => |c| {
            const b = c.rgba8();
            var buf: [9]u8 = undefined;
            const hex = if (b[3] == 255)
                std.fmt.bufPrint(&buf, "#{x:0>2}{x:0>2}{x:0>2}", .{ b[0], b[1], b[2] }) catch unreachable
            else
                std.fmt.bufPrint(&buf, "#{x:0>2}{x:0>2}{x:0>2}{x:0>2}", .{ b[0], b[1], b[2], b[3] }) catch unreachable;
            try s.write(hex);
        },
        .array => |items| {
            try s.beginArray();
            for (items) |it| try writeValue(s, it);
            try s.endArray();
        },
        .object => |entries| {
            try s.beginObject();
            for (entries) |e| {
                try s.objectField(e.key);
                try writeValue(s, e.value);
            }
            try s.endObject();
        },
    }
}

// ---- tests ------------------------------------------------------------------

const testing = std.testing;

const fixture_style =
    \\{"version": 8,
    \\ "sources": {"chart": {"type": "vector", "tiles": ["x/{z}/{x}/{y}"]}},
    \\ "layers": [
    \\   {"id": "bg", "type": "background", "paint": {"background-color": "#000000"}},
    \\   {"id": "water", "type": "fill", "source": "chart", "source-layer": "areas",
    \\    "filter": ["==", ["get", "kind"], "water"],
    \\    "layout": {"fill-sort-key": ["get", "rank"]},
    \\    "paint": {"fill-color": ["match", ["get", "depth"], "deep", "#0000ff", "#00ffff"],
    \\              "fill-opacity": 0.5}},
    \\   {"id": "hidden", "type": "fill", "source": "chart", "source-layer": "areas",
    \\    "layout": {"visibility": "none"}, "paint": {"fill-color": "#ff0000"}},
    \\   {"id": "coast", "type": "line", "source": "chart", "source-layer": "lines",
    \\    "minzoom": 10,
    \\    "paint": {"line-color": "#123456",
    \\              "line-width": ["interpolate", ["linear"], ["zoom"], 14, 2, 15, 4],
    \\              "line-dasharray": [2, 1]}},
    \\   {"id": "far", "type": "line", "source": "chart", "source-layer": "lines",
    \\    "maxzoom": 12, "paint": {"line-color": "#ffffff"}},
    \\   {"id": "buoys", "type": "symbol", "source": "chart", "source-layer": "points",
    \\    "layout": {"icon-image": ["get", "sym"], "icon-rotate": ["get", "orient"],
    \\               "text-field": ["get", "name"], "text-size": 12},
    \\    "paint": {"text-color": "#ff00ff"}}]}
;

fn square(a: Allocator, x0: i32, y0: i32, x1: i32, y1: i32) ![]const []const mvt.Point {
    const r = try a.dupe(mvt.Point, &.{
        .{ .x = x0, .y = y0 }, .{ .x = x1, .y = y0 }, .{ .x = x1, .y = y1 }, .{ .x = x0, .y = y1 },
    });
    return a.dupe([]const mvt.Point, &.{r});
}

/// areas: deep water (rank 2), shallow water (rank 1) inside it, and land
/// away from the query point. lines: one horizontal line at y = 2000.
/// points: one buoy 10 units from (2000, 2000).
fn fixtureTile(a: Allocator) !mvt.Tile {
    const areas = mvt.Layer{
        .name = "areas",
        .keys = try a.dupe([]const u8, &.{ "kind", "depth", "rank" }),
        .values = try a.dupe(mvt.Value, &.{
            .{ .string = "water" }, .{ .string = "deep" },  .{ .int = 2 },
            .{ .string = "land" },  .{ .string = "shoal" }, .{ .int = 1 },
        }),
        .features = try a.dupe(mvt.Feature, &.{
            .{ .id = 7, .geom_type = .polygon, .parts = try square(a, 1000, 1000, 3000, 3000), .tags = try a.dupe(u32, &.{ 0, 0, 1, 1, 2, 2 }) },
            .{ .id = 8, .geom_type = .polygon, .parts = try square(a, 1500, 1500, 2500, 2500), .tags = try a.dupe(u32, &.{ 0, 0, 1, 4, 2, 5 }) },
            .{ .id = 9, .geom_type = .polygon, .parts = try square(a, 100, 100, 300, 300), .tags = try a.dupe(u32, &.{ 0, 3 }) },
        }),
    };
    const seg = try a.dupe(mvt.Point, &.{ .{ .x = 0, .y = 2000 }, .{ .x = 4096, .y = 2000 } });
    const lines = mvt.Layer{
        .name = "lines",
        .features = try a.dupe(mvt.Feature, &.{
            .{ .geom_type = .linestring, .parts = try a.dupe([]const mvt.Point, &.{seg}) },
        }),
    };
    const pt = try a.dupe(mvt.Point, &.{.{ .x = 2010, .y = 2000 }});
    const points = mvt.Layer{
        .name = "points",
        .keys = try a.dupe([]const u8, &.{ "sym", "orient", "name" }),
        .values = try a.dupe(mvt.Value, &.{ .{ .string = "BOYLAT13" }, .{ .double = 45 }, .{ .string = "R \"2\"" } }),
        .features = try a.dupe(mvt.Feature, &.{
            .{ .id = 3, .geom_type = .point, .parts = try a.dupe([]const mvt.Point, &.{pt}), .tags = try a.dupe(u32, &.{ 0, 0, 1, 1, 2, 2 }) },
        }),
    };
    return .{ .layers = try a.dupe(mvt.Layer, &.{ areas, lines, points }) };
}

const fixture_id = coord.TileId{ .z = 14, .x = 4688, .y = 6266 };

/// lon/lat of tile units (x, y) in the fixture tile.
fn fixtureLonLat(x: f64, y: f64) [2]f64 {
    const r = fixture_id.worldRect();
    const span = r.x1 - r.x0;
    return coord.worldToLonLat(.{ r.x0 + x / 4096.0 * span, r.y0 + y / 4096.0 * span });
}

fn expectColor(hit: Hit, name: []const u8, rgba: [4]u8) !void {
    const v = hit.get(name) orelse return error.MissingValue;
    try testing.expectEqual(rgba, v.color.rgba8());
}

test "query: every layer that draws at the point, in drawing order, evaluated" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var style = try styles.parse(testing.allocator, fixture_style);
    defer style.deinit();
    const tile = try fixtureTile(a);
    const ll = fixtureLonLat(2000, 2000);

    const hits = try run(a, &style, &.{.{ .id = fixture_id, .tile = &tile }}, ll[0], ll[1], 14.5, .{ .tolerance_px = 8 });
    // shallow water, deep water, the line, the buoy. Not land (filter), not
    // "hidden" (visibility), not "far" (maxzoom 12).
    try testing.expectEqual(@as(usize, 4), hits.len);

    // fill-sort-key: rank 1 draws before rank 2.
    try testing.expectEqualStrings("water", hits[0].layer_id);
    try testing.expectEqual(@as(?u64, 8), hits[0].feature_id);
    try testing.expectEqual(Kind.polygon, hits[0].kind);
    try testing.expectEqual(@as(usize, 1), hits[0].layer_index);
    try testing.expectEqualStrings("areas", hits[0].source_layer);
    try expectColor(hits[0], "fill-color", .{ 0, 255, 255, 255 });
    try testing.expectEqual(@as(f64, 1), hits[0].get("fill-sort-key").?.number);
    try testing.expectEqual(@as(f64, 0.5), hits[0].get("fill-opacity").?.number);

    try testing.expectEqual(@as(?u64, 7), hits[1].feature_id);
    try expectColor(hits[1], "fill-color", .{ 0, 0, 255, 255 });
    try testing.expectEqual(@as(f64, 2), hits[1].get("fill-sort-key").?.number);

    try testing.expectEqualStrings("coast", hits[2].layer_id);
    try testing.expectEqual(properties.LayerType.line, hits[2].layer_type);
    try testing.expectEqual(Kind.line, hits[2].kind);
    try testing.expectEqual(@as(?u64, null), hits[2].feature_id);
    try expectColor(hits[2], "line-color", .{ 0x12, 0x34, 0x56, 255 });
    // The fractional zoom: halfway from 2 px at z14 to 4 px at z15.
    try testing.expectApproxEqAbs(@as(f64, 3), hits[2].get("line-width").?.number, 1e-9);
    const dash = hits[2].get("line-dasharray").?.array;
    try testing.expectEqual(@as(usize, 2), dash.len);
    try testing.expectEqual(@as(f64, 2), dash[0].number);

    try testing.expectEqualStrings("buoys", hits[3].layer_id);
    try testing.expectEqual(Kind.point, hits[3].kind);
    try testing.expectEqualStrings("BOYLAT13", hits[3].get("icon-image").?.string);
    try testing.expectEqual(@as(f64, 45), hits[3].get("icon-rotate").?.number);
    try testing.expectEqual(@as(f64, 1), hits[3].get("icon-size").?.number);
    try testing.expectEqualStrings("R \"2\"", hits[3].get("text-field").?.string);
    try testing.expectEqual(@as(f64, 12), hits[3].get("text-size").?.number);
    try expectColor(hits[3], "text-color", .{ 255, 0, 255, 255 });
    try testing.expectEqual(@as(usize, 3), hits[3].properties.len);

    // A layer list, and a tolerance too small for the buoy and the line.
    const only = try run(a, &style, &.{.{ .id = fixture_id, .tile = &tile }}, ll[0], ll[1], 14.5, .{
        .tolerance_px = 0.5,
        .layers = &.{ "buoys", "water" },
    });
    try testing.expectEqual(@as(usize, 2), only.len);
    try testing.expectEqualStrings("water", only[1].layer_id);

    // Below the line layer's minzoom, the line is gone.
    const low = try run(a, &style, &.{.{ .id = fixture_id, .tile = &tile }}, ll[0], ll[1], 9.5, .{ .tolerance_px = 8, .layers = &.{"coast"} });
    try testing.expectEqual(@as(usize, 0), low.len);

    // The JSON form.
    const json = try toJson(a, hits[2..3]);
    try testing.expectEqualStrings(
        \\[{"layer":"coast","type":"line","index":3,"source-layer":"lines","id":null,"kind":"line","properties":{},"values":{"line-color":"#123456","line-width":3,"line-dasharray":[2,1],"line-pattern":null,"line-sort-key":null}}]
    , json);
    const json0 = try toJson(a, hits[3..4]);
    try testing.expect(std.mem.indexOf(u8, json0, "\"icon-image\":\"BOYLAT13\"") != null);
    try testing.expect(std.mem.indexOf(u8, json0, "\"name\":\"R \\\"2\\\"\"") != null);
}

test "query: a point with no feature under it gives no hits" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var style = try styles.parse(testing.allocator, fixture_style);
    defer style.deinit();
    const tile = try fixtureTile(a);
    const ll = fixtureLonLat(3800, 3800);
    const hits = try run(a, &style, &.{.{ .id = fixture_id, .tile = &tile }}, ll[0], ll[1], 14.5, .{ .tolerance_px = 8 });
    try testing.expectEqual(@as(usize, 0), hits.len);
    try testing.expectEqualStrings("[]", try toJson(a, hits));
}

test "query: tile zoom is floor(zoom), clamped into the source band" {
    try testing.expectEqual(@as(u8, 14), tileZoom(14.9, 0, 0, 16));
    try testing.expectEqual(@as(u8, 14), tileZoom(18.2, 0, 0, 14));
    try testing.expectEqual(@as(u8, 15), tileZoom(14.2, 1, 0, 22));
    try testing.expectEqual(@as(u8, 5), tileZoom(2, 0, 5, 14));
}
