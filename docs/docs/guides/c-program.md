# Use the C API in a C program

This guide builds a C program that draws a view of a PMTiles archive with a style from a file. It writes a picture, and it prints what the style draws at the center. [Getting started](../getting-started.md) has a shorter program. [Use the C API](../c-api.md) has the rules of the API.

## Build the library

You need Zig and a C compiler, on macOS or Linux. The program uses `charttable_query`, which v0.4.0 does not have, so build the library from a checkout ([Installation](../installation.md#build-from-source)):

```sh
zig build shared -Doptimize=fast
```

## Get a map

The program needs an archive of vector tiles in the format PMTiles version 3, and a style for its layers. Use your own, or make the chart of this guide:

- The style is `test/assets/chart-day-style.json` of the charttable repository. Its source has the name `chart`.
- The archive comes from [tile57](https://beetlebug.org/tile57/), which makes tiles from nautical charts. The chart is the harbor of Annapolis from NOAA, in the file `bindings/go/testdata/US5MD1MC.000` of the tile57 repository.

```sh
tile57 bake US5MD1MC.000 -o out
```

This writes `out/US5MD1MC/US5MD1MC.pmtiles`. [Draw local PMTiles archives](offline-pmtiles.md) has the kinds of archives that charttable reads.

## Write the program

`view.c`:

```c
/* view.c: draw one view of a PMTiles archive, and print what is at its center. */
#include <charttable.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

enum { WIDTH = 800, HEIGHT = 600 };

static void check(const char *what, int status) {
    if (status >= 0) return;
    fprintf(stderr, "%s: error %d\n", what, status);
    exit(1);
}

static char *read_file(const char *path, size_t *len) {
    FILE *f = fopen(path, "rb");
    if (!f) { perror(path); exit(1); }
    fseek(f, 0, SEEK_END);
    long size = ftell(f);
    rewind(f);
    char *buf = malloc(size > 0 ? (size_t)size : 1);
    if (!buf || size < 0 || fread(buf, 1, (size_t)size, f) != (size_t)size) {
        fprintf(stderr, "%s: cannot read\n", path);
        exit(1);
    }
    fclose(f);
    *len = (size_t)size;
    return buf;
}

static void write_ppm(charttable *map, const char *path) {
    size_t len = (size_t)WIDTH * HEIGHT * 4;
    uint8_t *rgba = malloc(len);
    FILE *f = fopen(path, "wb");
    if (!rgba || !f) { fprintf(stderr, "%s: cannot write\n", path); exit(1); }
    check("snapshot", charttable_snapshot_rgba(map, rgba, len));
    fprintf(f, "P6\n%d %d\n255\n", WIDTH, HEIGHT);
    for (size_t i = 0; i < len; i += 4) fwrite(rgba + i, 1, 3, f);
    fclose(f);
    free(rgba);
    printf("%s: %d x %d pixels\n", path, WIDTH, HEIGHT);
}

/* Wait until the scene is complete, for at most 10 seconds. */
static void wait_idle(charttable *map) {
    for (int i = 0; i < 10000 && !charttable_idle(map); i++) {
        check("tick", charttable_tick(map, 1));
        usleep(1000);
    }
    if (!charttable_idle(map))
        fprintf(stderr, "%u tiles did not arrive\n", charttable_pending_tiles(map));
}

int main(int argc, char **argv) {
    if (argc != 7) {
        fprintf(stderr, "usage: view STYLE SOURCE PMTILES LON LAT ZOOM\n");
        return 2;
    }
    charttable_view view = { .lon = atof(argv[4]), .lat = atof(argv[5]),
                             .zoom = atof(argv[6]) };

    charttable_options options = { .workers = 4, .cache_bytes = 64u << 20 };
    charttable *map = charttable_open(&options);
    if (!map) return 1;

    /* A surface with no window. */
    check("attach", charttable_attach_surface(map, CHARTTABLE_NATIVE_NONE, NULL,
                                              WIDTH, HEIGHT));

    /* The style comes before the source: the source reads its encoding and
     * its maxzoom from the style. */
    size_t len;
    char *style = read_file(argv[1], &len);
    check("style", charttable_set_style_json(map, style, len));
    free(style);
    fputs(charttable_style_diagnostics(map, NULL), stderr);
    check("source", charttable_add_source_pmtiles(map, argv[2], argv[3]));

    charttable_set_view(map, &view);
    wait_idle(map);
    write_ppm(map, "view.ppm");

    const char *json;
    int hits = charttable_query(map, view.lon, view.lat, view.zoom, 4, NULL, 0, &json, NULL);
    check("query", hits);
    printf("%d hits\n%s\n", hits, json);

    charttable_close(map);
    return 0;
}
```

The program follows the rules of the API:

- Most functions give 0 or a negative `CHARTTABLE_ERR_*`. `charttable_query` gives a count, so `check` accepts each value from 0 up.
- The library copies the text of the style. The program can free it after the call.
- The library maps the archive into memory. The file must stay in place until `charttable_close`.
- The text of `charttable_style_diagnostics` and of `charttable_query` belongs to the library. It is valid until the next call of the same function. The program does not free it.
- The source name in [`charttable_add_source_pmtiles`](https://beetlebug.org/charttable/reference/charttable_add_source_pmtiles/) is the name in `sources` of the style. Another name gives no error, and its tiles do not draw.
- `wait_idle` has a limit, so a tile that never arrives does not stop the program.

## Compile and run

In the checkout of charttable:

```sh
cc -Wall -I include view.c -L zig-out/lib -lcharttable -Wl,-rpath,"$PWD/zig-out/lib" -o view
```

The arguments are the style, the name of the source, the archive, and the view. The output here has fewer properties than the real one:

```console
$ ./view test/assets/chart-day-style.json chart out/US5MD1MC/US5MD1MC.pmtiles -76.48 38.974 15
view.ppm: 800 x 600 pixels
1 hits
[{"layer":"fill-areas","type":"fill","index":1,"source-layer":"areas","id":null,"kind":"polygon","properties":{"color_token":"LANDA",...},"values":{"fill-color":"#bfbe8f","fill-opacity":1,"fill-pattern":null,"fill-sort-key":3000}}]
```

`view.ppm` shows the land, the water, and the piers of the harbor. The picture here is the same view, drawn with four times the pixels on each side and made smaller, so it is sharp on each display:

![The harbor of Annapolis: land, piers, depth areas, and the lines of a channel](../img/annapolis.png)

The data of the picture is from NOAA, and it is not for navigation. This style has no icons and no text. A style with a `symbol` layer needs a sprite and glyphs ([Give tiles, sprites, and glyphs](resources.md)).

## Change the style while the program runs

[`charttable_set_paint_property`](https://beetlebug.org/charttable/reference/charttable_set_paint_property/) changes one paint property. The value is JSON text, so a string has its own quotes:

```c
const char *gray = "\"#404850\"";
check("paint", charttable_set_paint_property(map, "fill-areas", "fill-color",
                                             gray, strlen(gray)));
wait_idle(map);
write_ppm(map, "gray.ppm");
```

This code makes each area gray. Add `#include <string.h>` for `strlen`. The function gives 1 when it changed only the colors, and 0 when the scene builds again. Both are a success. [`charttable_set_filter`](https://beetlebug.org/charttable/reference/charttable_set_filter/) and [`charttable_set_layer_visibility`](https://beetlebug.org/charttable/reference/charttable_set_layer_visibility/) change what a layer draws.

## Next steps

- Draw into a window, with input: [Draw in a window of your app](embed.md).
- Give tiles from your own cache or server: [Give tiles, sprites, and glyphs](resources.md).
- Know more about the time of a build: [The map and the scene](../concepts/scene.md).
- When the program does not link or the picture is empty: [Troubleshoot](troubleshoot.md).
