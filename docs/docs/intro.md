# charttable

charttable is a native map renderer in Zig. It implements the [MapLibre Style Specification](https://maplibre.org/maplibre-style-spec/). You give it a style JSON document and tiles, and it draws the map on the GPU, in a window of your app or into a buffer of pixels.

![The harbor of Annapolis: land, piers, depth areas, and the lines of a channel](img/annapolis.png)

charttable drew this picture on macOS with Metal. The tiles come from [tile57](https://beetlebug.org/tile57/) and the NOAA chart US5MD1MC, and the style is `test/assets/chart-day-style.json` of the repository. NOAA [releases its chart products with no restrictions on their use](https://nauticalcharts.noaa.gov/data/data-licensing.html). The picture is not for navigation. This style has no icons and no text. [Use the C API in a C program](guides/c-program.md) has the program.

charttable is a library with a C API and a Zig API. It is not a program, and it is not a part of the MapLibre project.

> [!NOTE]
> charttable draws a part of the style spec. [Style spec support](style-support.md) lists the layers and the properties that draw. [Known limitations](limitations.md) lists the gaps and the known faults. Read both before you choose charttable for an app.

## What you give, and what you get

| You give | How |
|---|---|
| A style | The text of a style JSON document, version 8. |
| Vector tiles | A local PMTiles archive, or a callback that gives the bytes of each tile. The formats are Mapbox Vector Tiles (MVT) and a subset of MapLibre Tiles (MLT). |
| Raster and elevation tiles | A callback that gives PNG or WebP bytes. |
| Icons and text | A sprite sheet and glyph ranges. |
| A surface | A window, a view, or an OpenGL ES context of your app. A surface with no window gives pixels in memory. |
| The time and the input | A call for each frame, and calls that move the camera. |

charttable gives frames on the surface. It also gives the features that the style draws at a point ([`charttable_query`](https://beetlebug.org/charttable/reference/charttable_query/)), with no surface.

## What the library does not do

- It opens no network connection. A URL in a style does not load. Your app loads the data and gives it to charttable ([Give tiles, sprites, and glyphs](guides/resources.md)).
- It makes no window and reads no input events. Your app turns a drag into a pan ([Draw in a window of your app](guides/embed.md)).
- It has no timer and reads no clock for the animations. Your app gives the elapsed time ([Frames and the camera](concepts/frames.md)).

## The backends

One build of the library has one backend:

| Target | Backend |
|---|---|
| macOS, iOS, visionOS | Metal |
| Windows | D3D12 (Direct3D 12), or Vulkan with `-Dgpu=vk` |
| Linux, Android | Vulkan |
| Each target that is not from Apple, with `-Dgpu=gles` | OpenGL ES 3.0 |

The releases have libraries for macOS, Linux, and Windows, on x86-64 and arm64. For another target, build from source. The CI of the project does not build for iOS, visionOS, or Android.

## The path of a map

```text
style JSON ──► layers and expressions ──┐
                                        ├──► scene ──► GPU backend ──► frame
PMTiles or your callback ──► tiles ─────┘                 ▲
                                                          │
your input ──► camera ────────────────────────────────────┘
```

A scene has the triangles, the icons, and the text of an area around the view. While the view stays in this area, a pan draws the same scene again. [The map and the scene](concepts/scene.md) explains when charttable builds a new one.

## The next pages

- [Installation](installation.md): get the library from a release, from Homebrew, or from source.
- [Getting started](getting-started.md): draw a first map with a short C program.
- [Use the C API in a C program](guides/c-program.md): draw a PMTiles archive with your style.
- [Use charttable in a Zig program](guides/zig.md): the same with the Zig package.
- [Draw in a window of your app](guides/embed.md): the surface, the frame, and the input.
- [Styles](concepts/styles.md) and [Sources and tiles](concepts/tiles.md): the data that you give.
- [Reference](https://beetlebug.org/charttable/reference/): one entry for each function of the C API.
- [Architecture](architecture.md): the parts of the library.
