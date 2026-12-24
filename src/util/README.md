# util: small tools

The files of this folder do not depend on the map. Read the one that you need.

| File | What it does |
|---|---|
| `png.zig` | Reads and writes PNG in Zig. It reads the sprites, and the raster tiles in a build with `-Dlibpng=false`. |
| `libpng.zig` | Reads PNG with libpng. It also reads the interlaced and 16-bit images that `png.zig` does not, but no image that is both. |
| `webp.zig` | Reads WebP with libwebp. With `-Dwebp=false`, each call gives `error.Unsupported`. |
| `lock.zig` | A lock that blocks in the kernel, and a sleep. |
| `clock.zig` | The time of the system and a clock for the profile of a frame. |
| `jsondepth.zig` | Refuses JSON with too many levels, before the parser of the standard library reads it. |

## Rules

- Call `jsondepth.ok` before you parse JSON from outside. The parser of the standard library calls itself for each level, and deep JSON overflows the stack.
- A wrong image is an error and never a crash.
- `Map.update` uses `clock.zig` only to measure its steps. Do not use it to move the map. The host gives the time to `charttable_tick`.

## Tests

`png.zig`, `libpng.zig`, `webp.zig`, and `jsondepth.zig` have tests. One test of `webp.zig` needs a file in `CHARTTABLE_TEST_WEBP`.
