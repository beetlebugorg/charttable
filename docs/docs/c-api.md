# Use the C API

The library has a C API with one header, [`include/charttable.h`](https://github.com/beetlebugorg/charttable/blob/main/include/charttable.h). Each name has the prefix `charttable_` or `CHARTTABLE_`. The C API is a layer over the [Zig API](zig-api.md).

The [API reference](https://beetlebug.org/charttable/reference/) has an entry for each function, with its arguments, its result, and its errors. This page has the rules that all functions use, and the types and the constants of the header. [Use the C API in a C program](guides/c-program.md) builds a full program, and [Use the C API from another language](guides/other-languages.md) has the calls from C++, Python, Go, and Rust.

The version is below 1.0, and the API can change. The names of this page are the names on the branch `main`. A release can be older: use the header of the library that you link.

## The order of the calls

| Step | Function |
|---|---|
| Make a map. | [`charttable_open`](https://beetlebug.org/charttable/reference/charttable_open/) |
| Give it a surface, then the density, then the size. | [`charttable_attach_surface`](https://beetlebug.org/charttable/reference/charttable_attach_surface/), [`charttable_set_pixel_density`](https://beetlebug.org/charttable/reference/charttable_set_pixel_density/), [`charttable_resize`](https://beetlebug.org/charttable/reference/charttable_resize/) |
| Set the style. | [`charttable_set_style_json`](https://beetlebug.org/charttable/reference/charttable_set_style_json/) |
| Give the sprite and the glyphs, if the style has symbols. | [`charttable_set_sprite`](https://beetlebug.org/charttable/reference/charttable_set_sprite/), [`charttable_add_glyphs`](https://beetlebug.org/charttable/reference/charttable_add_glyphs/) |
| Bind each source of the style. | [`charttable_add_source_pmtiles`](https://beetlebug.org/charttable/reference/charttable_add_source_pmtiles/) or [`charttable_add_source_provided`](https://beetlebug.org/charttable/reference/charttable_add_source_provided/) |
| Move the camera. | [`charttable_set_view`](https://beetlebug.org/charttable/reference/charttable_set_view/) |
| For each frame, tick, and draw when there is a change. | [`charttable_tick`](https://beetlebug.org/charttable/reference/charttable_tick/), [`charttable_needs_redraw`](https://beetlebug.org/charttable/reference/charttable_needs_redraw/), [`charttable_render`](https://beetlebug.org/charttable/reference/charttable_render/) |
| Free the map. | [`charttable_close`](https://beetlebug.org/charttable/reference/charttable_close/) |

Two steps have a fixed order. The density is a property of the surface, so attach the surface first. A source gets its encoding and its zoom range from the style, so set the style first.

## Errors

A function that can fail gives an `int`. `CHARTTABLE_OK` is success, and a negative value is an error. The library has no error text: the status is the full result.

| Status | Value | Cause |
|---|---|---|
| `CHARTTABLE_OK` | 0 | Success. |
| `CHARTTABLE_ERR_HANDLE` | -1 | The handle is NULL. |
| `CHARTTABLE_ERR_ARG` | -2 | An argument is not allowed, or its data does not decode. |
| `CHARTTABLE_ERR_STYLE` | -3 | The style does not parse, or the map has no style. |
| `CHARTTABLE_ERR_SOURCE` | -4 | An archive does not open, or the map has 128 sources already. |
| `CHARTTABLE_ERR_SURFACE` | -5 | The map has no surface, or the backend failed. |
| `CHARTTABLE_ERR_MEMORY` | -6 | An allocation failed, or an upload to the GPU failed. |
| `CHARTTABLE_ERR_UNSUPPORTED` | -7 | The backend of this library does not have the function or the surface kind. |

Some functions give a positive value too. Test for an error with `rc < 0`, and not with `rc != 0`:

- `charttable_render` and `charttable_render_gles` give 1 when they drew a frame.
- `charttable_set_paint_property` gives 1 when only the paint changed.
- `charttable_query` gives the number of hits.

`charttable_needs_redraw` and `charttable_idle` give 1 or 0, and no error. A function with no result gives no sign when it has no effect.

> [!WARNING]
> Each function accepts a NULL handle. The strings, the pixels, and the other input pointers must be correct: the library does not test them for NULL, unless the reference says that NULL is allowed.

## Threads

A map has one lock, and each function with a handle holds it. So you can call the functions from any thread, with these exceptions:

- Call `charttable_attach_surface`, `charttable_render`, and `charttable_snapshot_rgba` on the thread that owns the surface.
- With an OpenGL ES context, call `charttable_render_gles`, `charttable_detach_surface`, and `charttable_close` on that thread too. The context must be current in each of these calls.
- `charttable_close` is the last call. No other thread can be in a call with the handle.

The library does not check these rules.

The callbacks for tiles and for missing images run on the thread that calls `charttable_tick` or a function that draws. The library releases the lock before it calls them, so a callback can use the API. It must not close the map. The [decoder of the host](#callbacks) is different: it runs on the worker threads.

Two maps are independent, so two threads can use two maps at the same time. A map has threads of its own to decode tiles and to build a scene. They do not call the host.

## Memory

- The library copies each input before the function returns: strings, JSON, pixels, tiles, and structs. You can free them after the call.
- A PMTiles archive is different: the library maps the file, and the file must stay in place until `charttable_close`.
- The host frees no pointer that the library gives. A pointer is valid until the next call of the same function on the handle, or until `charttable_close`. The string of `charttable_version` is static.
- The window, the layer, or the GL context of the host must live until `charttable_detach_surface` or `charttable_close`.

## Units

- A size or a position with the name `_pt` is in points, the units of the window system. `_px` is in pixels. The pixel density is the number of pixels for one point.
- A position starts at the top left corner of the view. `x` goes right and `y` goes down.
- At zoom 0 the world is 512 points wide, as in the style spec, and each zoom level doubles it. Some libraries count from 256, and their zoom is 1 larger.
- Longitude, latitude, and bearing are in degrees.
- The library reads no clock for its animations. The host gives the elapsed time to `charttable_tick`.

## Limits

| Limit | Value |
|---|---|
| Sources of one map at one time | 8 |
| Tiles of one view, for all sources | 256 |
| Style document | 16 MiB |
| JSON of one property or filter | 1 MiB |
| Levels of brackets in a JSON text | 128 |
| Tile that the host gives | 32 MiB |
| Side of a raster tile | 4,096 pixels |
| Side of an image, a sprite sheet, or a glyph sheet | 16,384 pixels |
| All pixels of an image, a sprite sheet, or a glyph sheet | 67,108,864 |
| Index JSON of a sprite or a glyph sheet | 16 MiB |
| PNG of a sprite sheet, and one file of glyphs | 32 MiB |

`charttable_remove_source` takes a source away, and the next one gets its place.

## Structs

A struct has no size field and no version field, so compile your program with the header of the library that it links.

`charttable` is the opaque type of the handle.

`charttable_options` is the argument of `charttable_open`:

| Field | Type | Meaning |
|---|---|---|
| `workers` | `uint32_t` | The threads that decode tiles, at most 16. 0 gives 3. |
| `cache_bytes` | `uint64_t` | The memory for decoded tiles, in bytes. 0 gives 96 MiB. The tiles of the current view stay in memory, also when they need more. |

`charttable_view` is the camera, for `charttable_set_view` and `charttable_get_view`:

| Field | Type | Meaning |
|---|---|---|
| `lon` | `double` | The longitude of the center. |
| `lat` | `double` | The latitude of the center. |
| `zoom` | `double` | The zoom. It can have a fraction. |
| `bearing_deg` | `double` | The rotation of the picture, clockwise. The `bearing` of the style spec has the opposite sign. |

`charttable_provided_opts` is the argument of `charttable_add_source_provided_opts`. The style replaces each field but `minzoom` when it has the source.

| Field | Type | Meaning |
|---|---|---|
| `kind` | `uint32_t` | 0 for vector tiles, 1 for raster tiles (PNG or WebP, or a format that `charttable_set_tile_decoder` reads). |
| `encoding` | `uint32_t` | The format of a vector tile: 0 for MVT, 1 for MLT. |
| `minzoom` | `uint32_t` | The lowest zoom with tiles. |
| `maxzoom` | `uint32_t` | The highest zoom with tiles, at most 22. |

`charttable_gles_context` is the `native` argument for the kind `CHARTTABLE_NATIVE_GLES_CONTEXT`:

| Field | Type | Meaning |
|---|---|---|
| `get_proc_address` | `charttable_gles_get_proc` | The function that gives the address of a GL function. |
| `user` | `void *` | A pointer of the host, for `get_proc_address`. |

`charttable_gles_target` is the framebuffer of `charttable_render_gles`:

| Field | Type | Meaning |
|---|---|---|
| `framebuffer` | `uint32_t` | The name of the framebuffer. 0 is the default framebuffer of the context. |
| `width` | `uint32_t` | The width in pixels. |
| `height` | `uint32_t` | The height in pixels. |

## Callbacks

| Type | Arguments | Set with |
|---|---|---|
| `charttable_resource_fn` | `req_id`, `source`, `z`, `x`, `y`, `user` | [`charttable_set_resource_provider`](https://beetlebug.org/charttable/reference/charttable_set_resource_provider/) |
| `charttable_missing_image_fn` | `name`, `user` | [`charttable_set_missing_image_callback`](https://beetlebug.org/charttable/reference/charttable_set_missing_image_callback/) |
| `charttable_tile_decode_fn` | `bytes`, `len`, `out`, `user` | [`charttable_set_tile_decoder`](https://beetlebug.org/charttable/reference/charttable_set_tile_decoder/) |
| `charttable_gles_get_proc` | `name`, `user` | The struct `charttable_gles_context` |

A string argument is valid only during the callback. These rules are for each callback:

- **Return from it.** An exception of C++, a panic, or a `longjmp` must not leave the callback. The map does not repeat the requests that it was giving out, so `charttable_idle` stays 0. Catch the error in the callback, and answer the request with `CHARTTABLE_RESOURCE_FAILED`.
- **Keep the function and `user` until `charttable_close` returns.** A new function, or NULL, does not wait for a tick on another thread, and that tick can still call the old one.

`charttable_gles_get_proc` gives the address of the GL function `name`, or NULL.

`charttable_tile_decode_fn` runs on the worker threads, on several at the same time, and must call no function with a charttable handle. Its argument `out` is a `charttable_tile_image`, a struct that charttable owns. Only [`charttable_tile_pixels`](https://beetlebug.org/charttable/reference/charttable_tile_pixels/) takes it.

## Surface kinds

`charttable_native_kind` has the values for the argument `kind` of `charttable_attach_surface`. The backend is fixed when the library is built.

| Kind | Value | `native` | Backend |
|---|---|---|---|
| `CHARTTABLE_NATIVE_NONE` | 0 | NULL. There is no window, only `charttable_snapshot_rgba`. | All |
| `CHARTTABLE_NATIVE_METAL_LAYER` | 1 | A `CAMetalLayer *`. | Metal |
| `CHARTTABLE_NATIVE_WIN32_HWND` | 4 | A pointer to `{ void *hinstance; void *hwnd; }`. `hinstance` can be NULL. | D3D12, Vulkan |
| `CHARTTABLE_NATIVE_X11_WINDOW` | 5 | A pointer to `{ void *display; unsigned long window; }`, with the `Display *` and the `Window` of Xlib. | Vulkan |
| `CHARTTABLE_NATIVE_ANDROID_WINDOW` | 7 | An `ANativeWindow *`. | Vulkan |
| `CHARTTABLE_NATIVE_WAYLAND_SURFACE` | 8 | A pointer to `{ void *display; void *surface; }`, with the `wl_display *` and the `wl_surface *`. | Vulkan |
| `CHARTTABLE_NATIVE_D3D12_PANEL` | 10 | NULL. The library makes a swapchain, and `charttable_d3d12_swapchain` gives it. | D3D12 |
| `CHARTTABLE_NATIVE_GLES_CONTEXT` | 11 | A `charttable_gles_context *`. | OpenGL ES |

The header has no type for the three structs of the window kinds. Declare the struct in your program:

```c
struct { void *display; unsigned long window; } x11 = { display, window };
charttable_attach_surface(map, CHARTTABLE_NATIVE_X11_WINDOW, &x11, width_px, height_px);
```

## Resource status

The argument `status` of `charttable_resource_respond` is `CHARTTABLE_RESOURCE_OK` (0), `CHARTTABLE_RESOURCE_EMPTY` (1), or `CHARTTABLE_RESOURCE_FAILED` (2). The [entry of the function](https://beetlebug.org/charttable/reference/charttable_resource_respond/) has the meaning of each one.
