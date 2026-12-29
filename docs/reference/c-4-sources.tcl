# The C API: sources (include/charttable.h).

command charttable_add_source_pmtiles {
    group {c:Sources}
    synopsis {int charttable_add_source_pmtiles(charttable *, const char *name,
                                  const char *path);}
    summary {Gives a source of the style the tiles of a local PMTiles archive.}
    description {
        The archive must be a PMTiles file of version 3 with vector tiles, MVT or MLT. The directories and the tiles have no compression or gzip. For raster tiles, use `charttable_add_source_provided_opts`: this function reads each tile as a vector tile.

        Set the style first. The call reads the source `name` of the style: its `encoding` selects the decoder, and its `maxzoom` limits the tiles. Without an `encoding`, the tile type of the archive selects the decoder.

        A second call with the same name adds an archive to the source. For each tile, an archive with bounds that contain the whole tile comes first, and then the archive whose highest zoom is the nearest to the zoom of the tile. Add all the archives of a source before the first `charttable_tick`, because the map keeps the answers that it has, also the answer that there is no tile.

        The library maps the file into memory. The file must stay in place, with no change, until `charttable_close`. `charttable_remove_source` takes the source away, and the files stay open until `charttable_close`. [Draw local PMTiles archives](../../guides/offline-pmtiles/) has a full example.
    }
    argument name { summary {The name of the source in the style. The call copies it.} }
    argument path { summary {The path of the file. A relative path starts at the working directory of the process.} }
    returns {`CHARTTABLE_OK`, or a negative status.}
    status CHARTTABLE_ERR_HANDLE {The handle is NULL.}
    status CHARTTABLE_ERR_SOURCE {The file does not open, it is not a PMTiles file of version 3, or the map has 128 sources already.}
    status CHARTTABLE_ERR_MEMORY {An allocation failed.}
    code c {
        if (charttable_add_source_pmtiles(ct, "osm", "region.pmtiles") != CHARTTABLE_OK)
            fprintf(stderr, "cannot open region.pmtiles\n");
    }
    see {charttable_add_source_provided charttable_set_style_json charttable_idle}
    zig {
        synopsis {pub fn bindPmtiles(self: *Map, name: []const u8, archive: *caches.PmtilesSource) !usize}
        synopsis {pub fn bindPmtilesLibrary(self: *Map, name: []const u8, lib: *caches.PmtilesLibrary) !usize}
        synopsis {pub fn bindRasterPmtiles(self: *Map, name: []const u8, archive: *caches.PmtilesSource) !usize}
        description {
            `bindPmtiles` binds one archive, `bindPmtilesLibrary` binds many archives as one source, and `bindRasterPmtiles` binds an archive of PNG or WebP tiles. The last one has no C form. Each gives the index of the source.

            The caller opens the archive with `charttable.pmtiles.Reader.open`. The reader and the `PmtilesSource` or the `PmtilesLibrary` must live until `Map.deinit`, and then the caller frees them. The errors are `error.TooManySources` and `error.OutOfMemory`.
        }
        code {
            // Before the `defer map.deinit()`, so that the reader lives longer.
            var reader = try charttable.pmtiles.Reader.open(gpa, io, "region.pmtiles");
            defer reader.deinit();
            var archive: charttable.cache.PmtilesSource = .{ .reader = &reader };
            _ = try map.bindPmtiles("osm", &archive);
        }
    }
}

command charttable_source_archive_count {
    group {c:Sources}
    synopsis {uint32_t charttable_source_archive_count(charttable *, const char *name);}
    summary {Gives the number of PMTiles archives of a source.}
    description {
        Each `charttable_add_source_pmtiles` with the name adds one. A host can show this number, such as "12 charts".
    }
    argument name { summary {The name of the source in the style.} }
    returns {The number of archives. 0 for a name with no archive, and for a NULL handle.}
    code c {
        printf("%u archives\n", charttable_source_archive_count(ct, "osm"));
    }
    see {charttable_add_source_pmtiles charttable_remove_source}
}

