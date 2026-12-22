# Troubleshoot

This page lists common faults, their causes, and their fixes. The C API gives a status code for each error, and no error text. The faults of a style are in its diagnostics.

## First checks

1. Compare each result with `CHARTTABLE_OK`. The functions that draw, query, or set a paint property give 0 or more on success.
2. Print `charttable_style_diagnostics` after `charttable_set_style_json`.
3. Call `charttable_tick` in a loop, and print `charttable_pending_tiles` and `charttable_idle`. A scene builds on another thread, so the first frame can be empty.
4. Call `charttable_query` at a point where a feature must be. It uses the style and the tiles, with no surface. A result with hits means that the fault is after the tiles: the camera, the surface, the images, or the glyphs.

To print one line for each update of a map that is not idle, set the environment variable `CT_MAP_TRACE` to `1`.

## Status codes

| Status | Value | Usual cause |
|---|---|---|
| `CHARTTABLE_ERR_HANDLE` | -1 | The handle is NULL. |
| `CHARTTABLE_ERR_ARG` | -2 | An argument is not valid: a size of 0, an unknown layer or property, a value with the wrong type, a buffer that is too small, or bytes that do not decode. |
| `CHARTTABLE_ERR_STYLE` | -3 | The style did not load, or the map has no style. |
| `CHARTTABLE_ERR_SOURCE` | -4 | The PMTiles archive does not open, or the map has eight sources already. |
| `CHARTTABLE_ERR_SURFACE` | -5 | The map has no surface, or the backend could not make one. |
| `CHARTTABLE_ERR_MEMORY` | -6 | An allocation failed. |
| `CHARTTABLE_ERR_UNSUPPORTED` | -7 | The backend of the library does not have this kind of surface, or this function. |

## The style does not load

`charttable_set_style_json` gives `CHARTTABLE_ERR_STYLE` in these cases only, and the old style stays:

- The text is not JSON, its root is not an object, or it has more than 128 levels of brackets.
- `version` is not the number 8.
- Two layers have the same `id`.
- The document is larger than 16 MiB.

## A property does not change

| Call | Cause of `CHARTTABLE_ERR_ARG` | Fix |
|---|---|---|
| `charttable_set_paint_property(ct, "bg", "background-color", "red", 3)` | The value is JSON, and `red` with no quotes is not JSON. | Give `"\"red\""` with its length, 5. |
| The same call with a correct value | The style has no layer with this id, or charttable skipped the layer. | Look for the layer in the diagnostics. |
| The same call with a property such as `line-blur` | charttable does not have the property. | See [Style spec support](../style-support.md). |

