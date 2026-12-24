# FAQ

This page answers common questions. The answers come from the code of the main branch.

## Is charttable a version of MapLibre?

No. charttable is a separate renderer in Zig. It reads the same style JSON, from the published [style spec](https://maplibre.org/maplibre-style-spec/). It has no code of MapLibre, and its API is different. `THIRD-PARTY-NOTICES.md` gives the origin of each part.

## Does my MapLibre style draw?

A style with fill, line, symbol, raster, hillshade, and color-relief layers draws, with the limits of [Style spec support](style-support.md). charttable skips each layer type and property that it does not have. Read `charttable_style_diagnostics` after you load the style, and read its filters yourself, because some legacy filters give no diagnostic.

## Why does charttable not load the URLs of my style?

It has no network code. The host reads the tiles, the sprite sheets, and the glyphs, and gives the bytes to charttable ([Give tiles, sprites, and glyphs](guides/resources.md)). A local PMTiles archive needs no callback ([Draw local PMTiles archives](guides/offline-pmtiles.md)).

## Which tile formats can I use?

Vector tiles in MVT, and MLT in the subset that the reader has. Raster tiles and elevation tiles in PNG and WebP. A tile of another format, such as JPEG, needs [a decoder of the host](https://beetlebug.org/charttable/reference/charttable_set_tile_decoder/). [Sources and tiles](concepts/tiles.md) has the details.

## Can I draw GeoJSON?

No. The source type `geojson` is skipped. Convert the data to vector tiles, and give them as a PMTiles archive or through the callback.

## Can I add a marker?

There is no function for a marker, and no `circle` layer. Put the point in a vector tile of a source that the host gives, and draw it with a symbol layer. [`charttable_geo_to_screen`](https://beetlebug.org/charttable/reference/charttable_geo_to_screen/) gives the position of a point in the view, so the app can also draw a marker over the map.

## Can I tilt the map?

No. The camera has a position, a zoom, and a bearing. There is no pitch.

## Which GPU APIs can I use?

Metal on Apple systems, D3D12 or Vulkan on Windows, and Vulkan on Linux and Android. On each system that is not from Apple, a build with `-Dgpu=gles` draws with OpenGL ES 3.0. One library has one backend. [Installation](installation.md) has the build options.

## Does charttable run in a browser?

No. The build has no WebAssembly step, and there is no backend for WebGL or WebGPU.

## Can I call it from more than one thread?

Yes. One lock protects each map. The functions that use the surface are the exception: call them on the thread of the surface. [Use the C API](c-api.md) gives the rules.

## Can I find the feature under the pointer?

Yes. [`charttable_query`](https://beetlebug.org/charttable/reference/charttable_query/) gives the features at a longitude and a latitude as JSON, with their properties. It needs no surface.

## Can I change a color while the map runs?

Yes. `charttable_set_paint_property` sets one property from a JSON value. A color or an opacity that is the same for the full fill or line layer changes with no new geometry. Each other change must build the scene again.

The function has two faults: a later build can draw the old color again, and a new `line-width` can have no effect. [`charttable_set_layout_property`](https://beetlebug.org/charttable/reference/charttable_set_layout_property/) accepts the same names and values, and has neither fault. [Styles](concepts/styles.md#change-a-style-that-is-on-the-screen) has the details.

## Can I use more than one font?

No. A map has one set of glyphs, and `text-font` has no effect.

## Must I install libpng or libwebp?

No. A default build compiles both from source, with zlib. `-Dcodec-source=false` links the libraries of the system.

## What is the license?

charttable has the [MIT license](https://github.com/beetlebugorg/charttable/blob/main/LICENSE). `THIRD-PARTY-NOTICES.md` gives the notices of the parts of others.
