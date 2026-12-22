<h1 align="center">charttable</h1>

<p align="center">
  <b>A native map renderer in Zig for the MapLibre style spec.</b><br>
  charttable draws a style and its tiles on the GPU, in a window of your app,
  through a C API and a Zig API.
</p>

<p align="center">
  <a href="https://beetlebug.org/charttable/"><b>Docs</b></a>
  &nbsp;·&nbsp;
  <a href="https://beetlebug.org/charttable/reference/"><b>API reference</b></a>
  &nbsp;·&nbsp;
  <a href="https://github.com/beetlebugorg/charttable/actions/workflows/ci.yml"><img src="https://github.com/beetlebugorg/charttable/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  &nbsp;·&nbsp;
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue" alt="License"></a>
</p>

---

You give charttable a style JSON document of the [MapLibre Style Specification](https://maplibre.org/maplibre-style-spec/) and a place that gives tiles. It draws the map, and your app keeps its window, its events, and its network code.

> [!NOTE]
> charttable draws a part of the style spec. The goal is the full spec. [Style spec support](docs/docs/style-support.md) lists the layers and the properties that it draws, and [Known limitations](docs/docs/limitations.md) lists the known faults.

![The harbor of Annapolis: land, piers, depth areas, and the lines of a channel](docs/docs/img/annapolis.png)

charttable drew this picture on macOS with Metal. The tiles come from [tile57](https://beetlebug.org/tile57/) and the NOAA chart US5MD1MC, and the style is `test/assets/chart-day-style.json` of the repository. NOAA [releases its chart products with no restrictions on their use](https://nauticalcharts.noaa.gov/data/data-licensing.html). The picture is not for navigation.

## Features

- **Four backends.** Metal on macOS, iOS, and visionOS, D3D12 or Vulkan on Windows, and Vulkan on Linux and Android. On each target that is not from Apple, a build with `-Dgpu=gles` draws with OpenGL ES 3.0 in a context of your app.
- **One style format.** charttable reads the style JSON as the spec defines it. It draws `background`, `fill`, `line`, `symbol`, `raster`, `hillshade`, and `color-relief` layers.
- **Vector and raster tiles.** Vector tiles are MVT, or the subset of MLT that tile57 writes. Raster and elevation tiles are PNG or WebP.
- **No network code.** Vector tiles come from local PMTiles archives, or your app gives each tile through a callback. Your app also gives the sprites and the glyphs.
- **Expressions of the spec.** 575 of the 577 expression fixtures of the style spec pass (`zig build install test`, 2026-12-22, Apple M1, macOS 27.0). This score covers expressions only. It does not cover the drawing.
- **A pan with no rebuild.** A scene covers more than the view. While the view stays in it, a pan draws the same triangles with a new matrix. A new scene builds on another thread, and the old one draws until the new one is ready.
- **Queries.** `charttable_query` gives the features that the style draws at one point, with no window and no GPU.
- **Diagnostics.** `charttable_style_diagnostics` lists the layers and the properties of a style that charttable does not know.

## Start

```sh
brew install beetlebugorg/tap/charttable
```

This installs the header, the static library, and the shared library on macOS and Linux. Each [release](https://github.com/beetlebugorg/charttable/releases) also has archives for macOS, Linux, and Windows, and a `.deb` for Linux. [Installation](docs/docs/installation.md) has the details. On macOS, link the shared library: the linker of Apple rejects the static library of v0.4.0 ([issue 15](https://github.com/beetlebugorg/charttable/issues/15)).

This C code draws a map into a `CAMetalLayer` of your window:

```c
#include <charttable.h>

charttable *map = charttable_open(NULL);
charttable_attach_surface(map, CHARTTABLE_NATIVE_METAL_LAYER, layer, w_px, h_px);
charttable_set_pixel_density(map, density);
charttable_resize(map, w_pt, h_pt);
charttable_set_style_json(map, style_json, strlen(style_json));
charttable_add_source_pmtiles(map, "basemap", "basemap.pmtiles");

charttable_view view = {.lon = -76.48, .lat = 38.98, .zoom = 12};
charttable_set_view(map, &view);

/* for each frame */
charttable_tick(map, dt_ms);
if (charttable_needs_redraw(map)) charttable_render(map);
```

`basemap` is the name of a vector source in the style. The code leaves out the check of each status.

- [Getting started](docs/docs/getting-started.md) has a full first program.
- [Draw in a window of your app](docs/docs/guides/embed.md) covers each platform.
- [Draw in an OpenGL ES context](docs/docs/guides/gles-host.md) covers a host that has a context of its own.
- [Use the Zig API](docs/docs/zig-api.md) covers the Zig module.
- [The reference](https://beetlebug.org/charttable/reference/) has an entry for each C function.

The docs describe `main`, and a release can be older. For example, v0.4.0 does not have `charttable_query`.

## Build from source

The build needs Zig 0.17.0 or later. CI uses 0.17.1.

```sh
zig build
zig build shared
zig build install test
```

The first command builds the static library and the header into `zig-out/`. The second builds the shared library. The third runs the tests. The first build downloads the sources of libwebp, libpng, and zlib, at the versions of `build.zig.zon`. On Linux, the tests link the Vulkan loader. The package `libvulkan-dev` of Ubuntu has it.

[Installation](docs/docs/installation.md) lists the build options.

## AI-first development

This project is built with AI assistance. You can use AI tools for your work. The most useful contribution is a clear set of requirements or the smallest style that shows a fault. Read the [contributing guide](docs/docs/contributing.md), and [ISSUES.md](ISSUES.md) before you open an issue.

[DESIGN.md](DESIGN.md) has the design, and [src/README.md](src/README.md) is the way into the code.

## License

The code of charttable is [MIT](LICENSE), © Jeremy Collins. It is an implementation of the published spec, written without the source of MapLibre. Parts of it come from two projects of the same author, [lookout-core](https://github.com/beetlebugorg/lookout-core) and [tile57](https://github.com/beetlebugorg/tile57). The triangulation is a port of earcut (ISC). A default build contains libwebp, libpng, and zlib. [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md) has the licenses and the sources.
