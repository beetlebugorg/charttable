# Use the C API from another language

You can call charttable from each language that can call C. This guide draws the picture of [Getting started](../getting-started.md) from Python, and shows the parts that are different in C++, Go, and Rust. Do Getting started first: it shows that the library and the GPU driver work.

There is no binding to install. You declare the functions that you use, from the header of the library that you link.

## What to know in each language

- **The status is a number.** The library has no error text. Put the name of the call into your own message, and look up the number in [Errors](../c-api.md#errors). Test for `rc < 0`, because some functions give a positive value.
- **The callback for tiles runs inside `charttable_tick`,** on the thread that calls it. No lock is held, so the callback can answer at once.
- **The callback must return.** Catch each exception or panic in it, and answer with `CHARTTABLE_RESOURCE_FAILED`. The function and its `user` pointer must live until `charttable_close` returns ([Callbacks](../c-api.md#callbacks)).
- **Copy a text that the library gives.** It is valid until the next call of the same function on the map.
- **A struct has no size field.** Declare each field in the order and with the type of the header, and check your declarations when you change the version of the library.

## Python

The module `ctypes` of Python is sufficient. Save this program as `first.py` in the checkout:

```python
"""first.py: draw a first map from a style and one tile."""
import ctypes as C
import sys
import time

SIDE = 512
STYLE = b"""{"version": 8,
 "sources": {"demo": {"type": "vector", "maxzoom": 4,
   "tiles": ["host://demo/{z}/{x}/{y}"]}},
 "layers": [
  {"id": "sea", "type": "background",
   "paint": {"background-color": "#a8c8dc"}},
  {"id": "land", "type": "fill", "source": "demo", "source-layer": "land",
   "paint": {"fill-color": "#e8dcb0"}}]}"""
TILE = bytes.fromhex("1a2178020a046c616e64121418032210"
                     "09801080101a802000008020ff1f000f288020")


class View(C.Structure):
    _fields_ = [("lon", C.c_double), ("lat", C.c_double),
                ("zoom", C.c_double), ("bearing_deg", C.c_double)]


TILE_FN = C.CFUNCTYPE(None, C.c_uint64, C.c_char_p,
                      C.c_uint32, C.c_uint32, C.c_uint32, C.c_void_p)

lib = C.CDLL(sys.argv[1])


def declare(name, result, *args):
    f = getattr(lib, "charttable_" + name)
    f.restype, f.argtypes = result, args
    return f


MAP = C.c_void_p
open_map = declare("open", MAP, C.c_void_p)
close = declare("close", None, MAP)
attach = declare("attach_surface", C.c_int, MAP, C.c_int, C.c_void_p, C.c_uint32, C.c_uint32)
set_style = declare("set_style_json", C.c_int, MAP, C.c_char_p, C.c_size_t)
diagnostics = declare("style_diagnostics", C.c_char_p, MAP, C.c_void_p)
set_provider = declare("set_resource_provider", None, MAP, TILE_FN, C.c_void_p)
add_source = declare("add_source_provided", C.c_int, MAP, C.c_char_p)
respond = declare("resource_respond", None, MAP, C.c_uint64, C.c_char_p, C.c_size_t, C.c_int)
set_view = declare("set_view", None, MAP, C.POINTER(View))
tick = declare("tick", C.c_int, MAP, C.c_double)
idle = declare("idle", C.c_int, MAP)
snapshot = declare("snapshot_rgba", C.c_int, MAP, C.c_void_p, C.c_size_t)


def check(what, status):
    if status < 0:
        sys.exit(f"{what}: error {status}")


ct = open_map(None)
if not ct:
    sys.exit("open failed")
check("attach", attach(ct, 0, None, SIDE, SIDE))  # CHARTTABLE_NATIVE_NONE
check("style", set_style(ct, STYLE, len(STYLE)))
print(diagnostics(ct, None).decode(), end="", file=sys.stderr)


@TILE_FN
def give_tile(request, source, z, x, y, user):
    respond(ct, request, TILE, len(TILE), 0)  # CHARTTABLE_RESOURCE_OK


set_provider(ct, give_tile, None)
check("source", add_source(ct, b"demo"))
set_view(ct, View(-90, 66.5, 1, 0))

for _ in range(10000):
    if idle(ct):
        break
    check("tick", tick(ct, 16))
    time.sleep(0.001)
else:
    sys.exit("a tile has no answer")

rgba = C.create_string_buffer(SIDE * SIDE * 4)
check("snapshot", snapshot(ct, rgba, len(rgba)))
close(ct)

pixels = bytearray(SIDE * SIDE * 3)
for channel in range(3):
    pixels[channel::3] = rgba.raw[channel::4]
with open("first.ppm", "wb") as f:
    f.write(b"P6\n%d %d\n255\n" % (SIDE, SIDE) + pixels)
print("corner #" + pixels[:3].hex())
```

Give it the path of the shared library. On macOS, the name ends with `.dylib`:

```console
$ python3 first.py zig-out/lib/libcharttable.so
corner #a8c8dc
```

Two mistakes are easy to make with `ctypes`:

- **Declare `restype` and `argtypes` of each function.** With no `restype`, Python reads the handle as an `int` of 32 bits, and the next call ends the process.
- **Keep a name for the callback.** `set_provider(ct, TILE_FN(give), None)` keeps no reference to the new object. Python frees it, and the map calls freed memory. The decorator in the program keeps the name `give_tile`.

An exception in the callback does not stop the program. Python prints it and returns, and the tile has no answer.

## C++

Include the header as it is: it has `extern "C"`. A lambda with no capture can be the callback. `noexcept` stops the program at an exception that you did not catch, before it reaches the library:

```cpp
charttable_set_resource_provider(
    map,
    [](uint64_t id, const char *, uint32_t, uint32_t, uint32_t, void *user) noexcept {
        charttable_resource_respond(static_cast<charttable *>(user), id, tile,
                                    sizeof tile, CHARTTABLE_RESOURCE_OK);
    },
    map);
```

`first.c` is not C++: `malloc` needs a cast there, and the initializer `{ .lon = -90 }` needs C++20.

## Go

Use cgo. The exported function has no `const` in Go, so declare it with no `const` in the comment too, and convert it to the type of the header:

```go
/*
#cgo LDFLAGS: -lcharttable
#include <charttable.h>
void giveTile(uint64_t, char *, uint32_t, uint32_t, uint32_t, void *);
*/
import "C"

//export giveTile
func giveTile(id C.uint64_t, source *C.char, z, x, y C.uint32_t, user unsafe.Pointer) {
	C.charttable_resource_respond((*C.charttable)(user), id,
		(*C.uint8_t)(&tile[0]), C.size_t(len(tile)), C.CHARTTABLE_RESOURCE_OK)
}
```

The map is memory of C, so it can be the `user` pointer:

```go
C.charttable_set_resource_provider(ct, C.charttable_resource_fn(C.giveTile), unsafe.Pointer(ct))
```

For a Go value, use `cgo.Handle` of the package `runtime/cgo`, because C must not keep a pointer to memory of Go.

A goroutine can move to another thread between two calls. Call `runtime.LockOSThread` before `charttable_attach_surface`, and draw from the same goroutine. Build in the checkout with the paths of the library:

```sh
export CGO_CFLAGS="-I$PWD/include"
export CGO_LDFLAGS="-L$PWD/zig-out/lib -Wl,-rpath,$PWD/zig-out/lib"
go build first.go
```

## Rust

Declare the functions in an `extern "C"` block. This form is for the edition 2024 of Rust:

```rust
use std::ffi::{c_char, c_int, c_void};

#[repr(C)]
struct Charttable { _opaque: [u8; 0] }

type TileFn = extern "C" fn(u64, *const c_char, u32, u32, u32, *mut c_void);

#[link(name = "charttable")]
unsafe extern "C" {
    fn charttable_set_resource_provider(ct: *mut Charttable, cb: Option<TileFn>, user: *mut c_void);
    fn charttable_resource_respond(ct: *mut Charttable, id: u64, bytes: *const u8, len: usize, status: c_int);
}

extern "C" fn give_tile(id: u64, _source: *const c_char, _z: u32, _x: u32, _y: u32, user: *mut c_void) {
    unsafe { charttable_resource_respond(user.cast(), id, TILE.as_ptr(), TILE.len(), 0) }
}
```

Set it with the map as the `user` pointer:

```rust
charttable_set_resource_provider(ct, Some(give_tile), ct.cast());
```

- **A struct needs `#[repr(C)]`.** Without it, Rust can change the order of the fields.
- **A panic in `give_tile` ends the process.** Rust does not let it go into C. Use `std::panic::catch_unwind` in the callback to answer with `CHARTTABLE_RESOURCE_FAILED` instead.
- **A Rust string has no zero at its end.** Use a literal such as `c"demo"`, or `CString`, for a name. `charttable_set_style_json` has a length, so a `&str` works there.

Build with the paths of the library:

```sh
rustc --edition 2024 first.rs -L zig-out/lib -C link-arg=-Wl,-rpath,"$PWD/zig-out/lib"
```
