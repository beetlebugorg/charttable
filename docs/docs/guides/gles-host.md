# Draw in an OpenGL ES context

This guide draws a map into a framebuffer of an OpenGL ES 3.0 context of the host. Use it when a toolkit or a game engine has a context, and the map is one part of its picture. For a window that charttable draws alone, read [Draw in a window of your app](embed.md).

## Build the library

The backend is a choice of the build. The library then has no other backend:

```sh
zig build shared -Dgpu=gles
```

- It works for each target outside Apple. On macOS, iOS, and visionOS, `-Dgpu=gles` stops the build.
- The [releases](https://github.com/beetlebugorg/charttable/releases) have the default backend of each system. So build this library from source.
- The library links no GL library. It gets each GL function through a function of the host.

## The parts of the host and of charttable

| The host | charttable |
|---|---|
| Makes the context and its surface. | Makes no context for this kind of surface. |
| Makes the context current before each call of the list below. | Draws with the current context. |
| Gives a function that finds GL functions by name. | Gets its functions one time, at the attach. |
| Swaps the buffers. | Never swaps them. |
| Draws before and after the map. | Puts back the GL state that it changed. |

The context must be current on the calling thread for these functions:

- `charttable_attach_surface`
- `charttable_render`, `charttable_render_gles`, and `charttable_snapshot_rgba`
- `charttable_detach_surface` and `charttable_close`

The other functions use no GL. `charttable_tick`, the camera, the style, and the answers for tiles can come from another thread.

## The code

`gles.c` has the three calls that a host needs. It uses EGL for the function names:

```c
/* gles.c: a map in a framebuffer of an EGL context of the host. */
#include <EGL/egl.h>
#include <GLES3/gl3.h>
#include <charttable.h>
#include <string.h>

static void *get_proc(const char *name, void *user) {
    (void)user;
    return (void *)eglGetProcAddress(name);
}

/* The context is current. The size is in points, and `scale` is pixels for
 * one point. */
charttable *map_open(const char *style, uint32_t w, uint32_t h, float scale) {
    charttable *ct = charttable_open(NULL);
    if (!ct) return NULL;
    charttable_gles_context gl = {.get_proc_address = get_proc, .user = NULL};
    int rc = charttable_attach_surface(ct, CHARTTABLE_NATIVE_GLES_CONTEXT, &gl,
                                       (uint32_t)(w * scale), (uint32_t)(h * scale));
    if (rc != CHARTTABLE_OK) {
        charttable_close(ct);
        return NULL;
    }
    charttable_set_pixel_density(ct, scale);
    charttable_resize(ct, w, h);
    charttable_set_style_json(ct, style, strlen(style));
    return ct;
}

/* One frame, with the context current. Returns 1 when the map needs one more. */
int map_frame(charttable *ct, double elapsed_ms, uint32_t w_px, uint32_t h_px) {
    GLint fbo = 0;
    glGetIntegerv(GL_DRAW_FRAMEBUFFER_BINDING, &fbo);
    charttable_gles_target target = {(uint32_t)fbo, w_px, h_px};
    charttable_tick(ct, elapsed_ms);
    if (charttable_render_gles(ct, &target) < 0) return 0;
    return charttable_needs_redraw(ct);
}

/* The context is current. */
void map_close(charttable *ct) {
    charttable_detach_surface(ct);
    charttable_close(ct);
}
```

- **The attach.** charttable reads the struct `charttable_gles_context` only during the call. When a GL function is not there, or a shader does not compile, the call gives `CHARTTABLE_ERR_SURFACE` and prints the cause on stderr. In a library with another backend, it gives `CHARTTABLE_ERR_UNSUPPORTED`.
- **The size.** The attach has its size in pixels, and `charttable_resize` has it in points. Call `charttable_resize` after the attach.
- **The frame.** `target.framebuffer` is the framebuffer to draw into, and 0 is the default one. Many toolkits draw a widget into a framebuffer of their own, so the example asks GL for the current one.
- **The end.** Detach while the context is still there. The detach deletes the GL objects of the map. The style and the tiles stay, and the map can attach to a new context.

The host adds the sources and the camera as for each other surface ([Use the C API](../c-api.md)).

## What a frame does

`charttable_render_gles` clears the full target to the background color of the style, and draws the map. It does not keep what the host drew there before. To put the map in a part of a window, give it a framebuffer with a texture, and draw the texture. To draw over the map, draw after the call.

- The target needs a color attachment. It needs no depth and no stencil.
- The size of the target is the size of the frame in pixels. When it changes, also call `charttable_resize` with the size in points.
- `charttable_render` works too. It draws into the framebuffer that is bound for drawing, with the size of the last `charttable_resize` times the pixel density.

## The GL state

Each call that uses GL saves this state, and puts it back before it returns:

- the framebuffers for reading and drawing, and the renderbuffer
- the viewport, the color mask, and the clear color
- blend, depth test, stencil test, scissor test, face culling, rasterizer discard, alpha to coverage, and polygon offset: on or off
- the blend functions and equations
- the program and the vertex array
- the array buffer, the uniform buffer with its binding 0, and the pixel buffers
- the active texture unit, and the 2D texture and the sampler of unit 0
- the pack and unpack parameters

> [!NOTE]
> The detach and the close delete the objects of the map and do not save the state.

## The threads and the cost

A scene builds on a thread with no context. The upload to GL is in the next render call, on the thread of the context. So the frame with a new scene costs more than the others. A pan or a zoom inside the area of the scene uploads only one matrix block.

## Draw with no context of the host

A library with this backend can also make its own context, for pictures and tests:

```c
charttable_attach_surface(ct, CHARTTABLE_NATIVE_NONE, NULL, 800, 600);
```

charttable then opens libEGL at run time, and makes a context with no window. Only `charttable_snapshot_rgba` draws on such a surface. `charttable_render` gives 0, and `charttable_render_gles` gives `CHARTTABLE_ERR_UNSUPPORTED`. On Windows this kind gives `CHARTTABLE_ERR_SURFACE`, and a host must give its own context there.

CI runs the tests of this backend on Linux in this way, with the software renderer of Mesa.