command charttable_add_source_provided {
    group {c:Sources}
    synopsis {int charttable_add_source_provided(charttable *, const char *name);}
    summary {Makes the host give the tiles of a source, with the default options.}
    description {
        The call is `charttable_add_source_provided_opts` with NULL options. When the style has a source with this name, the kind, the encoding, and the highest zoom come from the style. If not, the source has MVT vector tiles for the zoom levels 0 to 22.

        Set the style first, and set the function that gets the requests with `charttable_set_resource_provider`.
    }
    argument name { summary {The name of the source in the style. The call copies it.} }
    returns {`CHARTTABLE_OK`, or a negative status.}
    status CHARTTABLE_ERR_HANDLE {The handle is NULL.}
    status CHARTTABLE_ERR_SOURCE {The map has 128 sources already.}
    status CHARTTABLE_ERR_MEMORY {An allocation failed.}
    code c {
        charttable_set_resource_provider(ct, on_tile, NULL);
        charttable_add_source_provided(ct, "osm");
    }
    see {charttable_add_source_provided_opts charttable_set_resource_provider charttable_resource_respond}
    zig {
        synopsis {pub fn bindProvider(self: *Map, name: []const u8, p: *providers.Provider) !usize}
        description {The host makes a `charttable.provider.Provider` with `Provider.init(gpa)`. The provider must live until `Map.deinit`, and then the caller frees it with `Provider.deinit`. The errors are `error.TooManySources` and `error.OutOfMemory`.}
        code {
            // Before the `defer map.deinit()`, so that the provider lives longer.
            var tiles = charttable.provider.Provider.init(gpa);
            defer tiles.deinit();
            _ = try map.bindProvider("osm", &tiles);
        }
    }
}

