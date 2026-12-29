//! The GPU scene contract: the POD types every layout stage emits and every
//! backend draws. Informed by the battle-tested lookout/tile57 layouts (the
//! world-anchor + screen-offset split, map_align, paint-order depth), and
//! generalized for a style-spec renderer:
//!
//! - Geometry is TILE-LOCAL: positions are world units relative to the tile's
//!   NW corner, drawn with a per-tile matrix (Camera.mvpOrigin). Absolute
//!   world f32 quantizes visibly at depth; small values keep f32 exact.
//! - The S-52 gates (scamin, disp_cat) become a generic per-vertex zoom
//!   visibility window [zmin, zmax]. Zoom-only filter conjuncts bake into it
//!   at layout, the shader compares against the frame's fractional zoom, and
//!   a zoom change never re-runs layout. Quantized to 1/256 zoom steps.
//! - Paint is a SEPARATE stream. Stream A (Vertex/Quad) is geometry and
//!   never changes for a paint-only restyle; stream B (PaintVertex) is what
//!   a palette flip or setPaintProperty re-evaluates and re-uploads.
//!
//! Layout invariants a backend must keep (the vertex/uniform contract):
//! - (x, y) is transformed by the camera; (ox, oy) is added AFTER projection
//!   in reference px. That split is what keeps a symbol a constant screen
//!   size while its anchor rides the map, with no re-tessellation on zoom.
//! - map_align set means (ox, oy) is stated in the MAP frame: a rotated view
//!   must turn it by (rot_sin, rot_cos). A line edge always sets it — leave
//!   it and the pen shears to |cos(rotation)| of its width.
//! - depth: later paint = smaller. Opaque ranges may draw front-to-back with
//!   depth write as a pure optimization; everything else draws in paint
//!   order, test only. 0 always passes.

const std = @import("std");

/// Quantized fractional zoom for the per-vertex visibility window:
/// zoom * 256, saturating. u16 spans zoom 0..255 at 1/256 steps.
pub fn zq(zoom: f64) u16 {
    if (zoom <= 0) return 0;
    const q = zoom * 256.0;
    if (q >= 65535.0) return 65535;
    return @intFromFloat(q);
}

/// The always-visible window.
pub const ZMIN_ALL: u16 = 0;
pub const ZMAX_ALL: u16 = 65535;

pub const Flags = struct {
    /// (ox, oy) is stated in the map frame; the shader must rotate it.
    pub const map_align: u8 = 1 << 0;
};

/// One vertex of HOST overlay geometry: a world-space position relative to
/// the overlay frame's own origin, and a colour. 24 bytes.
///
/// This is the only geometry charttable draws that it did not build. A host
/// that keeps its own annotations above the map (a chartplotter's own ship and
/// targets, an editor's handles) tessellates them itself and hands over one
/// flat stream; charttable draws it after the scene, in the same encoder, so
/// the two cannot tear apart. See Gpu.setOverlay.
pub const OverlayVertex = extern struct {
    x: f32,
    y: f32,
    r: f32,
    g: f32,
    b: f32,
    a: f32,
};

/// The host's own drawing above the map: triangles, and letters over them.
/// All positions are world units from one origin, the one that the uniforms
/// of Gpu.setOverlay are built for. The slices are borrowed for the call.
pub const Overlay = struct {
    /// Changes when a list or the glyph atlas changes. With the generation of
    /// the last call, the backend uploads nothing. 0 is reserved.
    generation: u64,
    triangles: []const OverlayVertex = &.{},
    /// Six for each letter. The UV is the one of the regular glyph atlas.
    /// The host sets the zoom window to always visible, and `depth` to 0.
    letters: []const Quad = &.{},
    /// One for each vertex of `letters`.
    letter_paint: []const PaintVertex = &.{},
    /// The color around a letter with a `weight` above 0.
    halo: [4]f32 = .{ 0, 0, 0, 0 },

    /// The letters to upload: none when the two lists do not fit together.
    pub fn drawnLetters(o: Overlay) []const Quad {
        return if (o.letters.len == o.letter_paint.len) o.letters else &.{};
    }
};

