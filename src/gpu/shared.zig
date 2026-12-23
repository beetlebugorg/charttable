//! What another renderer in the same process needs to sample a frame of this
//! one with no copy (`Gpu.createShared`). The layout is a C struct, so a host
//! can hand it on through a C API.

pub const SharedHandle = extern struct {
    kind: Kind,
    width: u32,
    height: u32,
    /// Metal: an id<MTLTexture>, BGRA8Unorm, of the default device. It holds
    /// one reference.
    metal: ?*anyopaque = null,
    /// Vulkan: an OPAQUE_FD handle of the memory of a VkImage, which the
    /// holder of this struct closes. The image has the type 2D, one mip level,
    /// one layer, one sample, optimal tiling, the format R8G8B8A8_UNORM, and
    /// the usage color attachment, sampled, and transfer source. An importer
    /// must create its image with the same values.
    fd: c_int = -1,
    /// `memoryTypeIndex` and `allocationSize` of the allocation.
    memory_type: u32 = 0,
    size: u64 = 0,
    /// 1 when the allocation is a dedicated one for the image.
    dedicated: u32 = 0,
    /// `deviceUUID` and `driverUUID` of VkPhysicalDeviceIDProperties. Only the
    /// same GPU with the same driver can read the memory.
    device: [16]u8 = @splat(0),
    driver: [16]u8 = @splat(0),

    pub const Kind = enum(c_int) { metal = 1, vulkan = 2 };
};
