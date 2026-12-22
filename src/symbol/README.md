# symbol: images and glyphs

This folder has the two atlases of a map. An atlas is one picture with many small images in it, and the GPU reads each icon and each letter from it.

## Read in this order

1. `sprite.zig`: `Sprite` loads the index JSON and the PNG of a sprite. It adds more sheets and images of the host below the first sheet.
2. `glyphs.zig`: `decode` reads a glyph PBF range, and `GlyphAtlas` holds the glyphs as distance fields. `addSdfSheet` adds an atlas that the host made.

`src/layout/symbol.zig` makes the quads that use the atlases. `src/capi.zig` uploads an atlas after a change.

## Rules

- The width of the sprite atlas is the width of the first sheet. An image that is wider gives an error.
- A removed or replaced image leaves its pixels in the atlas.
- `Sprite.generation` goes up when the pixels change. The backend then needs a new upload.
- The atlas can grow, so ask for the texture coordinates again for each build.
- A codepoint has one glyph. The first one stays, from whichever font it came.
- The fields `left` and `top` of a glyph are zigzag numbers. A decoder that reads them as plain numbers moves the letters up and down.

## Tests

Each file has its tests at its end. They make their sheets and ranges in memory, and need no GPU.
