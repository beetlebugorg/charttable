#version 300 es
// charttable GLSL ES 3.00 prelude. The backend (src/gpu/gpu_gles.zig) passes
// this text ahead of every stage, so the block and the per-draw uniforms are
// declared once and the two stages of a program cannot disagree about them.
precision highp float;
precision highp int;
precision highp sampler2D;

// scene.Uniforms, 144 bytes, std140 in this field order. The backend writes
// it once per frame. The per-draw fields (clip_rect, cell_px, color) are
// read from the plain uniforms below, so a draw sets three values and does
// not rewrite the block.
layout(std140) uniform U {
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

uniform vec4  u_clip;  // Uniforms.clip_rect of this draw
uniform vec2  u_cell;  // Uniforms.cell_px of this draw
uniform vec4  u_halo;  // Uniforms.color of this draw (the SDF halo)
// The target height in px. GL puts the origin of gl_FragCoord at the bottom
// row; the other backends put it at the top. The pattern phase flips y with
// this, so a pattern cell lands on the same pixels everywhere.
uniform float u_fb_h;
