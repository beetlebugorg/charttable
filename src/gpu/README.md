# gpu: the backends

This folder draws a scene. Each backend has a type `Gpu`, and `gpu.zig` chooses one at compile time.

| File | API | Used for |
|---|---|---|
| `gpu_metal.zig`, `metal_shim.m`, `metal_shim.h`, `c_metal.zig` | Metal | macOS, iOS, visionOS |
| `gpu_d3d12.zig`, `c_d3d12.zig` | D3D12 | Windows |
| `gpu_vk.zig`, `c_vk.zig` | Vulkan | Linux, Android, and Windows with `-Dgpu=vk` |
| `gpu_gles.zig` | OpenGL ES 3.0 | each target that is not from Apple, with `-Dgpu=gles` |
| `gpu_none.zig` | none | a target with no GPU API, such as wasm. Each call fails. |

## Read in this order

1. `gpu.zig`: the choice.
2. [src/scene/](../scene/README.md): what a backend gets.
3. One backend. `init` opens the device, `makeScene` copies a scene into buffers, `adoptScene` puts it in use, `updatePaint` writes the colors, and `renderWindow` and `renderOffscreen` draw.
4. The shaders of that backend, in [shaders/](../../shaders/). `metal.metal` is the reference for the others.

## Rules

- Each backend draws the same picture. A change of one is a change of all of them and of their shaders.
- `makeScene` can run on another thread than the drawing.
- Do not allocate memory for the draw calls in a frame: `makeScene` makes their space.
- The library does not link the Vulkan loader. The D3D12 and OpenGL ES backends load their functions by name.
- `gpu_gles.zig` restores each GL state that it changes, because the context belongs to the host.
- `metal_shim.m` compiles without ARC. Release each object that you retain.
- After a change of a shader of Vulkan, compile it by hand and commit the `.spv` file ([shaders/vk/README.md](../../shaders/vk/README.md)).

## Tests

The tests open a real device with no window, and skip when there is none. A build tests one backend only. CI runs the tests of Vulkan and of OpenGL ES, and only builds Metal and D3D12. Test a change of the drawing in a real window too. A snapshot has the background color of the style only after the map decoded a vector tile ([issue 14](https://github.com/beetlebugorg/charttable/issues/14)).
