# GLSL ES 3.00 shaders (OpenGL ES)

charttable's scene contract (src/scene/types.zig) stated in GLSL ES 3.00, for
the backend that `-Dgpu=gles` selects. There is no build-time shader step:
gpu_gles.zig embeds these files and the host's context compiles them at open.
Every stage is compiled as two strings, `prelude.glsl` and then the stage, so
the uniform block and the per-draw uniforms are declared once.

Each stage is a port of the file of the same name in `shaders/vk/`. Keep them
in step with those, and with `shaders/metal.metal`, the reference statement of
the contract.

## Differences from the Vulkan shaders

- The block `U` is `scene.Uniforms`, std140, at uniform buffer binding 0. The
  backend writes it once per frame.
- The fields that change per draw are plain uniforms: `u_clip`
  (`clip_rect`), `u_cell` (`cell_px`) and `u_halo` (`color`).
- `pattern.frag` counts `gl_FragCoord.y` from the top row with `u_fb_h`, the
  target height. GL counts it from the bottom row, and the other backends
  from the top.
- Every sampler reads texture unit 0.

## The vertex layout

The attribute locations are the ones in `shaders/vk/README.md`. The integer
attributes (`a_zwin`, `a_flags`, `a_pack`) use `glVertexAttribIPointer`, and
the paint streams are normalized `GL_UNSIGNED_BYTE` x4.
