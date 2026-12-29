// charttable chart shaders — Metal Shading Language.
//
// Ported from lookout/tile57 (tile57 shaders/lookout.metal) and rewritten for
// charttable's scene contract (src/scene/types.zig). Compiled at runtime by
// metal_shim.m (newLibraryWithSource), so there is no offline shader toolchain.
//
// Vertices are fetched by index from the raw scene buffers instead of through
// a vertex descriptor. TWO vertex streams: geometry rides [[buffer(0)]]
// (scene.Vertex / scene.Quad) and evaluated paint rides [[buffer(1)]]
// (scene.PaintVertex, one entry per stream-A vertex) — a paint-only restyle
// re-uploads stream B and never touches geometry. The uniform block sits at
// [[buffer(2)]] in the vertex stage and [[buffer(1)]] in the fragment stage.
//
// The structs below must stay byte-identical to scene/types.zig: Vertex 28 B,
// Quad 40 B, PaintVertex 4 B, Uniforms 128 B. The static_asserts turn a
// layout skew into a loud failure at pipeline build instead of a wrong frame.

#include <metal_stdlib>
using namespace metal;

// ---- shared uniform block (== scene.Uniforms, 128 bytes) --------------------
struct U {
    float4x4 mvp;        // column-major tile-local -> clip (Camera.mvpOrigin)
    float2   px_to_clip; // reference-px -> clip delta (the ox/oy channel)
    float    size_scale; // pixel density x symbol size multiplier
    float    zoom;       // fractional zoom * 256, tested against zmin/zmax
    float    zoom_t;     // fract(zoom): mix factor for zoom-interpolated paint
    float    world_per_px; // world units per reference px (offset -> world)
    float    rot_sin;
    float    rot_cos;
    float4   color;      // SDF halo background; SDF fragment stage only
    float2   anchor_px;  // pattern phase origin, framebuffer px
    float2   cell_px;    // pattern cell period, framebuffer px
    float4   clip_rect;  // the tile a triangle draw may paint: x0, y0, x1, y1
};
static_assert(sizeof(U) == 144, "U must match scene.Uniforms (144 B)");

// ---- vertex streams (== scene/types.zig structs) ----------------------------
struct Vertex {                 // scene.Vertex, 28 B
    // packed_float2 keeps the stride EXACTLY the CPU struct's — natural float2
    // alignment would round a mixed layout up and shear the stream.
    packed_float2 pos;          // tile-local world units (world - tile NW)
    packed_float2 off;          // screen offset, reference px, post-projection
    ushort zmin;                // visible while zmin <= u.zoom <= zmax
    ushort zmax;
    uchar  flags;               // bit 0: map_align
    uchar  wscale;              // width slope: log2 per level, biased 128, 1/32 steps
    uchar  fade;                // the share of the opacity it lacks, 255 for all
    uchar  pad1;
    float  depth;               // paint-order depth (0,1), later = smaller
};
static_assert(sizeof(Vertex) == 28, "Vertex must match scene.Vertex (28 B)");

struct Paint {                  // scene.PaintVertex, 4 B — stream B
    uchar4 color;               // straight-alpha RGBA
};
static_assert(sizeof(Paint) == 4, "Paint must match scene.PaintVertex (4 B)");

struct Quad {                   // scene.Quad, 40 B
    packed_float2 pos;          // tile-local anchor
    packed_float2 off;          // corner offset, reference px, run-rotated
    packed_float2 uv;           // atlas UV [0,1]
    float  weight;              // SDF halo/embolden width (0 for a sprite)
    ushort zmin;
    ushort zmax;
    uchar  flags;               // bit 0: map_align
    uchar  flip;                // 180-degree upright flip enable
    uchar  tangent_q;           // run angle, /256 turns
    uchar  pad;
    float  depth;
};
static_assert(sizeof(Quad) == 40, "Quad must match scene.Quad (40 B)");

constant uint FLAG_MAP_ALIGN = 1u;

// Longitude is cyclic, so a tile has a world copy every 1.0 world units and
// one of them is drawn. The host picks it, once per tile (Camera.placeTileX)
// and once per scene in the matrix (Camera.mvpOrigin wraps its x delta).
// Picking it here, per vertex, split every primitive lying across the
// half-world seam: the corners on one side moved a whole world and the
// corners on the other did not, so a coastline drew as a band stretched
// across the map.
static inline float4 project(constant U &u, float2 p) {
    return u.mvp * float4(p, 0.0, 1.0);
}

