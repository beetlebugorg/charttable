# The C API: frame loop (include/charttable.h).

command charttable_tick {
    group {c:Frame loop}
    synopsis {int charttable_tick(charttable *, double dt_ms);}
    summary {Moves the animations and collects the tiles that are ready.}
    description {
        Call it one time for each frame, before `charttable_render`. The library has no timer, so without a tick no animation moves.

        A tick does this work:

        1. It moves an ease of the zoom and a fling by the elapsed time. One tick moves them by at most 33 ms, so a late frame does not make the map jump.
        2. It collects the decoded tiles, and asks for the tiles that the view needs.
        3. It puts a finished scene in use, or starts a build on another thread.
        4. It calls the functions of `charttable_set_missing_image_callback` and `charttable_set_resource_provider`.

        A tick does not wait for a tile or for a build. It needs no surface and works on any thread.
    }
    argument dt_ms { summary {The time since the last tick, in milliseconds. With 0 or less, the animations do not move.} }
    returns {`CHARTTABLE_OK`, or a negative status.}
    status CHARTTABLE_ERR_HANDLE {The handle is NULL.}
    status CHARTTABLE_ERR_MEMORY {The update of the map failed, because an allocation failed.}
    code c {
        charttable_tick(ct, dt_ms);
        if (charttable_needs_redraw(ct))
            charttable_render(ct);
    }
    see {charttable_needs_redraw charttable_render charttable_idle}
    zig {
        synopsis {pub fn advance(self: *Map, dt: f64) void}
        synopsis {pub fn update(self: *Map) !Tick}
        description {`advance` moves the animations by a time in seconds, and `update` does the other work. The `Tick` says what changed: `rebuilt`, `tiles_landed`, `pending`, and `paint_refilled`, and the time of each part in microseconds.}
        code {
            map.advance(dt_ms / 1000.0);
            const tick = try map.update();
            if (tick.rebuilt) std.debug.print("a new scene\n", .{});
        }
    }
}

command charttable_needs_redraw {
    group {c:Frame loop}
    synopsis {int charttable_needs_redraw(charttable *);}
    summary {Says whether there is a frame to draw.}
    description {
        The result is 1 when the camera, the size, or the scene is different from the last frame, and while the map loads, builds, or moves. Then call `charttable_tick` and `charttable_render` for the next frame. When the result is 0, the loop can wait for the next input.
    }
    returns {1 or 0. 0 for a NULL handle.}
    see {charttable_idle charttable_render charttable_tick}
    zig {
        synopsis {pub fn needsRedraw(self: *Map) bool}
        description {The map compares its state with the state of the last `markDrawn`. Call `markDrawn` after each frame that you draw.}
    }
}

command charttable_idle {
    group {c:Frame loop}
    synopsis {int charttable_idle(charttable *);}
    summary {Says whether the scene of the view is complete.}
    description {
        The result is 1 when each tile of the view has an answer, the scene covers the view, and no animation runs. A tile that is empty or that failed has an answer. A map with no style is never idle.

        The result does not say that the last frame shows the scene. After a small pan, the map is idle and `charttable_needs_redraw` gives 1.

        For one picture, call `charttable_tick` until the result is 1, and then draw. A host that never answers a request keeps the map from being idle, so use a time limit.
    }
    returns {1 or 0. 0 for a NULL handle.}
    code c {
        for (int i = 0; i < 5000 && !charttable_idle(ct); i++) {
            charttable_tick(ct, 1);
            usleep(1000);
        }
    }
    see {charttable_needs_redraw charttable_pending_tiles charttable_failed_tiles charttable_snapshot_rgba}
    zig {
        synopsis {pub fn idle(self: *Map) bool}
    }
}

