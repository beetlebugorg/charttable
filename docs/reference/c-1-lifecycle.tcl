# The C API: lifecycle (include/charttable.h).

command charttable_open {
    group {c:Lifecycle}
    synopsis {charttable *charttable_open(const charttable_options *opts);}
    summary {Makes a map and gives its handle.}
    description {
        The new map has no style, no source, and no surface. The camera is at longitude 0, latitude 0, and zoom 0.

        The call starts no thread. The first tile request starts the tile workers.

        A field of [`charttable_options`](../../c-api/#structs) with the value 0 has the default: 3 workers, and 96 MiB of decoded tiles. More than 16 workers count as 16.
    }
    argument opts { summary {The options, or NULL for the defaults. The call copies them.} }
    returns {A handle, or NULL when an allocation fails. Free it with `charttable_close`.}
    code c {
        charttable_options opts = { .workers = 2, .cache_bytes = 64u << 20 };
        charttable *map = charttable_open(&opts);
        if (!map)
            return 1;
    }
    see {charttable_close charttable_attach_surface charttable_set_style_json}
    zig {
        synopsis {pub fn init(gpa: Allocator, opts: Options) Map}
        description {
            `init` is a function of `charttable.map_object.Map`. It allocates no memory and cannot fail. The tile workers use the allocator, so it must be thread-safe. The fields `cache.workers` and `cache.budget_bytes` of the options are the two fields of the C struct, and `init` does not limit the workers to 16.

            Keep the `Map` at one address after its first `update`, because its threads hold pointers to it.
        }
        code {
            var map = charttable.map_object.Map.init(gpa, .{ .cache = .{ .workers = 2 } });
            defer map.deinit();
        }
    }
}

command charttable_close {
    group {c:Lifecycle}
    synopsis {void charttable_close(charttable *);}
    summary {Frees a map, its surface, and each archive that it opened.}
    description {
        The call stops and joins the threads of the map. A build in progress ends first. NULL is allowed and has no effect.

        Each pointer that the map gave is invalid after the call, such as the JSON of `charttable_query`.

        > [!WARNING]
        > No other thread can be in a call with this handle, and none can use the handle after it. The lock of the map is in the memory that the call frees. Stop the threads that give tiles before you close the map.

        With an OpenGL ES context, call it on the thread of the context, with the context current.
    }
    see {charttable_open charttable_detach_surface}
    zig {
        synopsis {pub fn deinit(self: *Map) void}
        description {`deinit` does not free what the caller made and bound: the providers, the archives, the sprite, the glyph atlas, and the `Gpu`. Free these after the map. When you gave a `Gpu` to `setStagingGpu`, that `Gpu` must be alive until `deinit` ends, or until a call `setStagingGpu(null)`.}
    }
}

command charttable_version {
    group {c:Lifecycle}
    synopsis {const char *charttable_version(void);}
    summary {Gives the version of the library as a string.}
    description {
        A release has the version of its tag. A build from a source checkout gives `0.0.0-dev`, or the value of the build option `-Dversion`.

        The header has no version macro.
    }
    returns {A static NUL-terminated string. Do not free it. The call needs no handle.}
    code c {
        printf("charttable %s\n", charttable_version());
    }
    see {charttable_abi_layout}
    zig {
        none {The version is in a private module of the build. The module `charttable` does not export it.}
    }
}

command charttable_abi_layout {
    group {c:Lifecycle}
    synopsis {uint32_t charttable_abi_layout(void);}
    summary {Gives a number for the layout of the vertices and uniforms of the library.}
    description {
        The number has the sizes in bytes of four structs of the scene, one in each byte: the vertex, the quad, the range, and the uniform block, from the low byte to the high byte. It is the same in each build of one version of the source.

        A host that draws only through this API does not need it. The header has no constant to compare it with. A host that has its own shaders or its own copy of these structs can keep the number of the version that it was written for.

        The number does not cover the structs of `charttable.h`.
    }
    returns {The number. The call needs no handle.}
    code c {
        printf("layout 0x%08x\n", (unsigned)charttable_abi_layout());
    }
    see {charttable_version}
    zig {
        synopsis {pub fn abiLayout() u32}
        description {The function is `charttable.scene.abiLayout`.}
    }
}
