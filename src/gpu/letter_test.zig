//! One test of small letters for each renderer. A renderer runs it on the
//! platform that has it.

const std = @import("std");
const scene = @import("../scene/types.zig");

/// `g` is a new Gpu of 8 x 8 pixels, with no scene and no atlas. A thin stroke
/// that lies evenly on two pixels is paler there, and it does not vanish.
pub fn run(g: anytype, comptime Uniforms: type) !void {
    const a = std.testing.allocator;
    // The field of the stroke, one texel for each pixel: just below the edge
    // (191) at the pixels 4 and 5, and 32 lower for each pixel further away.
    const row = [8][4]u8{ @splat(57), @splat(89), @splat(121), @splat(153), @splat(185), @splat(185), @splat(153), @splat(121) };
    const field: [8][8][4]u8 = @splat(row);
    try g.uploadGlyphAtlas(std.mem.asBytes(&field), 8, 8);

    const corners = [_][4]f32{ .{ -1, -1, 0, 1 }, .{ 1, -1, 1, 1 }, .{ 1, 1, 1, 0 }, .{ -1, -1, 0, 1 }, .{ 1, 1, 1, 0 }, .{ -1, 1, 0, 0 } };
    var quads: [6]scene.Quad = undefined;
    for (&quads, corners) |*q, c| q.* = std.mem.zeroInit(scene.Quad, .{ .x = c[0], .y = c[1], .u = c[2], .v = c[3], .zmax = scene.ZMAX_ALL, .depth = 0.25 });
    const paint: [6]scene.PaintVertex = @splat(.{ .color = .{ 255, 0, 0, 255 } });
    const ranges = [_]scene.Range{
        std.mem.zeroInit(scene.Range, .{ .first = 0, .count = 6, .kind = .symbol, .prim = .quads, .atlas = .glyph }),
    };
    try g.uploadScene(a, .{ .vertices = &.{}, .indices = &.{}, .quads = &quads, .quad_paint = &paint, .ranges = &ranges });

    g.clear = .{ .r = 0, .g = 0, .b = 0, .a = 1 };
    var u = std.mem.zeroes(Uniforms);
    u.mvp = .{ 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1 };
    u.size_scale = 1;
    u.rot_cos = 1;
    u.clip_rect = scene.CLIP_NONE;
    const px = try g.renderOffscreen(a, u);
    defer a.free(px);
    const line = px[4 * 8 * 4 ..][0 .. 8 * 4];
    try std.testing.expect(line[4 * 4] > 40 and line[4 * 4] < 128);
    try std.testing.expectApproxEqAbs(@as(f32, @floatFromInt(line[4 * 4])), @as(f32, @floatFromInt(line[5 * 4])), 2);
    try std.testing.expectEqual(0, line[2 * 4]);
    try std.testing.expectEqual(0, line[7 * 4]);
}
