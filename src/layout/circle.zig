//! A point drawn as a circle: a disc and, around it, a ring for the stroke.
//! Every vertex has the place of the point, and the offsets in reference px
//! make the shape, so a circle keeps its size on the screen.

const std = @import("std");
const types = @import("../scene/types.zig");

pub const Options = struct {
    /// Tile-local world position of the point.
    x: f32,
    y: f32,
    depth: f32 = 0,
};

/// The largest circle, px. A style from outside can ask for any number.
const max_radius: f32 = 4096;

/// The most vertices of the circles of one layer in one tile: more than 100,000
/// dots with a stroke.
pub const max_vertices: usize = 1 << 22;

/// The corners of a circle, so that its edge is less than 0.1 px from the
/// true one: 12 for a dot, and never more than 128.
fn cornersOf(radius: f32) u32 {
    const step = std.math.acos(@max(0.0, 1.0 - 0.1 / @max(radius, 0.2)));
    return @intFromFloat(std.math.clamp(@ceil(std.math.pi / step), 12, 128));
}

fn vertex(o: Options, ox: f32, oy: f32) types.Vertex {
    return .{ .x = o.x, .y = o.y, .ox = ox, .oy = oy, .zmin = types.ZMIN_ALL, .zmax = types.ZMAX_ALL, .flags = 0, .depth = o.depth };
}

/// The area between the radius `inner` and the radius `outer`, px. An inner
/// radius of 0 gives a disc.
pub fn layoutRing(
    gpa: std.mem.Allocator,
    inner: f32,
    outer: f32,
    opts: Options,
    verts: *std.ArrayList(types.Vertex),
    indices: *std.ArrayList(u32),
) std.mem.Allocator.Error!void {
    if (!(outer > 0) or !(inner >= 0) or !(outer > inner)) return;
    const r1 = @min(outer, max_radius);
    const r0 = @min(inner, r1);
    if (r0 == r1) return;
    const n = cornersOf(r1);
    const base: u32 = @intCast(verts.items.len);
    try verts.ensureUnusedCapacity(gpa, 2 * n + 1);
    try indices.ensureUnusedCapacity(gpa, 6 * n);
    const disc = r0 == 0;
    if (disc) verts.appendAssumeCapacity(vertex(opts, 0, 0));
    for (0..n) |i| {
        const angle = std.math.tau * @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(n));
        const c = @cos(angle);
        const s = @sin(angle);
        verts.appendAssumeCapacity(vertex(opts, c * r1, s * r1));
        if (!disc) verts.appendAssumeCapacity(vertex(opts, c * r0, s * r0));
    }
    for (0..n) |k| {
        const i: u32 = @intCast(k);
        const j = (i + 1) % n;
        if (disc) {
            indices.appendSliceAssumeCapacity(&.{ base, base + 1 + i, base + 1 + j });
        } else {
            indices.appendSliceAssumeCapacity(&.{ base + 2 * i, base + 2 * j, base + 2 * i + 1 });
            indices.appendSliceAssumeCapacity(&.{ base + 2 * i + 1, base + 2 * j, base + 2 * j + 1 });
        }
    }
}

fn areaOf(verts: []const types.Vertex, indices: []const u32) f64 {
    var sum: f64 = 0;
    var i: usize = 0;
    while (i < indices.len) : (i += 3) {
        const a = verts[indices[i]];
        const b = verts[indices[i + 1]];
        const c = verts[indices[i + 2]];
        sum += @abs((@as(f64, b.ox) - a.ox) * (c.oy - a.oy) - (@as(f64, c.ox) - a.ox) * (b.oy - a.oy)) / 2;
    }
    return sum;
}

test "a disc and a ring have the area of a circle" {
    const gpa = std.testing.allocator;
    var verts: std.ArrayList(types.Vertex) = .empty;
    defer verts.deinit(gpa);
    var indices: std.ArrayList(u32) = .empty;
    defer indices.deinit(gpa);
    try layoutRing(gpa, 0, 20, .{ .x = 1, .y = 2 }, &verts, &indices);
    const disc = std.math.pi * 400.0;
    try std.testing.expectApproxEqRel(disc, areaOf(verts.items, indices.items), 0.01);
    const nv = verts.items.len;
    const ni = indices.items.len;
    try layoutRing(gpa, 20, 24, .{ .x = 1, .y = 2 }, &verts, &indices);
    try std.testing.expectApproxEqRel(std.math.pi * (24.0 * 24.0 - 400.0), areaOf(verts.items, indices.items[ni..]), 0.02);
    for (verts.items) |v| try std.testing.expect(v.x == 1 and v.y == 2);
    for (indices.items[ni..]) |ix| try std.testing.expect(ix >= nv and ix < verts.items.len);
}

test "a circle with no size, or a wild one, does no harm" {
    const gpa = std.testing.allocator;
    var verts: std.ArrayList(types.Vertex) = .empty;
    defer verts.deinit(gpa);
    var indices: std.ArrayList(u32) = .empty;
    defer indices.deinit(gpa);
    const nan = std.math.nan(f32);
    for ([_][2]f32{ .{ 0, 0 }, .{ 0, -3 }, .{ 5, 5 }, .{ 0, nan }, .{ nan, 4 }, .{ 9000, 9001 } }) |r| {
        try layoutRing(gpa, r[0], r[1], .{ .x = 0, .y = 0 }, &verts, &indices);
    }
    try std.testing.expectEqual(@as(usize, 0), verts.items.len);
    try layoutRing(gpa, 0, std.math.inf(f32), .{ .x = 0, .y = 0 }, &verts, &indices);
    for (verts.items) |v| try std.testing.expect(@abs(v.ox) <= max_radius and @abs(v.oy) <= max_radius);
}
