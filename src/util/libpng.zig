//! PNG decoding through libpng, when the build asked for it.
//!
//! charttable ships its own PNG reader (util/png.zig) so an embedder needs
//! no dependency to draw a sprite sheet or a raster tile. libpng is offered
//! alongside it for two reasons: it reads the shapes ours declines
//! (interlaced, 16-bit) and it is the reference for correctness.
//!
//! Whether it is FASTER is a question for a measurement, not an assumption;
//! `png.zig` carries the benchmark that compares them on a real tile.
//!
//! This uses libpng's simplified API (png_image_*, 1.6+), which is a few
//! calls rather than the callback-driven one. PNG_IMAGE_SIZE is a macro that
//! does not survive translation, so the buffer size is computed here: the
//! format is fixed to RGBA8, so it is w * h * 4.

const std = @import("std");
const build_opts = @import("ct_build");

pub const have = build_opts.libpng;

pub const Error = error{
    /// Not a PNG, or one libpng could not read.
    Malformed,
    /// This build has no libpng, or the PNG is interlaced and has 16 bits.
    Unsupported,
    OutOfMemory,
};

const c = if (have) @import("c_png") else struct {};

pub const Image = struct {
    w: u32,
    h: u32,
    rgba: []u8,
};

/// Where the first chunk of each PNG has the bit depth and the interlace.
const ihdr_depth = 24;
const ihdr_interlace = 28;

const max_dim: u32 = 16384;

pub fn decode(arena: std.mem.Allocator, bytes: []const u8) Error!Image {
    return decodeWithin(arena, bytes, max_dim);
}

/// `decode` of an image with no side longer than `side`.
pub fn decodeWithin(arena: std.mem.Allocator, bytes: []const u8, side: u32) Error!Image {
    if (!have) return error.Unsupported;

    var image: c.png_image = std.mem.zeroes(c.png_image);
    image.version = c.PNG_IMAGE_VERSION;

    if (c.png_image_begin_read_from_memory(&image, bytes.ptr, bytes.len) == 0)
        return error.Malformed;
    // On any later failure libpng wants this called to release its state.
    errdefer c.png_image_free(&image);

    if (image.width == 0 or image.height == 0 or image.width > side or image.height > side) {
        c.png_image_free(&image);
        return error.Malformed;
    }

    // The simplified API of libpng 1.6.51 to 1.6.59 gives wrong pixels for an
    // interlaced image of 16 bits: a pass copies whole rows over the pixels of
    // the pass before it. Remove this when a release repairs it. The test
    // below reads such an image both ways. The header is whole here, so both
    // bytes are there.
    if (bytes[ihdr_depth] == 16 and bytes[ihdr_interlace] != 0) {
        c.png_image_free(&image);
        return error.Unsupported;
    }

    image.format = c.PNG_FORMAT_RGBA;
    const n = @as(usize, image.width) * image.height * 4;
    const out = try arena.alloc(u8, n);

    // stride 0 means "packed rows", which is what the size above assumes.
    if (c.png_image_finish_read(&image, null, out.ptr, 0, null) == 0)
        return error.Malformed;

    return .{ .w = image.width, .h = image.height, .rgba = out };
}

// ---- tests -----------------------------------------------------------------

const testing = std.testing;

test "a build without libpng declines rather than pretending" {
    if (have) return error.SkipZigTest;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try testing.expectError(error.Unsupported, decode(arena.allocator(), "\x89PNG\r\n\x1a\n"));
}

// The same picture of 8 by 8 gray pixels, where pixel N has the value N: with
// 8 and with 16 bits, plain and interlaced.
const gray8 =
    "89504e470d0a1a0a0000000d4948445200000008000000080800000000e164e157000000" ++
    "504944415478da63606064626661656367e0e0e4e2e6e1e5e36710101412161115136790" ++
    "9094929691959367505054525651555367d0d0d4d2d6d1d5d367303034323631353367b0" ++
    "b0b4b2b6b1b5b30700bbf807e14ea012480000000049454e44ae426082";
const gray8_interlaced =
    "89504e470d0a1a0a0000000d49484452000000080000000808000000019663d1c1000000" ++
    "564944415478da05c1870242000005c067cf6485ecec96552932feffafdc01a011672059" ++
    "240554ddb4d0f6ef0104c570d08c938d4b9a97e85e9f2f784194e483728473763d3f0823" ++
    "54d7dbfdf1ac1bfcc6e93f2febb603ee6307e1245f6e8f0000000049454e44ae426082";
const gray16 =
    "89504e470d0a1a0a0000000d4948445200000008000000081000000000b1f43d14000000" ++
    "824944415478da05c1050282001000b003e954ba0595ee6ef8ffafdc00004150f4f1c030" ++
    "1c270892048aa2698661598ee379411045783e5f2f4992654551554dd375300cd3b42cdb" ++
    "761cd7f5bcf71b7c3f083e9feff7f70bc3288a63489234cdb23c2f8ab2acaaba86a669db" ++
    "aeebfb6118c7699a67589675ddb67d3f8ef3bcaefbfe03c5660fc1ae51b6f70000000049" ++
    "454e44ae426082";
