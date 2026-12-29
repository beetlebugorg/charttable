# Use the Zig API

charttable is a Zig package with the name `charttable`. It needs Zig 0.17.0 or later. `@import("charttable")` gives the names of [`src/root.zig`](https://github.com/beetlebugorg/charttable/blob/main/src/root.zig): one name for each module. The C API is a layer over these modules.

> [!WARNING]
> The Zig API has no stable part. Each module of the library is public, and a name can change in each version. Pin the version in `build.zig.zon`.

The [API reference](https://beetlebug.org/charttable/reference/) is in the order of the C functions. The tab Zig of an entry has the Zig function for the same work, with its signature and its errors. This page has the rules, and the parts of the Zig API with no C form. [Use charttable in a Zig program](guides/zig.md) builds a full program.

## Add the package

In a project with charttable in its `build.zig.zon` ([Installation](installation.md)), import the module in `build.zig`:

```zig
const charttable = b.dependency("charttable", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("charttable", charttable.module("charttable"));
```

The module exports the functions of the C API too, so a Zig program has the `charttable_` symbols.

## What the host does

`charttable.map_object.Map` has the style, the camera, the tiles, and the scene. The C handle has more: a lock, the surface, the sprite, the glyph atlas, the archives, and the callbacks. In Zig, the host has these parts:

| Part | C API | Zig API |
|---|---|---|
| Lock | In the handle. | None. Use one thread for a map, or your own lock. |
| Surface | `charttable_attach_surface` | A `charttable.gpu.Gpu` of the host. |
| Archives | The handle opens and closes them. | A `charttable.pmtiles.Reader` of the host. |
| Tiles of the host | Callbacks | A `charttable.provider.Provider`, with `drain` and `respond`. |
| Sprite and glyphs | The handle has them and uploads them. | A `charttable.sprite.Sprite` and a `charttable.glyphs.GlyphAtlas`, `Map.setAssets`, and an upload to the `Gpu`. |
| Missing images | A callback | The list `missing_images` of the scene. |

## A query with no surface

This program draws no picture. It gives one tile to the map and asks what the style draws at a point:

```zig
const std = @import("std");
const charttable = @import("charttable");

const style =
    \\{"version": 8,
    \\ "sources": {"demo": {"type": "vector", "maxzoom": 0}},
    \\ "layers": [{"id": "places", "type": "symbol", "source": "demo",
    \\   "source-layer": "p", "layout": {"icon-image": "dot"}}]}
;

// A vector tile with the layer "p" and one point in its center.
const tile = "\x1a\x13\x78\x02\x0a\x01p\x12\x09\x18\x01\x22\x05\x09\x80\x20\x80\x20\x28\x80\x20";

pub fn main() !void {
    const gpa = std.heap.smp_allocator;

    var tiles = charttable.provider.Provider.init(gpa);
    defer tiles.deinit();
    var map = charttable.map_object.Map.init(gpa, .{});
    defer map.deinit();

    try map.setStyleJson(style);
    _ = try map.bindProvider("demo", &tiles);
    map.setViewport(512, 512);
    map.setView(0, 0, 0);

    var requests: std.ArrayListUnmanaged(charttable.provider.Request) = .empty;
    defer requests.deinit(gpa);
    while (!map.idle()) {
        _ = try map.update();
        requests.clearRetainingCapacity();
        tiles.drain(&requests, gpa);
        for (requests.items) |r| tiles.respond(r.id, tile, .ok);
        charttable.lock.sleepMs(1);
    }

    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const hits = try map.query(arena.allocator(), 0, 0, 0, .{ .tolerance_px = 8 });
    std.debug.print("{s}\n", .{try charttable.query.toJson(arena.allocator(), hits)});
}
```

It prints one hit of the layer `places`.

## The frame

A host that draws does these steps for each frame:

1. `Map.advance` with the elapsed time in seconds.
2. `Map.update`.
3. `Gpu.uploadSpriteAtlas` and `Gpu.uploadGlyphAtlas`, when the pixels changed.
4. `Map.uploadIfChanged`, with one `Map.Uploaded` value for each `Gpu`.
5. `Gpu.renderWindow` with `Map.uniforms`, the uniform block for the camera of this moment.
6. `Map.markDrawn`. Without it, `Map.needsRedraw` is always true.

## Threads

- `Map` has no lock. Call `init`, `update`, and each other function on one thread, or under one lock of the host.
- `Map.update` can start a build on another thread. The build reads the style, the sources, the tiles, the sprite, and the glyph atlas. `Map.waitForBuild` waits for the build and puts its scene in use. Call it before you change the sprite, the glyph atlas, or a field of a provider.
- The functions of `Map` that change the style, the sources, or the assets call `waitForBuild` first.
- `Provider.drain` and `Provider.respond` work on any thread.
- A `Source.fetch` function runs on a worker thread of the map.
- The thread that owns the surface makes the `Gpu`, uploads, and draws.

## Memory

- The allocator of `Map.init` must be thread-safe.
- Do not move the `Map` or a `Provider` in memory after the first `update`.
- What you bind to a map must live until `Map.deinit`: the readers, the providers, the sprite, and the glyph atlas. Then free it. A `defer` for each part before the `defer` of the map gives this order.
- `Map.scene` and `Map.styleDiagnostics` give pointers into the map. A scene is valid until the next `update` or `waitForBuild`.
- A map without a `Gpu` of `setStagingGpu` has no GPU memory.

## Functions of `Map` with no C form

| Function | What it does |
|---|---|
| `bindSource` | Binds a source name to a `charttable.cache.Source`: a function `fetch` of the host that gives the bytes of a tile. It gives the index of the source. `error.TooManySources` after 128 sources. |
| `refreshSource` | Binds a name again to a source that has other tiles now, such as a library with one more chart. The map asks for each tile again, also for one that the source did not have. The picture stays until the new tiles are here. |
| `setStagingGpu` | Makes the build thread copy the scene to buffers of a `Gpu`, so `uploadIfChanged` only swaps them. Give `null` before you free the `Gpu`. The C API does not use it. |
| `buildInFlight` | Is true while a build runs or waits to be used. |
| `waitForBuild` | Waits for the build and puts its scene in use. |
| `buildingScene` | Is true while there is no full scene. It ignores the tiles that load. |
| `needsRebuild` | Is true when the view left the area or the zoom of the scene. |
| `buildZoom` | Gives the zoom of the next build: the camera zoom in steps of `Options.zoom_quantum`. |
| `buildTargetZoom` | Is the old name of `buildZoom`. |
| `tileLevel` | Gives the level of the 512-pixel tiles that the map draws. Ask your own data about a point at this level, and the answer is about the picture on the screen. |
| `tileVariant` | Gives the variant of the tiles of a source on the screen. The map keeps the tiles of the old variant until the new ones are there. Ask your own data with this variant, and the answer is about the picture on the screen. |
| `frameStale` | Is true when the camera or the scene is different from the last `markDrawn`. It ignores the work that waits. |
| `drawnView`, `markDrawnAs` | Are `markDrawn` in two steps, for a host that presents without its lock: get the view before the frame, and give it back after the frame. |
| `uniforms` | Gives the uniform block for the camera of this moment. |

## Options

`charttable.map_object.Options` has these fields. The C API sets only `cache.workers` and `cache.budget_bytes`.

| Field | Default | Meaning |
|---|---|---|
| `cache.workers` | 3 | The threads that decode tiles. |
| `cache.budget_bytes` | 96 MiB | The memory for decoded tiles. |
| `cache.max_inflight` | 64 | The largest number of tile requests that wait at one time. |
| `overscan` | 1.25 | The size of the area of a scene, as a factor of the view. |
| `zoom_quantum` | 0.25 | The zoom step of a build. |
| `tiles_per_build` | 2 | The number of tiles that one build can make new geometry for. More builds follow for the other tiles. |
| `zoom_rebuild` | 0.3 | Has no effect: the code does not read it. |

## Errors

A function that can fail gives an error union, and the entry of the reference lists its errors. There is no table from the errors to the C statuses: `src/capi.zig` maps them in each function.

## The other modules

These modules are the parts below `Map`. A program that only shows a map does not need them.

| Module | What it has |
|---|---|
| `charttable.camera` | `Camera`, and the Web Mercator functions `lonLatToWorld` and `worldToLonLat`. |
| `charttable.query` | `Hit`, `Options`, `run`, and `toJson` of the query. |
| `charttable.map` | `buildScene`, which makes one scene from decoded tiles. |
| `charttable.scene`, `charttable.batch` | The vertices, the quads, the ranges, and the uniforms, and how a backend groups them. |
| `charttable.gpu` | The backend of the target: `Gpu`, `Options`, `NativeKind`, and `Color`. `charttable.gpu.renders` is false when the target has no backend. |
| `charttable.style`, `charttable.properties` | The parser of the style, and the table of the properties. |
| `charttable.expr`, `charttable.eval`, `charttable.compile`, `charttable.value`, `charttable.color` | The expressions: parser, interpreter, compiler, values, and colors. |
| `charttable.cache`, `charttable.provider`, `charttable.pmtiles` | The tile cache, the tiles of the host, and the reader of PMTiles. |
| `charttable.mvt`, `charttable.mlt`, `charttable.coord` | The decoders of vector tiles, and the numbers of tiles. |
| `charttable.fill`, `charttable.line`, `charttable.symbol_layout`, `charttable.dem`, `charttable.earcut` | The geometry of the layers. |
| `charttable.sprite`, `charttable.glyphs` | The atlases of the images and the glyphs. |
| `charttable.png`, `charttable.libpng`, `charttable.webp` | The image decoders. |
| `charttable.lock`, `charttable.clock`, `charttable.jsondepth` | Small helpers. |
| `charttable.capi` | The implementation of the C API. |

Read the source of a module for its functions: the comments there are the only documentation of these parts.
