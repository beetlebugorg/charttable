# Give tiles, sprites, and glyphs

charttable has no network code, and it opens no URL of a style. The host gives it each tile, sprite sheet, image, and glyph range as bytes. This guide shows the calls for each of them. For tiles in a local PMTiles file, read [Draw local PMTiles archives](offline-pmtiles.md).

## Give tiles

1. Set the style. The map reads the type, the `encoding`, and the `maxzoom` of the source from it.
2. Set the callback with `charttable_set_resource_provider`. One callback serves all sources of the map.
3. Name each source with `charttable_add_source_provided`.
4. Call `charttable_tick` or `charttable_render`. charttable calls the callback for each tile that the map needs. It asks again for a tile only after the cache dropped it.
5. Answer each request with `charttable_resource_respond`, in the callback or later.

This program gives each request the same small tile. It draws nothing, so it needs no window. `tiles.c`:

```c
/* tiles.c: give the tiles of a source, and print what the map draws. */
#include <charttable.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

static const char style[] =
    "{\"version\": 8,"
    " \"sources\": {\"chart\": {\"type\": \"vector\", \"tiles\": [\"{z}/{x}/{y}\"], \"maxzoom\": 4}},"
    " \"layers\": ["
    "  {\"id\": \"sea\", \"type\": \"background\","
    "   \"paint\": {\"background-color\": \"#a8c8dc\"}},"
    "  {\"id\": \"land\", \"type\": \"fill\","
    "   \"source\": \"chart\", \"source-layer\": \"land\","
    "   \"paint\": {\"fill-color\": \"#e8dcb0\"}}]}";

/* One vector tile: the layer "land" with one square, whose name is "island". */
static const unsigned char tile[] = {
    0x1a, 0x37, 0x78, 0x02, 0x0a, 0x04, 0x6c, 0x61, 0x6e, 0x64, 0x12, 0x1a,
    0x08, 0x01, 0x12, 0x02, 0x00, 0x00, 0x18, 0x03, 0x22, 0x10, 0x09, 0x80,
    0x10, 0x80, 0x10, 0x1a, 0x80, 0x20, 0x00, 0x00, 0x80, 0x20, 0xff, 0x1f,
    0x00, 0x0f, 0x1a, 0x04, 0x6e, 0x61, 0x6d, 0x65, 0x22, 0x08, 0x0a, 0x06,
    0x69, 0x73, 0x6c, 0x61, 0x6e, 0x64, 0x28, 0x80, 0x20};

/* The requests that the program did not answer yet. */
typedef struct { uint64_t id; uint32_t z, x, y; } request;
static request queue[512];
static size_t queued;

static void on_tile(uint64_t id, const char *source, uint32_t z, uint32_t x,
                    uint32_t y, void *user) {
    (void)user;
    printf("request: %s %u/%u/%u\n", source, z, x, y);
    if (queued < 512) queue[queued++] = (request){id, z, x, y};
}

int main(void) {
    charttable *ct = charttable_open(NULL);
    if (!ct) return 1;
    charttable_resize(ct, 512, 512);
    if (charttable_set_style_json(ct, style, strlen(style)) != CHARTTABLE_OK) return 1;
    charttable_set_resource_provider(ct, on_tile, NULL);
    if (charttable_add_source_provided(ct, "chart") != CHARTTABLE_OK) return 1;

    charttable_view view = {.lon = 45, .lat = 40, .zoom = 2};
    charttable_set_view(ct, &view);

    for (int i = 0; i < 2000 && !charttable_idle(ct); i++) {
        charttable_tick(ct, 16);
        /* A real host starts its downloads here, and answers when they end. */
        for (size_t q = 0; q < queued; q++)
            charttable_resource_respond(ct, queue[q].id, tile, sizeof tile,
                                        CHARTTABLE_RESOURCE_OK);
        queued = 0;
        usleep(1000);
    }

    const char *json;
    int hits = charttable_query(ct, 45, 40, 2, 0, NULL, 0, &json, NULL);
    printf("idle: %d, hits: %d\n%s\n", charttable_idle(ct), hits, json ? json : "");
    charttable_close(ct);
    return 0;
}
```

Build it in a checkout of charttable on macOS or Linux, after `zig build shared` ([Installation](../installation.md)):

```sh
cc -Iinclude tiles.c -Lzig-out/lib -lcharttable -Wl,-rpath,"$PWD/zig-out/lib" -o tiles
./tiles
```

