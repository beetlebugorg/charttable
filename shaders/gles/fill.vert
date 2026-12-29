// charttable fill vertex shader (OpenGL ES 3.0): flat-color triangles, for
// area fills and line work. A port of shaders/vk/fill.vert. Keep the two in
// step. prelude.glsl comes first.
layout(location = 0) in vec2  a_pos;
layout(location = 1) in vec2  a_off;
layout(location = 2) in uint  a_zwin;
layout(location = 3) in uint  a_flags;
layout(location = 4) in float a_depth;
layout(location = 5) in vec4  a_color;
layout(location = 6) in vec4  a_color_hi;

out vec4 v_color;
out vec2 v_world;

vec2 world_of(vec2 p, vec2 off) {
    vec2 back = vec2( off.x * u.rot_cos + off.y * u.rot_sin,
                     -off.x * u.rot_sin + off.y * u.rot_cos);
    return p + back * u.size_scale * u.world_per_px;
}

bool gate(uint zwin) {
    float zmin = float(zwin & 0xFFFFu);
    float zmax = float(zwin >> 16);
    return zmin <= u.zoom && u.zoom <= zmax;
}

vec2 screen_offset(vec2 off, uint flags) {
    if ((flags & 1u) != 0u) {
        off = vec2(off.x * u.rot_cos - off.y * u.rot_sin,
                   off.x * u.rot_sin + off.y * u.rot_cos);
    }
    return off;
}

void main() {
    vec4 clip = u.mvp * vec4(a_pos, 0.0, 1.0);
    vec2 off = screen_offset(a_off, a_flags);
    float wslope = (float((a_flags >> 8) & 0xFFu) - 128.0) * (1.0 / 32.0);
    off *= exp2(wslope * u.zoom_t);
    clip.xy += off * u.px_to_clip * u.size_scale * clip.w;
    clip.z = a_depth * clip.w;
    gl_Position = gate(a_zwin) ? clip : vec4(0.0, 0.0, 2.0, 1.0); // z=2 -> clipped
    v_color = mix(a_color, a_color_hi, clamp(u.zoom_t, 0.0, 1.0));
    v_color.a *= 1.0 - float((a_flags >> 16) & 0xFFu) * (1.0 / 255.0); // fade_q
    v_world = world_of(a_pos, off);
}
