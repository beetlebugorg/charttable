//! One test of the host overlay for each renderer (Gpu.setOverlay). A renderer
//! runs it on the platform that has it.

const std = @import("std");
const scene = @import("../scene/types.zig");

/// `g` is a new Gpu of 64 x 64 pixels, with no scene and no atlas.
pub fn run(g: anytype, comptime Uniforms: type) !void {
    const a = std.testing.allocator;
    var u = std.mem.zeroes(Uniforms);
    u.mvp = .{ 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1 };
    u.size_scale = 1;
    u.rot_cos = 1;
    u.zoom = 2560;

    const blue = [4]u8{ 0, 0, 255, 255 };
    const red = [4]u8{ 255, 0, 0, 255 };
    const green = [4]u8{ 0, 255, 0, 255 };

    // A blue triangle over the whole view, and one letter over the upper half.
    var tri: [3]scene.OverlayVertex = undefined;
    for (&tri, [_][2]f32{ .{ -1, -1 }, .{ 3, -1 }, .{ -1, 3 } }) |*v, p|
        v.* = .{ .x = p[0], .y = p[1], .r = 0, .g = 0, .b = 1, .a = 1 };
    var letter: [6]scene.Quad = undefined;
    const corners = [_][4]f32{ .{ -1, 0, 0, 1 }, .{ 1, 0, 1, 1 }, .{ 1, 1, 1, 0 }, .{ -1, 0, 0, 1 }, .{ 1, 1, 1, 0 }, .{ -1, 1, 0, 0 } };
    for (&letter, corners) |*q, c| q.* = std.mem.zeroInit(scene.Quad, .{
        .x = c[0],
        .y = c[1],
        .u = c[2],
        .v = c[3],
        .weight = 0.3,
        .zmax = scene.ZMAX_ALL,
    });
    const paint: [6]scene.PaintVertex = @splat(.{ .color = red });
    var o = scene.Overlay{ .generation = 1, .triangles = &tri, .letters = &letter, .letter_paint = &paint, .halo = .{ 0, 1, 0, 1 } };

    // With no glyph atlas the triangle draws, and the letter does not.
    try g.setOverlay(o, u);
    try expect(g, a, u, .{ blue, blue, blue, blue });

    // The distance field rises from the left to the right: nothing, then the
    // halo, then the letter.
    var atlas: [16 * 4][4]u8 = undefined;
    for (&atlas, 0..) |*px, i| px.* = @splat(@intCast(i % 16 * 17));
    try g.uploadGlyphAtlas(std.mem.sliceAsBytes(&atlas), 16, 4);
    try expect(g, a, u, .{ blue, green, red, blue });

    // The same generation sends nothing, also when the lists are others.
    o.letters = &.{};
    o.letter_paint = &.{};
    try g.setOverlay(o, u);
    try expect(g, a, u, .{ blue, green, red, blue });
    o.generation = 2;
    try g.setOverlay(o, u);
    try expect(g, a, u, .{ blue, blue, blue, blue });

    // Letters and paint that do not fit together draw no letter.
    o = .{ .generation = 3, .triangles = &tri, .letters = &letter, .letter_paint = paint[0..5] };
    try g.setOverlay(o, u);
    try expect(g, a, u, .{ blue, blue, blue, blue });

    // Letters with no triangle, and then nothing at all.
    o = .{ .generation = 4, .letters = &letter, .letter_paint = &paint, .halo = .{ 0, 1, 0, 1 } };
    try g.setOverlay(o, u);
    const px = try g.renderOffscreen(a, u);
    defer a.free(px);
    try std.testing.expectEqual(red, at(px, 60, 16));
    g.clearOverlay();
    const none = try g.renderOffscreen(a, u);
    defer a.free(none);
    try std.testing.expect(!std.meta.eql(red, at(none, 60, 16)));
}

/// The pixels left, in the halo, and in the letter in the upper half, and one
/// in the lower half.
fn expect(g: anytype, a: std.mem.Allocator, u: anytype, want: [4][4]u8) !void {
    const px = try g.renderOffscreen(a, u);
    defer a.free(px);
    const got = [4][4]u8{ at(px, 8, 16), at(px, 39, 16), at(px, 60, 16), at(px, 60, 48) };
    try std.testing.expectEqual(want, got);
}

fn at(px: []const u8, x: usize, y: usize) [4]u8 {
    return px[(y * 64 + x) * 4 ..][0..4].*;
}
