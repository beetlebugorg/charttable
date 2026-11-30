// Flat color from stream B, clipped to the tile of the draw. A port of
// shaders/vk/fill.frag. prelude.glsl comes first.
in vec4 v_color;
in vec2 v_world;
layout(location = 0) out vec4 o_color;

bool clipped(vec2 world) {
    return world.x < u_clip.x || world.y < u_clip.y ||
           world.x > u_clip.z || world.y > u_clip.w;
}

void main() {
    if (clipped(v_world)) discard;
    o_color = v_color;
}
