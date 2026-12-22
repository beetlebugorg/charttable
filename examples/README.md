# examples

`macos/main.m` is `chartview`, a macOS program with one window and one map. It has the calls of a host in the order that a host needs them. Small programs in C and Zig are in the [docs](../docs/docs/getting-started.md).

## Build and run

```sh
zig build example
zig-out/bin/chartview style.json
```

The argument is a style file or its URL, or a PMTiles archive with a style as the second argument. The program downloads the tiles, the sprite, and the glyphs that the style names. charttable itself has no network code, so `chartview` shows how a host does this.

Drag to pan, and scroll or pinch to zoom. The keys `+`, `-`, and the arrows work too.

With `-Dtile57=DIR`, the program also uses [tile57](https://github.com/beetlebugorg/tile57) to make a nautical chart from a folder of archives. DIR is a checkout with a built `libtile57.a`. The `Makefile` in `macos/` is a second way to build, with `clang` and `TILE57=DIR`. It needs libwebp and libpng from Homebrew. The linker of Apple can reject the static library that it uses ([issue 15](https://github.com/beetlebugorg/charttable/issues/15)), so `zig build example` is the safe way.

## Read in this order

1. `ChartView` in `main.m`: the attach of the surface, the size, the frame, and the input.
2. `main`: the style, the sources, the sprite, and the glyphs.
3. The code in `#ifdef USE_TILE57_COMPOSE` is only for charts.

`CHARTTABLE_LON`, `CHARTTABLE_LAT`, `CHARTTABLE_ZOOM`, and `CHARTTABLE_BEARING` set the first view. `CHARTTABLE_SNAPSHOT=FILE.png` writes one picture and opens no window. That picture has no background color when the view has no decoded vector tile ([issue 14](https://github.com/beetlebugorg/charttable/issues/14)).

## Rules

- Take each path from an argument or the environment.
- Keep the code of tile57 in its `#ifdef`, so that the example builds without it.

## Tests

CI builds the example and does not run it. Run it by hand after a change of the C API or of the Metal backend.
