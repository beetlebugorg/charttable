# scene: the contract of the backends

This folder defines what a build makes and what each backend draws.

## Read in this order

1. `types.zig`: `Vertex`, `Quad`, `PaintVertex`, `Range`, `Draw`, and `Uniforms`.
2. `batch.zig`: `batch` merges the ranges of a scene into draw calls, and chooses the pipeline and the atlas of each one.

## Rules

- `(x, y)` is a position in the world. `(ox, oy)` is an offset in pixels, and the shader adds it after the projection.
- `PaintVertex` is a buffer of its own. A new color writes this buffer and leaves the geometry.
- A range of triangles counts indices. A range of quads counts vertices, with 6 for each quad.
- The order of the ranges is the order of the drawing. `batch` can merge ranges, and never moves one.
- `clip` has the bounds of the tile of a range, because a tile has geometry past its edge.
- The layout of each struct is fixed. The shaders of [shaders/](../../shaders/) and each backend have the same offsets, so change all of them together. `abiLayout` gives a number for the sizes.

## Tests

`types.zig` checks the offsets of the fields against the numbers in the shaders. `batch.zig` checks the merges. The tests need no GPU.
