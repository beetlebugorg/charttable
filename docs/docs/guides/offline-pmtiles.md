# Draw local PMTiles archives

[PMTiles](https://github.com/protomaps/PMTiles) is a file format that has all tiles of a map in one file. This guide binds a source of the style to one or more local archives. charttable reads them with no server and no network.

## What charttable reads

| Property of the archive | charttable |
|---|---|
| Version | 3 |
| Tiles | Vector tiles: MVT or MLT |
| Compression | gzip or none. Tiles with brotli or zstd fail. |
| Place | A local file. There are no HTTP ranges. |

`charttable_add_source_pmtiles` does not draw an archive of raster tiles. Read such an archive in the host, and give its tiles through the callback ([Give tiles, sprites, and glyphs](resources.md)). The Zig API has `Map.bindRasterPmtiles` for it.

## Bind an archive

Set the style first, and then bind the source by its name:

```c
charttable_set_style_json(ct, style, style_len);
int rc = charttable_add_source_pmtiles(ct, "chart", "overview.pmtiles");
```

The call opens the file and reads its header. It gives `CHARTTABLE_ERR_SOURCE` for a file that does not open or that is not PMTiles version 3, and for the ninth source of a map. A tile that charttable cannot read, for example because of its compression, gives no error here. The map then draws nothing for it.

- The zoom range comes from the archive. When the `maxzoom` of the style is lower, it is the limit.
- The `encoding` of the style selects the decoder. When the style has none, the header of the archive selects it.
- The library maps the file into memory. Do not change, move, or delete the file before `charttable_close`.
- `charttable_open` and the bind read no tiles, so a map with many archives opens fast and uses little memory.

## A full program

This program draws no picture. It loads the tiles of a view, and prints what the style draws in its center. `archive.c`:

```c
/* archive.c: bind PMTiles archives to a source, and query one point. */
#include <charttable.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

int main(int argc, char **argv) {
    if (argc < 6) {
        fprintf(stderr, "usage: archive STYLE SOURCE LON,LAT ZOOM ARCHIVE...\n");
        return 2;
    }
    FILE *f = fopen(argv[1], "rb");
    if (!f) return 1;
    static char style[1 << 20];
    size_t len = fread(style, 1, sizeof style, f);
    fclose(f);

    charttable *ct = charttable_open(NULL);
    if (!ct || charttable_set_style_json(ct, style, len) != CHARTTABLE_OK) return 1;
    fputs(charttable_style_diagnostics(ct, NULL), stderr);
    for (int i = 5; i < argc; i++) {
        int rc = charttable_add_source_pmtiles(ct, argv[2], argv[i]);
        if (rc != CHARTTABLE_OK) {
            fprintf(stderr, "%s: status %d\n", argv[i], rc);
            return 1;
        }
    }

    charttable_view view = {0};
    sscanf(argv[3], "%lf,%lf", &view.lon, &view.lat);
    view.zoom = atof(argv[4]);
    charttable_resize(ct, 800, 600);
    charttable_set_view(ct, &view);
    for (int i = 0; i < 5000 && !charttable_idle(ct); i++) {
        charttable_tick(ct, 16);
        usleep(1000);
    }

    const char *json;
    int hits = charttable_query(ct, view.lon, view.lat, view.zoom, 4, NULL, 0, &json, NULL);
    printf("idle: %d, hits: %d\n%s\n", charttable_idle(ct), hits, json ? json : "");
    charttable_close(ct);
    return 0;
}
```

Build it in a checkout of charttable on macOS or Linux, after `zig build shared`:

```sh
cc -Iinclude archive.c -Lzig-out/lib -lcharttable -Wl,-rpath,"$PWD/zig-out/lib" -o archive
```

On Linux with the Vulkan library, add `-lvulkan` ([issue 16](https://github.com/beetlebugorg/charttable/issues/16)).

A style for an archive with a layer `land`, `style.json`:

```json
{
  "version": 8,
  "sources": {"chart": {"type": "vector", "tiles": ["chart/{z}/{x}/{y}"]}},
  "layers": [
    {"id": "sea", "type": "background", "paint": {"background-color": "#a8c8dc"}},
    {"id": "land", "type": "fill", "source": "chart", "source-layer": "land",
     "paint": {"fill-color": "#e8dcb0"}}
  ]
}
```

The metadata of an archive lists its layers in `vector_layers`. The tool [`pmtiles`](https://docs.protomaps.com/pmtiles/cli) prints it with `pmtiles show --metadata FILE`. Use one of these names for `source-layer`.

The output below comes from two small test archives with one square in each tile. The `name` of a square has the archive and the tile numbers.

```console
$ ./archive style.json chart 22,20 3 overview.pmtiles detail.pmtiles
idle: 1, hits: 1
[{"layer":"land","type":"fill","index":1,"source-layer":"land","id":1,"kind":"polygon","properties":{"name":"overview 3/4/3"},"values":{"fill-color":"#e8dcb0","fill-opacity":1,"fill-pattern":null,"fill-sort-key":null}}]
$ ./archive style.json chart 11,11 4 overview.pmtiles detail.pmtiles
idle: 1, hits: 1
[{"layer":"land","type":"fill","index":1,"source-layer":"land","id":1,"kind":"polygon","properties":{"name":"detail 4/8/7"},"values":{"fill-color":"#e8dcb0","fill-opacity":1,"fill-pattern":null,"fill-sort-key":null}}]
```

## Many archives in one source

More calls with one source name add archives to that source. A map has at most eight sources, and a source can have more archives than that.

```c
charttable_add_source_pmtiles(ct, "chart", "overview.pmtiles");
charttable_add_source_pmtiles(ct, "chart", "detail.pmtiles");
```

charttable selects one archive for each tile. It does not join the tiles of two archives. The zoom range and the bounds in the headers control the choice:

1. An archive must have the zoom of the tile in its range.
2. An archive whose bounds contain the full tile goes first. Next is an archive that contains the center of the tile, and last one that only touches it.
3. In each group, the archive with the lowest maxzoom goes first, and then the one with the smallest bounds.
4. When the archive does not have the tile, charttable tries the next one.

In the example, `overview.pmtiles` has the zooms 0 to 3, and `detail.pmtiles` has 2 to 5. Both have the zooms 2 and 3, and the overview draws them, because its maxzoom is lower.

> [!NOTE]
> The deepest archive sets the maxzoom of the source. At a zoom above its own range, a less deep archive draws nothing, also where no other archive has data. In the example, the parts of the world that only the overview has are empty at the tiles of zoom 4 and 5.

- **Add all archives before the first tick.** The map keeps the answer "empty" for a tile, so an archive that comes later does not fill a tile that the view had already. The tile workers also read the list of the archives with no lock.
- When the archives have both MVT and MLT, set `encoding` in the style, and put each encoding in its own source. One source has one decoder.

## Problems

| Problem | Cause |
|---|---|
| The map has only the background color. | The `source-layer` is not in the archive, a filter rejects the features, or the view is outside the bounds. |
| The map is white, with no `background` color. | No vector tile of the view decoded: the compression is brotli or zstd, the archive has raster tiles, or the view has no tiles ([issue 14](https://github.com/beetlebugorg/charttable/issues/14)). |
| A label does not show. | The host gave no glyphs. |

[Troubleshoot](troubleshoot.md) has more.
