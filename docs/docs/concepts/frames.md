# Frames and the camera

charttable has no timer and no render thread. The host calls it for each frame, gives it the elapsed time, and moves the camera.

## The frame loop

```c
charttable_tick(ct, elapsed_ms);
if (charttable_needs_redraw(ct)) {
    charttable_render(ct);
}
```

1. [`charttable_tick`](https://beetlebug.org/charttable/reference/charttable_tick/) moves the animations by the elapsed time. It collects the decoded tiles, starts a build when the map needs one, and puts a finished scene in place. It calls the callbacks for tiles and images.
2. [`charttable_needs_redraw`](https://beetlebug.org/charttable/reference/charttable_needs_redraw/) gives 1 when the last drawn frame is old, or when work is in progress.
3. [`charttable_render`](https://beetlebug.org/charttable/reference/charttable_render/) copies new data to the GPU, and draws one frame into the surface.

A host with a display link or a frame clock calls the three functions at each step of the clock. When `charttable_needs_redraw` gives 0, the host can stop the clock. It starts the clock again after a call that changes the map, such as a pan or an answer for a tile.

`charttable_render` also does the work of a tick, but it does not move the animations. A host that never calls `charttable_tick` has no zoom ease and no fling.

[Draw in a window of your app](../guides/embed.md) puts this loop in an application.

## Redraw and idle

Two functions tell the state of the map, and they answer different questions:

| State | `charttable_needs_redraw` | `charttable_idle` |
|---|---|---|
| A tile is on its way, or a build runs | 1 | 0 |
| The camera moves in a zoom ease or a fling | 1 | 0 |
| The scene is complete, and the camera moved inside its area | 1 | 1 |
| The scene is complete and on the screen | 0 | 1 |

Use `charttable_needs_redraw` in the frame loop. Use `charttable_idle` before a snapshot, or to hide a progress display. [`charttable_pending_tiles`](https://beetlebug.org/charttable/reference/charttable_pending_tiles/) gives the number of tiles that the view waits for.

A tile with the answer "empty" or "failed" is complete. So `charttable_idle` gives 1 for a map whose tiles all failed. [`charttable_failed_tiles`](https://beetlebug.org/charttable/reference/charttable_failed_tiles/) gives the number of failed tiles. The map draws only the background there, so tell the user when it is not 0.

## One picture

A build and the tiles need time, so the first frame of a new map can have no tiles. For one picture, wait for the map to be idle:

```c
for (int i = 0; i < 5000 && !charttable_idle(ct); i++) {
    charttable_tick(ct, 16);
    usleep(1000);
}
int rc = charttable_snapshot_rgba(ct, pixels, size);
```

Give the loop a limit. A host that does not answer a tile request keeps the map from being idle.

> [!WARNING]
> The map draws its `background` layer only when the view has a decoded vector tile. With no vector source, or when each vector tile is empty or failed, the background is white, and the status is 0. [Issue 14](https://github.com/beetlebugorg/charttable/issues/14) shows a snapshot with no tile. [The map and the scene](scene.md#what-a-build-makes) gives the colors.

## The camera

The camera has a position in degrees, a zoom, and a bearing. It looks straight down: there is no pitch.

| Value | Meaning |
|---|---|
| `lon`, `lat` | The center of the view. |
| `zoom` | The world has 512 × 2^zoom points of width. One level more doubles the scale. |
| `bearing_deg` | The turn of the map, clockwise. At 0, north is at the top. At 90, west is at the top. |

These functions move it:

| Function | Movement |
|---|---|
| `charttable_set_view` | To a position, a zoom, and a bearing, at once. It stops an animation. |
| `charttable_pan` | By a distance in points, at once. |
| `charttable_zoom_at` | By a number of zoom levels, at once. One point of the view stays in place. |
| `charttable_zoom_toward` | The same, with an ease over the next ticks. |
| `charttable_fling` | With a speed that decreases. |

- The zoom stays in the range of `charttable_set_zoom_range`, from 0 to 24 by default.
- The view stops at the north and south edges of the map. It goes around the world to the east and west.
- To turn the view, call `charttable_set_view_up` with the compass direction that is up.
- One tick moves an animation by at most 33 ms, also after a long pause. So a slow frame makes an animation longer, and the view does not jump.

`charttable_screen_to_geo` and `charttable_geo_to_screen` convert between a point of the view and a position on the earth.

## Points and pixels

Sizes and positions of the camera functions are in points. A pixel density gives the pixels for one point. Two functions use pixels: `charttable_attach_surface` and `charttable_render_gles`. The buffer of `charttable_snapshot_rgba` is also in pixels.

`charttable_attach_surface` sets the size of the view to its size in pixels, and starts with the density 1. So give the density and the size in points after it:

```c
charttable_attach_surface(ct, kind, native, 1600, 1200);
charttable_set_pixel_density(ct, 2.0f);
charttable_resize(ct, 800, 600);
```

## Threads

Each function locks the map, so any thread can call it. The functions that draw or attach must be on the thread of the surface. [Architecture](../architecture.md) has the rules and the threads of charttable.
