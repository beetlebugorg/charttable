# Glossary

This page gives the meaning of each term that these docs use. A term in *italics* in a meaning has its own entry.

**Atlas**: One image that has many small images. A *map* has one atlas for its icons and one for its *glyphs*.

**Backend**: The code for one GPU API: Metal, Vulkan, D3D12 (Direct3D 12), or OpenGL ES. One library has one backend.

**Bearing**: The rotation of the view, in degrees.

**Build**: The step that makes a *scene* from the *style* and the *tiles*. It runs on its own thread. [The map and the scene](concepts/scene.md).

**Camera**: The position, the zoom, and the *bearing* of the view. [Frames and the camera](concepts/frames.md).

**Collision**: The test that hides a *symbol* when it overlaps a symbol that has its place already.

**Conformance**: The score of the expression fixtures of the style spec. It is a score of values, and not of pictures. [Style spec support](style-support.md#the-conformance-score).

**Data-driven**: Said of a property with an *expression* that reads the data of a *feature*.

**Diagnostic**: One line of text about a part of the style that charttable skipped or replaced. `charttable_style_diagnostics` gives them.

**Expression**: A JSON array that calculates a value, such as `["get", "name"]`.

**Feature**: One feature of a vector *tile*: a geometry (points, lines, or polygons) with properties.

**Filter**: An *expression* of a *layer* that selects the *features* that draw.

**Glyph**: The shape of one character. The host gives the glyphs as *SDF* images.

**Host**: The program that uses charttable. It owns the window, the network, and the clock.

**Idle**: The state of a *map* in which each tile of the view has an answer, the *scene* covers the view, and no animation runs.

**Layer**: One entry of `layers` of the *style*. It draws the *features* of one *source layer*, or the images of a raster source.

**Map**: The object that a host drives: a *style*, its *sources*, a *camera*, and the *scene*. A handle of the C API is one map.

**MLT**: MapLibre Tile, an encoding of vector tiles. charttable reads a subset.

**MVT**: Mapbox Vector Tile, the default encoding of vector tiles.

**Pixel density**: The number of pixels for one *point*.

**PMTiles**: A file format that has a full set of *tiles* in one file, with an index.

**Point**: The unit of sizes and positions in the view. One point is one pixel at a *pixel density* of 1.

**Provider**: The callback of the *host* that gets the requests for *tiles*. [Give tiles, sprites, and glyphs](guides/resources.md).

**Query**: What the style draws at one point, with no *surface*. `charttable_query` does it.

**Raster DEM**: A raster *tile* with elevations in its colors. Hillshade and color-relief layers use it.

**Scene**: What one *build* makes from the tiles: the vertices, the ranges, and the quads that a *backend* draws.

**SDF**: Signed distance field: an image in which each pixel has the distance to the edge of a shape. Text draws from it at any size.

**Snapshot**: A frame in a buffer of pixels, with no window. `charttable_snapshot_rgba` makes it.

**Source**: One entry of `sources` of the *style*, bound to a place that gives *tiles*: a *PMTiles* archive or a *provider*.

**Source layer**: One named layer of a vector *tile*. The key `source-layer` of a *layer* selects it.

**Sprite**: An image with the icons and the patterns of a style, and a JSON index with their names.

**Style**: The MapLibre style JSON. [Styles](concepts/styles.md).

**Surface**: The window or view that a *backend* draws into.

**Symbol**: An icon, a text, or both, from a symbol *layer*.

**Tick**: One call of `charttable_tick`. It moves the animations on and collects the tiles that are ready.

**Tile**: One decoded vector or raster tile of a *source*. Its address is a zoom, a column, and a row.
