# Styles

A style is a JSON document that follows the [MapLibre style spec](https://maplibre.org/maplibre-style-spec/). It names the sources, and it lists the layers that draw them. This page explains how charttable reads a style and what a change costs. [Style spec support](../style-support.md) lists the layers, properties, and expressions.

## A small style

```json
{
  "version": 8,
  "sources": {
    "chart": {"type": "vector", "tiles": ["chart/{z}/{x}/{y}"], "maxzoom": 14}
  },
  "layers": [
    {"id": "sea", "type": "background",
     "paint": {"background-color": "#a8c8dc"}},
    {"id": "land", "type": "fill", "source": "chart", "source-layer": "land",
     "filter": ["==", ["get", "kind"], "island"],
     "paint": {"fill-color": "#e8dcb0"}}
  ]
}
```

- charttable draws the layers in the order of the list. The first layer is at the bottom.
- `source` is the name of a source, and `source-layer` is the name of a layer in its vector tiles.
- `filter` selects the features. A layer with no filter draws each feature of its geometry type.
- `minzoom` and `maxzoom` of a layer limit its zoom. The layer draws at `minzoom` and does not draw at `maxzoom`. The test uses the [build zoom](scene.md#the-area-and-the-zoom-of-a-scene), in steps of 0.25, so a layer can start or stop up to 0.125 of a level before its value.

> [!WARNING]
> Write a filter with `get`: `["==", ["get", "kind"], "island"]`. The old form `["==", "kind", "island"]` compares two strings, so the layer is empty. It gives no diagnostic.

## What the host supplies

charttable opens no URL of a style. The host reads the style and gives its parts to the map:

| In the style | What the host does |
|---|---|
| `sources` | It binds each source by its name to an archive or to a callback ([Sources and tiles](tiles.md)). |
| `sprite` | It gives the index and the PNG of the sheet. |
| `glyphs` | It gives the glyph ranges. |

[Give tiles, sprites, and glyphs](../guides/resources.md) has the calls. A map binds a source with the values that the style has at that time, so set the style first.

A vector source with no `tiles` and no `url` gives a diagnostic, and works when the host binds it. Write a value in `tiles` to have no diagnostic. charttable does not use the value.

## Errors and diagnostics

`charttable_set_style_json` gives `CHARTTABLE_ERR_STYLE` in these cases, and the old style stays:

- The text is not JSON, or its root is not an object.
- `version` is not 8.
- Two layers have the same `id`.
- The document has more than 16 MiB.

Each other fault is a diagnostic. charttable skips the faulty part or uses the default value, and draws the rest. Read the diagnostics after each new style:

```c
size_t len;
const char *text = charttable_style_diagnostics(ct, &len);
if (len > 0) fputs(text, stderr);
```

Each line has the layer, the property, and a message. Some properties have no effect and give no diagnostic. [Style spec support](../style-support.md) names them.

## Values and expressions

A property has a constant value or an expression. An expression can use the zoom, the feature, or both. charttable divides the properties into four classes when it reads the style:

| Class | Example | When charttable evaluates it |
|---|---|---|
| Constant | `"#e8dcb0"` | When it reads the style. |
| Zoom | `["interpolate", ["linear"], ["zoom"], 5, 0.2, 10, 1]` | At each build. A color, an opacity, or a line width also follows the camera between builds. |
| Feature | `["get", "color"]` | One time for each feature, at the build. |
| Zoom and feature | An interpolation between two `get` values | For each feature at two zoom levels. For a fill or line color, the shader mixes the two values in each frame. |

An expression that fails for a feature gives the default value of the property. `fill-color` and `line-color` are different: when one of them fails or is null, the feature does not draw.

## Change a style that is on the screen

These functions change one layer of the current style:

| Function | What it changes |
|---|---|
| [`charttable_set_paint_property`](https://beetlebug.org/charttable/reference/charttable_set_paint_property/) | One paint property. |
| [`charttable_set_layout_property`](https://beetlebug.org/charttable/reference/charttable_set_layout_property/) | One layout property. |
| [`charttable_set_filter`](https://beetlebug.org/charttable/reference/charttable_set_filter/) | The full filter of a layer. |
| [`charttable_set_layer_visibility`](https://beetlebug.org/charttable/reference/charttable_set_layer_visibility/) | Shows or hides a layer. |

The value is a JSON text, so a string has its quotes:

```c
const char *red = "\"#c00000\"";
int rc = charttable_set_paint_property(ct, "land", "fill-color", red, strlen(red));
```

`charttable_set_paint_property` gives 1 when the map wrote only the colors again, and 0 when it makes a new scene. It gives 1 for a fill or line layer whose color and opacity do not depend on the feature. The new color is then in the next frame.

> [!WARNING]
> After the result 1, the map keeps triangles with the old color. A later build, such as after a pan, can draw the old color again. Set a color that must stay with `charttable_set_layout_property`.

> [!WARNING]
> For such a line layer, `charttable_set_paint_property` also gives 1 for `line-width` and `line-dasharray`, and the lines on the screen keep their old shape. It is the same for `fill-pattern` on such a fill layer. Use `charttable_set_layout_property` for these properties. It accepts the names of paint properties, and it always makes a new scene.

## Replace the style

`charttable_set_style_json` on a map with a style keeps these parts:

- the decoded tiles, so the map does not ask for them again
- the sources that the host bound, with the encoding and the maxzoom of the time when it bound them
- the images, the sprite, and the glyphs
- the camera

It drops each change that the four functions above made. The map asks for no tiles of a source that the new style does not name.
