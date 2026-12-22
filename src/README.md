# The source of charttable

This folder has the library: the C API, the map, the build of the scene, and the backends. [DESIGN.md](../DESIGN.md) has the rules and the reasons.

## Read in this order

1. `root.zig`: the list of the modules. It is the root of the Zig module `charttable`.
2. `capi.zig`: the functions of [`charttable.h`](../include/charttable.h). It has the lock, the checks of the arguments, and the callbacks. The work is in the other files.
3. `map_object.zig`: `Map`, the object that a host drives. `Map.update` chooses the tiles, starts a build, and puts a finished scene on the screen.
4. `map.zig`: `buildSceneWithRasters` makes a scene from decoded tiles and a style. `concatScenes` joins the scenes of single tiles.
5. `scene/types.zig`: the vertices, the ranges, and the uniform block that each backend draws.

`camera.zig` has the position, the zoom, the bearing, and their animations. `query.zig` gives the features at one point.

## The folders

| Folder | What it does |
|---|---|
| [style/](style/README.md) | Parses the style JSON, and runs its expressions. |
| [source/](source/README.md) | Reads, decodes, and caches the tiles. |
| [layout/](layout/README.md) | Makes triangles and quads from the features. |
| [symbol/](symbol/README.md) | Holds the images and the glyphs in two atlases. |
| [scene/](scene/README.md) | Defines the scene, and merges its ranges into draw calls. |
| [gpu/](gpu/README.md) | Draws a scene with one of the GPU APIs. |
| [util/](util/README.md) | PNG, WebP, locks, clocks, and the depth check of JSON. |

## Rules

- Import `gpu/gpu.zig` and never one backend. Only code inside `gpu/` names a GPU API.
- `Map` has no lock. `capi.zig` takes the lock of the handle for it.
- A build on another thread reads the style, the sources, and the atlases. A function of `Map` that changes one of them must call `waitForBuild` first.
- Bytes from a file or from the host can be hostile. Check each offset and each size, and return an error.
- Add a new file to `root.zig`, in the list and in its `test` block. Without that, its tests do not run.
- A new C function also goes into `charttable.h` and [docs/reference/](../docs/reference/README.md).

## Tests

The tests of a file are at its end. `zig build install test` runs all of them. [test/README.md](../test/README.md) has the data that some tests need.
