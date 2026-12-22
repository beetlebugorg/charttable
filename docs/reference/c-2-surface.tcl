# The C API: surface (include/charttable.h).

command charttable_attach_surface {
    group {c:Surface}
    synopsis {int charttable_attach_surface(charttable *, int kind, void *native,
                              uint32_t w_px, uint32_t h_px);}
    summary {Makes the render surface of a map from a window, a view, or a GL context of the host.}
    description {
        `kind` says what `native` is. The [table of the surface kinds](../../c-api/#surface-kinds) has each kind, its pointer, and the backend that draws it. [Draw in a window of your app](../../guides/embed/) has the steps for each platform.

        With the kind `CHARTTABLE_NATIVE_NONE` the surface has no window, and only `charttable_snapshot_rgba` draws. On Metal, Vulkan, and D3D12, a window kind with a NULL `native` gives the same surface without a window. The kind `CHARTTABLE_NATIVE_D3D12_PANEL` has no pointer: it always makes a swapchain.

        A map has one surface. The call frees the surface that the map had. The map keeps its style, tiles, and images, and uploads them to the new surface.

        The call sets the size of the view to `w_px` by `h_px` points. When the pixel density is not 1, call `charttable_set_pixel_density` and then `charttable_resize` after it. A density from an earlier surface is lost.

        Call it on the thread that owns the surface. The window, the layer, or the GL context must live until `charttable_detach_surface`. charttable reads the struct that `native` points to only during the call.
    }
    argument kind { summary {A value of `charttable_native_kind`.} }
    argument native { summary {The pointer that `kind` names, or NULL.} }
    argument w_px { summary {The width of the surface in pixels.} }
    argument h_px { summary {The height of the surface in pixels.} }
    returns {`CHARTTABLE_OK`, or a negative status.}
    status CHARTTABLE_ERR_HANDLE {The handle is NULL.}
    status CHARTTABLE_ERR_ARG {A size is 0. The map keeps its surface.}
    status CHARTTABLE_ERR_UNSUPPORTED {The backend of this library does not know the value of `kind`. The map keeps its surface. Vulkan and D3D12 know the window kinds of some other platforms: for these the call gives `CHARTTABLE_OK` and makes a surface with no window, and `charttable_render` gives 0.}
    status CHARTTABLE_ERR_SURFACE {The backend cannot make the surface: there is no GPU device or no driver, the pointer is not correct, or the backend cannot draw this kind. The map has no surface after it.}
    code c {
        /* An offscreen surface of 800 x 600 pixels. */
        if (charttable_attach_surface(ct, CHARTTABLE_NATIVE_NONE, NULL, 800, 600) != CHARTTABLE_OK)
            fprintf(stderr, "no GPU surface\n");
    }
    see {charttable_set_pixel_density charttable_resize charttable_detach_surface charttable_render charttable_snapshot_rgba}
    zig {
        synopsis {pub fn init(opts: Options) !Gpu}
        description {`init` is a function of `charttable.gpu.Gpu`, the type of the backend of the target. A `Map` does not own a `Gpu`: the host makes it, uploads the scene with `Map.uploadIfChanged`, and frees it with `Gpu.deinit`. Call `Map.setViewport` with the size in points. The option `want_msaa` has no C form, and is false in the C API.}
        code {
            var g = try charttable.gpu.Gpu.init(.{ .width = 800, .height = 600 });
            defer g.deinit();
            map.setViewport(800, 600);
        }
    }
}

command charttable_detach_surface {
    group {c:Surface}
    synopsis {void charttable_detach_surface(charttable *);}
    summary {Frees the render surface of a map.}
    description {
        The map keeps its style, its sources, its tiles, its images, and its camera. `charttable_tick` and `charttable_query` work with no surface. A later `charttable_attach_surface` uploads the scene and the images again.

        Call it before you destroy the window. With an OpenGL ES context, call it on the thread of the context, with the context current. A map with no surface does not change.
    }
    see {charttable_attach_surface charttable_close}
    zig {
        synopsis {pub fn deinit(self: *Gpu) void}
        description {`deinit` is a method of `charttable.gpu.Gpu`. Before it, call `Map.setStagingGpu(null)` when the map builds against this `Gpu`. For the next `Gpu`, start with a new `Map.Uploaded` value.}
    }
}

command charttable_d3d12_swapchain {
    group {c:Surface}
    synopsis {void *charttable_d3d12_swapchain(charttable *);}
    summary {Gives the swapchain that the D3D12 backend made for a panel of the host.}
    description {
        Use it after `charttable_attach_surface` with the kind `CHARTTABLE_NATIVE_D3D12_PANEL`. The pointer is an `IDXGISwapChain*` for `ISwapChainPanelNative::SetSwapChain`.

        The library owns the swapchain. `charttable_resize` can make its buffers again and keeps the pointer. Release each reference of your own before `charttable_detach_surface`.
    }
    returns {A borrowed `IDXGISwapChain*`. NULL for a NULL handle, for a map with no surface, for each other kind, and on each other backend.}
    see {charttable_attach_surface charttable_resize}
    zig {
        synopsis {pub fn swapchainPtr(self: *Gpu) ?*anyopaque}
        description {`swapchainPtr` is a method of `charttable.gpu.Gpu` on each backend.}
    }
}

command charttable_resize {
    group {c:Surface}
    synopsis {int charttable_resize(charttable *, uint32_t w_pt, uint32_t h_pt);}
    summary {Sets the size of the view in points.}
    description {
        The camera, the choice of the tiles, and each function with a position in points use this size. Call it at each change of the size of the window.

        The size of the frame in pixels depends on the surface. A window surface has the size of its layer or swapchain. An offscreen surface has the size in points times the pixel density, but on Metal the density has no effect on it.

        The call works with no surface. Then it sets the size of the view for `charttable_tick` and `charttable_screen_to_geo`.
    }
    argument w_pt { summary {The width in points.} }
    argument h_pt { summary {The height in points.} }
    returns {`CHARTTABLE_OK`, or a negative status.}
    status CHARTTABLE_ERR_HANDLE {The handle is NULL.}
    status CHARTTABLE_ERR_ARG {A size is 0.}
    code c {
        /* A window of 800 x 600 points on a display with 2 pixels for each point. */
        charttable_set_pixel_density(ct, 2.0f);
        charttable_resize(ct, 800, 600);
    }
    see {charttable_attach_surface charttable_set_pixel_density}
    zig {
        synopsis {pub fn resize(self: *Gpu, width_pts: u32, height_pts: u32) void}
        synopsis {pub fn setViewport(self: *Map, w_px: f32, h_px: f32) void}
        description {Call both, with the same size in points. `Map.setViewport` changes the camera, and `Gpu.resize` changes the surface. A new map has a view of 1 by 1.}
    }
}

command charttable_set_pixel_density {
    group {c:Surface}
    synopsis {void charttable_set_pixel_density(charttable *, float density);}
    summary {Sets the number of pixels for one point.}
    description {
        The value is the scale factor of the display, such as 2 on a display with two pixels for each point. Call it after `charttable_attach_surface`, and again when the window moves to a display with a different scale. Then call `charttable_resize`.

        The density is a property of the surface. With no surface the call has no effect. A backend ignores a value that is not between 0.2 and 8.

        When the host does not set a density, a backend with a window can compute one from the pixels of the window and the points of `charttable_resize`.
    }
    argument density { summary {Pixels for each point.} }
    see {charttable_attach_surface charttable_resize charttable_set_size_scale}
    zig {
        synopsis {pub fn setPixelDensity(self: *Gpu, d: f32) void}
        description {`setPixelDensity` is a method of `charttable.gpu.Gpu`.}
    }
}

command charttable_set_size_scale {
    group {c:Surface}
    synopsis {void charttable_set_size_scale(charttable *, float scale);}
    summary {Sets the scale of the size of symbols, text, and lines.}
    description {
        The value multiplies the size of each icon, each label, and each line width, on top of the pixel density. Use it when the symbols must have a given size in millimeters on the display of the host. The default is 1.

        A new value builds the scene again, because the placement of the symbols uses the drawn size. The call waits for a build in progress. A value of 0 or less, a NaN, and the current value have no effect.
    }
    argument scale { summary {The scale. 1 draws the sizes of the style.} }
    see {charttable_set_pixel_density}
    zig {
        synopsis {pub fn setSizeScale(self: *Map, scale: f32) void}
    }
}
