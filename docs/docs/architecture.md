# Architecture

This page gives the modules of charttable, the path from a style to a frame, and the threads. It is for a person who changes the code or who wants to know the cost of a call. [The map and the scene](concepts/scene.md) explains the same path for a user of the API.

## The path of the data

```text
style JSON                 tile bytes: PMTiles or the host
   │ parse                    │ decode (worker threads)
   ▼                          ▼
Style: layers, filters,    Tile: layers, features,         src/style/
expressions                geometry, properties            src/source/
   │                          │
   └────────────┬─────────────┘
                │ build (one thread)
                ▼
fills and lines of each tile,  +  symbols and rasters      src/map.zig
kept for each tile                of all tiles             src/layout/
                │ join, and sort by layer
                ▼
scene: vertices, paint, indices, quads, ranges             src/scene/types.zig
                │ copy to the GPU
                ▼
draw calls: neighbor ranges in one call                    src/scene/batch.zig
                │ one matrix for the frame
                ▼
Metal, Vulkan, D3D12, or OpenGL ES                         src/gpu/
```

1. **Parse the style.** `style.zig` reads the document into layers with typed values. An expression becomes a tree, and each part with no input becomes a value. A second step makes a small program from the tree of a filter, a color, an opacity, or a line width. An expression that the second step does not know runs in the interpreter, with the same result.
2. **Get the tiles.** `cache.zig` has the table of the decoded tiles and the worker threads. A worker reads the bytes from a source, and decodes them to a vector tile or an image.
3. **Build the parts of a tile.** `map.zig` goes through the layers and the features. It evaluates the filter, the sort key, and the paint values. `fill.zig` makes triangles from polygons, and `line.zig` makes them from strokes. The positions are relative to the corner of the tile.
4. **Place the symbols.** `symbol.zig` makes the quads of the icons and the glyphs, and rejects the ones that overlap. This step sees all tiles of the scene.
5. **Join the parts.** The build moves each part to the origin of the scene, and sorts the ranges by the number of their layer.
6. **Draw.** The backend copies the scene to buffers. `batch.zig` joins neighbor ranges with equal state into one draw call.

`map_object.zig` controls these steps. It selects the tiles, decides when to build, and keeps the old scene until the new one is complete.

## The modules

| Folder or file | Description |
|---|---|
| `src/capi.zig` | The C API: the handle, its lock, the callbacks, and the checks of the input. |
| `src/map_object.zig` | The map: the style, the sources, the camera, the kept parts, and the state of the build. |
| `src/map.zig` | The build: tiles and layers in, one scene out. |
| `src/query.zig` | The query: the features that the style draws at one point. It needs no GPU. |
| `src/camera.zig` | The camera, its animations, and the matrix of the frame. |
| `src/style/` | The style parser, the property tables, the colors, and the expressions: parser, type check, interpreter, and compiler. |
| `src/source/` | The tile numbers, the PMTiles reader, the MVT and MLT decoders, the cache, and the tiles of the host. |
| `src/layout/` | The geometry of fills, lines, and symbols, and the images of elevation tiles. |
| `src/symbol/` | The atlas of the images and the atlas of the glyphs. |
| `src/scene/` | The data types of a scene, and the draw calls. |
| `src/gpu/` | One file for each backend, and `gpu.zig`, which selects one at compile time. |
| `src/util/` | The PNG and WebP readers, the lock, the clock, and a check for the depth of a JSON document. |
| `shaders/` | The shaders of each backend. |

The parts below `map.zig` do not know the C API or the cache. The backends know only the types of the scene, so a new backend needs no change in the build.

## The data of a scene

A scene has two streams for the triangles:

- **The geometry**: a position in the world, an offset in points, a zoom range, and a depth. A vertex has 28 bytes.
- **The paint**: one color for each vertex, in 4 bytes.

A change of the color of a full layer writes only the paint stream. A color that depends on the zoom and the feature has a second paint stream with the values of the next zoom level, and the shader mixes the two.

