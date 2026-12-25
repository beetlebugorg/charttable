# Getting started

This page draws a first map with a C program. The program needs no map data and no window: it has a style and one small tile in its code, and it writes a picture to a file. Do the steps of [Installation](installation.md) first.

## Write the program

`first.c`:

```c
/* first.c: draw a first map from a style and one tile. */
#include <charttable.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

enum { SIDE = 512 };

/* A blue background, and a fill of the source layer "land". */
static const char style[] =
    "{\"version\": 8,"
    " \"sources\": {\"demo\": {\"type\": \"vector\", \"maxzoom\": 4,"
    "   \"tiles\": [\"host://demo/{z}/{x}/{y}\"]}},"
    " \"layers\": ["
    "  {\"id\": \"sea\", \"type\": \"background\","
    "   \"paint\": {\"background-color\": \"#a8c8dc\"}},"
    "  {\"id\": \"land\", \"type\": \"fill\","
    "   \"source\": \"demo\", \"source-layer\": \"land\","
    "   \"paint\": {\"fill-color\": \"#e8dcb0\"}}]}";

/* A Mapbox Vector Tile: the layer "land" with one square in the middle. */
static const uint8_t tile[] = {
    0x1a, 0x21,                               /* a layer of 33 bytes */
    0x78, 0x02,                               /* version 2 */
    0x0a, 0x04, 'l', 'a', 'n', 'd',           /* the name */
    0x12, 0x14, 0x18, 0x03, 0x22, 0x10,       /* one feature, a polygon */
    0x09, 0x80, 0x10, 0x80, 0x10,             /* move to 1024, 1024 */
    0x1a, 0x80, 0x20, 0x00, 0x00, 0x80, 0x20, /* lines to the other corners */
    0xff, 0x1f, 0x00, 0x0f,                   /* and the end of the ring */
    0x28, 0x80, 0x20,                         /* the extent, 4096 */
};

/* charttable calls this one time for each tile that the view needs. */
static void give_tile(uint64_t id, const char *source,
                      uint32_t z, uint32_t x, uint32_t y, void *user) {
    charttable *map = user;
    fprintf(stderr, "tile %s %u/%u/%u\n", source, z, x, y);
    charttable_resource_respond(map, id, tile, sizeof tile, CHARTTABLE_RESOURCE_OK);
}

int main(void) {
    charttable *map = charttable_open(NULL);
    if (!map) return 1;
    printf("charttable %s\n", charttable_version());

    /* A surface with no window. */
    int rc = charttable_attach_surface(map, CHARTTABLE_NATIVE_NONE, NULL, SIDE, SIDE);
    if (rc != CHARTTABLE_OK) {
        fprintf(stderr, "attach: error %d\n", rc);
        return 1;
    }

    /* The style, then the source: this program gives the tiles. */
    if (charttable_set_style_json(map, style, strlen(style)) != CHARTTABLE_OK) return 1;
    fputs(charttable_style_diagnostics(map, NULL), stderr);
    charttable_set_resource_provider(map, give_tile, map);
    if (charttable_add_source_provided(map, "demo") != CHARTTABLE_OK) return 1;

    /* The camera: the middle of the tile 1/0/0. */
    charttable_view view = { .lon = -90, .lat = 66.5, .zoom = 1 };
    charttable_set_view(map, &view);

    /* Load the tiles and build the scene, for at most 10,000 ticks. */
    for (int i = 0; i < 10000 && !charttable_idle(map); i++) {
        if (charttable_tick(map, 16) != CHARTTABLE_OK) return 1;
        usleep(1000);
    }
    if (!charttable_idle(map)) {
        fprintf(stderr, "%u tiles have no answer\n", charttable_pending_tiles(map));
        return 1;
    }

    /* Copy the picture, and write it as a PPM file. */
    size_t len = (size_t)SIDE * SIDE * 4;
    uint8_t *rgba = malloc(len);
    if (!rgba || charttable_snapshot_rgba(map, rgba, len) != CHARTTABLE_OK) return 1;
    FILE *f = fopen("first.ppm", "wb");
    if (!f) return 1;
    fprintf(f, "P6\n%d %d\n255\n", SIDE, SIDE);
    for (size_t i = 0; i < len; i += 4) fwrite(rgba + i, 1, 3, f);
    fclose(f);

    const uint8_t *mid = rgba + ((size_t)SIDE / 2 * SIDE + SIDE / 2) * 4;
    printf("corner #%02x%02x%02x\n", rgba[0], rgba[1], rgba[2]);
    printf("middle #%02x%02x%02x\n", mid[0], mid[1], mid[2]);

    free(rgba);
    charttable_close(map);
    return 0;
}
```

