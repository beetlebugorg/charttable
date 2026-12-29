# source: the tiles

This folder gets the bytes of a tile, decodes them, and keeps the result.

## Read in this order

1. `coord.zig`: the id of a tile, its square in the world, and its number in a PMTiles archive.
2. `mvt.zig`: the MVT decoder, and the types `Tile`, `Layer`, and `Feature` that the build reads.
3. `mlt.zig`: the MLT decoder. It gives the same types as `mvt.zig`.
4. `pmtiles.zig`: the reader of PMTiles version 3. It maps a file into memory, or reads bytes of the caller.
5. `cache.zig`: `Source` is a place that gives tiles, and `Cache` has the worker threads and the decoded tiles.
6. `provider.zig`: a `Source` whose tiles come from the host.

## Rules

- `Source.fetch` runs on a worker thread. The slots of the cache belong to the thread of the map, and only the two queues have a lock.
- A source that cannot answer yet returns `not_ready`. The cache then forgets the request, and the next update asks again. Never return `empty` for a tile that is late.
- An `empty` or `failed` answer stays in the cache until its eviction.
- Each tile has an arena of its own, and the eviction frees it as a whole.
- One cache has at most 128 sources, because `Key` has 7 bits for the source.
- Check each read against the length of the bytes. A cut or hostile tile is `error.Malformed`.
- `mlt.zig` reads only the encodings that tile57 writes. Its first comment lists them.

## Tests

Each file has its tests at its end, with tiles made in the test. Two tests read a real archive from `CHARTTABLE_TEST_CHART` ([test/README.md](../../test/README.md)).
