# Design

charttable is a map renderer in Zig that implements the published [MapLibre Style Specification](https://maplibre.org/maplibre-style-spec/). It is one library with a C API and a Zig API. A host gives it a style and tiles, and it draws frames with a GPU.

This page has the rules of the design, the reasons for them, and the plans. When it differs from the code, the code is correct. [Architecture](docs/docs/architecture.md) explains the parts for a user of the library, and [src/README.md](src/README.md) gives the files.

## The rules

- **The published spec is the format.** charttable reads the style JSON as the spec defines it, and has no format of its own. The goal is the full spec.
- **No knowledge of one kind of map.** The style gives the look. Before you add a function or an option, ask if it is useful for a map of OpenStreetMap tiles.
- **One handle with one lock.** Each C function that has a handle takes the lock of the handle. A callback of the host runs with the lock released.
- **Borrowed results.** A pointer that the library returns is valid until the next call of the same function. The host frees no memory of the library. The library copies input bytes before the call returns.
- **No network, no clock, no disk cache.** The host gives the time to `charttable_tick`, and the bytes of each tile that is not in a local PMTiles archive. The host also owns the storage of downloads. The library reads a clock only to measure its own steps, and no result depends on it.
- **No user interface.** The library has no controls and no gestures. The host turns its events into calls of the camera.
- **Clean room.** The code comes from the published pages of the spec, its test fixtures, and other projects of the same author. Nobody reads the source of MapLibre for it. [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md) records the sources, and one exception.

[WRITING.md](WRITING.md#names) defines the names of the project: map, style, layer, source, tile, scene, build, backend, and surface.

## From a style to a frame

1. `style/style.zig` parses the style JSON. Each property value is a constant or an expression. A fault in one part gives a diagnostic, and the rest of the style still draws.
2. The map chooses the tiles of the view for each source (`map_object.zig`).
3. Workers read and decode the tiles (`source/cache.zig`).
4. A build turns the tiles and the style into a scene (`map.zig`, `layout/`).
5. The backend copies the scene into GPU buffers, and draws it for each frame with a new uniform block (`gpu/`).

Steps 2 to 4 run only when the scene does not fit the view, when a tile arrives, or when the host changes something. A frame of a pan is step 5 alone.

## The scene

`src/scene/types.zig` is the contract between the build and the backends.

### Coordinates

The world is web mercator in a square from 0 to 1. A 32-bit float is too coarse for such a coordinate at a high zoom. So a scene has an origin near the view, and each vertex is relative to it. The camera is never in the vertices: one matrix for each frame has it.

Each vertex has a position in the world and an offset in pixels. The shader adds the offset after the projection. A line keeps its width and an icon keeps its size while the map zooms. The flag `map_align` marks an offset that turns with the map.

### Buckets

A build makes the fills and the lines of one tile as a *bucket*, relative to the corner of the tile. The map keeps the bucket for the next scene. A pan that needs two new tiles builds two buckets, and joins them with the buckets that it has. A bucket is valid for one state of the style and one build zoom.

Symbols and raster tiles are not in the buckets. A label can collide with a label of another tile, so each build places all the symbols of the scene again. A raster tile borrows its pixels from the tile cache.

A vector tile also has geometry past its edge. The geometry stays, because the joins of the lines need it. The fragment shader removes what is outside the tile, so a translucent fill does not draw two times at an edge.

### Two streams

The geometry and the colors of a vertex are in two buffers. A change of a color or an opacity that is the same for the whole fill or line layer writes only the color buffer. Each other change builds the scene again: a width, a value that comes from the feature, a color of another type of layer, a layout property, a filter, and the visibility.

The buckets keep the old color, so such a change also makes them stale, and the next build makes them again. A color that makes an opaque fill transparent needs a build at once, because the range is in the opaque pass.

A color that depends on the zoom and on the feature has two values for each vertex, for the integer zoom below and above. The shader mixes them. The width of a line that depends on the zoom has a slope in the vertex.

### The order

The order of the drawing is the order of the layers, then the sort key of the layer, then the order in the tile. Each range of the scene has the index of its layer as its key. `scene/batch.zig` merges ranges into draw calls and never changes the order. The Metal backend draws the opaque fills first, from front to back, with a depth test. The picture must be the same without that step.

## When a build runs

- A scene covers 1.25 times the view in each direction. A pan inside it needs no build.
- The build zoom has steps of 0.25, and its limit is the highest `maxzoom` of the sources. A filter, a `minzoom`, a `maxzoom`, and the expressions of a layout see the build zoom. So a layer appears at the nearest step, and a layer with a `minzoom` above that limit never draws.
- During a zoom gesture, a build runs only after a drift of one full zoom level, or when a value for an integer zoom is out of range. The scene still draws between these builds, because a zoom is a new matrix.
- A build runs on its own thread. Without a thread, it runs on the thread of the caller.
- With a scene on the screen, a new build waits until each of its tiles has an answer. After 45 updates it starts when half of them have one. An empty tile and a failed tile are answers.
- A new level of a raster source fades in during 15 updates.
- A vector source can have up to 16 variants of each tile (`Source.variant`, only in the Zig API). The host gives the number of the variant for a latitude and an exact zoom. The number is a part of the key of a tile. When it changes and stays the same for 15 updates, a build runs, also during a gesture. Fingers that tremble at a border then change nothing. Until that build is there, the tiles of the old variant stay. When a tile has no answer after the wait, the old one stays at its place.

The Zig API can also copy a finished scene into GPU buffers on the build thread (`Map.setStagingGpu`). The C API does not use it, so its copy runs in `charttable_render`.

"Idle" has an exact meaning: each tile of the view has an answer, the scene fits the view, and nothing moves. A map that is idle and drawn asks for no frame. The tile workers have no wake signal. Each one looks at its queue again after a sleep of at most 32 ms.

## Expressions

An expression is parsed one time into a typed tree (`style/expr.zig`). The parser folds each part that depends on neither the zoom nor the feature into a value, and rejects an expression with a wrong type.

There are two ways to run it:

- `style/eval.zig` walks the tree. It defines the correct result.
- `style/compile.zig` makes bytecode for the filter, the color, the opacity, and the width of a fill or a line. It finds each property key one time for each tile layer, and then reads by index. An expression that it cannot compile uses the tree.

The two must give the same value. The conformance test runs both on each fixture and fails on a difference.

An expression that fails for a feature gives the default of the property, and never stops the build. The color of a fill or a line is different: when it fails or gives null, the feature does not draw.

## Tiles

- A tile that the source cannot give yet is not an empty tile. The cache forgets the request, and the next update asks again. An empty or failed answer stays in the cache.
- The library never opens the `url` or the `tiles` of a source. The host binds each source by its name.
- An archive is memory-mapped. More than one archive can serve one source.
- The decoders treat each tile as hostile input. A wrong tile gives an error and never a crash.
- MLT is a subset: the encodings that tile57 writes.

## Symbols

- An icon comes from the sprite, or from an image that the host adds. A name that is in neither goes to the host one time through a callback, when the map has a sprite or an image.
- There is one glyph atlas for the whole map, so a map has one font.
- Collision uses a grid of boxes at the build zoom. A placed label also has the zoom at which it touches its nearest neighbor. The shader hides it below that zoom, until the next build.

## Backends

`gpu/gpu.zig` chooses the backend at compile time from the target and `-Dgpu`. Each backend has a type `Gpu` with the same functions for the scene, and draws the same scene. The shaders of each backend state the same contract as `shaders/metal.metal`.

- The library links no Vulkan loader: the program that uses it does. It loads the DLLs of D3D12 and the functions of OpenGL ES by name.
- Metal, D3D12, and OpenGL ES compile their shaders at run time. Vulkan has SPIR-V files in git.
- The OpenGL ES backend draws into a framebuffer of the host, and restores the GL state that it changes.

## Tests

`zig build install test` is the gate. The expression fixtures of the style spec are in `test/spec/`, and `PASS_FLOOR` in `src/style/conformance_test.zig` is the lowest score that passes. It only goes up. There is no test that compares a full map with a reference picture. [test/README.md](test/README.md) has the details.

## Plans

None of these draws on a map or runs in a build today. The list gives the direction and no dates.

**The spec**, in this order:

1. `circle` layers, `geojson` sources, filters in the legacy syntax, `feature-state`, the `format` and `image` expressions, `line-pattern`, and transitions.
2. `fill-extrusion`, `heatmap`, terrain, `sky`, projections and the globe, and `image` and `video` sources.

**The tests**: compare rendered maps with reference pictures.

**The speed**:

- Look up the layers of the style by source layer. A build goes through each layer for each tile today.
- Keep the zoom part of a filter in the vertices. The vertices have a lowest and a highest zoom for this, and only the labels use them.
- Keep the colors of a `match` or a `case` with few values in a table. A new palette then writes the table, with no new build.
- Make shader code from an expression, where it is faster than the bytecode. The tree stays the correct result.
- Keep the texture of a raster tile between two scenes. Each new scene uploads its raster tiles again today.
