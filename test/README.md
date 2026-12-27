# test: the data of the tests

The tests are in the files of `src/`. This folder has the data that they read.

| Path | What it is |
|---|---|
| `spec/expression/` | The expression fixtures of the MapLibre style spec: one folder with a `test.json` for each case. |
| `spec/VENDORED-COMMIT` | The commit of the style spec that the fixtures come from. |
| `spec/LICENSE.txt` | The license of the fixtures. |
| `spec/conformance-failures.txt` | The score, and the fixtures that fail. Each run writes it, and git ignores it. |
| `assets/` | Two styles that tile57 made. The tests with a real chart use them. |

## Run

```sh
zig build install test --summary all
```

On 2026-12-22, on an Apple M1 with macOS 27.0 and Zig 0.17.0, 243 of 261 tests passed and 18 were skipped. 575 of 577 fixtures passed. The two that fail are `interpolate-hcl/linear-color` and `interpolate-lab/linear-color`.

`-Dgpu=gles` runs the tests with the OpenGL ES backend, on a host that is not a Mac. The build has no option to run one test only.

## Tests that need data

A test that has no data or no GPU is skipped. A skipped test is not a pass. These variables give the data:

| Variable | What it names |
|---|---|
| `CHARTTABLE_TEST_CHART` | A PMTiles archive of tile57. |
| `CHARTTABLE_TEST_SPRITE_DIR` | A folder with `sprite-mln.json` and `sprite-mln.png`. |
| `CHARTTABLE_TEST_GLYPHS_DIR` | A folder with `Noto Sans Regular/0-255.pbf` and `256-511.pbf`. |
| `CHARTTABLE_TEST_WEBP` | A WebP image. |

On Windows, `CHARTTABLE_D3D12_WARP=1` makes the D3D12 backend skip the hardware adapters and open the software rasterizer (WARP). The GPU tests then run as on a machine with no GPU driver.

## Rules

- Do not edit a fixture. For newer fixtures, replace all of them and write the new commit into `VENDORED-COMMIT` and [THIRD-PARTY-NOTICES.md](../THIRD-PARTY-NOTICES.md).
- `PASS_FLOOR` in `src/style/conformance_test.zig` is the lowest score that passes. It only goes up, and `tools/conformance.tcl` checks it.
- The fixtures test the values of expressions. No test compares a full map with a reference picture.
- Put no chart and no path of your machine here.
