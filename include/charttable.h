/* charttable: a native map renderer that implements the MapLibre style spec.
 *
 * One opaque handle, one mutex behind it. Every function here is safe to call
 * from any thread and is serialized internally, with ONE exception that is a
 * platform rule rather than ours: charttable_attach_surface, _render and
 * _snapshot_rgba must be called from the thread that owns the surface. With
 * an OpenGL ES context (CHARTTABLE_NATIVE_GLES_CONTEXT), _render_gles,
 * _detach_surface and _close join them, and the context must be current on
 * that thread for each call.
 *
 * Conventions:
 *   - Sizes and positions are LOGICAL POINTS; the library scales by the
 *     pixel density the host declares (charttable_set_pixel_density), which
 *     may change after open.
 *   - Returned pointers are BORROWED and valid until the next call of the
 *     same function on the handle, or until charttable_close. Copy anything
 *     you need to keep.
 *   - Zoom is the MapLibre convention (a 512 px world tile at z0).
 *   - Nothing reads a wall clock: the host passes elapsed time to
 *     charttable_tick.
 *   - Every function is null-safe on the handle.
 *   - A callback must return: no C++ exception, panic or longjmp may leave it.
 *     The function and its `user` must stay valid until charttable_close
 *     returns.
 *
 * Return codes: CHARTTABLE_OK (0) on success, a negative CHARTTABLE_ERR_* on
 * failure, except where documented otherwise.
 */
#ifndef CHARTTABLE_H
#define CHARTTABLE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define CHARTTABLE_OK 0
#define CHARTTABLE_ERR_HANDLE (-1)
#define CHARTTABLE_ERR_ARG (-2)
#define CHARTTABLE_ERR_STYLE (-3)
#define CHARTTABLE_ERR_SOURCE (-4)
#define CHARTTABLE_ERR_SURFACE (-5)
#define CHARTTABLE_ERR_MEMORY (-6)
#define CHARTTABLE_ERR_UNSUPPORTED (-7)

typedef struct charttable charttable;

typedef struct {
    uint32_t workers;     /* tile decode threads, at most 16; 0 = 3 */
    uint64_t cache_bytes; /* resident decoded-tile budget; 0 = 96 MiB */
} charttable_options;

typedef struct {
    double lon;
    double lat;
    double zoom;
    double bearing_deg; /* a positive value turns the picture clockwise: the
                         * opposite sign of `bearing` in the style spec. For
                         * the compass direction that is up, use
                         * charttable_set_view_up */
} charttable_view;

/* Called once per image name the style asks for and the sprite cannot
 * resolve. `name` is borrowed for the call. Answer with charttable_add_image;
 * calling it from inside this callback is supported. A map with no sprite
 * and no image reports its names too. */
typedef void (*charttable_missing_image_fn)(const char *name, void *user);

/* ---- lifecycle ---------------------------------------------------------- */

/* Make a map. With NULL, the map has the default options. Returns NULL when an allocation
 * fails. charttable_close frees the map, its surface and its archives, and
 * must be the last call: no other thread may be in a call with the handle. */
charttable *charttable_open(const charttable_options *opts);
void charttable_close(charttable *);

/* How to interpret the `native` handle passed to charttable_attach_surface.
 * This header declares no type for the structs of the window kinds: the host
 * declares its own struct with the members in the order given here. */
typedef enum {
    CHARTTABLE_NATIVE_NONE = 0,            /* offscreen only (snapshot) */
    CHARTTABLE_NATIVE_METAL_LAYER = 1,     /* CAMetalLayer*  (metal backend) */
    CHARTTABLE_NATIVE_WIN32_HWND = 4,      /* struct { void *hinstance; void
                                            * *hwnd; }* (vk, d3d12) */
    CHARTTABLE_NATIVE_X11_WINDOW = 5,      /* struct { void *display; unsigned
                                            * long window; }* (vk) */
    CHARTTABLE_NATIVE_ANDROID_WINDOW = 7,  /* ANativeWindow*             (vk) */
    CHARTTABLE_NATIVE_WAYLAND_SURFACE = 8, /* struct { void *display; void
                                            * *surface; }* (vk) */
    CHARTTABLE_NATIVE_D3D12_PANEL = 10,    /* no handle (d3d12 backend): the
                                            * renderer makes a composition
                                            * swapchain and the host composes
                                            * it; fetch it with
                                            * charttable_d3d12_swapchain */
    CHARTTABLE_NATIVE_GLES_CONTEXT = 11    /* charttable_gles_context* (gles
                                            * backend, -Dgpu=gles) */
} charttable_native_kind;