command charttable_pending_tiles {
    group {c:Frame loop}
    synopsis {uint32_t charttable_pending_tiles(charttable *);}
    summary {Gives the number of tiles that the view waits for.}
    description {
        Use it for a progress display. The number is for the view that the last tick chose, at most 256 tiles for all sources. 0 does not mean that the scene is complete: use `charttable_idle` for that.
    }
    returns {The number of tiles. 0 for a NULL handle.}
    see {charttable_idle}
    zig {
        synopsis {pub fn pendingWanted(self: *const Map) usize}
    }
}

command charttable_failed_tiles {
    group {c:Frame loop}
    synopsis {uint32_t charttable_failed_tiles(charttable *);}
    summary {Gives the number of tiles of the view that failed.}
    description {
        A tile failed when the host answered with `CHARTTABLE_RESOURCE_FAILED`, when a PMTiles archive has the tile and cannot read it, or when the bytes are no tile. The map draws nothing at its place, so the user sees the background of the style. On a chart, that can look like open water. When the number is not 0, tell the user that a part of the map is missing.

        A tile that does not exist (`CHARTTABLE_RESOURCE_EMPTY`) does not count. The number is for the view that the last tick chose, and it includes tiles just outside of the picture. It goes down when a later answer has the tile.
    }
    returns {The number of tiles. 0 for a NULL handle.}
    see {charttable_idle charttable_pending_tiles charttable_resource_respond}
    zig {
        synopsis {pub fn failedWanted(self: *const Map) usize}
    }
}

command charttable_render {
    group {c:Frame loop}
    synopsis {int charttable_render(charttable *);}
    summary {Draws a frame into the attached surface.}
    description {
        The call does the work of `charttable_tick` with no animation, uploads what changed, draws the frame, and presents it. With an OpenGL ES context it draws into the framebuffer that is bound for drawing, and does not swap the buffers.

        The frame shows the scene that is ready. It does not wait for tiles or for a build. A frame before the first scene shows no layer.

        Call it on the thread that owns the surface. With an OpenGL ES context, that context must be current.
    }
    returns {1 when the backend drew the frame, 0 when it drew none, or a negative status. An offscreen surface gives 0. So does a window that has no drawable at this moment. On Vulkan and D3D12 a minimized window can give 1.}
    status CHARTTABLE_ERR_HANDLE {The handle is NULL.}
    status CHARTTABLE_ERR_SURFACE {The map has no surface.}
    status CHARTTABLE_ERR_MEMORY {The update of the map failed, or the upload of the scene failed.}
    code c {
        if (charttable_render(ct) < 0)
            fprintf(stderr, "the frame failed\n");
    }
    see {charttable_tick charttable_needs_redraw charttable_render_gles charttable_snapshot_rgba}
    zig {
        synopsis {pub fn uploadIfChanged(self: *Map, g: *gpu.Gpu, state: *Uploaded) !bool}
        synopsis {pub fn renderWindow(self: *Gpu, u: Uniforms) bool}
        synopsis {pub fn markDrawn(self: *Map) void}
        description {`uploadIfChanged` sends the scene to the `Gpu`, and gives false when nothing changed. Keep one `Map.Uploaded` value for each `Gpu`. `renderWindow` draws with the uniforms of the camera, and `markDrawn` tells the map that the frame is on the screen. The sprite and the glyph atlas of `Map.setAssets` go with the scene.}
        code {
            // `uploaded` starts as charttable.map_object.Map.Uploaded{}.
            _ = try map.update();
            _ = try map.uploadIfChanged(&g, &uploaded);
            if (g.renderWindow(map.uniforms())) map.markDrawn();
        }
    }
}