// The per-vertex zoom visibility window: zmin/zmax quantized to 1/256 zoom
// steps (scene.zq), compared against the frame's fractional zoom. Inclusive
// on both ends. This replaces lookout's cat_mask/scamin gates.
static inline bool gate(constant U &u, ushort zmin, ushort zmax) {
    return float(zmin) <= u.zoom && u.zoom <= float(zmax);
}

// (ox, oy) is added AFTER projection, in reference px. map_align means it is
// stated in the MAP frame: a rotated view must turn it by (rot_sin, rot_cos)
// or the pen shears to |cos(rotation)| of its width.
static inline float2 screen_offset(constant U &u, float2 off, uchar flags) {
    if ((flags & FLAG_MAP_ALIGN) != 0u) {
        off = float2(off.x * u.rot_cos - off.y * u.rot_sin,
                     off.x * u.rot_sin + off.y * u.rot_cos);
    }
    return off;
}

// ---- fill: flat-colour triangles (area fills, line work) --------------------
// Colour comes from the PAINT stream, one entry per vertex — ranges of
// differently-coloured fills merge into one draw.
struct FillOut {
    float4 pos [[position]];
    float4 color;
    float2 world;
};

// The zoom-interpolated pair: buffer(3) is the same property one integer
// zoom up. When no layer needs one the host binds buffer(1) here too, so the
// mix collapses to a no-op and costs a scene with no such property nothing.
// zoom_t is CLAMPED here: mid-gesture it can leave [0,1] while the
// re-bracketing rebuild is in flight, and holding the end color beats
// wrapping to the far one.
static inline float4 paint_of(const device Paint *lo, const device Paint *hi,
                              uint vid, constant U &u) {
    float4 a = float4(lo[vid].color) / 255.0;
    float4 b = float4(hi[vid].color) / 255.0;
    return mix(a, b, clamp(u.zoom_t, 0.0, 1.0));
}

// The world position a vertex's fragments cover: the vertex position plus its
// screen-space (ox, oy) converted to world units. The offset is applied after
// projection, so a line's stroke reaches ground its anchor does not, and a
// clip test against the anchor alone cuts the stroke along its length.
//
// Undoing the projection needs no inverse. The linear part of mvp is scale
// times rotation, so R(-view) applied to the offset and divided by pixels per
// world unit gives the world delta of the clip-space offset.
static inline float2 world_of(constant U &u, float2 p, float2 off) {
    float2 back = float2(off.x * u.rot_cos + off.y * u.rot_sin,
                        -off.x * u.rot_sin + off.y * u.rot_cos);
    return p + back * u.size_scale * u.world_per_px;
}

// A tile's triangles paint their own tile. The geometry keeps the buffered
// overhang a line's joins are built from, and the draw trims it
// (scene.CLIP_NONE). A draw with no tile of its own is set to CLIP_NONE and
// pays one compare.
static inline bool clipped(constant U &u, float2 world) {
    return world.x < u.clip_rect.x || world.y < u.clip_rect.y ||
           world.x > u.clip_rect.z || world.y > u.clip_rect.w;
}

vertex FillOut fill_vert(uint vid [[vertex_id]],
                         const device Vertex *verts [[buffer(0)]],
                         const device Paint *paint [[buffer(1)]],
                         constant U &u [[buffer(2)]],
                         const device Paint *paint_hi [[buffer(3)]]) {
    Vertex v = verts[vid];
    float4 clip = project(u, v.pos);
    float2 off = screen_offset(u, v.off, v.flags);
    // The baked width slope: a zoom-curve line width keeps following the
    // camera between rebuilds (scene.Vertex.wscale_q). wscale == 128 states
    // slope 0 and the factor collapses to 1. zoom_t is deliberately NOT
    // clamped — past the bracket the slope extrapolates, which is the
    // continuous answer while the re-bracketing rebuild lands.
    off *= exp2((float(v.wscale) - 128.0) * (1.0 / 32.0) * u.zoom_t);
    clip.xy += off * u.px_to_clip * u.size_scale * clip.w;
    clip.z = v.depth * clip.w; // paint-order depth (ortho: w = 1)
    FillOut out;
    out.pos = gate(u, v.zmin, v.zmax) ? clip : float4(0.0, 0.0, 2.0, 1.0); // z=2 -> clipped
    out.color = paint_of(paint, paint_hi, vid, u);
    out.color.a *= 1.0 - float(v.fade) * (1.0 / 255.0);
    out.world = world_of(u, v.pos, off);
    return out;
}