/// One triangle vertex (stream A). 28 bytes.
pub const Vertex = extern struct {
    x: f32, // tile-local world units (world - tile NW corner)
    y: f32,
    ox: f32, // screen-space offset, reference px, added after projection
    oy: f32,
    zmin: u16, // visible while zmin <= zq(zoom) <= zmax
    zmax: u16,
    flags: u8, // Flags.*
    /// Width slope: log2 of how fast this vertex's offset should grow per
    /// zoom level, quantized by wscaleQ. The shader scales (ox, oy) by
    /// exp2(wscaleS(wscale_q) * zoom_t), so a line whose style width is a
    /// zoom curve keeps FOLLOWING the camera between rebuilds instead of
    /// holding the width it was built at and snapping on adoption — the
    /// per-adoption width snap of the zoom shake during a zoom.
    /// WSCALE_FLAT (the offsets don't move) is the value for everything
    /// that is not a zoom-curve line width.
    wscale_q: u8 = WSCALE_FLAT,
    /// How much of its opacity this vertex lacks: 0 for all of it, 255 for nothing
    /// left. A soft edge goes from 0 to 255, and a line that is thinner than a pixel
    /// is paler. See fadeQ.
    fade_q: u8 = 0,
    _pad: u8 = 0,
    depth: f32, // paint-order depth in (0,1): later paint = smaller
};

/// Vertex.fade_q for a share of the full opacity.
pub fn fadeQ(strength: f64) u8 {
    return @intFromFloat(@round((1 - std.math.clamp(strength, 0, 1)) * 255));
}

/// wscale_q for "the offset does not vary with zoom".
pub const WSCALE_FLAT: u8 = 128;

/// Quantize a width slope (log2 of width ratio per zoom level) for
/// Vertex.wscale_q: bias 128, 1/32 of a doubling per step, clamped to
/// [-4, +3.97]. The worst quantization error is half a step — under 1.1%
/// of width per level of drift, well below what the eye reads as a snap.
pub fn wscaleQ(s: f64) u8 {
    const q = @round(s * 32.0) + 128.0;
    return @intFromFloat(std.math.clamp(q, 0, 255));
}

/// The slope a quantized wscale_q states.
pub fn wscaleS(q: u8) f64 {
    return (@as(f64, @floatFromInt(q)) - 128.0) / 32.0;
}

/// One textured-quad vertex (stream A): a sprite or an SDF glyph. Six per
/// quad (two triangles), non-indexed. 40 bytes.
///
/// flip / tangent_q keep a line-following text run upright: when flip is
/// set, the shader negates (ox, oy) — a 180° turn about the anchor — for
/// vertices whose run, once the view rotation is added, would read into the
/// screen's left half-plane (cos(angle + view_rotation) < 0), where
/// angle = tangent_q / 256 * 2π. flip=0 leaves tangent_q unused.
pub const Quad = extern struct {
    x: f32, // tile-local anchor
    y: f32,
    ox: f32, // corner offset, reference px, already rotated to the glyph run
    oy: f32,
    u: f32, // atlas UV [0,1]
    v: f32,
    weight: f32, // SDF sharpen: 0 for a sprite, >0 emboldens a glyph
    zmin: u16,
    zmax: u16,
    flags: u8,
    flip: u8,
    tangent_q: u8,
    _pad: u8 = 0,
    depth: f32,
};

/// Stream B: evaluated paint, one per stream-A vertex (triangle vertices and
/// quad vertices each get their own stream-B buffer). Straight alpha. A
/// sprite ignores it; an SDF glyph tints by it.
///
/// A property that depends on BOTH zoom and the feature cannot be refilled
/// per frame (each feature has its own curve) and cannot be baked (it has to
/// follow the camera), so the layout evaluates it at the two integer zooms
/// bracketing the build and the shader mixes by Uniforms.zoom_t. That second
/// value rides a PARALLEL stream rather than widening this one: a scene with
/// no such property carries no extra bytes at all, and the backend binds the
/// same buffer twice so the shader's mix collapses to a no-op.
pub const PaintVertex = extern struct {
    color: [4]u8,
};

/// What a range draws — picks a pipeline, never the order. Order is
/// paint_key alone.
pub const Kind = enum(u8) {
    area = 0,
    pattern = 1,
    line = 2,
    symbol = 3,
    text = 4,
    raster = 5,
};

pub const Prim = enum(u8) {
    triangles = 0, // range.first/count index the index buffer
    quads = 1, // range.first/count are quad-buffer vertices (6 per quad)
};

/// Which atlas texture a quads range samples.
pub const Atlas = enum(u8) {
    none = 0,
    sprite = 1,
    glyph = 2,
    glyph_bold = 3,
    glyph_italic = 4,
};