command charttable_render_gles {
    group {c:Frame loop}
    synopsis {int charttable_render_gles(charttable *, const charttable_gles_target *target);}
    summary {Draws a frame into a framebuffer of an OpenGL ES context of the host.}
    description {
        The function needs a library of the build option `-Dgpu=gles` and a surface of the kind `CHARTTABLE_NATIVE_GLES_CONTEXT`. It clears the framebuffer to the background of the style, draws the frame, and restores the GL state that it changed. It does not swap the buffers.

        The size of the target is the size of the frame in pixels. Call `charttable_resize` too when the size of the view in points changes.

        Call it on the thread of the context, with the context current. [Draw in an OpenGL ES context](../../guides/gles-host/) has a full example.
    }
    argument target { summary {The framebuffer and its size in pixels. The framebuffer 0 is the default framebuffer. The call copies the struct.} }
    returns {1 when it drew the frame, or a negative status.}
    status CHARTTABLE_ERR_HANDLE {The handle is NULL.}
    status CHARTTABLE_ERR_ARG {`target` is NULL, or a size is 0.}
    status CHARTTABLE_ERR_SURFACE {The map has no surface.}
    status CHARTTABLE_ERR_UNSUPPORTED {The library has another backend, or the surface has the kind `CHARTTABLE_NATIVE_NONE`.}
    status CHARTTABLE_ERR_MEMORY {The update of the map failed, or the upload of the scene failed.}
    code c {
        charttable_gles_target t = { .framebuffer = 0, .width = 1600, .height = 1200 };
        charttable_render_gles(ct, &t);
    }
    see {charttable_render charttable_attach_surface}
    zig {
        synopsis {pub fn renderFramebuffer(self: *Gpu, u: Uniforms, fbo: u32, w: u32, h: u32) bool}
        description {`renderFramebuffer` is a method of `charttable.gpu.Gpu` only in a build with `-Dgpu=gles`. The calls before and after it are the calls of `charttable_render`.}
    }
}

command charttable_snapshot_rgba {
    group {c:Frame loop}
    synopsis {int charttable_snapshot_rgba(charttable *, uint8_t *dst, size_t len);}
    summary {Draws a frame into a buffer of RGBA pixels.}
    description {
        The pixels have 8 bits for each channel, with the top row first and no space between the rows. The size is the size of the surface in pixels: see `charttable_resize`.

        The picture has the scene that is ready. Call `charttable_tick` until `charttable_idle` gives 1 before it. The call needs a surface, and `CHARTTABLE_NATIVE_NONE` is sufficient. It works with a window surface too. The call can start the function of `charttable_set_missing_image_callback`. It does not start the function that gives tiles.

        > [!WARNING]
        > The `background` layer draws only when the map has a decoded vector tile. Without one, the picture has another color, such as white, and the call gives `CHARTTABLE_OK` ([issue 14](https://github.com/beetlebugorg/charttable/issues/14)).
    }
    argument dst { summary {The buffer of the host.} }
    argument len { summary {The size of the buffer in bytes: at least width x height x 4, in pixels.} }
    returns {`CHARTTABLE_OK`, or a negative status.}
    status CHARTTABLE_ERR_HANDLE {The handle is NULL.}
    status CHARTTABLE_ERR_SURFACE {The map has no surface, or the backend cannot draw the frame or read it back.}
    status CHARTTABLE_ERR_ARG {The buffer is too small.}
    status CHARTTABLE_ERR_MEMORY {The update of the map failed, or the upload of the scene failed.}
    code c {
        /* After an attach with CHARTTABLE_NATIVE_NONE and 800 x 600. */
        size_t size = 800 * 600 * 4;
        uint8_t *pixels = malloc(size);
        if (pixels && charttable_snapshot_rgba(ct, pixels, size) == CHARTTABLE_OK)
            printf("first pixel %d %d %d\n", pixels[0], pixels[1], pixels[2]);
        free(pixels);
    }
    see {charttable_idle charttable_attach_surface charttable_render}
    zig {
        synopsis {pub fn renderOffscreen(self: *Gpu, alloc: std.mem.Allocator, u: Uniforms) ![]u8}
        description {The caller frees the pixels with the same allocator. Call `Map.uploadIfChanged` before it.}
        code {
            const pixels = try g.renderOffscreen(gpa, map.uniforms());
            defer gpa.free(pixels);
        }
    }
}