fragment float4 fill_frag(FillOut in [[stage_in]], constant U &u [[buffer(1)]]) {
    if (clipped(u, in.world)) discard_fragment();
    return in.color;
}

// ---- pattern: area fills tiled from a pattern cell --------------------------
// The tessellated polygon interior projects like fill_vert; the tiling is done
// per-fragment so the cell keeps a constant screen size and stays ANCHORED TO
// THE WORLD under a pan instead of swimming with the screen.
struct PatternOut {
    float4 pos [[position]];
    float2 anchor;
    float2 cell;
    float2 world;
};

vertex PatternOut pattern_vert(uint vid [[vertex_id]],
                               const device Vertex *verts [[buffer(0)]],
                               constant U &u [[buffer(2)]]) {
    Vertex v = verts[vid];
    float4 clip = project(u, v.pos);
    float2 off = screen_offset(u, v.off, v.flags);
    clip.xy += off * u.px_to_clip * u.size_scale * clip.w;
    clip.z = v.depth * clip.w; // paint-order depth: patterns depth-test too
    PatternOut out;
    out.pos = gate(u, v.zmin, v.zmax) ? clip : float4(0.0, 0.0, 2.0, 1.0);
    out.anchor = u.anchor_px;
    out.cell = u.cell_px;
    out.world = world_of(u, v.pos, off);
    return out;
}

// Phase = (fragment - world-origin) / cell, both in framebuffer px: a pan moves
// both by the same amount, so the pattern is fixed to the map, not the screen.
fragment float4 pattern_frag(PatternOut in [[stage_in]],
                             texture2d<float> cell [[texture(0)]],
                             sampler smp [[sampler(0)]],
                             constant U &u [[buffer(1)]]) {
    if (clipped(u, in.world)) discard_fragment();
    float2 sz = max(in.cell, float2(1.0));
    float2 uv = fract((in.pos.xy - in.anchor) / sz);
    float4 c = cell.sample(smp, uv);
    if (c.a < 0.02) discard_fragment(); // pattern cells are mostly transparent
    return c;
}

// ---- sprite/SDF quads: symbols and text --------------------------------------
struct QuadOut {
    float4 pos [[position]];
    float2 uv;
    float4 color;
    float  weight;
};

vertex QuadOut sprite_vert(uint vid [[vertex_id]],
                           const device Quad *verts [[buffer(0)]],
                           const device Paint *paint [[buffer(1)]],
                           constant U &u [[buffer(2)]],
                           const device Paint *paint_hi [[buffer(3)]]) {
    Quad v = verts[vid];
    float tangent = float(v.tangent_q) / 256.0 * 6.2831853071795864;

    float4 clip = project(u, v.pos);
    float2 off = v.off;
    // Keep a tangent-rotated run (line-following text) upright: if the run,
    // once the view rotation is added, would read into the screen's left
    // half-plane, turn it 180 degrees about the anchor.
    if (v.flip != 0 && (cos(tangent) * u.rot_cos - sin(tangent) * u.rot_sin) < 0.0) {
        off = -off;
    }
    off = screen_offset(u, off, v.flags);
    clip.xy += off * u.px_to_clip * u.size_scale * clip.w;
    clip.z = v.depth * clip.w; // paint-order depth: quads lose to later fills

    QuadOut out;
    out.pos = gate(u, v.zmin, v.zmax) ? clip : float4(0.0, 0.0, 2.0, 1.0);
    out.uv = v.uv;
    out.color = paint_of(paint, paint_hi, vid, u);
    out.weight = v.weight;
    return out;
}

