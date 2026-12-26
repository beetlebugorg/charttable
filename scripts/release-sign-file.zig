//! The signature of one file of a release, on the machine of the owner.
//!
//!   zig run scripts/release-sign-file.zig -- FILE < KEY
//!
//! It reads the secret key (the seed, 64 hex digits) from the standard
//! input, writes FILE.sig, the Ed25519 signature of the bytes of FILE in
//! hex, and prints the public key. scripts/release-sign.tcl uses it for
//! SHA256SUMS. The public key must be the one of scripts/release-key.txt,
//! or scripts/release-verify.zig refuses the signature.
//!
//! Exit status: 0 on success, 1 on an error, 2 on a wrong call.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Io = std.Io;
const Ed25519 = std.crypto.sign.Ed25519;

pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(a);
    var out_buf: [4096]u8 = undefined;
    var out_w = Io.File.stdout().writer(io, &out_buf);
    const out = &out_w.interface;
    defer out.flush() catch {};
    if (args.len != 2) {
        var err_buf: [256]u8 = undefined;
        var err_w = Io.File.stderr().writer(io, &err_buf);
        try err_w.interface.writeAll("usage: release-sign-file FILE < KEY\n");
        try err_w.interface.flush();
        std.process.exit(2);
    }
    var in_buf: [256]u8 = undefined;
    var in_r = Io.File.stdin().reader(io, &in_buf);
    const line = (try in_r.interface.takeDelimiter('\n')) orelse "";
    const kp = try keyOf(line);
    const bytes = try Io.Dir.cwd().readFileAlloc(io, args[1], a, .limited(256 << 20));
    const sig = try kp.sign(bytes, null);
    const sig_hex = std.fmt.bytesToHex(sig.toBytes(), .lower);
    const sig_path = try std.fmt.allocPrint(a, "{s}.sig", .{args[1]});
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = sig_path, .data = &sig_hex });
    try out.print("release-sign-file: {s}, key {s}\n", .{ sig_path, std.fmt.bytesToHex(kp.public_key.toBytes(), .lower) });
}

/// The key pair of a secret key: the seed in 64 hex digits.
fn keyOf(text: []const u8) !Ed25519.KeyPair {
    const secret_hex = std.mem.trim(u8, text, " \t\r\n");
    var seed: [Ed25519.KeyPair.seed_length]u8 = undefined;
    if (secret_hex.len != 2 * seed.len) return error.BadKey;
    _ = try std.fmt.hexToBytes(&seed, secret_hex);
    return Ed25519.KeyPair.generateDeterministic(seed);
}
