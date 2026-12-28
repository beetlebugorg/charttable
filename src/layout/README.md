# layout: from features to triangles

This folder makes the geometry of a scene. Each file has functions that add vertices to a list of the caller. `src/map.zig` calls them for each feature, and gives them the values of the style.

## Read in this order

1. `fill.zig`: groups the rings of a polygon and calls `earcut.zig` for the triangles.
2. `line.zig`: makes the strokes of a line, with its joins, its caps, and its dashes.
3. `line_pattern.zig`: makes the quads of an image that repeats along a line.
4. `circle.zig`: makes the disc and the stroke of a circle.
5. `symbol.zig`: makes the quads of an icon and of a text, finds places along a line, and has the `Collider`.
6. `dem.zig`: decodes elevation tiles, and makes the images of `hillshade` and `color-relief`.
7. `earcut.zig`: a port of the earcut library.

## Rules

- A position is in world units from the corner of the tile. A width and an icon size are in the offsets, in pixels.
- Set the flag `map_align` on an offset that turns with the map. Each vertex of a line needs it, or the line gets thinner in a rotated view.
- Keep the geometry past the edge of a tile. The fragment shader cuts it. A quad has no such cut, so `line_pattern.zig` cuts its pieces itself.
- A ring or a line that is too short does not draw, and gives no error.
- `Collider` refuses a box that is not finite or is larger than its limit. A valid style can give an infinite size.
- `earcut.zig` has the license of earcut. Record a change of its origin in [THIRD-PARTY-NOTICES.md](../../THIRD-PARTY-NOTICES.md).

This folder has no GPU code and reads no style.

## Tests

Each file has its tests at its end. They check positions, areas, and counts, and need no GPU. One test of `fill.zig` reads a real archive from `CHARTTABLE_TEST_CHART`.
