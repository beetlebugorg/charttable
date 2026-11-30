// Textured-quad vertex shader: sprite symbols, SDF text, and raster tiles. A
// port of shaders/vk/sprite.vert. prelude.glsl comes first.
layout(location = 0) in vec2  a_pos;
layout(location = 1) in vec2  a_off;
layout(location = 2) in vec2  a_uv;
layout(location = 3) in float a_weight;
layout(location = 4) in uint  a_zwin;
layout(location = 5) in uint  a_pack;
layout(location = 6) in float a_depth;
layout(location = 7) in vec4  a_color;
layout(location = 8) in vec4  a_color_hi;

out vec2  v_uv;
out vec4  v_color;
out float v_weight;

void main() {
    uint flags = a_pack & 0xFFu;
    bool flip  = ((a_pack >> 8) & 0xFFu) != 0u;
    float tangent = float((a_pack >> 16) & 0xFFu) / 256.0 * 6.2831853071795864;

    vec4 clip = u.mvp * vec4(a_pos, 0.0, 1.0);

    vec2 off = a_off;
    if (flip && (cos(tangent) * u.rot_cos - sin(tangent) * u.rot_sin) < 0.0) {
        off = -off;
    }
    if ((flags & 1u) != 0u) {
        off = vec2(off.x * u.rot_cos - off.y * u.rot_sin,
                   off.x * u.rot_sin + off.y * u.rot_cos);
    }
    clip.xy += off * u.px_to_clip * u.size_scale * clip.w;
    clip.z = a_depth * clip.w;

    float zmin = float(a_zwin & 0xFFFFu);
    float zmax = float(a_zwin >> 16);
    bool vis = zmin <= u.zoom && u.zoom <= zmax;
    gl_Position = vis ? clip : vec4(0.0, 0.0, 2.0, 1.0);
    v_uv = a_uv;
    v_color = mix(a_color, a_color_hi, clamp(u.zoom_t, 0.0, 1.0));
    v_weight = a_weight;
}