## Compile and run

On Linux, the library draws with Vulkan, and Vulkan needs a driver. On Debian and Ubuntu, `mesa-vulkan-drivers` has the drivers for the GPUs of Intel and AMD, and one that draws on the CPU. That one works on a computer with no GPU too:

```sh
sudo apt install mesa-vulkan-drivers libvulkan1
```

Save `first.c` in the checkout of charttable. Run this command there after `zig build shared`, on macOS or on Linux:

```sh
cc -I include first.c -L zig-out/lib -lcharttable -Wl,-rpath,"$PWD/zig-out/lib" -o first
```

For a library from Homebrew or from a release, use the paths of [Installation](installation.md#link-your-program). The program also works with v0.4.0.

```console
$ ./first
charttable 0.0.0-dev
tile demo 1/0/0
tile demo 1/1/1
tile demo 1/0/1
tile demo 1/1/0
corner #a8c8dc
middle #e8dcb0
```

The order of the `tile` lines can change. With Vulkan, the library also prints some lines that start with `vk:`, such as the name of the device. `first.ppm` has a blue area with a square in the middle. The blue comes from the layer `sea`, and the square from the layer `land`. On macOS, `sips -s format png first.ppm --out first.png` makes a PNG file of it. On Linux, `pnmtopng first.ppm > first.png` from the package `netpbm` does it.

`attach: error -5` (`CHARTTABLE_ERR_SURFACE`) means that the library found no GPU device or no driver. On Linux, install the driver from above.

## What the program does

- **Open.** [`charttable_open`](https://beetlebug.org/charttable/reference/charttable_open/) makes a *map*: one handle for the style, the tiles, the camera, and the scene. `NULL` gives the default options.
- **Attach.** [`charttable_attach_surface`](https://beetlebug.org/charttable/reference/charttable_attach_surface/) makes the surface that the map draws into. The kind `CHARTTABLE_NATIVE_NONE` has no window.
- **Set the style.** [`charttable_set_style_json`](https://beetlebug.org/charttable/reference/charttable_set_style_json/) reads the style. charttable skips a part that it does not know, and [`charttable_style_diagnostics`](https://beetlebug.org/charttable/reference/charttable_style_diagnostics/) gives one line for each fault. Print it for each new style. This style gives no line.
- **Bind the source.** The style names a source `demo`. charttable opens no URL of a style, so the text in `tiles` has no effect on the loading. [`charttable_add_source_provided`](https://beetlebug.org/charttable/reference/charttable_add_source_provided/) says that the program gives the tiles.
- **Set the camera.** [`charttable_set_view`](https://beetlebug.org/charttable/reference/charttable_set_view/) sets the center and the zoom. At zoom 1, the world is 1,024 points wide, and each of its four tiles is 512 points wide. So the view shows the tile 1/0/0 in its full size.
- **Wait.** Tiles decode on other threads, and the scene builds on one more. [`charttable_tick`](https://beetlebug.org/charttable/reference/charttable_tick/) collects the finished work and calls `give_tile` for each tile that the map needs. [`charttable_idle`](https://beetlebug.org/charttable/reference/charttable_idle/) gives 1 when the scene is complete. A tile with no answer keeps it at 0, so the loop has a limit. The map also asks for the neighbors of the tile, because a scene covers more than the view.
- **Copy the picture.** [`charttable_snapshot_rgba`](https://beetlebug.org/charttable/reference/charttable_snapshot_rgba/) draws the scene of this moment. It does not wait for tiles, so the program waits first.

## Change the map

- Change `fill-color` in the style, and compile again.
- Change the zoom to `2`. Each tile is now a smaller part of the world, and the center of the view is a corner of four tiles. So the picture has a part of a square in each corner.
- Add a layer of the type `line` with the same `source` and `source-layer`. It draws the outline of the square.
- Answer with `CHARTTABLE_RESOURCE_EMPTY`, and with `NULL` and `0` for the bytes. The map now has no tile with data, and the picture is not blue. charttable reads the `background` layer only together with a vector tile ([Frames and the camera](concepts/frames.md#one-picture)).

## The next steps

- Draw real data: [Use the C API in a C program](guides/c-program.md) draws a PMTiles archive with your style.
- Show the map in a window: [Draw in a window of your app](guides/embed.md).
- Use C++, Python, Go, or Rust: [Use the C API from another language](guides/other-languages.md).
- Use Zig: [Use charttable in a Zig program](guides/zig.md).
- Add icons and text: [Give tiles, sprites, and glyphs](guides/resources.md).
- When the picture is not correct: [Troubleshoot](guides/troubleshoot.md).