/* ---- OpenGL ES (a library built with -Dgpu=gles) -------------------------
 *
 * charttable draws with the host's OpenGL ES 3.0 context. It creates no
 * window, no EGLSurface and no context, and it never swaps buffers. It loads
 * every GL function through get_proc_address, so the library links no GL
 * library. Make the context current before attach, render, render_gles,
 * snapshot, detach and close, on the thread that owns it.
 *
 * Each of those calls saves the GL state it changes and restores it before
 * it returns: the framebuffer bindings, the viewport, the enables, the blend
 * state, the color mask, the clear color, the program, the vertex array, the
 * array, uniform and pixel buffer bindings, the texture and sampler of unit
 * 0, and the pack and unpack parameters. charttable needs no depth or stencil
 * attachment: it draws in paint order.
 *
 * In a library with this backend, kind CHARTTABLE_NATIVE_NONE opens libEGL at
 * run time and makes a headless context of its own, for snapshots. */

/* Return the address of the GL function `name` (for example "glDrawArrays"),
 * or NULL. eglGetProcAddress, or QOpenGLContext::getProcAddress, does this. */
typedef void *(*charttable_gles_get_proc)(const char *name, void *user);

/* `native` for CHARTTABLE_NATIVE_GLES_CONTEXT. charttable reads it only
 * during charttable_attach_surface. */
typedef struct {
    charttable_gles_get_proc get_proc_address;
    void *user; /* passed back to get_proc_address */
} charttable_gles_context;

/* A framebuffer of the host's context. 0 names the default framebuffer.
 * width and height are pixels. */
typedef struct {
    uint32_t framebuffer;
    uint32_t width;
    uint32_t height;
} charttable_gles_target;

/* Create the render surface. `native` is a CAMetalLayer* when kind is
 * CHARTTABLE_NATIVE_METAL_LAYER, NULL for CHARTTABLE_NATIVE_D3D12_PANEL and
 * for offscreen-only rendering. It replaces an attached surface. It sets the
 * view to w_px x h_px points, so with a density other than 1 call
 * charttable_set_pixel_density and then charttable_resize after it. */
int charttable_attach_surface(charttable *, int kind, void *native,
                              uint32_t w_px, uint32_t h_px);
void charttable_detach_surface(charttable *);

/* D3D12-panel mode only. The renderer-owned IDXGISwapChain* for
 * ISwapChainPanelNative::SetSwapChain; NULL on any other kind or backend. The
 * renderer keeps ownership and rebuilds its buffers on charttable_resize, so
 * drop your reference before charttable_detach_surface. */
void *charttable_d3d12_swapchain(charttable *);

/* The size of the view in points. It works with no surface too. */
int charttable_resize(charttable *, uint32_t w_pt, uint32_t h_pt);

/* Pixels for each point. It belongs to the surface: with no surface it has no
 * effect, and a new surface needs it again. A value that is not between 0.2
 * and 8 is ignored. */
void charttable_set_pixel_density(charttable *, float density);

/* The physical size multiplier for symbols, text and line widths. S-52
 * specifies symbol sizes in millimeters and the sprite is rasterized at the
 * catalogue's own px-per-mm, so a host that wants those physical sizes on ITS
 * display passes the ratio here. 1.0 (default) draws sprite cells at their
 * logical size. A new value builds the scene again, because the placement of
 * the symbols uses the drawn size. A value of 0 or less is ignored. */
void charttable_set_size_scale(charttable *, float scale);

/* The zoom range of the camera, 0 to 24 by default. Raise the minimum when
 * the data is not useful at a low zoom. */
void charttable_set_zoom_range(charttable *, double min_zoom, double max_zoom);

/* A number that changes when the size of a vertex or a uniform type changes.
 * This header has no constant for it. A host that depends on these types keeps
 * the number of the version that it was written for, and compares it here. */
uint32_t charttable_abi_layout(void);

/* The version this library was built as ("0.4.1"), NUL-terminated. The string
 * is static: do not free it, and it needs no handle. */
const char *charttable_version(void);

/* ---- style and sources -------------------------------------------------- */

int charttable_set_style_json(charttable *, const char *json, size_t len);

/* Every degradation the style parse recorded, one per line, NUL-terminated.
 * Borrowed until the next call to this function. NULL for a NULL handle, and
 * when an allocation fails. */
const char *charttable_style_diagnostics(charttable *, size_t *out_len);

/* Point a style source name at a local pmtiles archive. The decoder follows
 * the style's `encoding` field, falling back to the archive's declared tile
 * type, so MVT and MLT archives both just work. */
int charttable_add_source_pmtiles(charttable *, const char *name,
                                  const char *path);

