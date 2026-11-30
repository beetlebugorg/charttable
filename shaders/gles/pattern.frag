// Phase = (fragment - world origin) / cell, in framebuffer px, with y counted
// from the top row as the other backends count it. A port of
// shaders/vk/pattern.frag. prelude.glsl comes first.
uniform sampler2D cell;

in vec2 v_anchor;
in vec2 v_world;
layout(location = 0) out vec4 o_color;

bool clipped(vec2 world) {
    return world.x < u_clip.x || world.y < u_clip.y ||
           world.x > u_clip.z || world.y > u_clip.w;
}

void main() {
    if (clipped(v_world)) discard;
    vec2 frag = vec2(gl_FragCoord.x, u_fb_h - gl_FragCoord.y);
    vec2 sz = max(u_cell, vec2(1.0));
    vec2 uv = fract((frag - v_anchor) / sz);
    vec4 c = texture(cell, uv);
    if (c.a < 0.02) discard;
    o_color = c;
}