pub const AtlasBit = struct {
    pub fn bit(a: Atlas) u8 {
        return @as(u8, 1) << @as(u3, @intCast(@backingInt(a)));
    }
};

/// The five pipelines. One enum for every backend — Metal folding raster
/// into sprite or D3D12 keeping it separate is a backend detail; the
/// classification is shared.
pub const Pipeline = enum(u8) {
    fill = 0, // flat-color triangles, color per stream-B vertex
    pattern = 1, // area fill tiled from a pattern cell
    sprite = 2, // symbol quads from the sprite atlas
    sdf = 3, // SDF glyph quads with halo tiers
    raster = 4, // world-space textured quads (raster sources)
};

pub const NO_PATTERN: u32 = 0xFFFF_FFFF;

/// One image the scene carries its own texture for, indexed by Range.pattern.
///
/// Two uses, same table: an area-fill PATTERN cell (w and h ARE the on-screen
/// period in device px; the host tiles it per fragment, phase-anchored to the
/// WORLD origin so it rides the map under a pan instead of swimming), and a
/// RASTER tile (the whole image mapped once across its quad, sampled 0..1).
pub const PatternCell = struct {
    w: u32,
    h: u32,
    rgba: []const u8,
};

/// A contiguous slice of ONE buffer drawing with ONE pipeline. Ranges are
/// sorted by paint_key (opaque — compare, never decode); draw them in order
/// and the frame is correct.
pub const Range = extern struct {
    first: u32, // into indices (triangles) or quad vertices (quads)
    count: u32,
    paint_key: u32,
    pattern: u32 = NO_PATTERN, // into the scene's patterns, pattern ranges only
    /// The bounds of the tile this range's geometry came from, world units
    /// in the scene frame. See CLIP_NONE. Triangle ranges only. Every other
    /// range is set to CLIP_NONE.
    clip: [4]f32 = CLIP_NONE,
    kind: Kind,
    prim: Prim,
    atlas: Atlas = .none,
    flags: u8 = 0, // FLAG_*
    /// The SDF halo color for a text range, straight-alpha RGBA, valid only
    /// with FLAG_HALO. Without the flag the halo is the scene's effective
    /// background — right for a chart (S-52 halos ARE the background) and the
    /// only sane default for a style that sets no text-halo-color.
    halo: [4]u8 = .{ 0, 0, 0, 0 },
    /// How far the whole range moves, reference px, right and down. The move turns with
    /// the map, or stays with FLAG_SHIFT_SCREEN. Its clip moves too.
    shift: [2]f32 = .{ 0, 0 },

    pub const FLAG_OPAQUE: u8 = 1 << 0;
    pub const FLAG_HALO: u8 = 1 << 1;
    pub const FLAG_SHIFT_SCREEN: u8 = 1 << 2;
};

/// Per-frame host state the batch classification depends on. Zero-init is
/// NOT the default — it would claim no atlases uploaded.
pub const BatchOpts = struct {
    /// Host draws opaque triangle ranges in its own depth pre-pass first.
    exclude_opaque_tris: bool = false,
    /// Bit per Atlas the host actually uploaded (AtlasBit.bit). A quads
    /// range whose atlas is missing falls back: bold/italic → glyph;
    /// glyph/sprite missing entirely → the range is dropped.
    atlas_have: u8,
    /// SDF halo background (the style's effective background), premixed.
    halo: [4]f32,
};

/// One draw call. first/count index the same buffers Range does; a merged
/// draw is a wider slice. The two uniform fields are the only parts of the
/// block that vary per draw.
pub const Draw = extern struct {
    first: u32,
    count: u32,
    prim: Prim,
    pipeline: Pipeline,
    atlas: Atlas, // AFTER the missing-tier fallback
    /// 1 when `shift` stays with the screen, and does not turn with the map.
    shift_screen: u8 = 0,
    pattern: u32, // look up YOUR cell texture; derive cell_px from its size
    color: [4]f32, // the uniform's color (halo on SDF draws)
    /// Copied into Uniforms.clip_rect. The batcher resolves it, so a backend
    /// does not look it up.
    clip: [4]f32 = CLIP_NONE,
    /// Range.shift. A backend draws with Uniforms.moved.
    shift: [2]f32 = .{ 0, 0 },
};