fragment float4 sprite_frag(QuadOut in [[stage_in]],
                            texture2d<float> atlas [[texture(0)]],
                            sampler smp [[sampler(0)]]) {
    // Authored colours MODULATED by the paint stream: every symbol bakes
    // white there, so a sprite keeps its texels, while a raster tile mid
    // cross-fade rides its ramping alpha (map_object.tickFade). Fully
    // transparent fragments are DISCARDED: no quad pipeline writes depth,
    // but a faded-out tile's pixels would still blend for nothing, and the
    // discard removes a fully faded tile outright.
    float4 c = atlas.sample(smp, in.uv) * in.color;
    if (c.a < (1.0 / 255.0)) discard_fragment();
    return c;
}

// SDF text: sample the signed-distance field (.r), antialias by the size of
// a pixel in the glyph, tint by the PAINT stream. `weight` is the halo /
// embolden width in SDF field units (0 = none); the halo renders in the
// color the host stamped on the draw (u.color) — the style's
// text-halo-color, or the frame's effective background — so night text is not
// trapped inside a glaring light outline.
//
// SDF_EDGE is where fontnik puts the glyph outline: byte 191 of 255 (cutoff
// 0.25), with distance running 255/8 per px of a 24-px em. Thresholding at
// 0.5 instead would dilate every glyph by 2 em-px on each side — legible, but
// visibly bolder than the reference render.
constant float SDF_EDGE = 191.0 / 255.0;

fragment float4 sdf_frag(QuadOut in [[stage_in]],
                         constant U &u [[buffer(1)]],
                         texture2d<float> atlas [[texture(0)]],
                         sampler smp [[sampler(0)]]) {
    float d = atlas.sample(smp, in.uv).r;
    // One px of the glyph is 1/8 of the field. The derivative of the field itself
    // is 0 where a thin stroke lies evenly on two pixels, and the stroke is gone.
    float2 px = in.uv * float2(atlas.get_width(), atlas.get_height());
    float w = 0.105 * sqrt(0.5 * (dot(dfdx(px), dfdx(px)) + dot(dfdy(px), dfdy(px))));
    float a = smoothstep(SDF_EDGE - w, SDF_EDGE + w, d);
    if (in.weight > 0.0) {
        float halo_a = smoothstep(SDF_EDGE - in.weight - w, SDF_EDGE - in.weight + w, d);
        float cov = max(a, halo_a);
        if (cov <= 0.0) discard_fragment();
        float3 col = mix(u.color.rgb, in.color.rgb, a);
        return float4(col, cov * in.color.a);
    }
    if (a <= 0.0) discard_fragment();
    return float4(in.color.rgb, in.color.a * a);
}


// ---- the host overlay pass --------------------------------------------------
//
// Geometry the HOST hands over already tessellated, drawn after the scene in
// the same encoder: a chartplotter's own ship, its targets and its routes, or
// any annotation an embedder keeps above the map. charttable neither builds
// nor styles it — it owns the surface, so it is the only thing that can draw
// it in the right place in the frame.
//
// The stream is world-space positions relative to the frame's own origin, with
// a colour per vertex. The host supplies the matching uniform (an mvp built
// for that origin), so this shader reads only mvp.
struct OverlayVertex {          // scene.OverlayVertex, 24 B
    // packed_float2/4 hold the stride at 24; natural alignment would pad to 32
    // and shear the stream.
    packed_float2 world;
    packed_float4 color;
};
static_assert(sizeof(OverlayVertex) == 24, "OverlayVertex must match scene.OverlayVertex");

struct OverlayOut {
    float4 pos [[position]];
    float4 color;
};

vertex OverlayOut overlay_vert(uint vid [[vertex_id]],
                               const device OverlayVertex *verts [[buffer(0)]],
                               constant U &u [[buffer(2)]]) {
    OverlayVertex v = verts[vid];
    // The host places the whole frame at once, in the matrix
    // (Camera.mvpOrigin). See project() above.
    float4 clip = u.mvp * float4(v.world, 0.0, 1.0);
    // z = 0 is the near plane. Every paint-order depth the scene writes is in
    // (0,1), so a depth-test-only overlay pass is never hidden by the map it
    // annotates — and it writes no depth, so it cannot hide the map either.
    clip.z = 0.0;
    OverlayOut out;
    out.pos = clip;
    out.color = v.color;
    return out;
}

fragment float4 overlay_frag(OverlayOut in [[stage_in]]) {
    return in.color;
}