The position moves with the map, and the offset keeps its size on the screen. So a line keeps its width, and an icon keeps its size, while the matrix changes. When a line width depends on the zoom, each vertex also has the rate of the change, and the shader follows the camera until the next build.

Icons, glyphs, and raster tiles are quads, with 40 bytes for each vertex.

A range is a part of the buffers with one layer and one state. It has the bounds of its tile, and the fragment shader drops the pixels outside them.

`charttable_abi_layout` gives a number that changes when the size of one of these types changes.

## The backends

| Backend | Targets | Shaders |
|---|---|---|
| Metal | macOS, iOS, visionOS | Source text in the library, compiled at the attach |
| D3D12 | Windows | Source text in the library, compiled at the attach |
| Vulkan | Linux, Android, and other targets, and Windows with `-Dgpu=vk` | SPIR-V in the library |
| OpenGL ES 3.0 | Each target outside Apple, with `-Dgpu=gles` | Source text in the library, compiled at the attach |

One library has one backend. A build selects it, and a program cannot change it at run time. CI runs the tests with Vulkan and with OpenGL ES on Linux. It compiles the macOS and Windows libraries, and runs no test on them.

Each backend draws the ranges in the order of the style. The OpenGL ES backend uses no depth buffer.

## The threads

| Thread | Work |
|---|---|
| The thread that calls the API | The camera, the adoption of tiles and scenes, the callbacks, the query, and the draw calls. |
| The tile workers | Read and decode. 3 threads by default, at most 16, from the first tile request until the close. |
| The build thread | One build. The map starts it for a build, and it ends with the build. |

An idle tile worker sleeps, and looks for work after 1 ms to 32 ms.

### The rules for a host

- Each function of the C API locks the handle for its full time. Any thread can call it.
- `charttable_attach_surface`, `charttable_render`, and `charttable_snapshot_rgba` must be on the thread of the surface. With an OpenGL ES context, this is also true for `charttable_render_gles`, `charttable_detach_surface`, and `charttable_close`. charttable does not check this rule.
- `charttable_close` must be the last call. No other thread can be in a function of the handle at that time.
- The callbacks run with the lock released, on the thread that called the tick or the render. They can call the API.
- A call that changes a style, a sprite, or the glyphs waits for the build in progress. A tick and a render do not wait for it.

The [Zig API](zig-api.md) has no lock. The host calls a `Map` from one thread.

## The memory

- **Tiles.** Each decoded tile has its own memory block. The cache frees the block in one step. `cache_bytes` limits the sum.
- **Scenes.** Two memory blocks alternate: the old scene stays in one while the build writes the other.
- **Kept parts.** The map frees the triangles of a tile when the view does not use the tile.
- **Archives.** The library maps a PMTiles file into memory. The system reads the pages that a tile needs.
- **Atlases.** An atlas only grows. The pixels of a removed image stay until a new sprite replaces the atlas.

## Limits on the input

A tile or a style can come from the network, so the library limits its size before it decodes:

| Input | Limit |
|---|---|
| A style document | 16 MiB |
| The JSON of one property or filter | 1 MiB |
| One answer for a tile | 32 MiB |
| One tile of an archive, after gzip | 32 MiB |
| One side of a raster tile | 4,096 pixels |
| One side of a sprite sheet or a glyph sheet | 16,384 pixels |
| All pixels of a sprite sheet, a glyph sheet, or the atlas of the sprites | 67,108,864 |
| The index JSON of a sprite or a glyph sheet | 16 MiB |
| The PNG of a sprite sheet, and one file of glyphs | 32 MiB |
| Pattern cells of one scene, together with its raster tiles | 67,108,864 pixels |
| Entries of one archive directory | 4,194,304 |
| Text and lists that one evaluation of an expression makes | 65,536 bytes and places |
| Values that the constant parts of the expressions of one style keep | 1 MiB, or four times the style document when that is more |

The tests give cut and damaged tiles and archives to the decoders, which must give an error and not stop the program. `src/stranger_test.zig` changes true examples at random and has the worst inputs that were found. [SECURITY.md](https://github.com/beetlebugorg/charttable/blob/main/SECURITY.md) tells how to report a fault.
