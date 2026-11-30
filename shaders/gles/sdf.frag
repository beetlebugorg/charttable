// SDF text with an optional halo in the color of the draw (u_halo). A port of
// shaders/vk/sdf.frag. prelude.glsl comes first.
uniform sampler2D atlas;

in vec2  v_uv;
in vec4  v_color;
in float v_weight;
layout(location = 0) out vec4 o_color;

const float SDF_EDGE = 191.0 / 255.0;

void main() {
    float d = texture(atlas, v_uv).r;
    float w = fwidth(d);
    float a = smoothstep(SDF_EDGE - w, SDF_EDGE + w, d);
    if (v_weight > 0.0) {
        float halo_a = smoothstep(SDF_EDGE - v_weight - w, SDF_EDGE - v_weight + w, d);
        float cov = max(a, halo_a);
        if (cov <= 0.0) discard;
        vec3 col = mix(u_halo.rgb, v_color.rgb, a);
        o_color = vec4(col, cov * v_color.a);
        return;
    }
    if (a <= 0.0) discard;
    o_color = vec4(v_color.rgb, v_color.a * a);
}
