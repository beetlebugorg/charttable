// Area fills tiled from a pattern cell. A port of shaders/vk/pattern.vert.
// prelude.glsl comes first.
layout(location = 0) in vec2  a_pos;
layout(location = 1) in vec2  a_off;
layout(location = 2) in uint  a_zwin;
layout(location = 3) in uint  a_flags;
layout(location = 4) in float a_depth;

out vec2 v_anchor;
out vec2 v_world;

vec2 world_of(vec2 p, vec2 off) {
    vec2 back = vec2( off.x * u.rot_cos + off.y * u.rot_sin,
                     -off.x * u.rot_sin + off.y * u.rot_cos);
    return p + back * u.size_scale * u.world_per_px;
}

void main() {
    vec4 clip = u.mvp * vec4(a_pos, 0.0, 1.0);
    vec2 off = a_off;
    if ((a_flags & 1u) != 0u) {
        off = vec2(off.x * u.rot_cos - off.y * u.rot_sin,
                   off.x * u.rot_sin + off.y * u.rot_cos);
    }
    clip.xy += off * u.px_to_clip * u.size_scale * clip.w;
    clip.z = a_depth * clip.w;

    float zmin = float(a_zwin & 0xFFFFu);
    float zmax = float(a_zwin >> 16);
    bool vis = zmin <= u.zoom && u.zoom <= zmax;
    gl_Position = vis ? clip : vec4(0.0, 0.0, 2.0, 1.0);
    v_anchor = u.anchor_px;
    v_world = world_of(a_pos, off);
}
