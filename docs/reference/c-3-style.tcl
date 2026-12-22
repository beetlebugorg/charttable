# The C API: style (include/charttable.h).

command charttable_set_style_json {
    group {c:Style}
    synopsis {int charttable_set_style_json(charttable *, const char *json, size_t len);}
    summary {Replaces the style of a map with a style JSON document.}
    description {
        The document follows the [MapLibre style spec](https://maplibre.org/maplibre-style-spec/). [Style spec support](../../style-support/) has the parts that charttable draws.

        The library opens no URL of the style. The host binds each source by its name, and gives the sprite and the glyphs.

        A part that the parser cannot use does not fail the call. `charttable_style_diagnostics` has a line for each one. Only three faults of a document fail the call: JSON that does not parse, a `version` that is not 8, and two layers with one `id`.

        The map keeps its sources, tiles, images, and camera. A source keeps the encoding and the zoom range that it got from the earlier style, so set the style before you add the sources. The call waits for a build in progress.
    }
    argument json { summary {The document in UTF-8. It needs no NUL. The call copies it.} }
    argument len { summary {The length in bytes, at most 16 MiB.} }
    returns {`CHARTTABLE_OK`, or a negative status. After a failure the map keeps its earlier style.}
    status CHARTTABLE_ERR_HANDLE {The handle is NULL.}
    status CHARTTABLE_ERR_STYLE {The document is too long, has one of the three faults, or has more than 128 levels of brackets. A failed allocation gives this status too.}
    code c {
        const char *style =
            "{\"version\": 8, \"sources\": {}, \"layers\": ["
            " {\"id\": \"sea\", \"type\": \"background\","
            "  \"paint\": {\"background-color\": \"#204060\"}}]}";
        if (charttable_set_style_json(ct, style, strlen(style)) != CHARTTABLE_OK)
            fprintf(stderr, "the style does not parse\n");
    }
    see {charttable_style_diagnostics charttable_add_source_pmtiles charttable_set_sprite}
    zig {
        synopsis {pub fn setStyleJson(self: *Map, json: []const u8) !void}
        description {The errors are `error.InvalidJson`, `error.WrongVersion`, `error.DuplicateLayerId`, and `error.OutOfMemory`. The Zig function has no limit of the length.}
    }
}

command charttable_style_diagnostics {
    group {c:Style}
    synopsis {const char *charttable_style_diagnostics(charttable *, size_t *out_len);}
    summary {Gives the text of each part of the style that the parser skipped or replaced.}
    description {
        The text has one line for each part: `LAYER: PROPERTY: MESSAGE`. LAYER is empty for a fault outside a layer, such as a source.

        The lines are from the last `charttable_set_style_json`. The functions that set one property give a status and add no line.

        > [!NOTE]
        > An empty text does not mean that charttable draws each part of the style. Some known properties have no effect and give no line ([Style spec support](../../style-support/)).
    }
    argument out_len { summary {Gets the length without the NUL. NULL is allowed.} }
    returns {A NUL-terminated string, empty when there is no diagnostic. Do not free it. It is valid until the next call of this function on the handle, or until `charttable_close`. NULL for a NULL handle, or when an allocation fails.}
    code c {
        size_t n;
        const char *text = charttable_style_diagnostics(ct, &n);
        if (text && n > 0)
            fprintf(stderr, "%s", text);
    }
    see {charttable_set_style_json}
    zig {
        synopsis {pub fn styleDiagnostics(self: *const Map) []const styles.Diagnostic}
        description {Each `Diagnostic` has the fields `layer`, `property`, and `message`. The slice borrows from the style, and is valid until the next `setStyleJson` or `deinit`. It is empty when the map has no style.}
        code {
            for (map.styleDiagnostics()) |d|
                std.debug.print("{s}: {s}: {s}\n", .{ d.layer, d.property, d.message });
        }
    }
}

command charttable_set_paint_property {
    group {c:Style}
    synopsis {int charttable_set_paint_property(charttable *, const char *layer,
                                  const char *name, const char *json_value,
                                  size_t len);}
    summary {Sets one paint property of a layer from a JSON value.}
    description {
        The value has the same form as in a style: a constant or an expression. A string keeps its JSON quotes: `"#ff0000"`.

        When `fill-color` and `fill-opacity`, or `line-color` and `line-opacity`, have one value for the whole layer, a change of them needs no new geometry, and the call gives 1. When one of them comes from the features, and on a symbol, raster, or background layer, the scene builds again, and the call gives 0. The two results are both a success.

        > [!WARNING]
        > The result 1 has two faults:
        >
        > - The new color is only in the scene on the screen. A later build, such as after a pan or a new tile, can draw the old color again.
        > - On a fill or line layer with one color, the call gives 1 for each other property too, such as `line-width` and `line-dasharray`, and the new value does not show.
        >
        > `charttable_set_layout_property` has neither fault. It accepts the paint properties too, and always builds the scene again.

        The call waits for a build in progress. The old value stays in memory until the next `charttable_set_style_json`, so the memory grows when a host sets a property many times.
    }
    argument layer { summary {The `id` of the layer.} }
    argument name { summary {The name of the property, such as `fill-color`.} }
    argument json_value { summary {The value as JSON. The call copies it.} }
    argument len { summary {The length of the JSON in bytes, at most 1 MiB, with no NUL.} }
    returns {1 when only the paint changed, 0 when the scene builds again, or a negative status.}
    status CHARTTABLE_ERR_HANDLE {The handle is NULL.}
    status CHARTTABLE_ERR_ARG {There is no such layer, the layer type has no such property, the value has the wrong type, or the JSON does not parse or is too long.}
    status CHARTTABLE_ERR_STYLE {The map has no style.}
    status CHARTTABLE_ERR_MEMORY {An allocation failed.}
    code c {
        const char *red = "\"#ff0000\"";
        int rc = charttable_set_paint_property(ct, "water", "fill-color", red, strlen(red));
        if (rc < 0)
            fprintf(stderr, "status %d\n", rc);
    }
    see {charttable_set_layout_property charttable_set_filter charttable_set_layer_visibility}
    zig {
        synopsis {pub fn setPaintProperty(
        self: *Map,
        layer_id: []const u8,
        name: []const u8,
        json_value: std.json.Value,
    ) !bool}
        description {The value is a parsed `std.json.Value`, and the map keeps no pointer to it. The result is true when only the paint changed. The two faults of the tab C are in this function too, and `setLayoutProperty` has neither. The errors are `error.NoStyle`, `error.UnknownLayer`, `error.UnknownProperty`, `error.BadValue`, and `error.OutOfMemory`.}
        code {
            _ = try map.setPaintProperty("water", "fill-color", .{ .string = "#ff0000" });
        }
    }
}

command charttable_set_layout_property {
    group {c:Style}
    synopsis {int charttable_set_layout_property(charttable *, const char *layer,
                                   const char *name, const char *json_value,
                                   size_t len);}
    summary {Sets one layout property of a layer from a JSON value.}
    description {
        The value has the same form as in a style. The scene always builds again.

        The call finds the property by its name and does not check that it is a layout property. So it also sets a paint property that changes the geometry, such as `line-width`, and a color that must stay after the next build.
    }
    argument layer { summary {The `id` of the layer.} }
    argument name { summary {The name of the property, such as `icon-size`.} }
    argument json_value { summary {The value as JSON. The call copies it.} }
    argument len { summary {The length of the JSON in bytes, at most 1 MiB, with no NUL.} }
    returns {`CHARTTABLE_OK`, or a negative status.}
    status CHARTTABLE_ERR_HANDLE {The handle is NULL.}
    status CHARTTABLE_ERR_ARG {There is no such layer, the layer type has no such property, the value has the wrong type, or the JSON does not parse or is too long.}
    status CHARTTABLE_ERR_STYLE {The map has no style.}
    status CHARTTABLE_ERR_MEMORY {An allocation failed.}
    code c {
        charttable_set_layout_property(ct, "buoys", "icon-size", "1.5", 3);
    }
    see {charttable_set_paint_property charttable_set_layer_visibility}
    zig {
        synopsis {pub fn setLayoutProperty(
        self: *Map,
        layer_id: []const u8,
        name: []const u8,
        json_value: std.json.Value,
    ) !void}
        description {The errors are the errors of `setPaintProperty`. `setLayoutProperty` does not wait for a build in progress. Call `waitForBuild` before it.}
    }
}

command charttable_set_filter {
    group {c:Style}
    synopsis {int charttable_set_filter(charttable *, const char *layer,
                          const char *json_filter, size_t len);}
    summary {Replaces the filter of a layer, or clears it.}
    description {
        The new filter replaces the whole filter of the layer. To add a condition, give an `all` expression that has the old filter and the new condition. The scene builds again.

        > [!WARNING]
        > Write a filter as an expression: `["==", ["get", "class"], "river"]`. The old form `["==", "class", "river"]` compares two strings. It gives no error, and the layer is empty.
    }
    argument layer { summary {The `id` of the layer.} }
    argument json_filter { summary {The filter as JSON, or NULL to draw each feature. The call copies it.} }
    argument len { summary {The length of the JSON in bytes, at most 1 MiB, with no NUL. It has no effect when `json_filter` is NULL.} }
    returns {`CHARTTABLE_OK`, or a negative status.}
    status CHARTTABLE_ERR_HANDLE {The handle is NULL.}
    status CHARTTABLE_ERR_ARG {There is no such layer, the filter is not an expression that charttable has, or the JSON does not parse or is too long.}
    status CHARTTABLE_ERR_STYLE {The map has no style.}
    code c {
        const char *rivers = "[\"==\", [\"get\", \"class\"], \"river\"]";
        charttable_set_filter(ct, "water", rivers, strlen(rivers));
        charttable_set_filter(ct, "water", NULL, 0);
    }
    see {charttable_set_layer_visibility charttable_set_paint_property}
    zig {
        synopsis {pub fn setFilter(self: *Map, layer_id: []const u8, json_filter: ?std.json.Value) !void}
        description {`null` clears the filter. The errors are `error.NoStyle`, `error.UnknownLayer`, and `error.BadValue`.}
    }
}

command charttable_set_layer_visibility {
    group {c:Style}
    synopsis {int charttable_set_layer_visibility(charttable *, const char *layer, int on);}
    summary {Shows or hides a layer.}
    description {
        The call sets the layout property `visibility` of the layer to `visible` or `none`. The scene builds again. `charttable_query` gives no hit of a hidden layer.
    }
    argument layer { summary {The `id` of the layer.} }
    argument on { summary {0 hides the layer. Each other value shows it.} }
    returns {`CHARTTABLE_OK`, or a negative status.}
    status CHARTTABLE_ERR_HANDLE {The handle is NULL.}
    status CHARTTABLE_ERR_ARG {There is no such layer.}
    status CHARTTABLE_ERR_STYLE {The map has no style.}
    status CHARTTABLE_ERR_MEMORY {An allocation failed.}
    code c {
        charttable_set_layer_visibility(ct, "buoys", 0);
    }
    see {charttable_set_layout_property}
    zig {
        synopsis {pub fn setLayerVisibility(self: *Map, layer_id: []const u8, on: bool) !void}
    }
}