/// The per-draw uniform block the shaders read, byte for byte. The layout is
/// not the host's to choose: it is the other half of the vertex contract.
/// std140 and C agree on this order: color at byte 96, clip_rect at 128, the
/// block 144 bytes.
pub const Uniforms = extern struct {
    mvp: [16]f32, // column-major tile-local -> clip (Camera.mvpOrigin)
    px_to_clip: [2]f32, // reference-px -> clip delta (the ox/oy channel)
    size_scale: f32, // pixel density x symbol size multiplier
    zoom: f32, // fractional zoom * 256, tested against zmin/zmax
    /// Camera zoom MINUS the scene's paint_zoom_floor. Equals fract(zoom)
    /// whenever the scene's bracket matches the camera (the steady state);
    /// mid-gesture it may leave [0, 1] while a rebuild is in flight. The
    /// shaders CLAMP it for the zoom-interpolated paint mix and use it raw
    /// for the line-width slope (Vertex.wscale_q), where extrapolating the
    /// slope is the continuous answer and snapping back to a bracket end is
    /// exactly the jump this field exists to remove.
    zoom_t: f32,
    /// World units per reference pixel, the reciprocal of Camera.worldToPx.
    /// It converts a vertex's screen-space (ox, oy) into a world delta, so the
    /// fragment stage tests the position a line's stroke covers against
    /// clip_rect instead of the position of its anchor.
    ///
    /// This slot held a per-vertex antimeridian wrap until it split every
    /// primitive lying across the half-world seam. The host picks the world
    /// copy now, in Camera.placeTileX and Camera.mvpOrigin.
    world_per_px: f32,
    rot_sin: f32,
    rot_cos: f32,
    color: [4]f32, // SDF halo background; SDF fragment stage only
    anchor_px: [2]f32, // pattern phase origin, framebuffer px
    cell_px: [2]f32, // pattern cell period, framebuffer px
    /// The tile a triangle draw belongs to, in the scene frame: (x0, y0, x1,
    /// y1). The fragment stage drops fragments outside it. See CLIP_NONE.
    clip_rect: [4]f32 = CLIP_NONE,

    /// The block for one draw: its clip, and its place when it is moved. The move is in
    /// the matrix, so the clip moves with it and no shader knows of it.
    pub fn moved(u: Uniforms, d: Draw) Uniforms {
        var out = u;
        out.clip_rect = d.clip;
        if (d.shift[0] == 0 and d.shift[1] == 0) return out;
        const s: f32 = if (d.shift_screen != 0) 0 else u.rot_sin;
        const c: f32 = if (d.shift_screen != 0) 1 else u.rot_cos;
        const by = [2]f32{ d.shift[0] * c - d.shift[1] * s, d.shift[0] * s + d.shift[1] * c };
        for (by, u.px_to_clip, 0..) |px, to_clip, i|
            for (0..4) |col| {
                out.mvp[col * 4 + i] += px * to_clip * u.size_scale * u.mvp[col * 4 + 3];
            };
        return out;
    }
};

/// The clip_rect that admits every fragment.
///
/// A triangle draw's clip is the bounds of the tile its geometry came from,
/// in world units in the scene frame. An MVT tile holds its features clipped
/// to its own bounds plus an overhang, so two neighbours both hold the strip
/// along the edge they share. A line's joins and caps are built from that
/// overhang, so it stays in the geometry. Painting it twice blends a
/// translucent fill twice, and the tile grid then shows through the map as a
/// lattice of darker strips, so the draw trims it. The test is in world space
/// because a scissor rect cannot express a tile under a rotated view.
///
/// CLIP_NONE covers the ranges with no tile of their own: symbols, whose
/// labels may overhang the tile holding the anchor, raster quads, which are
/// already one tile with no overhang, and the host overlay.
pub const CLIP_NONE: [4]f32 = .{ -1e30, -1e30, 1e30, 1e30 };

comptime {
    std.debug.assert(@sizeOf(Vertex) == 28);
    std.debug.assert(@sizeOf(Quad) == 40);
    std.debug.assert(@sizeOf(PaintVertex) == 4);
    std.debug.assert(@sizeOf(Range) == 48);
    std.debug.assert(@sizeOf(Uniforms) == 144);
    std.debug.assert(@offsetOf(Uniforms, "color") == 96);
    std.debug.assert(@offsetOf(Uniforms, "anchor_px") == 112);
    std.debug.assert(@offsetOf(Uniforms, "clip_rect") == 128);
}