/* How many archives the source `name` has now. 0 for a name with no archive. */
uint32_t charttable_source_archive_count(charttable *, const char *name);

/* Set one paint property from a JSON fragment ("#ff0000", 0.5, or a whole
 * expression). A color or opacity the layer applies uniformly refills the
 * paint stream and never re-lays-out: returns 1 when it was served that way,
 * 0 when it needed a rebuild, negative on error. Each other property needs a
 * rebuild, and so does an opaque fill that is not opaque any more. */
int charttable_set_paint_property(charttable *, const char *layer,
                                  const char *name, const char *json_value,
                                  size_t len);

/* Layout is geometry, so this always rebuilds. */
int charttable_set_layout_property(charttable *, const char *layer,
                                   const char *name, const char *json_value,
                                   size_t len);

/* Replace the full filter of a layer. NULL removes it, and the layer then
 * draws each feature. The new filter does not merge with the old one: give
 * each condition again. */
int charttable_set_filter(charttable *, const char *layer,
                          const char *json_filter, size_t len);

int charttable_set_layer_visibility(charttable *, const char *layer, int on);

/* ---- host-supplied resources -------------------------------------------- */

/* Called when charttable needs tile bytes it cannot fetch itself. Answer with
 * charttable_resource_respond, at any time and from any thread: the request
 * PARKS until you do, and a slow answer never becomes a permanently missing
 * tile. Answering from inside this callback is supported. It runs on the
 * thread of charttable_tick, _render or _render_gles. */
typedef void (*charttable_resource_fn)(uint64_t req_id, const char *source,
                                       uint32_t z, uint32_t x, uint32_t y,
                                       void *user);

void charttable_set_resource_provider(charttable *, charttable_resource_fn cb,
                                      void *user);

/* Route a style source name through the host: every tile of that source
 * becomes a callback. Vector MVT over z0-22. */
int charttable_add_source_provided(charttable *, const char *name);

/* The same, saying what the source actually serves. A source that stops at
 * z12 must say so: above its maxzoom the map draws the tiles of maxzoom, and
 * the default 22 makes the map ask for tiles you can only 404. When the style
 * has a source of this name, its type, encoding and maxzoom replace the values
 * here, whether the style or the source comes first. A zeroed struct has maxzoom 0: pass NULL for the default. */
typedef struct {
    uint32_t kind;     /* 0 vector, 1 raster (PNG or WebP bytes, or
                        * what charttable_set_tile_decoder reads) */
    uint32_t encoding; /* 0 MVT, 1 MLT */
    uint32_t minzoom, maxzoom;
} charttable_provided_opts;

int charttable_add_source_provided_opts(charttable *, const char *name,
                                        const charttable_provided_opts *);

/* The host has other tiles for a source of charttable_add_source_provided, such
 * as one more chart. The map asks again for each tile that the view needs, and
 * the picture stays until the answers are here. An answer to an older request is
 * ignored. Each other name does nothing and is no error. */
int charttable_refresh_source(charttable *, const char *name);

/* Take a source away, of any kind, with its tiles and its open requests. An
 * answer that comes later is ignored. A chart holds 128 sources, and this gives
 * the place back. Call it before you set the style of another publisher: two
 * styles often use one name for two places, and the tiles of the first would
 * show in the second. A name with no source is no error. */
int charttable_remove_source(charttable *, const char *name);

/* Answer one request. status 0 = bytes attached, 1 = no tile there, 2 = tried
 * and failed. Only status 0 reads `bytes`, which is copied before this
 * returns. Status 1 is remembered. After status 2 the map asks again for a tile
 * that the view still needs: after 1 s, then after twice as long each time, up
 * to 60 s, in the time that charttable_tick gets as dt_ms. An unknown or
 * already-answered id is ignored. */
#define CHARTTABLE_RESOURCE_OK 0
#define CHARTTABLE_RESOURCE_EMPTY 1
#define CHARTTABLE_RESOURCE_FAILED 2
void charttable_resource_respond(charttable *, uint64_t req_id,
                                 const uint8_t *bytes, size_t len, int status);

/* Raster tiles of another format. charttable reads PNG and WebP. For each other
 * picture, such as a JPEG, it calls this function. With no function, or when
 * the function does not give 0, the tile counts in charttable_failed_tiles.
 *
 * The function runs on the worker threads, on several at the same time, and
 * must call no function with a charttable handle. `bytes` has `len` bytes with
 * no zero after them, is valid only during the call, and can be cut or
 * damaged. Read the size of the picture, get the memory for the pixels from
 * charttable_tile_pixels, fill it, and return 0. */
