# Use charttable in a Zig program

This guide makes a Zig project with charttable as a package. The program draws a view of a PMTiles archive to a PNG file. [Use the Zig API](../zig-api.md) has the rules for threads, memory, and frames.

> [!WARNING]
> The Zig API is the set of the modules of the library, and any name can change. Pin a commit.

## Make the project

You need Zig 0.17.0 or later. In an empty folder:

```sh
zig init --minimal
mkdir -p src
zig fetch --save https://github.com/beetlebugorg/charttable/archive/2f4d3dd5dc8c2139799fd84ded7d2ac116ea8fd2.tar.gz
```

`zig fetch` writes the package `charttable` with its hash into `build.zig.zon`. The program of this page was built with this commit. The source of the release v0.4.0 is for Zig 0.16.

Replace `build.zig`:

```zig
const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const charttable = b.dependency("charttable", .{
        .target = target,
        .optimize = optimize,
    });

    const exe = b.addExecutable(.{
        .name = "view",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    exe.root_module.addImport("charttable", charttable.module("charttable"));
    b.installArtifact(exe);
}
```

The options `target` and `optimize` of your build go to charttable. The package has the other [options of the build](../installation.md#options-of-the-build) too, such as `.gpu` and `.webp`.

## Write the program

`src/main.zig`:

```zig
//! view: draw one view of a PMTiles archive to view.png, and print the
//! layers at its center.
const std = @import("std");
const ct = @import("charttable");

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;
    const arena = init.arena.allocator();

    const args = try init.minimal.args.toSlice(arena);
    if (args.len != 7) {
        std.debug.print("usage: view STYLE SOURCE PMTILES LON LAT ZOOM\n", .{});
        std.process.exit(2);
    }
    const lon = try std.fmt.parseFloat(f64, args[4]);
    const lat = try std.fmt.parseFloat(f64, args[5]);
    const zoom = try std.fmt.parseFloat(f64, args[6]);

    // The archive must outlive the map, so its `defer` comes first.
    var reader = try ct.pmtiles.Reader.open(gpa, io, args[3]);
    defer reader.deinit();
    var archive: ct.cache.PmtilesSource = .{ .reader = &reader };

    var map = ct.map_object.Map.init(gpa, .{ .cache = .{ .workers = 4 } });
    defer map.deinit();

    // The style comes before the source: the source reads its encoding and
    // its maxzoom from the style.
    const style = try std.Io.Dir.cwd().readFileAlloc(io, args[1], arena, .limited(16 << 20));
    try map.setStyleJson(style);
    for (map.styleDiagnostics()) |d| {
        std.debug.print("{s}: {s}: {s}\n", .{ d.layer, d.property, d.message });
    }
    _ = try map.bindPmtiles(args[2], &archive);

    map.setViewport(800, 600);
    map.setView(lon, lat, zoom);

    // Each update collects the tiles that are ready, and starts a build of
    // the scene or puts a finished one in place.
    while (!map.idle()) {
        _ = try map.update();
        try io.sleep(.fromMilliseconds(1), .awake);
    }

    // Upload the scene to a surface with no window, and draw it.
    var gpu = try ct.gpu.Gpu.init(.{ .width = 800, .height = 600 });
    defer gpu.deinit();
    var uploaded: ct.map_object.Map.Uploaded = .{};
    _ = try map.uploadIfChanged(&gpu, &uploaded);
    try gpu.savePng(gpa, "view.png", map.uniforms());

    // The layers at the center, as values and not as JSON.
    const hits = try map.query(arena, lon, lat, zoom, .{ .tolerance_px = 4 });
    for (hits) |hit| {
        std.debug.print("{s}: {t} of {s}\n", .{ hit.layer_id, hit.kind, hit.source_layer });
    }
}
```

- `Map` is the map of the C API without its lock. Call it from one thread.
- The program makes the `Gpu` itself. The query and the scene need no `Gpu`.
- A `defer` runs in reverse order, so the map goes away before the archive that it reads.
- `savePng` writes the file relative to the current folder.

## Build and run

```sh
zig build -Doptimize=fast
```

The arguments are those of [the C program](c-program.md#get-a-map), with the same style and archive:

```console
$ zig-out/bin/view chart-day-style.json chart US5MD1MC.pmtiles -76.48 38.974 15
fill-areas: polygon of areas
```

`view.png` has the same pixels as the picture of the C program.

## Build for Linux and Android

The package does not contain the Vulkan headers of the repository. So a build for the Vulkan backend stops with this error:

```text
error: 'vulkan/vulkan.h' not found
```

Two other ways avoid this fault. No program of either one ran on Linux or Android:

- Use a checkout in place of the fetched package. In `build.zig.zon`, give `.charttable = .{ .path = "../charttable" }`. In `build.zig`, link the Vulkan loader, because the library does not name it: `exe.root_module.linkSystemLibrary("vulkan", .{});` A cross build for `x86_64-linux-gnu` with a checkout found the headers. The link with the loader is not tested.
- Use the OpenGL ES backend, which needs no headers. Its cross build for `x86_64-linux-gnu` compiled. Give the option to the package:

```zig
const charttable = b.dependency("charttable", .{
    .target = target,
    .optimize = optimize,
    .gpu = .gles,
});
```

Metal and D3D12 do not have this fault.

## Give tiles from Zig

`Map.bindPmtiles` binds a vector archive, and `Map.bindRasterPmtiles` binds an archive of PNG or WebP tiles. For tiles of your own, bind a `charttable.provider.Provider`. [Use the Zig API](../zig-api.md#a-query-with-no-surface) has a program with a provider.
