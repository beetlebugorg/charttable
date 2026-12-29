//! A line drawn with an image that repeats along it, such as the teeth of a
//! border. The image has the height of the line width, and its own shape gives
//! the length of one piece.
//!
//! Each piece is a textured quad. Its two ends have their own place on the
//! line, and the offsets in px go to the two sides. So the pieces stay
//! together while the view zooms, and no gap opens before the next build.
//!
//! The pieces are cut at the bounds of the tile, as a tile carries a border of
//! its neighbors and a textured quad has no clip of its own.

const std = @import("std");
const types = @import("../scene/types.zig");
const mvt = @import("../source/mvt.zig");
const sprites = @import("../symbol/sprite.zig");

pub const Options = struct {
    icon: sprites.Icon,
    width_px: f32,
    /// Reference px per tile-local world unit at the zoom of the build.
    px_per_unit: f64,
    /// A ring of a polygon: the line goes back to its first point.
    closed: bool = false,
    depth: f32 = 0,
    /// The corner of the tile from the scene origin.
    dx: f64 = 0,
    dy: f64 = 0,
};

/// The most pieces of one layer in one tile. A tile that is drawn six zooms
/// past its own has 4,096 of them on a line of 8 px that goes across it.
pub const max_pieces: usize = 1 << 18;

/// The sharpest corner that two pieces share, as the length of its side by
/// the half width. A sharper one has a small notch outside.
const max_miter: f64 = 2;

const V2 = struct {
    x: f64,
    y: f64,
};

/// The unit vector to the upper side of the image, for a line that goes from
/// `a` to `b`. Null when both are one point.
fn sideOf(a: V2, b: V2) ?V2 {
    const dx = b.x - a.x;
    const dy = b.y - a.y;
    const len = @sqrt(dx * dx + dy * dy);
    if (!(len > 0)) return null;
    return .{ .x = dy / len, .y = -dx / len };
}

/// The side at a corner between two pieces, long enough that both keep their
/// width. A corner that is too sharp gives null.
fn miter(a: V2, b: V2) ?V2 {
    const mx = a.x + b.x;
    const my = a.y + b.y;
    const dot = mx * a.x + my * a.y; // 1 + cos of the turn
    if (!(dot > 2 / (max_miter * max_miter))) return null;
    return .{ .x = mx / dot, .y = my / dot };
}

/// `left` is the number of pieces that the layer can still have in this tile.
/// At 0 the rest of the line does not draw.
pub fn layoutPatternLine(
    gpa: std.mem.Allocator,
    parts: []const []const mvt.Point,
    extent: u32,
    tile_span: f64,
    opts: Options,
    left: *usize,
    quads: *std.ArrayList(types.Quad),
) std.mem.Allocator.Error!void {
    if (extent == 0 or opts.icon.w == 0 or opts.icon.h == 0) return;
    const w = opts.width_px;
    if (!(w > 0) or !(w <= 4096) or !(opts.px_per_unit > 0)) return;
    const period = @as(f64, @floatFromInt(opts.icon.w)) * w / @as(f64, @floatFromInt(opts.icon.h));
    if (!(period >= 0.5)) return;

    const unit = tile_span / @as(f64, @floatFromInt(extent));
    var pts: std.ArrayList(V2) = .empty;
    defer pts.deinit(gpa);
    for (parts) |part| {
        pts.clearRetainingCapacity();
        try pts.ensureUnusedCapacity(gpa, part.len + 1);
        for (part) |p| {
            const q = V2{ .x = @as(f64, @floatFromInt(p.x)) * unit, .y = @as(f64, @floatFromInt(p.y)) * unit };
            if (pts.items.len > 0) {
                const last = pts.items[pts.items.len - 1];
                if (last.x == q.x and last.y == q.y) continue;
            }
            pts.appendAssumeCapacity(q);
        }
        if (pts.items.len < 2) continue;
        if (opts.closed) {
            const a = pts.items[0];
            const z = pts.items[pts.items.len - 1];
            if (a.x != z.x or a.y != z.y) pts.appendAssumeCapacity(a);
        }
        // The px from the start of the line to this segment, less the full
        // pieces. The full length has no room in a number when a tile puts
        // its points very far outside, and the next piece would never come.
        var phase: f64 = 0;
        const n = pts.items.len;
        for (0..n - 1) |i| {
            const a = pts.items[i];
            const b = pts.items[i + 1];
            const side = sideOf(a, b) orelse continue;
            const len = std.math.hypot(b.x - a.x, b.y - a.y) * opts.px_per_unit;
            const before = if (i > 0) sideOf(pts.items[i - 1], a) else if (opts.closed) sideOf(pts.items[n - 2], a) else null;
            const after = if (i + 2 < n) sideOf(b, pts.items[i + 2]) else if (opts.closed) sideOf(b, pts.items[1]) else null;
            const from = if (before) |s| miter(s, side) orelse side else side;
            const to = if (after) |s| miter(side, s) orelse side else side;
            if (inTile(a, b, tile_span)) |t| {
                try segment(gpa, a, b, side, from, to, t, phase, len, period, opts, left, quads);
                if (left.* == 0) return;
            }
            phase = @mod(phase + len, period);
        }
    }
}