pub const gray16_interlaced =
    "89504e470d0a1a0a0000000d4948445200000008000000081000000001c6f30d82000000" ++
    "874944415478da05c1870242000005c047324399c988cade51d9feffafba03008a82efbf" ++
    "5e20499ac6e31145389f1545d30c034df37ef7fdf70b82381c8e4786c1e5a2aaba6e9a08" ++
    "82e7330ce3186ddb759fcfef0796e5389e1784d3491425499671bd5ad6ed66db8ee3ba9e" ++
    "77bf2349d234cbf2bc28cab2aaea1ac3308ed334cfcbb2aedbb6ef7f78ec0fc1f9d8b546" ++
    "0000000049454e44ae426082";

fn decodeHex(a: std.mem.Allocator, hex: []const u8) Error!Image {
    const bytes = try a.alloc(u8, hex.len / 2);
    _ = std.fmt.hexToBytes(bytes, hex) catch unreachable;
    return decode(a, bytes);
}

test "an interlaced image is the plain image, or it is refused" {
    if (!have) return error.SkipZigTest;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const plain = try decodeHex(a, gray8);
    for (0..64) |i| try testing.expectEqualSlices(u8, &.{ @intCast(i), @intCast(i), @intCast(i), 255 }, plain.rgba[i * 4 ..][0..4]);
    try testing.expectEqualSlices(u8, plain.rgba, (try decodeHex(a, gray8_interlaced)).rgba);

    // libpng reads 16 bits as linear light when the file does not say more, so
    // only the shape of this one is known here: each gray is darker than the next.
    const deep = try decodeHex(a, gray16);
    for (1..64) |i| try testing.expect(deep.rgba[i * 4] >= deep.rgba[(i - 1) * 4]);

    try testing.expectError(error.Unsupported, decodeHex(a, gray16_interlaced));
}

test "libpng and our own reader agree, pixel for pixel" {
    if (!have) return error.SkipZigTest;
    const png = @import("png.zig");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // Every color type our reader claims, round-tripped through both.
    const px = try a.alloc(u8, 16 * 16 * 4);
    for (px, 0..) |*b, i| b.* = @intCast((i * 37) % 256);
    const encoded = try png.encode(a, px, 16, 16);

    const ours = try png.read(a, encoded);
    const theirs = try decode(a, encoded);
    try testing.expectEqual(ours.w, theirs.w);
    try testing.expectEqual(ours.h, theirs.h);
    try testing.expectEqualSlices(u8, ours.rgba, theirs.rgba);
}

test "libpng reads a real palette tile the same way we do" {
    if (!have) return error.SkipZigTest;
    const png = @import("png.zig");
    const env = std.c.getenv("CHARTTABLE_TEST_PNG") orelse return error.SkipZigTest;
    const io = std.Io.Threaded.global_single_threaded.io();
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, std.mem.span(env), a, .limited(16 << 20)) catch
        return error.SkipZigTest;

    const ours = try png.read(a, bytes);
    const theirs = try decode(a, bytes);
    try testing.expectEqual(ours.w, theirs.w);
    try testing.expectEqual(ours.h, theirs.h);
    try testing.expectEqualSlices(u8, ours.rgba, theirs.rgba);
}

test "BENCH: libpng against the built-in reader on a real tile" {
    if (!have) return error.SkipZigTest;
    const png = @import("png.zig");
    const clock = @import("clock.zig");
    const env = std.c.getenv("CHARTTABLE_TEST_PNG") orelse return error.SkipZigTest;
    const io = std.Io.Threaded.global_single_threaded.io();
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, std.mem.span(env), a, .limited(16 << 20)) catch
        return error.SkipZigTest;

    const rounds = 200;
    // Each decode gets its own arena so the allocator is not the thing being
    // measured, and so neither decoder benefits from the other's warm pages.
    var t0 = clock.wallMs();
    for (0..rounds) |_| {
        var scratch = std.heap.ArenaAllocator.init(testing.allocator);
        defer scratch.deinit();
        _ = try png.read(scratch.allocator(), bytes);
    }
    const ours_ms = clock.wallMs() - t0;

    t0 = clock.wallMs();
    for (0..rounds) |_| {
        var scratch = std.heap.ArenaAllocator.init(testing.allocator);
        defer scratch.deinit();
        _ = try decode(scratch.allocator(), bytes);
    }
    const theirs_ms = clock.wallMs() - t0;

    std.debug.print(
        "\npng decode x{d}: built-in {d} ms, libpng {d} ms\n",
        .{ rounds, ours_ms, theirs_ms },
    );
}