command charttable_add_source_provided_opts {
    group {c:Sources}
    synopsis {int charttable_add_source_provided_opts(charttable *, const char *name,
                                        const charttable_provided_opts *);}
    summary {Makes the host give the tiles of a source, with a kind, an encoding, and a zoom range.}
    description {
        The style wins over the options. When the style has a source with this name at the time of the call, its `type`, `encoding`, and `maxzoom` replace `kind`, `encoding`, and `maxzoom`. The `minzoom` always comes from the options, because the call does not read the `minzoom` of the style.

        > [!WARNING]
        > A struct with only zeros is not the default. It has `maxzoom` 0, so a source that the style does not name gives only the tile of zoom 0. Give NULL for the defaults, or set `maxzoom`.

        The zoom range has a limit of 22. A `maxzoom` below `minzoom` counts as `minzoom`. Above `maxzoom` the map draws the tiles of `maxzoom` larger.

        A second call with the same name replaces the earlier binding, and the map keeps the tiles that it has. When the source has other tiles now, call `charttable_refresh_source`.
    }
    argument name { summary {The name of the source in the style. The call copies it.} }
    argument opts { summary {A [`charttable_provided_opts`](../../c-api/#structs), or NULL for vector tiles, MVT, and the zoom levels 0 to 22. The call copies it.} }
    returns {`CHARTTABLE_OK`, or a negative status.}
    status CHARTTABLE_ERR_HANDLE {The handle is NULL.}
    status CHARTTABLE_ERR_SOURCE {The map has 128 sources already.}
    status CHARTTABLE_ERR_MEMORY {An allocation failed.}
    code c {
        /* Vector tiles in MLT, for the zoom levels 0 to 14. */
        charttable_provided_opts o = { .kind = 0, .encoding = 1, .minzoom = 0, .maxzoom = 14 };
        charttable_add_source_provided_opts(ct, "osm", &o);
    }
    see {charttable_add_source_provided charttable_set_resource_provider charttable_resource_respond}
    zig {
        synopsis {pub fn bindProvider(self: *Map, name: []const u8, p: *providers.Provider) !usize}
        description {Set the fields `kind`, `encoding`, `minzoom`, `maxzoom`, `tile_size`, and `bounds` of the provider before the call. `bounds` is the area with data, in world fractions, and limits the requests. It has no C form.}
    }
}

command charttable_refresh_source {
    group {c:Sources}
    synopsis {int charttable_refresh_source(charttable *, const char *name);}
    summary {Asks the host again for the tiles of a source, and keeps the picture until they are here.}
    description {
        Call it when the host has other tiles for a source of `charttable_add_source_provided`, such as a library with one more chart. The map asks again for each tile that the view needs. The old tiles show until the new ones are here, so the map does not blink.

        An answer to an older request is ignored. For an archive and for a name with no source, the call does nothing and gives `CHARTTABLE_OK`.
    }
    argument name { summary {The name of the source.} }
    returns {`CHARTTABLE_OK`, or a negative status.}
    status CHARTTABLE_ERR_HANDLE {The handle is NULL.}
    code c {
        /* The program made new tiles for the source "osm". */
        charttable_refresh_source(ct, "osm");
    }
    see {charttable_add_source_provided charttable_remove_source}
    zig {
        synopsis {pub fn refreshSource(self: *Map, name: []const u8, src: caches.Source) !usize}
        description {Call `Provider.reset` before, so that no older answer counts. Give the source of the provider with `Provider.source`.}
        code {
            tiles.reset();
            _ = try map.refreshSource("osm", tiles.source());
        }
    }
}

command charttable_remove_source {
    group {c:Sources}
    synopsis {int charttable_remove_source(charttable *, const char *name);}
    summary {Takes a source away, with its tiles and its open requests.}
    description {
        The source can be of each kind. The next source gets its place, so a map can have more than 128 sources one after the other.

        Call it before you set the style of another publisher. Two styles often use one name for two places, and the map keeps the tiles by the name. Without this call, the tiles of the first style show in the second one.

        An answer for one of its requests that comes later is ignored. A name with no source is no error.
    }
    argument name { summary {The name of the source.} }
    returns {`CHARTTABLE_OK`, or a negative status.}
    status CHARTTABLE_ERR_HANDLE {The handle is NULL.}
    code c {
        charttable_remove_source(ct, "osm");
        charttable_set_style_json(ct, other, strlen(other));
        charttable_add_source_provided(ct, "osm");
    }
    see {charttable_add_source_provided charttable_add_source_pmtiles charttable_set_style_json}
    zig {
        synopsis {pub fn unbindSource(self: *Map, name: []const u8) void}
        description {A source of `bindProvider` also needs `Provider.reset`, which forgets the requests and the answers of the provider. Call it after `unbindSource`. The provider, or the reader of an archive, must still live until `Map.deinit`, because a worker can be reading it.}
        code {
            map.unbindSource("osm");
            tiles.reset();
        }
    }
}

command charttable_set_resource_provider {
    group {c:Sources}
    synopsis {void charttable_set_resource_provider(charttable *, charttable_resource_fn cb,
                                      void *user);}
    summary {Sets the function that charttable calls for each tile that the host gives.}
    description {
        One function serves all the sources of `charttable_add_source_provided`. It gets the number of the request, the name of the source, the tile, and `user`. Answer each request with `charttable_resource_respond`, in the function or later, and from any thread.

        The function runs on the thread that calls `charttable_tick`, `charttable_render`, or `charttable_render_gles`, and with no lock, so it can call this API. It must not call `charttable_close`. `charttable_snapshot_rgba` and `charttable_query` do not call it. A slow function makes the frame slow: start the work and return.

        The map asks for a tile one time while the request has no answer. A request has no time limit. The requests from before this call wait, and the function gets them at the next tick.

        [Give tiles, sprites, and glyphs](../../guides/resources/) has a full example.
    }
    argument cb { summary {The function, or NULL to stop the calls. The string `source` is valid only during the call.} }
    argument user { summary {A pointer of the host. The function gets it in each call.} }
    code c {
        /* At the top level of the file: */
        static void on_tile(uint64_t req_id, const char *source,
                            uint32_t z, uint32_t x, uint32_t y, void *user) {
            queue_download(user, req_id, source, z, x, y);
        }
    }
    see {charttable_resource_respond charttable_add_source_provided}
    zig {
        synopsis {pub fn drain(self: *Provider, out: *std.ArrayListUnmanaged(Request), gpa: Allocator) void}
        description {The Zig API has no callback. After each `Map.update`, take the new requests of each provider with `drain`, a method of `charttable.provider.Provider`. It appends them to the list. A `Request` has the fields `id`, `z`, `x`, and `y`. The ids of two providers can be the same, so keep the provider with the id, or set the field `id_bias` of each one.}
    }
}

command charttable_set_tile_decoder {
    group {c:Sources}
    synopsis {int charttable_set_tile_decoder(charttable *, charttable_tile_decode_fn cb,
                                void *user);}
    summary {Sets the function that decodes the raster tiles that charttable cannot read, such as JPEG.}
    description {
        charttable reads PNG and WebP. It gives each other picture of a raster source to this function. It also gives it a WebP picture when the build has no libwebp. A damaged PNG or WebP picture is a failed tile at once. With no function, or when the function does not give 0, the tile counts in `charttable_failed_tiles`.

        Set the function before the first source of the map. After it, the call gives `CHARTTABLE_ERR_SOURCE` and changes nothing.

        > [!WARNING]
        > The function runs on the worker threads, on several at the same time. It must call no function with a charttable handle: a call can wait for the worker that makes it, without end.

        The function reads the size of the picture, gets the memory for the pixels from `charttable_tile_pixels`, fills it, and returns 0.
    }
    argument cb { summary {The function, or NULL for none. `bytes` has `len` bytes and no zero after them, and is valid only during the call. A tile can be cut or damaged, so the function must not read past `len`.} }
    argument user { summary {A pointer of the host. The function gets it in each call. It must stay valid until `charttable_close` returns.} }
    returns {`CHARTTABLE_OK`, or a negative status.}
    status CHARTTABLE_ERR_HANDLE {The handle is NULL.}
    status CHARTTABLE_ERR_SOURCE {The map has a source already.}
    code c {
        /* At the top level of the file. my_jpeg_size and my_jpeg_rgba are
         * from the image library of your program. */
        static int decode(const uint8_t *bytes, size_t len,
                          charttable_tile_image *out, void *user) {
            uint32_t w, h;
            if (!my_jpeg_size(bytes, len, &w, &h)) return -1;
            uint8_t *rgba = charttable_tile_pixels(out, w, h);
            if (!rgba) return -1;
            return my_jpeg_rgba(bytes, len, rgba) ? 0 : -1;
        }

        /* After charttable_open, before the first source: */
        charttable_set_tile_decoder(ct, decode, NULL);
    }
    see {charttable_tile_pixels charttable_failed_tiles charttable_add_source_provided_opts}
    zig {
        synopsis {pub fn setTileDecoder(self: *Map, decoder: ?caches.Decoder) error{HasSources}!void}
        description {A `charttable.cache.Decoder` has the fields `ptr` and `decode`. `decode` gets `ptr`, an arena, and the bytes, and gives a `charttable.cache.Image` or null. It allocates the pixels from the arena. `ptr` must live until `Map.deinit`.}
    }
}

command charttable_tile_pixels {
    group {c:Sources}
    synopsis {uint8_t *charttable_tile_pixels(charttable_tile_image *out, uint32_t w,
                                uint32_t h);}
    summary {Gives the memory for the pixels of a tile, inside the function of charttable_set_tile_decoder.}
    description {
        The memory has `w * h * 4` bytes: the rows from the top, with no gap, and each pixel as red, green, blue, and alpha. The alpha is not multiplied into the colors. The memory starts as zeros, so set the alpha to 255 for a picture without one.

        charttable owns the memory. Do not free it, and do not keep it after the function returns. A second call in the same function gives new memory for a new size.
    }
    argument out { summary {The pointer that the function got.} }
    argument w { summary {The width in pixels, from 1 to 4096.} }
    argument h { summary {The height in pixels, from 1 to 4096.} }
    returns {The memory. NULL when a side is out of its range, or when an allocation failed. Then the function must not return 0.}
    see {charttable_set_tile_decoder}
}

command charttable_resource_respond {
    group {c:Sources}
    synopsis {void charttable_resource_respond(charttable *, uint64_t req_id,
                                 const uint8_t *bytes, size_t len, int status);}
    summary {Gives charttable the answer to one tile request.}
    description {
        The bytes are one tile with no compression around it. charttable does not decompress gzip here. A vector tile is MVT or MLT, and a raster tile is PNG or WebP. For another format, such as JPEG, set `charttable_set_tile_decoder`.

        | Status | Value | Meaning |
        |---|---|---|
        | `CHARTTABLE_RESOURCE_OK` | 0 | The bytes are the tile. |
        | `CHARTTABLE_RESOURCE_EMPTY` | 1 | There is no such tile. |
        | `CHARTTABLE_RESOURCE_FAILED` | 2 | The host cannot get the tile. |

        Each other value counts as `CHARTTABLE_RESOURCE_FAILED`. The map keeps the answer 1 and does not ask again for that tile. It also does not ask again when the bytes do not decode, or when the body has more than 32 MiB: it draws nothing there. After the answer 2 it draws nothing there, and asks again while the view needs the tile: after 1 second, then after twice as long each time, up to 60 seconds. The seconds are those that `charttable_tick` gets as `dt_ms`.

        Any thread can call the function. A number that is unknown or that has an answer already has no effect. The tile decodes on a worker thread, and a later `charttable_tick` uses it.
    }
    argument req_id { summary {The number of the request.} }
    argument bytes { summary {The tile, for the status 0. The call copies it. NULL counts as an empty body.} }
    argument len { summary {The length in bytes.} }
    argument status { summary {One of the three values of the table.} }
    code c {
        charttable_resource_respond(ct, req_id, body, body_len, CHARTTABLE_RESOURCE_OK);
        charttable_resource_respond(ct, other_id, NULL, 0, CHARTTABLE_RESOURCE_EMPTY);
    }
    see {charttable_set_resource_provider charttable_pending_tiles}
    zig {
        synopsis {pub fn respond(self: *Provider, req_id: u64, bytes: []const u8, status: Status) void}
        description {`respond` is a method of `charttable.provider.Provider`. The status is `.ok`, `.empty`, or `.failed`. The provider has a lock, so any thread can call `respond` and `drain`. The Zig function has no limit of the length.}
    }
}
