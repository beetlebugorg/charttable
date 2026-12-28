# Style spec support

This page lists the layers, the sources, the properties, and the expressions of the [MapLibre Style Specification](https://maplibre.org/maplibre-style-spec/) that charttable draws. The lists come from the code of the main branch. [Styles](concepts/styles.md) describes how charttable reads a style.

## How to read the tables

| Word | Meaning |
|---|---|
| Yes | The value changes the picture. |
| No effect | The parser accepts the value, but the renderer does not use it. There is no diagnostic. |
| Skipped | charttable ignores the item and adds a line to the diagnostics. A skipped property gets its default value. |

A property that is not in the tables of this page is skipped, with a diagnostic of the form `LAYER: PROPERTY: unknown paint property for a line layer`.

The tables were checked on 2026-12-22 on a Mac with an Apple M1. A test program built the scene of a small tile with and without each property of the tables, and compared the two scenes. The check covers the scene that a backend gets. It does not compare pixels, and it does not compare a picture with a picture of MapLibre.

## Get the diagnostics of your style

[`charttable_style_diagnostics`](https://beetlebug.org/charttable/reference/charttable_style_diagnostics/) gives one line for each skipped item. Read it after each call of `charttable_set_style_json`:

```c
#include <charttable.h>
#include <stdio.h>
#include <string.h>

int main(void) {
    const char *style =
        "{\"version\":8,"
        "\"sources\":{\"s\":{\"type\":\"vector\",\"tiles\":[\"t\"]}},"
        "\"layers\":["
        "{\"id\":\"roads\",\"type\":\"line\",\"source\":\"s\","
        "\"source-layer\":\"roads\",\"paint\":{\"line-blur\":1}},"
        "{\"id\":\"towns\",\"type\":\"heatmap\",\"source\":\"s\","
        "\"source-layer\":\"towns\"}]}";

    charttable *ct = charttable_open(NULL);
    if (charttable_set_style_json(ct, style, strlen(style)) != CHARTTABLE_OK) {
        charttable_close(ct);
        return 1;
    }
    fputs(charttable_style_diagnostics(ct, NULL), stdout);
    charttable_close(ct);
    return 0;
}
```

The program prints one line for `line-blur` of the layer `roads`, and one line for the type of the layer `towns`. The layer `roads` draws with no blur.

> [!WARNING]
> An empty text is no proof that the style draws in full. The values with the word "No effect", and the [legacy filters](#filters) that compare two strings, give no diagnostic.

## Root of the style

| Key | Support |
|---|---|
| `version` | Must be `8`. Any other value is an error, and the old style stays. |
| `layers`, `sources` | Yes. |
| `sprite` | The parser reads a string or an array of `id` and `url`. charttable does not open the URL: the host gives the sheets ([Give tiles, sprites, and glyphs](guides/resources.md)). |
| `glyphs` | The parser reads the string. charttable does not open the URL: the host gives the glyphs. |
| `name`, `metadata` | The parser reads them. They do not change the picture. |
| `center`, `zoom`, `bearing`, `pitch`, `light`, `sky`, `terrain`, `projection`, `transition`, `state` | No effect. The host sets the camera. |

## Sources

| Type | Support | Tiles |
|---|---|---|
| `vector` | Yes | MVT, and the subset of MLT that the reader of charttable has. |
| `raster` | Yes | PNG and WebP. A tile of another format, such as JPEG, needs [a decoder of the host](https://beetlebug.org/charttable/reference/charttable_set_tile_decoder/). |
| `raster-dem` | Yes | PNG and WebP with the encoding `mapbox` or `terrarium`. Each other encoding is read as `mapbox`. |
| `geojson`, `image`, `video` | Skipped | |

charttable reads `encoding`, `maxzoom`, and, for a raster, `tileSize`. It does not open `url` or `tiles`, and it does not use `scheme`, `bounds`, `minzoom`, or `attribution` of a source. The host gives each source its tiles ([Sources and tiles](concepts/tiles.md)).

## Layer types

| Type | Support |
|---|---|
| `background` | Yes. One color for the frame, below all other layers. With two background layers, the last one with a color gives it. A layer with a pattern draws at its place in the style. |
| `fill` | Yes. Polygons only. |
| `line` | Yes. Lines, and the outlines of polygons. |
| `symbol` | Yes. Icons and text. |
| `circle` | Yes, on points. |
| `raster` | Yes. |
| `hillshade` | Yes. |
| `color-relief` | Yes. |
| `heatmap`, `fill-extrusion`, `sky` | Skipped. The other layers draw. |

These keys work on each layer type that draws: `id`, `source`, `source-layer`, `minzoom`, `maxzoom`, `filter`, and the layout property `visibility`. A layer draws at its `minzoom` and does not draw at its `maxzoom`. Both can be fractions. The test uses the build zoom, which has steps of 0.25, so a layer can start or stop up to 0.125 of a level before its value ([The map and the scene](concepts/scene.md#the-area-and-the-zoom-of-a-scene)). Two layers with the same `id` are an error, and the old style stays.

## Properties

The column "Feature" tells if the value can depend on the data of a feature. In a property with "No", an expression on the data of a feature is skipped. `text-halo-color` is the exception. Each property accepts an expression on the zoom.

### Background

| Property | Support | Feature |
|---|---|---|
| `background-color` | Yes | No |
| `background-opacity` | No effect | No |
| `background-pattern` | Yes. The image repeats over the whole view, and the layer draws no color. If the sprite does not have the image, the layer draws nothing. | No |

### Fill

| Property | Support | Feature |
|---|---|---|
| `fill-color` | Yes. A feature whose color fails or is null does not draw. | Yes |
| `fill-opacity` | Yes for a color. No effect with `fill-pattern`. | Yes |
| `fill-pattern` | Yes. A name with no image draws no fill. | Yes |
| `fill-sort-key` | Yes, inside one tile | Yes |
| `fill-antialias` | No effect. The edges have no antialiasing. | No |
| `fill-outline-color`, `fill-translate`, `fill-translate-anchor` | Skipped | |

To draw an outline, add a `line` layer on the same source layer.

### Line

| Property | Support | Feature |
|---|---|---|
| `line-color` | Yes. A feature whose color fails or is null does not draw. | Yes |
| `line-opacity`, `line-width` | Yes | Yes |
| `line-dasharray` | Yes | Yes |
| `line-cap`, `line-join` | Yes | Yes |
| `line-sort-key` | Yes, inside one tile | Yes |
| `line-pattern` | Yes. The image has the height of `line-width` and repeats along the line. A name with no image draws no line. | Yes |
| `line-blur`, `line-gap-width`, `line-gradient`, `line-miter-limit`, `line-offset`, `line-round-limit`, `line-translate`, `line-translate-anchor` | Skipped | |

### Circle

| Property | Support | Feature |
|---|---|---|
| `circle-radius`, `circle-color`, `circle-opacity` | Yes | Yes |
| `circle-stroke-width`, `circle-stroke-color`, `circle-stroke-opacity` | Yes | Yes |
| `circle-sort-key` | Yes, inside one tile | Yes |
| `circle-blur`, `circle-pitch-alignment`, `circle-pitch-scale`, `circle-translate`, `circle-translate-anchor` | Skipped | |

### Symbol: placement

| Property | Support | Feature |
|---|---|---|
| `symbol-placement` | Yes: `point`, `line`, and `line-center`. `point` draws on point features only. | No |
| `symbol-spacing` | Yes | No |
| `symbol-sort-key` | Yes, inside one tile | Yes |
| `symbol-z-order` | No effect | No |
| `symbol-avoid-edges` | Skipped | |

### Symbol: icons

| Property | Support | Feature |
|---|---|---|
| `icon-image` | Yes. A name with no image goes to the missing-image callback. | Yes |
| `icon-size`, `icon-rotate` | Yes | Yes |
| `icon-allow-overlap`, `icon-ignore-placement` | Yes | No |
| `icon-overlap` | Yes. While it is not set, `icon-allow-overlap` holds. | No |
| `icon-anchor`, `icon-offset` | Yes | Yes |
| `icon-opacity` | Yes | Yes |
| `icon-rotation-alignment` | Yes | No |
| `icon-padding` | Yes, with one to four numbers. | Yes |
| `icon-optional` | Yes. Without it, a label goes when its icon has no space. | No |
| `icon-keep-upright`, `icon-pitch-alignment`, `icon-text-fit`, `icon-text-fit-padding` | Skipped | |
| `icon-color`, `icon-halo-blur`, `icon-halo-color`, `icon-halo-width`, `icon-translate`, `icon-translate-anchor` | Skipped. An icon has the colors of its image. | |

### Symbol: text

| Property | Support | Feature |
|---|---|---|
| `text-field` | Yes, for a string or a `format` expression. See the notes below. | Yes |
| `text-size`, `text-color` | Yes | Yes |
| `text-anchor`, `text-offset`, `text-max-width` | Yes | Yes |
| `text-variable-anchor` | Yes. The label takes the first anchor where it is free. | No |
| `text-variable-anchor-offset`, `text-radial-offset` | Yes | Yes |
| `text-letter-spacing` | Yes | Yes |
| `text-line-height` | Yes | No |
| `text-justify` | Yes. While it is not set, it is `auto`: the lines begin at the side of the anchor. | Yes |
| `text-transform` | Yes, for Latin, Greek, and Cyrillic letters. | Yes |
| `text-padding` | Yes. While it is not set, a label has no space around it. | No |
| `text-halo-width` | Yes | Yes |
| `text-halo-color` | Yes, with one color for the layer. See the notes below. | No |
| `text-allow-overlap` | Yes. It also lets the icons of the layer overlap. | No |
| `text-overlap` | Yes. While it is not set, `text-allow-overlap` holds. | No |
| `text-opacity` | Yes | Yes |
| `text-rotation-alignment` | Yes | No |
| `text-max-angle` | Yes, on a line. In a layer with labels it also applies to the icons. | No |
| `text-font` | No effect. A map has one set of glyphs. | |
| `text-halo-blur` | No effect | |
| `text-optional` | No effect. An icon always stays when its label has no space. | |
| `text-ignore-placement`, `text-keep-upright`, `text-pitch-alignment`, `text-rotate`, `text-writing-mode` | Skipped | |
| `text-translate`, `text-translate-anchor` | Skipped | |

These rules of the text differ from the spec, and give no diagnostic:

- **A number draws no text.** `["get", "depth"]` with a number draws no label. Write `["to-string", ["get", "depth"]]`.
- **A token stays as it is.** `"{name}"` draws the characters of the token. Write `["get", "name"]`.
- **A small digit is made from the normal one.** The sheet of glyphs can have no `₈` or `⁸`. Then the normal digit draws, smaller and at that height, and the host gets no missing glyph.
- **A halo color with an expression on a feature** does not get the data of the feature. The layer has one halo color.
- **The alpha of the halo color has no effect.** With no `text-halo-color`, the halo has the color of the background.

### Raster

| Property | Support | Feature |
|---|---|---|
| `raster-opacity` | No effect | No |
| `raster-brightness-max` | Yes | No |
| `raster-brightness-min`, `raster-contrast`, `raster-fade-duration`, `raster-hue-rotate`, `raster-resampling`, `raster-saturation` | Skipped | |

### Hillshade and color relief

| Property | Support | Feature |
|---|---|---|
| `hillshade-accent-color`, `hillshade-exaggeration`, `hillshade-highlight-color`, `hillshade-illumination-direction`, `hillshade-shadow-color` | Yes | No |
| `hillshade-illumination-altitude`, `hillshade-illumination-anchor`, `hillshade-method` | Skipped | |
| `color-relief-color` | Yes | No |
| `color-relief-opacity` | Yes | No |

## Expressions

The parser compares the types when it reads the style. An expression that it cannot read is skipped, and the property gets its default. An expression that fails on one feature gives the default for that feature, with no diagnostic. When `fill-color` or `line-color` fails or is null, the feature does not draw.

| Group | Operators |
|---|---|
| Data | `get`, `has`, `id`, `geometry-type` |
| Decision | `case`, `match`, `coalesce`, `all`, `any`, `!`, `==`, `!=`, `<`, `<=`, `>`, `>=` |
| Lookup | `at`, `in`, `index-of`, `length`, `slice` |
| Types | `array`, `boolean`, `literal`, `number`, `object`, `string`, `to-boolean`, `to-color`, `to-number`, `to-string`, `typeof`, `number-format`, `collator`, `format`, `image` |
| Curves | `interpolate` (`linear`, `exponential`, `cubic-bezier`), `interpolate-hcl`, `interpolate-lab`, `step` |
| Camera | `zoom` |
| Variables | `let`, `var` |
| Strings | `concat`, `downcase`, `upcase`, `split`, `join`, `is-supported-script`, `resolved-locale` |
| Colors | `rgb`, `rgba`, `to-rgba` |
| Math | `+`, `-`, `*`, `/`, `%`, `^`, `abs`, `acos`, `asin`, `atan`, `ceil`, `cos`, `e`, `floor`, `ln`, `ln2`, `log10`, `log2`, `max`, `min`, `pi`, `round`, `sin`, `sqrt`, `tan` |

These operators do not work in a map, or have a limit:

| Operator | What occurs |
|---|---|
| `format` | Works in `text-field`: `font-scale`, `text-color`, and `vertical-align` of each part. `text-font` has no effect. An `image` between the parts does not draw. |
| `accumulated` | Skipped. |
| `join` as the first operator of a property | Skipped. Write `["concat", ["join", ...]]`. |
| `within`, `distance` | The parser reads them. The map gives them no geometry, so a filter with one of them removes each feature. |
| `properties` | The map does not give the full object of a feature, so the expression fails. |
| `feature-state`, `global-state` | The value is always null. The API has no function that sets a state. |
| `elevation` | Works in `color-relief-color`. Its value is 0 in each other property. |
| `line-progress`, `heatmap-density` | The value is always 0. |

### The conformance score

The tests run the expression fixtures of the style spec. The score is 575 of 577, from `zig build install test --summary all` on 2026-12-22 (macOS 27.0, Apple M1, Zig 0.17.0). The two that fail are `interpolate-hcl/linear-color` and `interpolate-lab/linear-color`.

The score is about the values of expressions. It gives no information about the drawing: some of the operators of the table above pass their fixtures, but get no data in a map. The repository has no render test of the spec.

## Filters

A filter is an expression that gives true or false. When the parser cannot read a filter, it drops the full layer and adds a diagnostic.

The filter syntax from before expressions is not supported. Some of these filters are also valid expressions with another meaning, so there is no diagnostic:

| Legacy filter | What occurs | Write this |
|---|---|---|
| `["==", "class", "park"]` | Compares two strings. The layer is empty, with no diagnostic. | `["==", ["get", "class"], "park"]` |
| `["!=", "class", "park"]` | Compares two strings. Each feature draws, with no diagnostic. | `["!=", ["get", "class"], "park"]` |
| `["==", "$type", "Polygon"]` | Compares two strings. The layer is empty, with no diagnostic. | `["==", ["geometry-type"], "Polygon"]` |
| `[">", "rank", 2]` | The layer goes, with a diagnostic. | `[">", ["get", "rank"], 2]` |
| `["in", "class", "park", "wood"]` | The layer goes, with a diagnostic. | `["in", ["get", "class"], ["literal", ["park", "wood"]]]` |
| `["!in", ...]`, `["!has", ...]`, `["none", ...]` | The layer goes, with a diagnostic. | `["!", ["in", ...]]`, `["!", ["has", ...]]`, `["!", ["any", ...]]` |
| `["has", "class"]` | Works: the expression has the same form. | |

A property function with `stops` is not supported. The property is skipped, and gets its default. Write `interpolate` or `step`.

## Colors

A color can be `#rgb`, `#rgba`, `#rrggbb`, `#rrggbbaa`, `rgb()`, `rgba()`, `hsl()`, `hsla()`, or a name. charttable has only a part of the CSS color names: `rebeccapurple` and `chocolate` are not in it, for example. A color that it cannot read is skipped, with a diagnostic.