/// The part of the segment inside the tile, as two numbers from 0 to 1.
fn inTile(a: V2, b: V2, span: f64) ?[2]f64 {
    var t0: f64 = 0;
    var t1: f64 = 1;
    for ([2][2]f64{ .{ a.x, b.x }, .{ a.y, b.y } }) |c| {
        const d = c[1] - c[0];
        if (d == 0) {
            if (c[0] < 0 or c[0] > span) return null;
            continue;
        }
        const u = (0 - c[0]) / d;
        const v = (span - c[0]) / d;
        t0 = @max(t0, @min(u, v));
        t1 = @min(t1, @max(u, v));
    }
    return if (t0 < t1) .{ t0, t1 } else null;
}

fn segment(
    gpa: std.mem.Allocator,
    a: V2,
    b: V2,
    side: V2,
    from: V2,
    to: V2,
    t: [2]f64,
    phase: f64,
    len: f64,
    period: f64,
    opts: Options,
    left: *usize,
    quads: *std.ArrayList(types.Quad),
) std.mem.Allocator.Error!void {
    // All lengths are from the place where the segment comes into the tile, so
    // they are never longer than the way across it.
    const start = t[0] * len;
    const span = t[1] * len - start;
    const ahead = @mod(phase + start, period);
    if (!(span > 0) or !std.math.isFinite(span) or !std.math.isFinite(ahead)) return;
    // The first and the last half point of the image have one color each, or they
    // take color from the image beside it in the sheet. A small one is left out: the
    // rest of the image is then a little longer, by less than half a px.
    const half_point = 0.5 / @as(f64, @floatFromInt(opts.icon.w));
    const edge = if (half_point * period < 0.25 or opts.icon.w < 2) 0 else half_point;
    var at: f64 = 0;
    var cycle: f64 = 0;
    while (at < span and left.* > 0) : (cycle += 1) {
        const next = @min(span, (cycle + 1) * period - ahead);
        // Each turn has to go forward, or the loop has no end.
        if (!(next > at)) {
            if (cycle > 0) return;
            continue;
        }
        const t0 = if (at == 0) t[0] else t[0] + (t[1] - t[0]) * (at / span);
        const t1 = if (next == span) t[1] else t[0] + (t[1] - t[0]) * (next / span);
        const part = [2]f64{ (at + ahead) / period - cycle, (next + ahead) / period - cycle };
        // The bounds of the parts of the image, and what it has at each of them
        const cuts = [4]f64{ 0, edge, 1 - edge, 1 };
        for (cuts[1..], cuts[0..3]) |hi, lo| {
            const from_u = @max(lo, part[0]);
            const to_u = @min(hi, part[1]);
            if (!(to_u > from_u) or left.* == 0) continue;
            const k0 = if (from_u == part[0]) t0 else t0 + (t1 - t0) * (from_u - part[0]) / (part[1] - part[0]);
            const k1 = if (to_u == part[1]) t1 else t0 + (t1 - t0) * (to_u - part[0]) / (part[1] - part[0]);
            // Only the ends of the segment itself are corners.
            const s0 = if (k0 <= 0) from else side;
            const s1 = if (k1 >= 1) to else side;
            try piece(gpa, .{
                .{ .x = a.x + (b.x - a.x) * k0, .y = a.y + (b.y - a.y) * k0 },
                .{ .x = a.x + (b.x - a.x) * k1, .y = a.y + (b.y - a.y) * k1 },
            }, .{ s0, s1 }, .{ from_u, to_u }, edge, opts, quads);
            left.* -= 1;
        }
        at = next;
    }
}

