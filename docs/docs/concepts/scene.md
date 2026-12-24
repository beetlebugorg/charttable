# The map and the scene

A map is the object that a host drives. It makes a scene from its style and its tiles, and a backend draws the scene. This page explains the scene, and when the map makes a new one.

## The map

One handle of the C API (`charttable *`) is one map. A map has these parts:

| Part | Description |
|---|---|
| The style | One style document ([Styles](styles.md)). |
| The sources | The places that give the tiles, at most eight ([Sources and tiles](tiles.md)). |
| The images and glyphs | One atlas for the images, and one atlas for the glyphs. |
| The camera | A position, a zoom, and a bearing ([Frames and the camera](frames.md)). |
| The scene | The triangles, colors, and quads of the current view. |
| The surface | The place that the backend draws into. A map works with no surface: it gets its tiles, makes its scene, and answers queries. |

Two maps in one process share no data.

## From the style to a frame

```text
style JSON ──► layers with expressions ─┐
                                        ├─► build ──► scene ──► frame
source ──► tile bytes ──► decoded tiles ┘     ▲                   ▲
                                              │                   │
                                     images and glyphs         camera
```

The build is the expensive step. It evaluates the filter and the properties of each layer for each feature, and makes triangles from the geometry. A frame draws the finished scene with the matrix of the camera. A pan, a zoom, or a turn inside the area of the scene changes only that matrix.

## What a build makes

| Layer type | What the build makes |
|---|---|
| `background` | The clear color of the frame. Of two background layers with a color, the later one gives it. A layer with a pattern makes one triangle that is larger than the view. |
| `fill` | Triangles from each polygon, with a color or a pattern. |
| `line` | Triangles for the stroke, with its caps, joins, and dashes. |
| `symbol` | One quad for each icon, and one for each glyph of a label. |
| `raster` | One quad for each tile, with the image of the tile. |
| `hillshade`, `color-relief` | One quad for each elevation tile, with an image that the build computes. |

[Style spec support](../style-support.md) gives the properties of each type.

> [!WARNING]
> A build reads the `background` layer only together with a vector tile. A scene with no decoded vector tile has a white background ([issue 14](https://github.com/beetlebugorg/charttable/issues/14)). A frame before the first scene has the default color of the backend: white on Metal, and `#93aebb` on the others. The color of the others comes from the code and from the issue.

The ranges of the scene are in the order of the layers in the style. In one layer, the sort key gives the order of the features of each tile.

### Fills and lines: one part for each tile

The map keeps the triangles of the fills and lines of each tile. When a pan adds two tiles to the view, a build makes triangles for these two tiles and uses the kept triangles of the others. The kept triangles are good for one style and one build zoom. A change of either makes the map compute them again.

The tiles of most tools hold some geometry outside their bounds. The backend cuts each fill and line at the bounds of its tile, so a transparent fill has no darker strip where two tiles meet.

### Symbols: one pass for the full view

Labels of two tiles can overlap, so each build places the symbols of all its tiles together. The first symbol that gets a place keeps it:

1. A symbol of an earlier layer of the style goes before a symbol of a later layer.
2. In one layer, the tiles have a fixed order. In one tile, a lower `symbol-sort-key` goes first.

A symbol that overlaps a placed one is not in the scene, unless the layer permits it with `icon-allow-overlap` or `text-allow-overlap`. The icon and the label of one feature get their places separately, so one can show without the other.

A symbol keeps its size on the screen during a zoom. The build also computes the zoom at which each label touches its neighbor, and the shader hides the label below that zoom. So labels do not pile up while the user zooms out and before the next scene is ready.

## The area and the zoom of a scene

A scene covers more than the view: 1.25 times its width and its height, with the view in the center. For a turned view, charttable first computes the box around the turned view.

The build zoom is the zoom of the camera, rounded to a quarter of a level. The build evaluates the expressions with `zoom`, the layer ranges `minzoom` and `maxzoom`, and the places of the symbols at the build zoom.

The build zoom has no limit from the sources. Past the deepest tile of a source, the build uses the deepest tiles, and a layer with a `minzoom` there draws.

## When the map makes a new scene

| Change | New scene |
|---|---|
| The camera moves inside the area of the scene | No |
| The camera leaves the area of the scene | Yes |
| The build zoom changes | Yes, when the movement ends. During the movement, after one full zoom level. |
| The first scene is there, and more tiles of the view arrive | Yes, when all tiles of the view have an answer (see below). |
| The style, a layout property, a filter, or the visibility of a layer changes | Yes |
| The color or the opacity of a full fill or line layer changes | No. The map writes only the colors again ([Styles](styles.md#change-a-style-that-is-on-the-screen)). |
| A sprite, an image, or glyphs are added | Yes |
| The size scale changes | Yes |

A movement ends 15 updates after the last pan or zoom call of the host. One call of `charttable_tick`, and one call of a render or snapshot function, is one update. `charttable_set_view` is not such a movement: the new scene starts at once.

The build runs on its own thread, and the frames draw the old scene until the new one is complete. When the system gives no thread, the build runs in the update.

### Wait for the tiles

The first scene has the tiles that are there at that time, so a map fills in while it loads. Each later scene waits until each tile of the view has an answer. This prevents a picture with holes in place of a complete old one. After 45 updates, the map makes a scene when at least half of the tiles have an answer.

A new level of a raster source fades in over the old level in 15 updates.

## Limits

- One view uses at most 256 tiles, for all its sources together. A larger view draws only the first 256.
- There is one scene for each map, and one surface.
- The scene is a plane in web mercator. There is no pitch, terrain, or globe.

[Known limitations](../limitations.md) has the full list. [Architecture](../architecture.md) gives the modules and the vertex data.
