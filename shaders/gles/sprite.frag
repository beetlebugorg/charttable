// The atlas texel modulated by the paint stream. A port of
// shaders/vk/sprite.frag. prelude.glsl comes first.
uniform sampler2D atlas;

in vec2  v_uv;
in vec4  v_color;
in float v_weight;
layout(location = 0) out vec4 o_color;

void main() {
    vec4 c = texture(atlas, v_uv) * v_color;
    if (c.a < (1.0 / 255.0)) discard;
    o_color = c;
}