When `charttable_set_paint_property` gives 1 and the new value does not show, or the old color comes back after a pan, call [`charttable_set_layout_property`](https://beetlebug.org/charttable/reference/charttable_set_layout_property/) with the same arguments. [Styles](../concepts/styles.md#change-a-style-that-is-on-the-screen) has the reason.

## A layer does not draw

| Diagnostic, or its start | Cause | Fix |
|---|---|---|
| `unsupported layer type "circle"` | charttable does not have the layer type. | Use another layer type. |
| `unsupported source type "geojson"` | charttable does not have the source type. | Give the data as vector tiles. |
| `invalid filter expression` | The filter has the legacy syntax, or an error. The full layer goes. | Write the filter as an expression ([Filters](../style-support.md#filters)). |
| `line-pattern is tier 2` | charttable has no line patterns. The full layer goes. | Remove `line-pattern`, and give the layer a color. |
| `invalid or unsupported expression` | The property gets its default. | See [Expressions](../style-support.md#expressions). |
| `constant null does not match the property's number type` | The value is an object, such as a legacy function with `stops`. | Write `interpolate` or `step`. |
| `feature-driven expression on a property without data-driven support` | The property has one value for the layer. | Make one layer for each value. |

When there is no diagnostic, look for these causes:

- **The filter compares two strings.** `["==", "class", "park"]` is always false. Write `["==", ["get", "class"], "park"]`.
- **The source has no tiles.** The style names a source, but the host did not add it. Call `charttable_add_source_pmtiles` or `charttable_add_source_provided` with the exact name of the style.
- **The name of the source layer is wrong.** `source-layer` must be the name of a layer in the tile.
- **The zoom is outside the layer.** A layer does not draw below its `minzoom`, or at its `maxzoom` and above. It also never draws when its `minzoom` is above the largest `maxzoom` of the sources.
- **The geometry has another type.** A fill layer draws polygons only. A symbol layer with the placement `point` draws points only.

## The map is empty

- **`charttable_pending_tiles` does not go to 0.** The host did not answer a request. Answer each one with `charttable_resource_respond`, also when there is no tile (`CHARTTABLE_RESOURCE_EMPTY`) or the download failed (`CHARTTABLE_RESOURCE_FAILED`).
- **The callback gets no request.** The callback runs inside `charttable_tick`, `charttable_render`, and `charttable_render_gles`. `charttable_snapshot_rgba` does not call it.
- **The map is idle, but vector tiles do not show.** The tiles did not decode. The body of an answer must have no gzip compression. For MLT tiles, the source of the style needs `"encoding": "mlt"`.
- **The map is idle, but raster tiles do not show.** The tiles can be JPEG, which charttable does not read. Give PNG or WebP. A PMTiles archive of raster tiles does not draw through `charttable_add_source_pmtiles`: give its tiles through the callback.
- **The map asks for tiles that do not exist.** The options have a wrong `maxzoom`. A struct with only zeros has the highest zoom 0. When the style has a source of this name, the `maxzoom` of the style is used. Add the source after the style.
- **The background color is missing.** The frame is white, or `#93aebb`. The map draws its `background` layer only when the view has a decoded vector tile. Wait for `charttable_idle`, and give the map a source with data in the view. This is issue [#14](https://github.com/beetlebugorg/charttable/issues/14).

## Icons and text do not draw

- **No icon.** The map has no image with this name. charttable does not open the `sprite` URL of the style. Load the sheet with `charttable_set_sprite`, or answer the missing-image callback with `charttable_add_image`. The callback gets each name one time, and no name while the map has no sprite and no image. Add one image first ([Give tiles, sprites, and glyphs](resources.md)).
- **No text.** The map has no glyphs. charttable does not open the `glyphs` URL. Load the ranges with `charttable_add_glyphs` or `charttable_set_glyph_sheet`.
- **Gaps in a text.** The atlas does not have the glyph of a character. Load the range that has it.
- **No text for a number.** `["get", "depth"]` with a number draws no text. Write `["to-string", ["get", "depth"]]`.
- **The icon draws, but its text does not.** The two collide. Set `text-anchor` and `text-offset`, or `text-allow-overlap`.
- **The text shows `{name}`.** charttable does not replace tokens. Write `["get", "name"]`.

[Give tiles, sprites, and glyphs](resources.md) has the calls.

## The surface

| Fault | Cause | Fix |
|---|---|---|
| `charttable_attach_surface` gives `CHARTTABLE_ERR_UNSUPPORTED`. | The backend does not have this kind of surface. | Use a kind of your backend ([Draw in a window of your app](embed.md)). |
| `charttable_attach_surface` gives 0, and `charttable_render` gives 0 for each frame. | The surface has no window. On Vulkan and D3D12, the window kind of some other platforms gives this result. | Use a kind of your backend, with a pointer that is not NULL. |
| `charttable_attach_surface` gives `CHARTTABLE_ERR_ARG`. | The width or the height is 0. | Attach when the window has a size. |
| The map has the wrong size on a display with a high density. | The density was set before the attach, or not set. | Call `charttable_attach_surface`, then `charttable_set_pixel_density`, then `charttable_resize` with the size in points. |
| `charttable_snapshot_rgba` gives `CHARTTABLE_ERR_ARG`. | The buffer is too small. | Give the width × the height × 4 bytes, in pixels. |
| `charttable_render_gles` gives `CHARTTABLE_ERR_UNSUPPORTED`. | The library has another backend. | Build with `-Dgpu=gles` ([Draw in an OpenGL ES context](gles-host.md)). |

## The program does not link

| Fault | Cause | Fix |
|---|---|---|
| macOS: `64-bit mach-o not 8-byte aligned`, then undefined `charttable_*` symbols | Issue [#15](https://github.com/beetlebugorg/charttable/issues/15). | Link `libcharttable.dylib`, from `zig build shared`. |
| Linux: undefined `vk*` symbols | Issue [#16](https://github.com/beetlebugorg/charttable/issues/16). | Add `-lvulkan` to the link command. |
| Windows: `unable to find dynamic system library 'vulkan'` in the tests | Issue [#18](https://github.com/beetlebugorg/charttable/issues/18). | Build with no `-Dgpu=vk`. |
| Windows: `charttable.lib` is an import library, and the static library is gone | Issue [#19](https://github.com/beetlebugorg/charttable/issues/19). | Build `lib` and `shared` with a different `--prefix` for each. |

## Report a fault

If the fault is not on this page or in [Known limitations](../limitations.md), open an [issue](https://github.com/beetlebugorg/charttable/issues). Include the smallest style that shows it, the diagnostics, the backend, and the text of `charttable_version`.
