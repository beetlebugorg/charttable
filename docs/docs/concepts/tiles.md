# Sources and tiles

A source of the style gets its tiles from a PMTiles archive or from the host. This page explains which tiles a map asks for, and what it keeps.

## Bind a source

A style gives a name and a type to each source. The host binds the name to a place that gives tiles:

| Function | Where the tiles come from |
|---|---|
| [`charttable_add_source_pmtiles`](https://beetlebug.org/charttable/reference/charttable_add_source_pmtiles/) | A local PMTiles archive with vector tiles ([guide](../guides/offline-pmtiles.md)). |
| [`charttable_add_source_provided`](https://beetlebug.org/charttable/reference/charttable_add_source_provided/) | A callback of the host, for vector, raster, and elevation tiles ([guide](../guides/resources.md)). |

- A map has at most eight sources. The ninth gives `CHARTTABLE_ERR_SOURCE`.
- A source that no call binds draws no tiles. It does not keep the map from being idle.
- No function removes a source. Close the map to release its archives.

## The formats

| Tile | Formats |
|---|---|
| Vector | MVT, and MLT ([MapLibre Tile](https://github.com/maplibre/maplibre-tile-spec)) with `"encoding": "mlt"` in the source. The MLT decoder reads a part of the format. |
| Raster | PNG and WebP. There is no JPEG decoder. |
| Elevation (`raster-dem`) | PNG and WebP, with the `mapbox` or `terrarium` packing. |

The style selects the decoder. For an archive, the header of the archive selects it when the style has no `encoding`.

## The tile grid

Tiles are in web mercator, with the numbers `z/x/y`. `x` counts from west to east, and `y` counts from north to south. At zoom 0, one tile is the full world and has 512 points on the screen. This is the zoom of the style spec. A map library that counts with 256 points for each tile has numbers that are one level higher for the same scale.

A view across the antimeridian (longitude 180) asks for the tiles of both sides. A view that is wider than the world shows a tile one time for each copy of the world.

## Which tiles a map asks for

For each source that the style names, the map uses the tiles that cover the area of the scene, which has 1.25 times the size of the view. The zoom of the tiles is the build zoom, rounded to a full level, inside the zoom range of the source.

- **Above the range.** The map draws the tiles of the maxzoom larger. A source with maxzoom 14 also draws at zoom 17. The layers of the style follow the camera to zoom 17 ([The map and the scene](scene.md)).
- **Below the range, tiles from the host.** The map asks for the tiles of the minzoom, and these can be many. Set `minzoom` in the options only when the lower tiles do not exist.
- **Below the range, an archive.** The map asks for the lower tiles, the archive has none, and the source draws nothing there.
- **Raster tiles with 256 pixels.** With `"tileSize": 256`, the map uses tiles that are one level deeper, so that the picture is as sharp as with 512 pixels.

`maxzoom` of the style source goes into the range. The map does not read `minzoom` or `bounds` of a style source.

During a zoom, the map also asks for the tiles of the zoom that the camera moves to.

## The states of a tile

```text
          ask                bytes, and a worker decodes them
 (none) ───────► loading ──┬──────────────────────────────────► ready
    ▲                      ├── the source has no tile there ──► empty
    │                      └── an error, or a bad tile ───────► failed
    │
    └───────────── the cache is full, and it drops a ready tile
```

- **loading**: the map waits for an answer. A host can answer late. The tile stays in this state until the host answers.
- **ready**: the decoded tile is in the cache.
- **empty**: the source has no data there. The tile draws nothing.
- **failed**: the source could not give the tile, or the bytes do not decode. The map draws a hatch over the area of the tile, on top of all layers, so that missing data does not look like an area with no features. [`charttable_failed_tiles`](https://beetlebug.org/charttable/reference/charttable_failed_tiles/) gives the number of these tiles.

The map asks again for a failed tile: 2 seconds after the failure, and then after a wait that doubles up to 60 seconds. The seconds are the time that the host gives to `charttable_tick`. So a host that draws only on a change must also call it now and then, such as one time each second, while `charttable_failed_tiles` is not 0. During a new request the tile stays a failed tile, and `charttable_idle` stays 1.

The map keeps the answer "empty". Only a new map asks for such a tile again.

## The cache and the workers

Worker threads read and decode the tiles. The map starts them with its first request. The options of [`charttable_open`](https://beetlebug.org/charttable/reference/charttable_open/) set these values:

| Option | Default | Description |
|---|---|---|
| `workers` | 3 | The threads that read and decode, at most 16. |
| `cache_bytes` | 96 MiB | The memory for decoded tiles. |

When the cache is over its limit, the map frees tiles that it did not use lately. It never frees a tile of the current view, so a large view can use more than `cache_bytes`. The limit does not count the scene, the atlases, or the memory of the GPU.

At most 64 requests are with the workers at one time. The map asks for the others in the next updates.

There is no cache on disk. A host that downloads tiles keeps them itself.

## More than one archive

More calls of `charttable_add_source_pmtiles` with one name put more archives behind one source. Each tile then comes from one archive. [Draw local PMTiles archives](../guides/offline-pmtiles.md) explains the choice.

## Read a tile with no surface

[`charttable_query`](https://beetlebug.org/charttable/reference/charttable_query/) gives the features that the style draws at one point. It uses the tile at the zoom rounded down, and a scene uses the build zoom rounded to the nearest level. So a query at zoom 9.7 reads a tile of level 9, and the picture has tiles of level 10.