typedef struct charttable_tile_image charttable_tile_image;
typedef int (*charttable_tile_decode_fn)(const uint8_t *bytes, size_t len,
                                         charttable_tile_image *out,
                                         void *user);

/* Set the function before the first source: with a source, the call gives
 * CHARTTABLE_ERR_SOURCE. NULL takes it away. `user` must stay valid until
 * charttable_close returns. */
int charttable_set_tile_decoder(charttable *, charttable_tile_decode_fn cb,
                                void *user);

/* Only inside a charttable_tile_decode_fn. Gives w * h * 4 bytes for the
 * pixels: rows from the top, with no gap, each pixel as red, green, blue, and
 * alpha that is not multiplied into the colors. charttable owns the memory. It
 * starts as zeros, so set the alpha. NULL when a side is 0 or more than 4096,
 * or when an allocation fails: then do not return 0. */
uint8_t *charttable_tile_pixels(charttable_tile_image *out, uint32_t w,
                                uint32_t h);

/* ---- images ------------------------------------------------------------- */

/* An image, a sprite sheet, or a glyph sheet has at most 16,384 pixels on a
 * side and 67,108,864 pixels in all. An index JSON has at most 16 MiB, and a
 * PNG or a file of glyphs 32 MiB. Over a limit, a call gives
 * CHARTTABLE_ERR_ARG and reads nothing. */

/* The style's sprite sheet: MapLibre sprite index JSON + its PNG. Replaces
 * any sheet already loaded, along with runtime images added before it. */
int charttable_set_sprite(charttable *, const char *index_json,
                          size_t json_len, const uint8_t *png, size_t png_len);

/* One more sheet of the style's sprite array ("sprite": [{"id", "url"}]),
 * besides the default sheet. The style names its images "ID:NAME"; a bare
 * name is an image of the default sheet. Load the default sheet first:
 * charttable_set_sprite replaces the whole atlas. */
int charttable_add_sprite_sheet(charttable *, const char *id,
                                const char *index_json, size_t json_len,
                                const uint8_t *png, size_t png_len);

/* A host-baked SDF glyph sheet: an RGBA atlas plus an index naming each
 * glyph's UVs and its metrics in EM units:
 *
 *   {"em_px": 32, "pad": 6,
 *    "glyphs": {"65": [u0, v0, u1, v1, off_x, off_y, w, h, advance]}}
 *
 * For a host whose text engine bakes its own atlas (tile57_bake_glyph_sdf
 * emits exactly this), so it need not also produce fontnik PBFs. */
int charttable_set_glyph_sheet(charttable *, const char *index_json, size_t json_len,
                               const uint8_t *rgba, uint32_t w, uint32_t h);

/* One fontnik glyph-PBF range into the SDF text atlas. */
int charttable_add_glyphs(charttable *, const uint8_t *pbf, size_t len);

void charttable_set_missing_image_callback(charttable *,
                                           charttable_missing_image_fn cb,
                                           void *user);

/* Straight-alpha RGBA8, w*h*4 bytes, copied before this returns. Works with
 * or without a style sprite. */
int charttable_add_image(charttable *, const char *name, const uint8_t *rgba,
                         uint32_t w, uint32_t h, float pixel_ratio);
void charttable_remove_image(charttable *, const char *name);

/* ---- camera ------------------------------------------------------------- */

void charttable_set_view(charttable *, const charttable_view *);
void charttable_get_view(charttable *, charttable_view *);

/* The same, with the compass direction that is up: 0 has north at the top, and
 * 90 has east there, as `bearing` in the style spec. The direction is from
 * TRUE north, and not from magnetic north. A value that is not a
 * finite number gives CHARTTABLE_ERR_ARG and moves nothing. */
int charttable_set_view_up(charttable *, double lon, double lat, double zoom,
                           double up_deg);
/* The compass direction that is up, from 0 to 360, also after
 * charttable_set_view. */
double charttable_get_view_up(charttable *);

void charttable_pan(charttable *, float dx_pt, float dy_pt);
void charttable_zoom_at(charttable *, double dzoom, float x_pt, float y_pt);

/* Zoom about a screen point, EASED over the next frames, with the world point
 * under the cursor held fixed the whole way. What a wheel, pinch or zoom
 * button should call; _zoom_at is the instant form. */
void charttable_zoom_toward(charttable *, double dzoom, float x_pt, float y_pt);

/* Start a fling at vx, vy LOGICAL POINTS PER SECOND; (0,0) stops one. It
 * decays inside charttable_tick and keeps needs_redraw true until it
 * settles. */
