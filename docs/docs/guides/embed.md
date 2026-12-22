# Draw in a window of your app

This guide puts a map in a window or a view of an application. The app owns the window, the frame clock, and the input. charttable draws into the surface that the app attaches.

An app that has its own OpenGL ES context attaches this context. [Draw in an OpenGL ES context](gles-host.md) is the guide for it.

## The steps of a host

1. Open one map for each view.
2. When the window exists and has a size, attach the surface, set the pixel density, and set the size in points.
3. Set the style, bind the sources, and set the view. These calls also work before the attach.
4. For each frame, call the frame loop.
5. Turn the input into camera calls.
6. When the window changes its size or its density, tell the map.
7. Detach the surface before the window goes away. Close the map at the end.

Call the attach, the render, and the snapshot on the thread that owns the surface.

## Attach a window

[`charttable_attach_surface`](https://beetlebug.org/charttable/reference/charttable_attach_surface/) has a kind and a pointer. The kinds depend on the backend of the library:

| Platform | Kind | The pointer | Backend |
|---|---|---|---|
| macOS, iOS, visionOS | `CHARTTABLE_NATIVE_METAL_LAYER` | A `CAMetalLayer *` | Metal |
| Windows | `CHARTTABLE_NATIVE_WIN32_HWND` | A struct with the instance and the `HWND` | D3D12, Vulkan |
| Windows, XAML | `CHARTTABLE_NATIVE_D3D12_PANEL` | `NULL` | D3D12 |
| Linux, X11 | `CHARTTABLE_NATIVE_X11_WINDOW` | A struct with the display and the window | Vulkan |
| Linux, Wayland | `CHARTTABLE_NATIVE_WAYLAND_SURFACE` | A struct with the display and the surface | Vulkan |
| Android | `CHARTTABLE_NATIVE_ANDROID_WINDOW` | An `ANativeWindow *` | Vulkan |

A value that the backend does not know gives `CHARTTABLE_ERR_UNSUPPORTED`. Vulkan and D3D12 know the window kinds of some other platforms: for these the attach gives `CHARTTABLE_OK` and makes a surface with no window. This comes from the code, not from a run. So use only the kinds of your backend, and test that `charttable_render` gives 1. A size of 0 gives `CHARTTABLE_ERR_ARG`, so do not attach a window that has no size.

The attach has the size in pixels. Then give the density and the size in points, in this order:

```c
int rc = charttable_attach_surface(map, kind, native, w_px, h_px);
if (rc != CHARTTABLE_OK) return rc;
charttable_set_pixel_density(map, density);
charttable_resize(map, w_pt, h_pt);
```

### Structs for Windows, X11, and Wayland

The header does not declare the structs of these kinds. Declare them in your program, with the fields in this order:

```c
typedef struct {
    void *hinstance;
    void *hwnd;
} charttable_win32_window;

typedef struct {
    void *display;        /* Display * */
    unsigned long window; /* Window */
} charttable_x11_window;

typedef struct {
    void *display; /* struct wl_display * */
    void *surface; /* struct wl_surface * */
} charttable_wayland_surface;
```

This function attaches an `HWND`:

```c
int attach(charttable *map, HWND hwnd) {
    RECT r;
    GetClientRect(hwnd, &r);
    float density = GetDpiForWindow(hwnd) / 96.0f;
    uint32_t w = (uint32_t)(r.right - r.left), h = (uint32_t)(r.bottom - r.top);
    charttable_win32_window native = { GetModuleHandle(NULL), hwnd };
    int rc = charttable_attach_surface(map, CHARTTABLE_NATIVE_WIN32_HWND, &native, w, h);
    if (rc != CHARTTABLE_OK) return rc;
    charttable_set_pixel_density(map, density);
    return charttable_resize(map, (uint32_t)(w / density), (uint32_t)(h / density));
}
```

For a XAML panel, attach with `CHARTTABLE_NATIVE_D3D12_PANEL` and give the swapchain of [`charttable_d3d12_swapchain`](https://beetlebug.org/charttable/reference/charttable_d3d12_swapchain/) to the panel. Release your reference to it before you detach.

## Draw a frame

```c
charttable_tick(map, elapsed_ms);
if (charttable_needs_redraw(map)) charttable_render(map);
```

Call this from the frame clock of the platform. Call it also while tiles are on their way and there is no input, because the tick collects the tiles. `charttable_render` gives 1 when it drew. When it gives 0, there was no frame to draw into: try again at the next frame. [Frames and the camera](../concepts/frames.md) explains the loop, and when the app can stop the clock.

## Turn input into camera calls

Positions and distances are in points, from the top left of the view.

| Input | Call |
|---|---|
| Drag | `charttable_pan(map, dx, dy)`: the map follows the pointer. |
| End of a fast drag | `charttable_fling(map, vx, vy)`, in points for each second. `charttable_fling(map, 0, 0)` stops it at the next touch. |
| Wheel, zoom button | `charttable_zoom_toward(map, levels, x, y)`: the zoom has an ease, and the point below the pointer stays in place. |
| Pinch | `charttable_zoom_at(map, levels, x, y)`: at once, so the map follows the fingers. |
| Click | [`charttable_screen_to_geo`](https://beetlebug.org/charttable/reference/charttable_screen_to_geo/), then [`charttable_query`](https://beetlebug.org/charttable/reference/charttable_query/) at this position. |

This function prints the features below a click:

```c
void click(charttable *map, float x, float y) {
    charttable_view view;
    double lon, lat;
    const char *json;
    charttable_get_view(map, &view);
    charttable_screen_to_geo(map, x, y, &lon, &lat);
    if (charttable_query(map, lon, lat, view.zoom, 6, NULL, 0, &json, NULL) > 0) puts(json);
}
```

## Change the size, and leave

- **The window has a new size.** Call `charttable_resize` with the size in points. For a minimized window with the size 0, the call gives `CHARTTABLE_ERR_ARG` and changes nothing.
- **The window moves to a display with another density.** Call `charttable_set_pixel_density`, then `charttable_resize`, then `charttable_render`. A new density alone does not make `charttable_needs_redraw` give 1.
- **The window goes away, and the map stays.** Call `charttable_detach_surface` before you destroy the window. On Android, do this when the system destroys the surface. The style, the tiles, and the camera stay in the map. Attach the next window when it exists.
- **The view ends.** Stop the frame clock, then call `charttable_close`. No other thread can use the map during this call or after it.

## A full program for macOS

This program shows a map in a window, with drag and scroll. It has the arguments of [the C program](c-program.md). `window.m`:

```objc
/* window.m: a map in a window on macOS. */
#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>
#include <charttable.h>

@interface MapView : NSView
@end

@implementation MapView {
    charttable *_map;
    NSTimer *_timer;
    double _last;
}

- (instancetype)initWithFrame:(NSRect)frame map:(charttable *)map {
    if ((self = [super initWithFrame:frame])) {
        _map = map;
        self.wantsLayer = YES;
    }
    return self;
}

- (CALayer *)makeBackingLayer { return [CAMetalLayer layer]; }

/* The API has the origin at the top left. */
- (BOOL)isFlipped { return YES; }

- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    [_timer invalidate];
    _timer = nil;
    if (!self.window) {
        charttable_detach_surface(_map);
        return;
    }
    CGFloat scale = self.window.backingScaleFactor;
    NSSize size = self.bounds.size;
    self.layer.contentsScale = scale;
    int rc = charttable_attach_surface(_map, CHARTTABLE_NATIVE_METAL_LAYER,
                                       (__bridge void *)self.layer,
                                       (uint32_t)(size.width * scale),
                                       (uint32_t)(size.height * scale));
    if (rc != CHARTTABLE_OK) {
        NSLog(@"attach: error %d", rc);
        return;
    }
    charttable_set_pixel_density(_map, (float)scale);
    charttable_resize(_map, (uint32_t)size.width, (uint32_t)size.height);

    _last = CACurrentMediaTime();
    __weak MapView *view = self;
    _timer = [NSTimer timerWithTimeInterval:1.0 / 60 repeats:YES
                                      block:^(NSTimer *t) { (void)t; [view frameStep]; }];
    [NSRunLoop.mainRunLoop addTimer:_timer forMode:NSRunLoopCommonModes];
}

/* One frame: the time goes in as milliseconds. */
- (void)frameStep {
    double now = CACurrentMediaTime();
    charttable_tick(_map, (now - _last) * 1000);
    _last = now;
    if (charttable_needs_redraw(_map)) charttable_render(_map);
}

- (void)setFrameSize:(NSSize)size {
    [super setFrameSize:size];
    charttable_resize(_map, (uint32_t)size.width, (uint32_t)size.height);
}

/* The window moved to a display with a different density. */
- (void)viewDidChangeBackingProperties {
    [super viewDidChangeBackingProperties];
    if (!self.window) return;
    self.layer.contentsScale = self.window.backingScaleFactor;
    charttable_set_pixel_density(_map, (float)self.window.backingScaleFactor);
    charttable_resize(_map, (uint32_t)self.bounds.size.width,
                      (uint32_t)self.bounds.size.height);
    charttable_render(_map);
}

- (void)mouseDragged:(NSEvent *)e {
    charttable_pan(_map, (float)e.deltaX, (float)e.deltaY);
}

- (void)scrollWheel:(NSEvent *)e {
    NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
    double step = e.hasPreciseScrollingDeltas ? 0.01 : 0.25;
    charttable_zoom_toward(_map, e.scrollingDeltaY * step, (float)p.x, (float)p.y);
}
@end

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc != 7) {
            fprintf(stderr, "usage: window STYLE SOURCE PMTILES LON LAT ZOOM\n");
            return 2;
        }
        NSData *style = [NSData dataWithContentsOfFile:@(argv[1])];
        charttable *map = charttable_open(NULL);
        if (!style || !map) return 1;
        if (charttable_set_style_json(map, style.bytes, style.length) != CHARTTABLE_OK) return 1;
        if (charttable_add_source_pmtiles(map, argv[2], argv[3]) != CHARTTABLE_OK) return 1;
        charttable_view view = { .lon = atof(argv[4]), .lat = atof(argv[5]),
                                 .zoom = atof(argv[6]) };
        charttable_set_view(map, &view);

        NSApplication *app = NSApplication.sharedApplication;
        app.activationPolicy = NSApplicationActivationPolicyRegular;
        NSRect frame = NSMakeRect(0, 0, 800, 600);
        NSWindow *window = [[NSWindow alloc]
            initWithContentRect:frame
                      styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                                NSWindowStyleMaskResizable
                        backing:NSBackingStoreBuffered
                          defer:NO];
        window.title = @"charttable";
        window.contentView = [[MapView alloc] initWithFrame:frame map:map];
        [window makeKeyAndOrderFront:nil];
        [app run];
    }
    return 0;
}
```

Compile it in a checkout of charttable, after `zig build shared`:

```sh
clang -fobjc-arc -I include window.m -L zig-out/lib -lcharttable \
    -Wl,-rpath,"$PWD/zig-out/lib" -framework Cocoa -framework QuartzCore -o window
./window chart-day-style.json chart US5MD1MC.pmtiles -76.48 38.974 14
```

The view turns its y axis with `isFlipped`, because the API has the origin at the top left. The program ends with the app, so it does not close the map.

The repository has a larger example, [`examples/macos/main.m`](https://github.com/beetlebugorg/charttable/blob/main/examples/macos/main.m), which `zig build example` compiles.

## Ship the app

- Put the shared library in the app, or link the static one ([Link your program](../installation.md#link-your-program)).
- charttable has the MIT license. Its code and the codecs have more notices: put the text of [`THIRD-PARTY-NOTICES.md`](https://github.com/beetlebugorg/charttable/blob/main/THIRD-PARTY-NOTICES.md) in the app.
- The tiles, the fonts, and the icons of a map have licenses of their own. charttable draws no attribution line, so the app shows it.
