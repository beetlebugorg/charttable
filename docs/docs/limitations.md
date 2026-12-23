# Known limitations

This page lists what charttable does not do, and the known faults of the main branch. [Style spec support](style-support.md) has the list of each layer, property, and expression.

> [!WARNING]
> charttable is a map renderer. It is not a certified navigation display. A style or a tile with a part that charttable does not draw can hide data.

## Parts of the style that do not draw

- **Layer types.** `circle`, `heatmap`, `fill-extrusion`, and `sky` are skipped, with a diagnostic.
- **Sources.** `geojson`, `image`, and `video` are skipped, with a diagnostic.
- **Properties with no effect.** The parser accepts `background-opacity`, `fill-antialias`, `raster-opacity`, `symbol-z-order`, `text-font`, `text-halo-blur`, and `text-optional`, but the renderer does not use them. There is no diagnostic.
- **Legacy syntax.** The filters from before expressions and the property functions with `stops` do not work. A filter such as `["==", "class", "park"]` gives an empty layer with no diagnostic ([Filters](style-support.md#filters)).
- **Rich text and images in expressions.** `format` and `image` are skipped.

## Camera

The camera has a position, a zoom, and a bearing. There is no pitch, terrain in 3D, globe, or other projection: the map is flat, in Web Mercator. A paint change has no transition. A raster tile fades in.

## Text and symbols

- **One font for each map.** All glyphs go into one atlas, and the first glyph of a codepoint stays. `text-font` does not select a font.
- **No text shaping.** The layout puts one glyph for each codepoint, from left to right. Scripts that join letters or go from right to left, such as Arabic, do not draw correctly.
- **Straight text on lines.** A label on a line is straight, at the angle of the line at its center. It does not bend with the line.
- **At most eight lines** in one label. The other lines do not draw.
- **An icon hides the text on top of it.** An icon and a text of the same feature can collide. Only the icon draws when the two are on the same point and overlap is off.
- **The collision test ignores the rotation of the map.** It runs when the scene builds, with the map at north up. Labels can overlap on a rotated map.
- **SDF icons.** The key `sdf` of a sprite index is ignored. An icon always has the colors of its image.

## Fill and line edges

Fills and lines have no antialiasing. The C API has no option for it.

## Tiles

- **No network.** charttable opens no URL. The host gives each tile, sprite sheet, and glyph range ([Give tiles, sprites, and glyphs](guides/resources.md)).
- **No JPEG.** A raster tile is PNG or WebP. A JPEG tile is a failed tile.
- **PMTiles.** The reader opens version 3, with gzip or no compression. The tiles of an archive with brotli or zstd are failed tiles. `charttable_add_source_pmtiles` draws vector archives only.
- **MLT.** The reader has a subset of the format: the subset that the encoder of tile57 writes.
- **Limits.** One map has at most eight sources, and there is no function that removes one. One view asks for at most 256 tiles.
- **No reason for a failed tile.** The map draws a hatch over a failed tile, and `charttable_failed_tiles` counts it. The API does not tell the host which tile failed, or why.

## Queries

[`charttable_query`](https://beetlebug.org/charttable/reference/charttable_query/) gives the features of fill, line, and symbol layers. It does not read raster, hillshade, or color-relief layers. It does not run the collision test, so a label that is hidden on the map is still in the result.

## Known faults

These issues are open. The text describes the main branch on 2026-12-22.

| Issue | Fault | Workaround |
|---|---|---|
| [#14](https://github.com/beetlebugorg/charttable/issues/14) | The color of the `background` layer is missing while the map has no decoded vector tile. The frame has another color, and the status is 0 ([The map and the scene](concepts/scene.md#what-a-build-makes)). The issue describes it as a fault of Metal. A Metal snapshot with a decoded vector tile is correct. | Use a style with a vector source, and wait for `charttable_idle`. The view must have a tile with data. |
| [#15](https://github.com/beetlebugorg/charttable/issues/15) | On macOS, some versions of the linker reject the members of `libcharttable.a`. | Link the shared library. |
| [#16](https://github.com/beetlebugorg/charttable/issues/16) | On Linux with Vulkan, `libcharttable.so` does not name `libvulkan.so.1`, so a program does not link. | Add `-lvulkan` to the link command of the program. |
| [#17](https://github.com/beetlebugorg/charttable/issues/17) | The library exports `charttable_source_archive_count`, but the header does not declare it. | Do not use the function. |
| [#18](https://github.com/beetlebugorg/charttable/issues/18) | On Windows, the tests with `-Dgpu=vk` do not link, because the build looks for `vulkan` and not for `vulkan-1`. | Use the default backend, D3D12. |
| [#19](https://github.com/beetlebugorg/charttable/issues/19) | On Windows, `zig build lib shared` writes the static library and the import library of the DLL to the same file, `charttable.lib`. | Build the two with different install prefixes, as the release does. |

### Faults with no issue

A run on 2026-12-22 (macOS 27.0, Apple M1, Metal) showed each of these faults. For the last row, only the code shows it.

| Fault | Workaround |
|---|---|
| Fills and lines of the tile 0/0/0 can draw one world too far to the west. A new map has its camera at the position 0, 0 and the zoom 0, so it shows this fault ([Getting started](getting-started.md#change-the-map)). | Use the zoom 1 or higher, and a source with more levels. |
| After `charttable_set_paint_property` gives 1, a later build can draw the old color again ([Styles](concepts/styles.md#change-a-style-that-is-on-the-screen)). | Use `charttable_set_layout_property`. |
| `charttable_set_paint_property` gives 1 for `line-width` and `line-dasharray` on a line layer with one color, and the new value does not show. | Use `charttable_set_layout_property`. |
| An image that `charttable_add_image` gets during a build is lost, and the call gives 0 ([`charttable_add_image`](https://beetlebug.org/charttable/reference/charttable_add_image/)). | Add the images before the first tick, or when `charttable_idle` gives 1. |
| The missing-image callback gets no name while the map has no sprite and no image ([Give tiles, sprites, and glyphs](guides/resources.md)). | Add one image first. |
| A layer with a `minzoom` above the largest `maxzoom` of the sources never draws ([The map and the scene](concepts/scene.md#the-area-and-the-zoom-of-a-scene)). | Give the layer a lower `minzoom`. |
| The answers `CHARTTABLE_RESOURCE_EMPTY` and `CHARTTABLE_RESOURCE_FAILED` are final: the map does not ask for the tile again ([Give tiles, sprites, and glyphs](guides/resources.md#answer-a-request)). | Do not answer while the network is down. |
| A feature does not draw when its `fill-color` or `line-color` fails or is null. The default color is not used ([Styles](concepts/styles.md#values-and-expressions)). | Give a second color, such as `["to-color", ["get", "color"], "#808080"]`. For a null value, `coalesce` also works. |
| A positive `bearing_deg` turns the picture clockwise. The `bearing` of the style spec has the opposite sign. | Change the sign of a bearing of a style. |
| The Zig package does not have the Vulkan headers, so a build with the Vulkan backend stops ([Use charttable in a Zig program](guides/zig.md#build-for-linux-and-android)). | Use a checkout, or the OpenGL ES backend. |
| On Vulkan and D3D12, `charttable_attach_surface` gives 0 for the window kind of some other platforms, and makes a surface with no window ([Draw in a window of your app](guides/embed.md#attach-a-window)). | Use only the kinds of your backend. |

## Platforms

The tests of CI run on Linux with Vulkan and with OpenGL ES. CI builds the macOS library and the libraries for Windows, but runs no test on them. CI does not build for iOS, visionOS, or Android.

## API stability

The Zig module has no separate public API: it exports the modules of the source, and their names can change. The build from source reports the version `0.0.0-dev`.