/// One quad from `ends[0]` to `ends[1]` with the part `u` of the image. The top of the
/// image is at the right of the way.
fn piece(gpa: std.mem.Allocator, ends: [2]V2, sides: [2]V2, u: [2]f64, edge: f64, opts: Options, quads: *std.ArrayList(types.Quad)) std.mem.Allocator.Error!void {
    const icon = opts.icon;
    // Half a point inside the image, or its ends take color from the image
    // beside it in the sheet.
    const pu = (icon.u1 - icon.u0) / @as(f32, @floatFromInt(icon.w));
    const pv = (icon.v1 - icon.v0) / @as(f32, @floatFromInt(icon.h));
    const lo = icon.u0 + pu * 0.5;
    const hi = icon.u1 - pu * 0.5;
    const top = icon.v0 + pv * 0.5;
    const bottom = icon.v1 - pv * 0.5;
    // The line is as much thinner as the half points at its two sides.
    const half = opts.width_px * 0.5 * (1 - 1 / @as(f32, @floatFromInt(@max(2, icon.h))));
    var v: [4]types.Quad = undefined; // start up, end up, end down, start down
    for ([4]u1{ 0, 1, 1, 0 }, [4]f32{ 1, 1, -1, -1 }, 0..) |e, up, i| {
        v[i] = .{
            .x = @floatCast(ends[e].x + opts.dx),
            .y = @floatCast(ends[e].y + opts.dy),
            .ox = @as(f32, @floatCast(sides[e].x)) * half * up,
            .oy = @as(f32, @floatCast(sides[e].y)) * half * up,
            .u = lo + (hi - lo) * @as(f32, @floatCast(std.math.clamp((u[e] - edge) / (1 - 2 * edge), 0, 1))),
            .v = if (up > 0) bottom else top,
            .weight = 0,
            .zmin = types.ZMIN_ALL,
            .zmax = types.ZMAX_ALL,
            .flags = types.Flags.map_align,
            .flip = 0,
            .tangent_q = 0,
            .depth = opts.depth,
        };
    }
    try quads.appendSlice(gpa, &.{ v[0], v[1], v[2], v[0], v[2], v[3] });
}

const test_icon = sprites.Icon{ .u0 = 0, .v0 = 0, .u1 = 1, .v1 = 1, .w = 16, .h = 8, .pixel_ratio = 1 };

test "the pieces of a pattern lie end to end along the line" {
    const gpa = std.testing.allocator;
    var quads: std.ArrayList(types.Quad) = .empty;
    defer quads.deinit(gpa);
    var left = max_pieces;
    // 512 px for 4096 units: this line has 100 px. A piece has 20 px, as the
    // image is twice as long as it is high, and the line is 10 px wide.
    const line = [_]mvt.Point{ .{ .x = 400, .y = 800 }, .{ .x = 1200, .y = 800 } };
    try layoutPatternLine(gpa, &.{&line}, 4096, 1, .{ .icon = test_icon, .width_px = 10, .px_per_unit = 512 }, &left, &quads);
    // The half point at each end of the image has a quad of its own.
    try std.testing.expectEqual(@as(usize, 5 * 3 * 6), quads.items.len);
    for (0..5) |i| {
        const q = quads.items[i * 18 ..][0..18];
        const start = (50.0 + 20.0 * @as(f32, @floatFromInt(i))) / 512.0;
        try std.testing.expectApproxEqAbs(start, q[0].x, 1e-6);
        try std.testing.expectApproxEqAbs(start + 0.625 / 512.0, q[6].x, 1e-6);
        for (1..15) |k| if (k * 6 < quads.items.len)
            try std.testing.expectApproxEqAbs(quads.items[(k - 1) * 6 + 1].x, quads.items[k * 6].x, 1e-6);
        // Going to the east, the top of the image is below the line. A point of the
        // image has 1.25 px each way, so half a point is left out at each side.
        try std.testing.expectApproxEqAbs(@as(f32, -4.375), q[0].oy, 1e-5);
        try std.testing.expect(q[0].v > q[2].v);
        try std.testing.expectEqual(q[0].u, q[1].u);
        try std.testing.expect(q[6].u < q[7].u);
    }
}