On Linux with the Vulkan library, add `-lvulkan` ([issue 16](https://github.com/beetlebugorg/charttable/issues/16)).

The order of the requests can change. The last lines are always these:

```text
idle: 1, hits: 1
[{"layer":"land","type":"fill","index":1,"source-layer":"land","id":1,"kind":"polygon","properties":{"name":"island"},"values":{"fill-color":"#e8dcb0","fill-opacity":1,"fill-pattern":null,"fill-sort-key":null}}]
```

### Answer a request

`charttable_resource_respond` has a status:

| Status | Meaning | What the map does |
|---|---|---|
| `CHARTTABLE_RESOURCE_OK` | The bytes are the tile. | It copies the bytes before the call returns, and decodes them on a worker thread. |
| `CHARTTABLE_RESOURCE_EMPTY` | The source has no tile there. | It draws nothing there, and does not ask again. |
| `CHARTTABLE_RESOURCE_FAILED` | The host did not get the tile, because of an error. | It draws nothing there, and asks again later. |

- **Any thread can answer**, at any time. A download thread can call the function when it has the bytes.
- **Answer each request.** A request with no answer keeps `charttable_idle` at 0, and later scenes wait for it ([The map and the scene](../concepts/scene.md)).
- **Give the bytes with no gzip.** Many tile servers and MBTiles files have gzip tiles, so unpack them first.
- **One answer has at most 32 MiB.** The map does not draw a larger one, and does not ask for it again.
- A second answer for one request has no effect.

After `FAILED` the map asks again while the view needs the tile: after 1 second, then after twice as long each time, up to 60 seconds. So a map that starts with no network fills when the network is back. The seconds are those that `charttable_tick` gets, so a host that stops its ticks gets no new request.

> [!WARNING]
> `EMPTY` is final for the life of the map. Do not give it for a download that failed.

charttable does not tell the host when the view leaves a tile that it asked for. The answer is still useful: the map uses it when the view comes back.

### Say what the source has

`charttable_add_source_provided_opts` gives the kind, the encoding, and the zoom range of a source:

```c
charttable_provided_opts opts = {.kind = 0, .encoding = 1, .minzoom = 0, .maxzoom = 14};
charttable_add_source_provided_opts(ct, "chart", &opts);
```

| Field | Values |
|---|---|
| `kind` | 0 for vector tiles, 1 for raster and elevation tiles |
| `encoding` | 0 for MVT, 1 for MLT |
| `minzoom`, `maxzoom` | The zoom range of the tiles, from 0 to 22 |

When the style has a source of this name, its type, its `encoding`, and its `maxzoom` replace the first, second, and last field. Set `maxzoom` in the style: with the default 22, the map asks for deep tiles that the source does not have. A struct with only zeros has `maxzoom` 0. For the default values, give NULL.

### Raster and elevation tiles

The style source has the type `raster` or `raster-dem`, and the bytes of a tile are a PNG or a WebP file. charttable has no JPEG decoder: a JPEG tile is a failed tile. The host must convert it to PNG.

## Give a sprite

A sprite is a JSON index and a PNG sheet with the images of a style. Read the two files of the URL in `sprite`, and give them to the map:

```c
charttable_set_sprite(ct, index_json, json_len, png, png_len);
```

- The call replaces the full atlas, so call it before the other functions of this section. It drops the images and the sheets that the host added before.
- On a display with two pixels for one point, give the `@2x` files. The field `pixelRatio` of the index sets the size on the screen.
- charttable ignores the fields `sdf`, `content`, `stretchX`, and `stretchY`.

For a style with a list of sprites, call `charttable_set_sprite` for the sheet with the id `default`. Then add each other sheet with its id:

```c
charttable_add_sprite_sheet(ct, "extra", index_json, json_len, png, png_len);
```

The style names an image of this sheet `extra:NAME`.

## Give one image

`charttable_add_image` adds an image from RGBA pixels, with straight alpha. A callback can ask for the images that the sprite does not have:

```c
static void on_missing(const char *name, void *user) {
    charttable *ct = user;
    uint32_t w = 32, h = 32;
    unsigned char *rgba = calloc((size_t)w * h, 4);
    if (!rgba) return;
    /* Draw the picture of `name` into rgba here. */
    charttable_add_image(ct, name, rgba, w, h, 2.0f);
    free(rgba);
}
```

```c
static const unsigned char empty[4] = {0};
charttable_add_image(ct, "-", empty, 1, 1, 1.0f);
charttable_set_missing_image_callback(ct, on_missing, ct);
```

The image has 32 × 32 pixels and the ratio 2, so it has 16 × 16 points on the screen.

- **The callback needs an atlas.** In a map with no sprite and no image, charttable does not look for the names of images, and does not call the callback. The image `-` in the example makes the atlas. A map with a sprite does not need it.
- **One call for each name.** charttable calls the callback one time for a name in the life of the map. After `charttable_set_sprite`, add the images again.
- An image is at most as wide as the atlas: the width of the sprite sheet, or 511 pixels in a map with no sprite.

> [!WARNING]
> Add an image in the callback, or at any time. An image that comes during a build goes into the atlas after the build, and the scene builds again.

## Give glyphs

A map draws text only with glyphs from the host. There are two forms:

| Function | Input |
|---|---|
| `charttable_add_glyphs` | One glyph range of the `glyphs` URL of the style: a PBF file with 256 codepoints. |
| `charttable_set_glyph_sheet` | An atlas of signed distance fields that the host made, with a JSON index. The [reference](https://beetlebug.org/charttable/reference/charttable_set_glyph_sheet/) has the format. |

```c
charttable_add_glyphs(ct, pbf, pbf_len);
```

- charttable does not ask for glyphs. Give the ranges for the languages of the map: `0-255` has the Latin letters of most western languages.
- A map has one font. All ranges go into one atlas, and charttable does not read `text-font`. The first glyph for a codepoint stays, so give the main font first.
- A codepoint with no glyph leaves a space in the label. There is no message for it.

## Threads

The tile callback and the image callback run on the thread that called `charttable_tick`, `charttable_render`, or `charttable_render_gles`. `charttable_snapshot_rgba` calls only the image callback. The callbacks can call each function of the map, but must not close it. A callback that downloads a file stops the frames of the host, so put the request in a queue and return.