/// Layout guard: packs the sizes the shaders and backends assume so an ABI
/// or struct-layout skew fails loudly at open instead of shading wrong.
pub fn abiLayout() u32 {
    return @sizeOf(Vertex) | (@as(u32, @sizeOf(Quad)) << 8) |
        (@as(u32, @sizeOf(Range)) << 16) | (@as(u32, @sizeOf(Uniforms)) << 24);
}

// The GLSL in shaders/vk declares these offsets by hand (there is no vertex
// descriptor generated from this file), and so does every backend that binds
// the streams. A silent drift here shades wrong rather than failing, so pin
// them: shaders/vk/README.md carries the same table.
test "vertex attribute offsets match what the shaders declare" {
    try std.testing.expectEqual(@as(usize, 0), @offsetOf(Vertex, "x"));
    try std.testing.expectEqual(@as(usize, 8), @offsetOf(Vertex, "ox"));
    try std.testing.expectEqual(@as(usize, 16), @offsetOf(Vertex, "zmin"));
    try std.testing.expectEqual(@as(usize, 18), @offsetOf(Vertex, "zmax"));
    try std.testing.expectEqual(@as(usize, 20), @offsetOf(Vertex, "flags"));
    // The width slope rides byte 1 of the same R32_UINT word the shaders
    // already fetch for flags.
    try std.testing.expectEqual(@as(usize, 21), @offsetOf(Vertex, "wscale_q"));
    try std.testing.expectEqual(@as(usize, 24), @offsetOf(Vertex, "depth"));

    try std.testing.expectEqual(@as(usize, 0), @offsetOf(Quad, "x"));
    try std.testing.expectEqual(@as(usize, 8), @offsetOf(Quad, "ox"));
    try std.testing.expectEqual(@as(usize, 16), @offsetOf(Quad, "u"));
    try std.testing.expectEqual(@as(usize, 24), @offsetOf(Quad, "weight"));
    try std.testing.expectEqual(@as(usize, 28), @offsetOf(Quad, "zmin"));
    try std.testing.expectEqual(@as(usize, 30), @offsetOf(Quad, "zmax"));
    // The shaders read one R32_UINT here and unpack it: flags in byte 0,
    // flip in byte 1, tangent_q in byte 2.
    try std.testing.expectEqual(@as(usize, 32), @offsetOf(Quad, "flags"));
    try std.testing.expectEqual(@as(usize, 33), @offsetOf(Quad, "flip"));
    try std.testing.expectEqual(@as(usize, 34), @offsetOf(Quad, "tangent_q"));
    try std.testing.expectEqual(@as(usize, 36), @offsetOf(Quad, "depth"));

    // And the zoom window really is one 32-bit word: zmin low, zmax high.
    const v = Vertex{ .x = 0, .y = 0, .ox = 0, .oy = 0, .zmin = 0x1234, .zmax = 0x5678, .flags = 1, .depth = 0 };
    const word = std.mem.bytesAsValue(u32, std.mem.asBytes(&v)[16..20]).*;
    try std.testing.expectEqual(@as(u32, 0x5678_1234), word);
}

test "wscale quantizes around flat and clamps" {
    try std.testing.expectEqual(WSCALE_FLAT, wscaleQ(0));
    try std.testing.expectEqual(@as(f64, 0), wscaleS(WSCALE_FLAT));
    // One doubling per level survives the round trip exactly.
    try std.testing.expectEqual(@as(f64, 1), wscaleS(wscaleQ(1)));
    try std.testing.expectEqual(@as(f64, -1), wscaleS(wscaleQ(-1)));
    // Quantization error is bounded by half a step.
    try std.testing.expect(@abs(wscaleS(wscaleQ(0.7)) - 0.7) <= 0.5 / 32.0);
    // Saturation, not wraparound, at the extremes.
    try std.testing.expectEqual(@as(u8, 0), wscaleQ(-100));
    try std.testing.expectEqual(@as(u8, 255), wscaleQ(100));
}

test "zq quantizes and saturates" {
    try std.testing.expectEqual(@as(u16, 0), zq(-1.0));
    try std.testing.expectEqual(@as(u16, 0), zq(0.0));
    try std.testing.expectEqual(@as(u16, 256 * 12), zq(12.0));
    try std.testing.expectEqual(@as(u16, 3200), zq(12.5));
    try std.testing.expectEqual(@as(u16, 65535), zq(300.0));
}
