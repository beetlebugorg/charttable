# The C API: query (include/charttable.h).

command charttable_query {
    group {c:Query}
    synopsis {int charttable_query(charttable *, double lon, double lat, double zoom,
                     double tolerance_px, const char *const *layers,
                     size_t layer_count, const char **out_json,
                     size_t *out_len);}
    summary {Gives the features that the style draws at one point, as JSON.}
    description {
        The query needs a style and its sources. It needs no surface, and does not use the camera. Only fill, line, circle, and symbol layers give hits. The filter, the visibility, `minzoom`, and `maxzoom` of a layer apply.

        | Layer | Hit |
        |---|---|
        | fill | A polygon contains the point. The tolerance has no effect. |
        | line | A line, or the outline of a polygon, is in the tolerance. |
        | symbol | The point of the feature is in the tolerance. With `symbol-placement` on a line, the line is in the tolerance. |

        The query has no placement and no collision of symbols, so a label that the map hides is a hit too. The tolerance is from the point of the feature, and not from the picture of the icon or the text.

        ### The tiles

        The query reads one tile of each source: the tile of the point at the zoom, rounded down, in the zoom range of the source. When the map has no such tile, the query reads it from the PMTiles archive on the thread of the caller. For a source of `charttable_add_source_provided`, the query gives no hit and makes a request. The function of `charttable_set_resource_provider` gets the request at the next tick, and a query after the answer has the hits.

        ### The JSON

        The result is an array in the order of the drawing: the layer at the top is last. Each hit is an object:

        | Key | Value |
        |---|---|
        | `layer` | The `id` of the layer. |
        | `type` | `fill`, `line`, `circle`, or `symbol`. |
        | `index` | The index of the layer in the style. |
        | `source-layer` | The layer of the vector tile. |
        | `id` | The id of the feature, or null. |
        | `kind` | `polygon`, `line`, or `point`. |
        | `properties` | The properties of the feature in the tile. |
        | `values` | The values of the style for this feature. A color is `#rrggbb`, or `#rrggbbaa` when it is not opaque. |

        `values` has these properties, with their default when the style does not set them:

        - fill: `fill-color`, `fill-opacity`, `fill-pattern`, `fill-sort-key`.
        - line: `line-color`, `line-width`, `line-dasharray`, `line-pattern`, `line-sort-key`.
        - circle: `circle-color`, `circle-opacity`, `circle-radius`, `circle-sort-key`.
        - symbol: `icon-image`, `icon-rotate`, `icon-size`, `text-field`, `text-color`, `text-size`, `symbol-sort-key`.
    }
    argument lon { summary {The longitude in degrees.} }
    argument lat { summary {The latitude in degrees.} }
    argument zoom { summary {The zoom for the expressions and the tiles. It can have a fraction.} }
    argument tolerance_px { summary {The largest distance for a line, a circle, or a symbol, in pixels at the zoom, where a tile is 512 pixels wide. 0 or more.} }
    argument layers { summary {The `id` of each layer to test, or NULL for all layers.} }
    argument layer_count { summary {The number of the ids. It has no effect when `layers` is NULL and the count is 0.} }
    argument out_json { summary {Gets the JSON, NUL-terminated. Do not free it. It is valid until the next `charttable_query` on the handle, or until `charttable_close`. NULL after an error.} }
    argument out_len { summary {Gets the length without the NUL. NULL is allowed.} }
    returns {The number of hits, 0 or more, or a negative status. With 0 hits the JSON is `[]`.}
    status CHARTTABLE_ERR_HANDLE {The handle is NULL.}
    status CHARTTABLE_ERR_ARG {`out_json` is NULL, `layers` is NULL with a count above 0, an id is NULL, a number is not finite, or the tolerance is negative.}
    status CHARTTABLE_ERR_STYLE {The map has no style.}
    status CHARTTABLE_ERR_MEMORY {An allocation failed.}
    code c {
        const char *layers[] = { "buoys", "water" };
        const char *json;
        int n = charttable_query(ct, -76.48, 38.98, 14.0, 8.0, layers, 2, &json, NULL);
        if (n > 0)
            printf("%d hits: %s\n", n, json);
    }
    see {charttable_screen_to_geo charttable_set_layer_visibility}
    zig {
        synopsis {pub fn query(self: *Map, a: Allocator, lon: f64, lat: f64, zoom: f64, opts: queries.Options) ![]queries.Hit}
        description {
            The result is a slice of `charttable.query.Hit` in the order of the drawing. `Hit.get` gives one value by its name. `charttable.query.toJson` makes the JSON of the C function.

            Give an arena as the allocator: the hits have many small allocations and no function to free them. The hits also borrow from the style and the tiles, so use them before the next call that changes the map. The errors are `error.NoStyle`, `error.BadArgument`, and `error.OutOfMemory`.
        }
        code {
            var arena = std.heap.ArenaAllocator.init(gpa);
            defer arena.deinit();
            for (try map.query(arena.allocator(), 0, 0, 0, .{ .tolerance_px = 8 })) |hit|
                std.debug.print("{s} {t}\n", .{ hit.layer_id, hit.kind });
        }
    }
}
