//! Renderer backend selector. Every backend implements the same `Gpu` API
//! behind this file, so the rest of the library imports `gpu` and never names
//! a backend:
//!   * Apple (macOS / iOS / visionOS) -> gpu_metal.zig (direct Metal)
//!   * Windows                        -> gpu_d3d12.zig (Direct3D 12)
//!   * Linux / Android                -> gpu_vk.zig (raw Vulkan)
//!   * freestanding / wasi            -> gpu_none.zig (stub)
//!   * `-Dgpu=gles`, off Apple        -> gpu_gles.zig (OpenGL ES 3.0)
//! The target OS decides, except on Windows, where `-Dgpu=vk` selects the
//! Vulkan backend instead (it carries a win32 surface path), and wherever
//! `-Dgpu=gles` selects the OpenGL ES backend. All backends
//! expose: Gpu (+ its Scene/SceneData), Uniforms, Options, NativeKind, Color.
const builtin = @import("builtin");
const ct_build = @import("ct_build");

const impl = if (ct_build.gpu_gles)
    @import("gpu_gles.zig")
else if (builtin.os.tag == .windows and ct_build.gpu_d3d12)
    @import("gpu_d3d12.zig")
else switch (builtin.os.tag) {
    .macos, .ios, .visionos => @import("gpu_metal.zig"),
    // gpu_none.zig stays for a target with neither (a pure wasm or freestanding
    // build); everything with a window system draws with Vulkan.
    .freestanding, .wasi => @import("gpu_none.zig"),
    else => @import("gpu_vk.zig"),
};

pub const Gpu = impl.Gpu;
pub const Uniforms = impl.Uniforms;
pub const Options = impl.Options;
pub const NativeKind = impl.NativeKind;
pub const Color = impl.Color;
/// Whether the selected backend draws at all. False only for gpu_none.zig.
pub const renders = impl.renders;
/// The OpenGL ES backend's own names (GlesContext, TestHost), in a build
/// with `-Dgpu=gles` only.
pub const gles = if (ct_build.gpu_gles) impl else void;
/// A frame that another renderer of the process samples with no copy. `void`
/// for a backend without `Gpu.createShared`.
pub const SharedTexture = if (@hasDecl(impl, "SharedTexture")) impl.SharedTexture else void;
pub const SharedHandle = @import("shared.zig").SharedHandle;

test {
    _ = impl;
}
