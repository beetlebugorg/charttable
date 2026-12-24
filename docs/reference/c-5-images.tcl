# The C API: images and glyphs (include/charttable.h).

command charttable_set_sprite {
    group {c:Images and glyphs}
    synopsis {int charttable_set_sprite(charttable *, const char *index_json,
                          size_t json_len, const uint8_t *png, size_t png_len);}
    summary {Sets the default sprite sheet of a map from its index JSON and its PNG.}
    description {
        The two files have the [sprite format of the style spec](https://maplibre.org/maplibre-style-spec/sprite/). charttable reads `x`, `y`, `width`, `height`, and `pixelRatio` of each image, and does not use the other keys. An SDF icon draws as a plain picture.

        The call replaces each image that the map has: the earlier sheet, the sheets of `charttable_add_sprite_sheet`, and the images of `charttable_add_image`. Call it before them.

        The PNG has 8 bits for each channel, as gray, gray with alpha, RGB, or RGBA, or it has a palette with 1, 2, 4, or 8 bits for each pixel. A PNG with interlace does not load. The two sides are at most 16,384 pixels. The width of the sheet is also the limit for the images that you add later.

        The call waits for a build in progress, and the scene builds again. Until the new scene is ready, the map draws the earlier scene with the earlier sheet.
    }
    argument index_json { summary {The index as JSON.} }
    argument json_len { summary {The length of the index in bytes.} }
    argument png { summary {The sheet as a PNG file.} }
    argument png_len { summary {The length of the PNG in bytes. The call copies the two inputs.} }
    returns {`CHARTTABLE_OK`, or a negative status. After a failure the map keeps its images.}
    status CHARTTABLE_ERR_HANDLE {The handle is NULL.}
    status CHARTTABLE_ERR_ARG {The index or the PNG does not decode, an image is outside the sheet, or a `pixelRatio` is not between 1/16 and 16.}
    code c {
        if (charttable_set_sprite(ct, index, index_len, png, png_len) != CHARTTABLE_OK)
            fprintf(stderr, "the sprite does not load\n");
    }
    see {charttable_add_sprite_sheet charttable_add_image charttable_set_missing_image_callback}
    zig {
        synopsis {pub fn load(alloc: Allocator, index_json: []const u8, sheet_png: []const u8) Error!Sprite}
        synopsis {pub fn setAssets(self: *Map, assets: Assets) void}
        synopsis {pub fn retireSprite(self: *Map, old: sprites.Sprite) void}
        description {
            `load` is a function of `charttable.sprite.Sprite`, and copies its inputs. `Map.setAssets` binds the sprite and the glyph atlas in one call, so give the two each time. They must live until `Map.deinit`. The errors of `load` are `error.Malformed`, `error.Unsupported`, `error.AtlasFull`, and `error.OutOfMemory`.

            `Map.uploadIfChanged` uploads the pixels of the sprite and of the glyph atlas together with the scene that uses them. A host does not upload them itself.

            To replace the sprite, give the old one to `Map.retireSprite` in place of `deinit`, and then call `setAssets` with the new one. The scene on the screen needs the old pixels until the next scene is ready. The map frees the old sprite after that.
        }
        code {
            // Before the `defer map.deinit()`, so that the sprite lives longer.
            var sprite = try charttable.sprite.Sprite.load(gpa, index_json, sheet_png);
            defer sprite.deinit();
            map.setAssets(.{ .sprite = &sprite });
        }
    }
}

command charttable_add_sprite_sheet {
    group {c:Images and glyphs}
    synopsis {int charttable_add_sprite_sheet(charttable *, const char *id,
                                const char *index_json, size_t json_len,
                                const uint8_t *png, size_t png_len);}
    summary {Adds one more sheet of the sprite array of the style.}
    description {
        The sheet is an entry of the array form of `sprite` in the style. The style names its images `ID:NAME`. An image of the default sheet has its bare name.

        Load the default sheet first with `charttable_set_sprite`, because that call removes the other sheets. A second call with the same `id` replaces the images with the same names. The pixels of the replaced images stay in memory until the next `charttable_set_sprite`.

        The PNG and the index have the rules of `charttable_set_sprite`. The call waits for a build in progress, and the scene builds again.
    }
    argument id { summary {The `id` of the sheet in the style. It cannot be empty or `default`.} }
    argument index_json { summary {The index as JSON.} }
    argument json_len { summary {The length of the index in bytes.} }
    argument png { summary {The sheet as a PNG file.} }
    argument png_len { summary {The length of the PNG in bytes. The call copies its inputs.} }
    returns {`CHARTTABLE_OK`, or a negative status.}
    status CHARTTABLE_ERR_HANDLE {The handle is NULL.}
    status CHARTTABLE_ERR_ARG {The `id` is not allowed, the index or the PNG does not decode, or an image does not fit. An image must be narrower than the default sheet, or than 512 pixels when there is none. When an image does not fit, the images before it stay.}
    status CHARTTABLE_ERR_MEMORY {An allocation failed.}
    code c {
        /* "sprite": [{"id": "default", ...}, {"id": "roads", ...}] */
        charttable_add_sprite_sheet(ct, "roads", index, index_len, png, png_len);
    }
    see {charttable_set_sprite charttable_add_image}
    zig {
        synopsis {pub fn addSheet(self: *Sprite, id: []const u8, index_json: []const u8, sheet_png: []const u8) Error!void}
        description {`addSheet` is a method of `charttable.sprite.Sprite`. Call `Map.waitForBuild` before it and `Map.setAssets` after it.}
    }
}

command charttable_set_glyph_sheet {
    group {c:Images and glyphs}
    synopsis {int charttable_set_glyph_sheet(charttable *, const char *index_json, size_t json_len,
                               const uint8_t *rgba, uint32_t w, uint32_t h);}
    summary {Adds the glyphs of an SDF atlas that the host made.}
    description {
        Use it when the text engine of the host makes its own atlas of signed distance fields. `charttable_add_glyphs` is the way for the glyph files of a style.

        The index has this form:

        ```json
        {"em_px": 32,
         "glyphs": {"65": [0.0, 0.0, 0.1, 0.1, 0.05, -0.7, 0.6, 0.7, 0.65]}}
        ```

        - `em_px` is the size of one em in pixels of the sheet, from 1 to 1,024.
        - A key of `glyphs` is a code point in decimal.
        - A value has nine numbers: `u0`, `v0`, `u1`, `v1`, `off_x`, `off_y`, `w`, `h`, and `advance`. The first four are the cell as fractions of the sheet. The last five are in em, and `off_y` goes down from the baseline. charttable does not read `w` and `h`: the size of the glyph comes from its cell.
        - Each cell has a border of 3 pixels around the glyph. A cell with a side over 512 pixels gives a glyph with an advance and no picture.

        The red channel is the distance field, with the edge of the glyph at 128. The call copies the cells into the one glyph atlas of the map. A code point that the atlas has already does not change.

        The call waits for a build in progress, and the scene builds again.
    }
    argument index_json { summary {The index as JSON.} }
    argument json_len { summary {The length of the index in bytes.} }
    argument rgba { summary {The sheet, `w * h * 4` bytes, from the top row down. The call copies it.} }
    argument w { summary {The width in pixels, at most 16,384.} }
    argument h { summary {The height in pixels, at most 16,384.} }
    returns {`CHARTTABLE_OK`, or a negative status.}
    status CHARTTABLE_ERR_HANDLE {The handle is NULL.}
    status CHARTTABLE_ERR_ARG {A side is 0 or too large, the index is not correct, or the sheet adds no new glyph.}
    status CHARTTABLE_ERR_MEMORY {An allocation failed.}
    see {charttable_add_glyphs}
    zig {
        synopsis {pub fn addSdfSheet(
        self: *GlyphAtlas,
        index_json: []const u8,
        rgba: []const u8,
        sheet_w: u32,
        sheet_h: u32,
    ) Error!usize}
        description {`addSdfSheet` is a method of `charttable.glyphs.GlyphAtlas`, and gives the number of new glyphs. Call `Map.waitForBuild` before it and `Map.setAssets` after it.}
    }
}

command charttable_add_glyphs {
    group {c:Images and glyphs}
    synopsis {int charttable_add_glyphs(charttable *, const uint8_t *pbf, size_t len);}
    summary {Adds the glyphs of one glyph PBF range.}
    description {
        The file is one range of a font, such as `0-255.pbf`, in the [glyph format of the style spec](https://maplibre.org/maplibre-style-spec/glyphs/). Call the function for each range that the labels need. A code point with no glyph leaves a space of half an em, and charttable does not ask for the missing range.

        The map has one glyph atlas for all fonts, and charttable does not read `text-font`. The first glyph of a code point stays, so load the main font first.

        The call waits for a build in progress, and the scene builds again.
    }
    argument pbf { summary {The file, with no compression around it. The call copies it.} }
    argument len { summary {The length in bytes.} }
    returns {`CHARTTABLE_OK`, or a negative status. A file with no new glyph gives `CHARTTABLE_OK`.}
    status CHARTTABLE_ERR_HANDLE {The handle is NULL.}
    status CHARTTABLE_ERR_ARG {The file does not decode, or the atlas is full.}
    status CHARTTABLE_ERR_MEMORY {An allocation failed.}
    code c {
        charttable_add_glyphs(ct, latin, latin_len);  /* the file 0-255.pbf */
    }
    see {charttable_set_glyph_sheet}
    zig {
        synopsis {pub fn addRange(self: *GlyphAtlas, pbf: []const u8) Error!usize}
        description {`addRange` is a method of `charttable.glyphs.GlyphAtlas`, and gives the number of new glyphs. Make the atlas with `GlyphAtlas.init(gpa, charttable.glyphs.default_width)`. Call `Map.waitForBuild` before `addRange` and `Map.setAssets` after it. `Map.uploadIfChanged` uploads the atlas.}
    }
}

command charttable_set_missing_image_callback {
    group {c:Images and glyphs}
    synopsis {void charttable_set_missing_image_callback(charttable *,
                                           charttable_missing_image_fn cb,
                                           void *user);}
    summary {Sets the function that charttable calls for an image name that the sprite does not have.}
    description {
        A host can make its images when the style asks for them. The names come from `icon-image`, `fill-pattern`, and `background-pattern`. The function gets each name one time in the life of the handle. Answer with `charttable_add_image` in the function.

        The function runs on the thread that calls `charttable_tick`, `charttable_render`, `charttable_render_gles`, or `charttable_snapshot_rgba`, and with no lock, so it can call this API. It must not call `charttable_close`.
        The function also gets the names in a map with no sprite and no image. The first `charttable_add_image` makes the atlas.
    }
    argument cb { summary {The function, or NULL to stop the calls. The string `name` is valid only during the call.} }
    argument user { summary {A pointer of the host. The function gets it in each call.} }
    code c {
        /* At the top level of the file. `user` is the map. */
        static void on_missing_image(const char *name, void *user) {
            static uint8_t dot[8 * 8 * 4];
            memset(dot, 0xff, sizeof dot);
            charttable_add_image(user, name, dot, 8, 8, 1.0f);
        }
    }
    see {charttable_add_image charttable_set_sprite}
    zig {
        synopsis {pub fn scene(self: *const Map) ?*const Built}
        description {The Zig API has no callback. After an `update` with `rebuilt` true, read the names in `missing_images` of the scene. The field `missing_glyphs` has the code points that the glyph atlas does not have, and has no C form. The two lists are valid until the next `update`.}
        code {
            if (map.scene()) |scene| {
                for (scene.missing_images) |name| std.debug.print("no image {s}\n", .{name});
            }
        }
    }
}

command charttable_add_image {
    group {c:Images and glyphs}
    synopsis {int charttable_add_image(charttable *, const char *name, const uint8_t *rgba,
                         uint32_t w, uint32_t h, float pixel_ratio);}
    summary {Adds or replaces one image by name.}
    description {
        The image is for `icon-image`, `fill-pattern`, and `background-pattern` of the style. It goes into the atlas of the sprite, and works with no sprite too. The scene builds again.

        The call never waits for a build in progress. It copies the image, and the image goes into the atlas at the first tick or frame after the build.

        An image must be narrower than the default sprite sheet, or than 512 pixels when the map has none. A replaced image keeps its place in memory until the next `charttable_set_sprite`.
    }
    argument name { summary {The name that the style uses. The call copies it.} }
    argument rgba { summary {The pixels, `w * h * 4` bytes, from the top row down. The alpha is straight: the colors are not multiplied by it. The call copies them.} }
    argument w { summary {The width in pixels.} }
    argument h { summary {The height in pixels, at most 16,384.} }
    argument pixel_ratio { summary {The pixels of the image for each point, from 1/16 to 16. An image of 32 pixels with the ratio 2 draws 16 points wide.} }
    returns {`CHARTTABLE_OK`, or a negative status.}
    status CHARTTABLE_ERR_HANDLE {The handle is NULL.}
    status CHARTTABLE_ERR_ARG {A side is 0 or too large, the ratio is out of its range, or the atlas is full.}
    status CHARTTABLE_ERR_MEMORY {An allocation failed.}
    code c {
        uint8_t white[16 * 16 * 4];
        memset(white, 0xff, sizeof white);
        charttable_add_image(ct, "square", white, 16, 16, 2.0f);
    }
    see {charttable_remove_image charttable_set_missing_image_callback charttable_set_sprite}
    zig {
        synopsis {pub fn addImage(self: *Sprite, name: []const u8, rgba: []const u8, w: u32, h: u32, pixel_ratio: f32) Error!void}
        description {`addImage` is a method of `charttable.sprite.Sprite`. For a map with no sprite, make one with `Sprite.initEmpty(gpa, 512)`. Call `Map.waitForBuild` before `addImage`, because the build reads the sprite, and `Map.setAssets` after it.}
        code {
            map.waitForBuild();
            try sprite.addImage("square", &pixels, 16, 16, 2);
            map.setAssets(.{ .sprite = &sprite });
        }
    }
}

command charttable_remove_image {
    group {c:Images and glyphs}
    synopsis {void charttable_remove_image(charttable *, const char *name);}
    summary {Removes one image by name.}
    description {
        The call removes an image of the sprite, of a sheet, or of `charttable_add_image`. A name that the map does not have has no effect. The pixels stay in memory until the next `charttable_set_sprite`.

        The call does not make the scene build again. The image can stay on the screen until another change builds the scene. The call waits for a build in progress.
    }
    argument name { summary {The name of the image. An image of a sheet has the name `ID:NAME`.} }
    code c {
        charttable_remove_image(ct, "square");
    }
    see {charttable_add_image}
    zig {
        synopsis {pub fn removeImage(self: *Sprite, name: []const u8) void}
        description {`removeImage` is a method of `charttable.sprite.Sprite`. Call `Map.waitForBuild` before it. `Map.setAssets` after it builds the scene again.}
    }
}