test "a pattern goes around a corner with no gap, and stops at the tile" {
    const gpa = std.testing.allocator;
    var quads: std.ArrayList(types.Quad) = .empty;
    defer quads.deinit(gpa);
    var left = max_pieces;
    // To the east, then to the south and far out of the tile.
    const line = [_]mvt.Point{ .{ .x = 2000, .y = 4000 }, .{ .x = 2080, .y = 4000 }, .{ .x = 2080, .y = 9000 } };
    try layoutPatternLine(gpa, &.{&line}, 4096, 1, .{ .icon = test_icon, .width_px = 10, .px_per_unit = 512 }, &left, &quads);
    // 10 px to the corner in two quads, 10 px after it, and 2 px of the next image.
    try std.testing.expectEqual(@as(usize, 6 * 6), quads.items.len);
    try std.testing.expectApproxEqAbs(quads.items[7].ox, quads.items[12].ox, 1e-5);
    try std.testing.expectApproxEqAbs(quads.items[7].oy, quads.items[12].oy, 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 4.375), quads.items[7].ox, 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, -4.375), quads.items[7].oy, 1e-5);
    for (quads.items) |q| try std.testing.expect(q.y <= 1.000001);
}

test "a pattern line from a hostile tile ends" {
    const gpa = std.testing.allocator;
    var quads: std.ArrayList(types.Quad) = .empty;
    defer quads.deinit(gpa);
    var left = max_pieces;
    var line: [4000]mvt.Point = undefined;
    for (&line, 0..) |*p, i| p.* = if (i % 2 == 0) .{ .x = -2147483648, .y = 2000 } else .{ .x = 2147483647, .y = 2001 };
    for ([_]f32{ 1, 0.001, std.math.nan(f32), std.math.inf(f32), -4 }) |w| {
        try layoutPatternLine(gpa, &.{&line}, 4096, 1, .{ .icon = test_icon, .width_px = w, .px_per_unit = 1 << 20 }, &left, &quads);
    }
    try std.testing.expect(quads.items.len <= max_pieces * 6);
}

test "a line that is very long outside the tile still draws inside it" {
    const gpa = std.testing.allocator;
    var quads: std.ArrayList(types.Quad) = .empty;
    defer quads.deinit(gpa);
    // After these points the length of the line is so large that one more
    // piece does not change it.
    var line: [40002]mvt.Point = undefined;
    for (line[0..40000], 0..) |*p, i| p.* = if (i % 2 == 0) .{ .x = -2147483648, .y = -5 } else .{ .x = 2147483647, .y = -5 };
    line[40000] = .{ .x = 0, .y = -5 };
    line[40001] = .{ .x = 0, .y = 4096 };
    var icon = test_icon;
    icon.w = 1;
    icon.h = 16;
    var left: usize = 1000;
    try layoutPatternLine(gpa, &.{&line}, 4096, 1, .{ .icon = icon, .width_px = 8, .px_per_unit = 1 << 31 }, &left, &quads);
    try std.testing.expectEqual(@as(usize, 0), left);
    try std.testing.expectEqual(@as(usize, 1000 * 6), quads.items.len);
}
