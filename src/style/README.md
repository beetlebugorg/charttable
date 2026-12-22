# style: the style and its expressions

This folder turns the style JSON into a typed `Style`, and gives the value of a property for a zoom and a feature.

## Read in this order

1. `value.zig`: the values of an expression and their types. `color.zig` parses CSS colors.
2. `properties.zig`: one table for each type of layer, with the name, the type, and the default of each property.
3. `style.zig`: `parse` makes the `Style`, its layers, its sources, and the diagnostics.
4. `expr.zig`: parses an expression into a tree and folds its constant parts. `typecheck.zig` has the types that it checks.
5. `eval.zig`: walks the tree and gives the value.
6. `compile.zig`: makes bytecode from the tree, for the filter, the color, the opacity, and the width.

`geojson.zig` has the geometry of `within` and `distance`. `legacy.zig` converts a property function with `stops` into an expression. Only the conformance test uses `legacy.zig`: `style.zig` gives a diagnostic for such a property.

## Rules

- Only three faults reject a style: JSON that does not parse or has no object at its root, a `version` that is not 8, and two layers with one id. Each other fault gives a diagnostic and the default.
- A property in a table of `properties.zig` gives no diagnostic. Add a property only together with the code that draws it, or the user gets no message.
- `eval.zig` defines the correct value. `compile.zig` must give the same value or not compile the expression.
- Work from the pages of the spec and the fixtures. Do not read the source of MapLibre.

## Tests

- `conformance_test.zig` runs the fixtures of [test/spec/](../../test/README.md) through both ways, and compares the values.
- `expr_test.zig` has expressions from the spec pages and from styles that tile57 writes.

When the conformance score goes up, raise `PASS_FLOOR` in `conformance_test.zig`. Never lower it.