void charttable_fling(charttable *, double vx, double vy);
void charttable_screen_to_geo(charttable *, float x_pt, float y_pt,
                              double *lon, double *lat);
void charttable_geo_to_screen(charttable *, double lon, double lat,
                              float *x_pt, float *y_pt);

/* ---- the frame loop ----------------------------------------------------- */

/* Advance animation and tile loading. `dt_ms` is the host's elapsed time. */
int charttable_tick(charttable *, double dt_ms);

/* Is there a FRAME TO DRAW? 1 while tiles load, an animation
 * runs, or a rebuild is due, and when the camera moved since the last frame
 * reached the screen. Panning or zooming inside the built coverage rebuilds nothing
 * and is still damage, because the matrix changed. */
int charttable_needs_redraw(charttable *);

/* Honest completeness: every tile this view asked for has an answer, the
 * scene covers the view, and nothing is animating. Not "the style loaded",
 * and deliberately NOT the negation of needs_redraw: a camera that moved but
 * whose tiles are all resident is COMPLETE, it just owes a frame. */
int charttable_idle(charttable *);

/* Tiles this view is still waiting on, for a progress readout. */
uint32_t charttable_pending_tiles(charttable *);

/* Tiles of this view that failed: the host answered with an error, or the
 * bytes are no tile. The map draws nothing there, only the background of the
 * style, so a hole can look like open water. Tell the user when this is not 0.
 * A tile that does not exist (CHARTTABLE_RESOURCE_EMPTY) does not count. */
uint32_t charttable_failed_tiles(charttable *);

/* ---- query --------------------------------------------------------------- */

/* What the style draws at lon/lat and `zoom`, with no surface: a JSON array
 * of hits in drawing order. Each hit is an object with "layer", "type",
 * "index" (in the style), "source-layer", "id" (null when the feature has
 * none), "kind" ("point", "line" or "polygon"), "properties" (the feature's
 * tile properties) and "values" (the evaluated icon-image, icon-rotate,
 * icon-size, text-field, text-color, text-size, symbol-sort-key, line-color,
 * line-width, line-dasharray, line-pattern, line-sort-key, circle-color,
 * circle-opacity, circle-radius, circle-sort-key, fill-color, fill-opacity,
 * fill-pattern and fill-sort-key that apply to the layer type). A color is
 * "#rrggbb", or "#rrggbbaa" when it is not opaque.
 *
 * A fill layer hits when a polygon contains the point. A line layer, a circle
 * layer, and a symbol layer hit when their geometry is within `tolerance_px`
 * (px at the query zoom). The layer minzoom/maxzoom, filter and visibility apply.
 * Expressions see the fractional zoom; tiles come from floor(zoom), clamped
 * into each source's zoom band. There is no symbol placement and no
 * collision: a label the renderer hides is still a hit.
 *
 * `layers` limits the query to `layer_count` layer ids; NULL means every
 * layer. Tiles that are not resident are read on the calling thread. A tile
 * that the host supplies is asked for instead, and a query after the answer
 * has its hits.
 *
 * Returns the hit count (0 or more), or a negative CHARTTABLE_ERR_*.
 * *out_json is BORROWED and stays valid until the next charttable_query on
 * this handle or charttable_close. *out_len (optional) is its length without
 * the NUL. */
int charttable_query(charttable *, double lon, double lat, double zoom,
                     double tolerance_px, const char *const *layers,
                     size_t layer_count, const char **out_json,
                     size_t *out_len);

/* Draw into the attached surface. Returns 1 if it drew, 0 if there was
 * nothing to draw, negative on error. With CHARTTABLE_NATIVE_GLES_CONTEXT it
 * draws into the framebuffer bound for drawing, at the size of the last
 * charttable_resize times the pixel density. */
int charttable_render(charttable *);

/* OpenGL ES only. Clear `target` to the style's background and draw a frame
 * into it. The size of the target becomes the size of the frame in pixels, so
 * a resized framebuffer needs only a new target; call charttable_resize too,
 * for the viewport in points. Returns 1 if it drew, CHARTTABLE_ERR_UNSUPPORTED
 * on another backend or kind, other negative values on error. */
int charttable_render_gles(charttable *, const charttable_gles_target *target);

/* Render offscreen and copy RGBA8 (top-down, w*h*4) into dst. w and h are the
 * size of the surface in pixels. It draws the scene that is ready: tick until
 * charttable_idle returns 1 first. With no scene yet, it waits for the first
 * one, which can have the background alone. */
int charttable_snapshot_rgba(charttable *, uint8_t *dst, size_t len);

#ifdef __cplusplus
}
#endif

#endif /* CHARTTABLE_H */
