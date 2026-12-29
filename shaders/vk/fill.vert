#version 450
// charttable fill vertex shader (Vulkan / SDL_GPU): flat-color triangles —
// area fills and line work. The contract is src/scene/types.zig;
// shaders/metal.metal is its reference statement and this must match it.
//
// TWO streams: geometry in binding 0 (scene.Vertex, 28 B), evaluated paint in
// binding 1 (scene.PaintVertex, 4 B), fetched by the same vertex index. A
// paint-only restyle re-uploads binding 1 and never touches geometry.

layout(location = 0) in vec2  a_pos;    // tile-local world units
layout(location = 1) in vec2  a_off;    // screen offset, reference px
layout(location = 2) in uint  a_zwin;   // zmin | zmax<<16
layout(location = 3) in uint  a_flags;  // bit 0: map_align (low byte); byte 1: width slope (wscale_q); byte 2: fade_q
layout(location = 4) in float a_depth;  // paint-order depth (0,1)
layout(location = 5) in vec4  a_color;    // stream B, UNORM8x4 straight alpha
// The zoom-interpolated pair's upper half: the same property one integer
// zoom up, mixed by u.zoom_t. A scene with no such property binds stream B
// here too, so the mix collapses to a no-op and costs nothing.
layout(location = 6) in vec4  a_color_hi;

layout(set = 1, binding = 0) uniform U {
    mat4  mvp;
    vec2  px_to_clip;
    float size_scale;
    float zoom;       // fractional zoom * 256
    float zoom_t;
    float world_per_px;
    float rot_sin;
    float rot_cos;
    vec4  color;
    vec2  anchor_px;
    vec2  cell_px;
    vec4  clip_rect;
} u;

layout(location = 0) out vec4 v_color;
layout(location = 1) out vec2 v_world;

// Longitude is cyclic, so a tile has a world copy every 1.0 world units and
// one of them is drawn. The host picks it, once per tile (Camera.placeTileX)
// and once per scene in the matrix (Camera.mvpOrigin wraps its x delta).
// Picking it here, per vertex, split every primitive lying across the
// half-world seam.
vec4 project(vec2 p) {
    return u.mvp * vec4(p, 0.0, 1.0);
}

// The world position a vertex's fragments cover: the vertex position plus its
// screen-space (ox, oy) converted to world units. The offset is applied after
// projection, so a line's stroke reaches ground its anchor does not, and a
// clip test against the anchor alone cuts the stroke along its length.
//
// Undoing the projection needs no inverse. The linear part of mvp is scale
// times rotation, so R(-view) applied to the offset and divided by pixels per
// world unit gives the world delta of the clip-space offset.
vec2 world_of(vec2 p, vec2 off) {
    vec2 back = vec2( off.x * u.rot_cos + off.y * u.rot_sin,
                     -off.x * u.rot_sin + off.y * u.rot_cos);
    return p + back * u.size_scale * u.world_per_px;
}

// The per-vertex zoom visibility window, quantized to 1/256 zoom steps and
// inclusive at both ends. This replaces lookout's scamin / cat_mask gates.
bool gate(uint zwin) {
    float zmin = float(zwin & 0xFFFFu);
    float zmax = float(zwin >> 16);
    return zmin <= u.zoom && u.zoom <= zmax;
}

// (ox, oy) is added AFTER projection, in reference px. map_align means it is
// stated in the MAP frame: a rotated view must turn it, or the pen shears to
// |cos(rotation)| of its width.
vec2 screen_offset(vec2 off, uint flags) {
    if ((flags & 1u) != 0u) {
        off = vec2(off.x * u.rot_cos - off.y * u.rot_sin,
                   off.x * u.rot_sin + off.y * u.rot_cos);
    }
    return off;
}

void main() {
    vec4 clip = project(a_pos);
    vec2 off = screen_offset(a_off, a_flags);
    // The baked width slope (scene.Vertex.wscale_q, byte 1 of the flags
    // word): a zoom-curve line width keeps following the camera between
    // rebuilds. 128 states slope 0 and the factor collapses to 1. zoom_t is
    // deliberately NOT clamped here — past the bracket the slope
    // extrapolates, the continuous answer while the rebuild lands.
    float wslope = (float((a_flags >> 8) & 0xFFu) - 128.0) * (1.0 / 32.0);
    off *= exp2(wslope * u.zoom_t);
    clip.xy += off * u.px_to_clip * u.size_scale * clip.w;
    clip.z = a_depth * clip.w; // paint-order depth (ortho: w = 1)
    gl_Position = gate(a_zwin) ? clip : vec4(0.0, 0.0, 2.0, 1.0); // z=2 -> clipped
    // Clamped: mid-gesture zoom_t can leave [0,1]; hold the end color
    // rather than wrapping to the far one.
    v_color = mix(a_color, a_color_hi, clamp(u.zoom_t, 0.0, 1.0));
    v_color.a *= 1.0 - float((a_flags >> 16) & 0xFFu) * (1.0 / 255.0); // fade_q
    v_world = world_of(a_pos, off);
}
