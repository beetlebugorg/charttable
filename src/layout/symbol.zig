//! Symbol layout: icons and text into the scene's Quad stream. Anchors are
//! tile-local world positions; corner offsets are reference px added after
//! projection, so a symbol holds its screen size while its anchor rides the
//! map (the scene contract in scene/types.zig). Rotation is baked into the
//! offsets; map-aligned symbols additionally set the map_align flag so a
//! turning view rotates them.
//!
//! Text shaping here is the chart subset: runs of glyphs from a fontnik SDF
//! atlas (EM 24 px), scaled to text-size, wrapped at spaces against
//! text-max-width, anchored per the spec's text-anchor vocabulary, offset in
//! em units. Vertical text and BiDi are later work.
//!
//! `placeAlongLine` is the spec's symbol-placement "line"/"line-center": the
//! arc-length walk ports tile57 scene/linestyle.zig (lsPointAndTangent /
//! drawComplexRun's period loop), including its half-open tile ownership rule
//! — an anchor in the buffer overhang belongs to exactly one tile, or every
//! seam draws the symbol twice.

const std = @import("std");
const types = @import("../scene/types.zig");
const sprites = @import("../symbol/sprite.zig");
const glyphs = @import("../symbol/glyphs.zig");
const mvt = @import("../source/mvt.zig");

/// Fontnik rasterization EM in atlas pixels (tile57 bakes at 24).
pub const glyph_em_px: f32 = 24.0;

pub const Anchor = enum {
    center,
    left,
    right,
    top,
    bottom,
    top_left,
    top_right,
    bottom_left,
    bottom_right,

    pub fn parse(s: []const u8) ?Anchor {
        const table = std.StaticStringMap(Anchor).initComptime(.{
            .{ "center", .center },             .{ "left", .left },
            .{ "right", .right },               .{ "top", .top },
            .{ "bottom", .bottom },             .{ "top-left", .top_left },
            .{ "top-right", .top_right },       .{ "bottom-left", .bottom_left },
            .{ "bottom-right", .bottom_right },
        });
        return table.get(s);
    }
};

pub const Common = struct {
    /// Tile-local world anchor.
    x: f32,
    y: f32,
    /// Rotation baked into the corner offsets, degrees clockwise.
    rotate_deg: f32 = 0,
    /// Offsets stated in the map frame (rotate with the view).
    map_align: bool = false,
    /// Line-following text: let the shader turn the offsets 180° about the
    /// anchor when the run would read into the screen's left half-plane
    /// (the Quad.flip contract in scene/types.zig).
    flip: bool = false,
    /// The run's angle for that test, in /256 turns. Unused when flip is off.
    tangent_q: u8 = 0,
    zmin: u16 = types.ZMIN_ALL,
    zmax: u16 = types.ZMAX_ALL,
    depth: f32 = 0,
};

/// An angle (radians, y-down) as the Quad contract's /256 turns.
pub fn tangentQ(angle_rad: f32) u8 {
    const turns = angle_rad / (2.0 * std.math.pi);
    const wrapped = turns - @floor(turns); // [0, 1)
    return @intFromFloat(@min(255.0, wrapped * 256.0));
}

/// The screen-space box a placement occupies, reference px around the
/// projected anchor — what the collision pass tests.
pub const Box = struct {
    x0: f32,
    y0: f32,
    x1: f32,
    y1: f32,
    /// Spec "cooperative": two boxes that are both not firm may overlap.
    firm: bool = true,
};

/// Spec icon-overlap and text-overlap.
pub const Overlap = enum { never, always, cooperative };

fn rot(deg: f32, ox: f32, oy: f32) [2]f32 {
    if (deg == 0) return .{ ox, oy };
    const r = deg * std.math.pi / 180.0;
    const c = @cos(r);
    const s = @sin(r);
    return .{ c * ox - s * oy, s * ox + c * oy };
}

fn emitQuad(
    gpa: std.mem.Allocator,
    quads: *std.ArrayList(types.Quad),
    common: Common,
    // unrotated corner rect in reference px, y down
    x0: f32,
    y0: f32,
    x1: f32,
    y1: f32,
    uv: [4]f32, // u0 v0 u1 v1
    weight: f32,
) !void {
    const flags: u8 = if (common.map_align) types.Flags.map_align else 0;
    const corners = [4][2]f32{ .{ x0, y0 }, .{ x1, y0 }, .{ x1, y1 }, .{ x0, y1 } };
    const uvs = [4][2]f32{ .{ uv[0], uv[1] }, .{ uv[2], uv[1] }, .{ uv[2], uv[3] }, .{ uv[0], uv[3] } };
    const order = [6]u8{ 0, 1, 2, 0, 2, 3 };
    try quads.ensureUnusedCapacity(gpa, 6);
    for (order) |ci| {
        const o = rot(common.rotate_deg, corners[ci][0], corners[ci][1]);
        quads.appendAssumeCapacity(.{
            .x = common.x,
            .y = common.y,
            .ox = o[0],
            .oy = o[1],
            .u = uvs[ci][0],
            .v = uvs[ci][1],
            .weight = weight,
            .zmin = common.zmin,
            .zmax = common.zmax,
            .flags = flags,
            .flip = @intFromBool(common.flip),
            .tangent_q = common.tangent_q,
            .depth = common.depth,
        });
    }
}

/// Where the spec anchor is on a box of `w` by `h`: the place of the top left
/// corner from the point.
fn cornerOf(anchor: Anchor, w: f32, h: f32) [2]f32 {
    return .{
        switch (anchor) {
            .left, .top_left, .bottom_left => 0,
            .right, .top_right, .bottom_right => -w,
            else => -w * 0.5,
        },
        switch (anchor) {
            .top, .top_left, .top_right => 0,
            .bottom, .bottom_left, .bottom_right => -h,
            else => -h * 0.5,
        },
    };
}

pub const IconPlace = struct {
    anchor: Anchor = .center,
    /// Spec icon-offset, in px of the image: icon-size scales it.
    offset: [2]f32 = .{ 0, 0 },
};

/// One icon: six quad vertices at the anchor, scaled by icon-size / the
/// sprite's pixel ratio. The rotation is around the point, and it takes the
/// offset along. Returns the screen-space box for collision.
pub fn layoutIcon(
    gpa: std.mem.Allocator,
    icon: sprites.Icon,
    size_mult: f32,
    place: IconPlace,
    common: Common,
    quads: *std.ArrayList(types.Quad),
) !Box {
    const w = @as(f32, @floatFromInt(icon.w)) / icon.pixel_ratio * size_mult;
    const h = @as(f32, @floatFromInt(icon.h)) / icon.pixel_ratio * size_mult;
    const corner = cornerOf(place.anchor, w, h);
    const x0 = corner[0] + place.offset[0] * size_mult;
    const y0 = corner[1] + place.offset[1] * size_mult;
    try emitQuad(gpa, quads, common, x0, y0, x0 + w, y0 + h, .{ icon.u0, icon.v0, icon.u1, icon.v1 }, 0);
    const box = Box{ .x0 = x0, .y0 = y0, .x1 = x0 + w, .y1 = y0 + h };
    // A turned icon on its point keeps its upright box. One beside its point
    // goes to another side, and the box goes with it.
    const centered = place.anchor == .center and place.offset[0] == 0 and place.offset[1] == 0;
    if (centered or common.rotate_deg == 0) return box;
    var turned = Box{ .x0 = std.math.floatMax(f32), .y0 = std.math.floatMax(f32), .x1 = -std.math.floatMax(f32), .y1 = -std.math.floatMax(f32) };
    for ([4][2]f32{ .{ box.x0, box.y0 }, .{ box.x1, box.y0 }, .{ box.x1, box.y1 }, .{ box.x0, box.y1 } }) |c| {
        const o = rot(common.rotate_deg, c[0], c[1]);
        turned.x0 = @min(turned.x0, o[0]);
        turned.y0 = @min(turned.y0, o[1]);
        turned.x1 = @max(turned.x1, o[0]);
        turned.y1 = @max(turned.y1, o[1]);
    }
    return turned;
}

/// Where a label stands: the spec anchor, and the offset in ems.
pub const TextPlace = struct { anchor: Anchor, offset_em: [2]f32 };

/// The offset of spec text-radial-offset: `r` ems away from the point, on the
/// side where the label is.
pub fn radialOffset(anchor: Anchor, r: f32) [2]f32 {
    const d = r / @sqrt(2.0);
    return switch (anchor) {
        .center => .{ 0, 0 },
        .left => .{ r, 0 },
        .right => .{ -r, 0 },
        .top => .{ 0, r },
        .bottom => .{ 0, -r },
        .top_left => .{ d, d },
        .top_right => .{ -d, d },
        .bottom_left => .{ d, -d },
        .bottom_right => .{ -d, -d },
    };
}

/// The offset of spec text-offset for one of the anchors that may vary: its
/// size counts, and the anchor gives the side.
pub fn sideOffset(anchor: Anchor, offset: [2]f32) [2]f32 {
    const x = @abs(offset[0]);
    const y = @abs(offset[1]);
    return .{
        switch (anchor) {
            .left, .top_left, .bottom_left => x,
            .right, .top_right, .bottom_right => -x,
            else => 0,
        },
        switch (anchor) {
            .top, .top_left, .top_right => y,
            .bottom, .bottom_left, .bottom_right => -y,
            else => 0,
        },
    };
}

/// Write a label in capital or in small letters, in place. A letter whose
/// other form has another number of bytes stays, so the parts of a formatted
/// text keep their ends.
pub fn changeCase(text: []u8, upper: bool) void {
    var i: usize = 0;
    while (i < text.len) {
        const c = text[i];
        if (c < 0x80) {
            text[i] = if (upper) std.ascii.toUpper(c) else std.ascii.toLower(c);
            i += 1;
            continue;
        }
        const n = std.unicode.utf8ByteSequenceLength(c) catch 1;
        if (n == 2 and i + 2 <= text.len) {
            if (std.unicode.utf8Decode(text[i..][0..2])) |cp| {
                const other = otherCase(cp, upper);
                if (other >= 0x80 and other < 0x800) _ = std.unicode.utf8Encode(other, text[i..][0..2]) catch {};
            } else |_| {}
        }
        i += n;
    }
}

/// The other form of a letter of Latin, Greek, or Cyrillic with two bytes.
fn otherCase(cp: u21, upper: bool) u21 {
    const Row = struct { first: u21, last: u21, down: u21 };
    // Small letters that are `down` after their capital.
    const rows = [_]Row{
        .{ .first = 0xE0, .last = 0xF6, .down = 0x20 },
        .{ .first = 0xF8, .last = 0xFE, .down = 0x20 },
        .{ .first = 0x3B1, .last = 0x3C1, .down = 0x20 },
        .{ .first = 0x3C3, .last = 0x3CB, .down = 0x20 },
        .{ .first = 0x430, .last = 0x44F, .down = 0x20 },
        .{ .first = 0x450, .last = 0x45F, .down = 0x50 },
    };
    for (rows) |r| {
        if (upper and cp >= r.first and cp <= r.last) return cp - r.down;
        if (!upper and cp + r.down >= r.first and cp + r.down <= r.last) return cp + r.down;
    }
    // Pairs side by side: the capital is even in these, and odd in the next.
    const even = (cp >= 0x100 and cp <= 0x12F) or (cp >= 0x132 and cp <= 0x137) or (cp >= 0x14A and cp <= 0x177);
    const odd = (cp >= 0x139 and cp <= 0x148) or (cp >= 0x179 and cp <= 0x17E);
    if (!even and !odd) return cp;
    const is_upper = (cp % 2 == 0) == even;
    if (upper == is_upper) return cp;
    return if (upper) cp - 1 else cp + 1;
}

pub const TextOpts = struct {
    size_px: f32 = 16,
    anchor: Anchor = .center,
    /// Spec text-offset, in ems of text-size.
    offset_em: [2]f32 = .{ 0, 0 },
    /// SDF embolden (halo handled by the draw's color).
    weight: f32 = 0,
    /// Spec text-max-width, ems: the greedy wrap point. 0 never wraps.
    max_width_em: f32 = 10,
    /// Spec text-letter-spacing, ems.
    letter_spacing_em: f32 = 0,
    /// The parts of a formatted text, in the order of their `end`.
    runs: []const Run = &.{},
    /// Takes the part of each glyph that is drawn, for the color of its six
    /// vertices.
    glyph_runs: ?*std.ArrayList(u32) = null,
    /// Spec text-justify: where the short lines stand under the long one.
    justify: Justify = .auto,
    /// Spec text-line-height, ems.
    line_height_em: f32 = default_line_height_em,
    /// The layout before the standard: see `Assets.old_layout` in map.zig.
    old: bool = false,
};

/// With `auto` the lines begin at the side of the anchor.
pub const Justify = enum { auto, left, center, right };

fn partOf(j: Justify) f32 {
    return switch (j) {
        .left => 0,
        .right => 1,
        else => 0.5,
    };
}

/// The style of a part of a label: ["format"] can give one to each part.
pub const Run = struct {
    /// The first byte after the part.
    end: usize,
    /// Spec font-scale, a factor of text-size.
    scale: f32 = 1,
    /// Spec vertical-align of the part in its line.
    valign: Valign = .bottom,
};

pub const Valign = enum { bottom, center, top };

/// A smaller part of a line goes up by its difference in this height to stand
/// at the top.
const cap_height_em = glyphs.cap_height_em;

/// A label with its parts. No parts is one part with the size of the label.
const Label = struct {
    text: []const u8,
    runs: []const Run = &.{},
    /// Spec text-letter-spacing, px after each letter.
    spacing: f32 = 0,
    old: bool = false,

    /// The letters of `slice`, which lies inside `text`.
    fn letters(self: Label, slice: []const u8) Codepoints {
        var it = Codepoints{ .text = slice, .runs = self.runs };
        if (self.runs.len > 0 and slice.len > 0) {
            it.base = @intFromPtr(slice.ptr) - @intFromPtr(self.text.ptr);
            it.run = std.sort.partitionPoint(Run, self.runs, it.base, struct {
                fn before(at: usize, r: Run) bool {
                    return r.end <= at;
                }
            }.before);
        }
        return it;
    }

    /// The largest scale of a part in the line `slice`.
    fn lineScale(self: Label, slice: []const u8) f32 {
        if (self.runs.len == 0) return 1;
        var it = self.letters(slice);
        var most: f32 = 0;
        while (it.next() != null) most = @max(most, it.style().scale);
        return if (most > 0) most else 1;
    }
};

/// Spec text-line-height's default, ems.
pub const default_line_height_em: f32 = 1.2;

/// A wrapped run is at most this many lines; the rest is dropped. A chart
/// label that wants more than eight lines is a data bug, not a label.
const max_lines = 8;

const Metrics = struct { width: f32, ascent: f32, descent: f32, inked: bool };

/// The codepoints of text from a tile or a style, which can be any bytes. Each
/// byte that is not part of a valid sequence is one U+FFFD.
const Codepoints = struct {
    text: []const u8,
    i: usize = 0,
    runs: []const Run = &.{},
    /// The place of `text` in the label.
    base: usize = 0,
    /// The part of the letter that `next` gave.
    run: usize = 0,

    fn style(self: *const Codepoints) Run {
        if (self.run >= self.runs.len) return .{ .end = 0 };
        return self.runs[self.run];
    }

    fn next(self: *Codepoints) ?u21 {
        while (self.run < self.runs.len and self.runs[self.run].end <= self.base + self.i) self.run += 1;
        const rest = self.text[self.i..];
        if (rest.len == 0) return null;
        // A byte that can start no sequence. `utf8Decode` of one such byte
        // gives the byte itself back, so it must not get there.
        const n = std.unicode.utf8ByteSequenceLength(rest[0]) catch {
            self.i += 1;
            return std.unicode.replacement_character;
        };
        if (n <= rest.len) {
            if (std.unicode.utf8Decode(rest[0..n])) |cp| {
                self.i += n;
                return cp;
            } else |_| {}
        }
        self.i += 1;
        return std.unicode.replacement_character;
    }
};

/// A small digit above or below the line, made from the normal one.
const Small = struct { digit: u21, up: f32 };

/// Its size and its two places, as a part of the em. They are the ones of most
/// fonts that have the small digits.
const small_scale: f32 = 0.6;
const small_low: f32 = -0.14;
const small_high: f32 = 0.33;

fn smallDigit(cp: u21) ?Small {
    return switch (cp) {
        0x2080...0x2089 => .{ .digit = '0' + (cp - 0x2080), .up = small_low },
        0x2070, 0x2074...0x2079 => .{ .digit = '0' + (cp - 0x2070), .up = small_high },
        0xB9 => .{ .digit = '1', .up = small_high },
        0xB2, 0xB3 => .{ .digit = '2' + (cp - 0xB2), .up = small_high },
        else => null,
    };
}

/// A glyph and how it draws: a factor of the size, and ems above the baseline.
const Shaped = struct { m: glyphs.GlyphMetrics, scale: f32 = 1, up: f32 = 0 };

/// The glyph of a letter. A chart writes the tenths of a depth as a small low
/// digit, and most sheets of letters have none. 4.8 without its 8 is another
/// depth, so the normal digit takes its place, smaller and lower.
fn glyphOf(atlas: *const glyphs.GlyphAtlas, cp: u21, old: bool) ?Shaped {
    if (atlas.get(cp)) |m| return .{ .m = m, .scale = if (old) 1 else glyph_em_px / m.em };
    const small = smallDigit(cp) orelse return null;
    const m = atlas.get(small.digit) orelse return null;
    return .{ .m = m, .scale = small_scale * @as(f32, if (old) 1 else glyph_em_px / m.em), .up = small.up };
}

/// The width of a space that no sheet has, ems. A letter that is missing takes
/// half an em, but a thin space before the tenths of a depth is far less.
fn spaceOf(cp: u21) ?f32 {
    return switch (cp) {
        0x2000, 0x2002 => 0.5,
        0x2001, 0x2003 => 1,
        0x2004 => 1.0 / 3.0,
        0x2005 => 0.25,
        0x2006 => 1.0 / 6.0,
        0x2008, 0x2009, 0x202F => 0.2,
        0x200A => 0.1,
        0x200B...0x200F, 0x2060, 0xFEFF => 0,
        else => null,
    };
}

/// How far a smaller part goes up in a line of the scale `line_scale`, ems.
fn raiseOf(r: Run, line_scale: f32) f32 {
    return switch (r.valign) {
        .bottom => 0,
        .center => cap_height_em * 0.5 * (line_scale - r.scale),
        .top => cap_height_em * (line_scale - r.scale),
    };
}

/// Advance width and ink extents of one line, in px at `scale`. Codepoints
/// missing from the atlas advance by half an em (the tofu-free chart
/// convention).
fn measure(label: Label, line: []const u8, atlas: *const glyphs.GlyphAtlas, scale: f32) Metrics {
    var m = Metrics{ .width = 0, .ascent = 0, .descent = 0, .inked = false };
    measureMore(&m, label, line, atlas, scale, label.lineScale(line));
    return m;
}

/// `measure` of a line that goes on with `text`.
fn measureMore(m: *Metrics, label: Label, text: []const u8, atlas: *const glyphs.GlyphAtlas, scale: f32, line_scale: f32) void {
    var it = label.letters(text);
    while (it.next()) |cp| {
        const r = it.style();
        const shaped = glyphOf(atlas, cp, label.old) orelse {
            m.width += glyph_em_px * (spaceOf(cp) orelse 0.5) * scale * r.scale + label.spacing;
            continue;
        };
        const g = shaped.m;
        const s = scale * r.scale * shaped.scale;
        m.width += g.advance * s + label.spacing;
        if (g.h > 0) {
            const up = (raiseOf(r, line_scale) + shaped.up * r.scale) * glyph_em_px * scale;
            m.ascent = @max(m.ascent, g.top * s + up);
            m.descent = @max(m.descent, (g.h - 2 * @as(f32, @floatFromInt(glyphs.buffer_px)) - g.top) * s - up);
            m.inked = true;
        }
    }
}

/// The ink of a line: its last letter has no space after it.
fn trimmed(m: Metrics, label: Label) Metrics {
    var t = m;
    if (!label.old and m.width > label.spacing) t.width -= label.spacing;
    return t;
}

/// Break `text` into display lines: hard breaks at "\n", then a greedy wrap
/// at spaces against `max_px`. A single word wider than the limit stays on
/// its own line (never split mid-word). Lines are slices of `text`.
fn wrapLines(
    label: Label,
    atlas: *const glyphs.GlyphAtlas,
    scale: f32,
    max_px: f32,
    out: *[max_lines][]const u8,
) usize {
    var n: usize = 0;
    var para_it = std.mem.splitScalar(u8, label.text, '\n');
    while (para_it.next()) |para| {
        if (n == max_lines) break;
        if (max_px <= 0) {
            out[n] = para;
            n += 1;
            continue;
        }
        var start: usize = 0; // line start in `para`
        var last_break: ?usize = null; // index of the last space seen after `start`
        // The line so far, `para[start..seen]`. Each word is measured one time,
        // and one time more after a break: a line can have 10^6 of them.
        var so_far = Metrics{ .width = 0, .ascent = 0, .descent = 0, .inked = false };
        var seen: usize = 0;
        var i: usize = 0;
        while (i <= para.len) : (i += 1) {
            const at_end = i == para.len;
            if (!at_end and para[i] != ' ') continue;
            // `para[start..i]` is the line with one more word on it.
            measureMore(&so_far, label, para[seen..i], atlas, scale, 1);
            seen = i;
            if (so_far.width > max_px) {
                if (last_break) |b| {
                    if (n == max_lines) return n;
                    out[n] = para[start..b];
                    n += 1;
                    start = b + 1;
                    last_break = null;
                    so_far = measure(label, para[start..i], atlas, scale);
                    // Re-test the tail against the limit on the next word.
                }
            }
            if (!at_end) last_break = i;
        }
        if (n == max_lines) break;
        out[n] = para[start..];
        n += 1;
    }
    return n;
}

/// Shape text into SDF glyph quads: wrapped lines stacked at
/// `line_height_em`, the block anchored per the spec's text-anchor
/// vocabulary. Returns the block's collision box, or null when nothing
/// inked.
/// Codepoints a layout wanted and the atlas did not hold, so a host can fetch
/// them and lay the run out again. The set, not the count: what a host needs is
/// which characters to bake.
pub const Misses = std.AutoArrayHashMapUnmanaged(u21, void);

pub fn layoutText(
    gpa: std.mem.Allocator,
    text: []const u8,
    atlas: *const glyphs.GlyphAtlas,
    opts: TextOpts,
    common: Common,
    quads: *std.ArrayList(types.Quad),
    misses: ?*Misses,
) !?Box {
    const scale = opts.size_px / glyph_em_px;
    const em = opts.size_px;

    // Every codepoint the run wants, before the wrap drops any of it: a label
    // cut short for want of a glyph would otherwise never ask for the glyph
    // that would have let it fit.
    if (misses) |set| {
        var scan = Codepoints{ .text = text };
        while (scan.next()) |cp| {
            if (cp == '\n' or cp == ' ') continue;
            if (glyphOf(atlas, cp, false) != null or spaceOf(cp) != null) continue;
            set.put(gpa, cp, {}) catch {};
        }
    }

    var lines: [max_lines][]const u8 = undefined;
    const label = Label{ .text = text, .runs = opts.runs, .spacing = opts.letter_spacing_em * em, .old = opts.old };
    const n_lines = wrapLines(label, atlas, scale, opts.max_width_em * em, &lines);
    if (n_lines == 0) return null;

    var mets: [max_lines]Metrics = undefined;
    const lh = opts.line_height_em * em;
    // The baseline of each line under the first one, px.
    var below: [max_lines]f32 = undefined;
    var scales: [max_lines]f32 = undefined;
    var any = false;
    var widest: f32 = 0;
    for (lines[0..n_lines], 0..) |ln, i| {
        scales[i] = label.lineScale(ln);
        // Each line is a box of its own height with the capitals in its
        // middle, so a small line keeps clear of a large one above it.
        below[i] = if (i == 0) 0 else below[i - 1] + 0.5 * (scales[i - 1] + scales[i]) * lh +
            0.5 * cap_height_em * em * (scales[i] - scales[i - 1]);
        mets[i] = trimmed(measure(label, ln, atlas, scale), label);
        if (mets[i].inked) any = true;
        widest = @max(widest, mets[i].width);
    }
    if (!any or widest <= 0) return null;

    // The block: first baseline at `ascent` below its top, each next one a
    // line height further down. Its lines count whole, with or without ink.
    const last = scales[n_lines - 1];
    const ascent = if (opts.old) mets[0].ascent else 0.5 * scales[0] * (lh + cap_height_em * em);
    const descent = if (opts.old) mets[n_lines - 1].descent else 0.5 * last * (lh - cap_height_em * em);
    const height = below[n_lines - 1] + ascent + descent;

    // Anchor: where the anchor point sits ON the block.
    const top: f32 = switch (opts.anchor) {
        .top, .top_left, .top_right => 0,
        .bottom, .bottom_left, .bottom_right => -height,
        else => -height * 0.5,
    } + opts.offset_em[1] * em;
    const ox = opts.offset_em[0] * em;

    var box = Box{ .x0 = std.math.floatMax(f32), .y0 = top, .x1 = -std.math.floatMax(f32), .y1 = top + height };
    for (lines[0..n_lines], 0..) |ln, li| {
        const m = mets[li];
        // The pen starts at this line's left edge, on its baseline.
        const side: Justify = switch (opts.anchor) {
            .left, .top_left, .bottom_left => .left,
            .right, .top_right, .bottom_right => .right,
            else => .center,
        };
        const dx: f32 = ox + switch (side) {
            .left => 0,
            .right => -m.width,
            else => -m.width * 0.5,
        } + if (opts.justify == .auto) 0 else (widest - m.width) * (partOf(opts.justify) - partOf(side));
        const dy: f32 = top + ascent + below[li];
        box.x0 = @min(box.x0, dx);
        box.x1 = @max(box.x1, dx + m.width);

        var pen: f32 = 0;
        var it = label.letters(ln);
        while (it.next()) |cp| {
            const r = it.style();
            const shaped = glyphOf(atlas, cp, label.old) orelse {
                pen += glyph_em_px * (spaceOf(cp) orelse 0.5) * scale * r.scale + label.spacing;
                continue;
            };
            const g = shaped.m;
            const s = scale * r.scale * shaped.scale;
            if (g.h > 0) {
                const buf: f32 = @floatFromInt(glyphs.buffer_px);
                // The padded SDF cell, positioned by the unpadded ink metrics.
                const up = (raiseOf(r, scales[li]) + shaped.up * r.scale) * em;
                const gx0 = dx + pen + (g.left - buf) * s;
                const gy0 = dy - up - (g.top + buf) * s;
                const gw = g.w * s;
                const gh = g.h * s;
                try emitQuad(gpa, quads, common, gx0, gy0, gx0 + gw, gy0 + gh, .{ g.u0, g.v0, g.u1, g.v1 }, opts.weight);
                if (opts.glyph_runs) |list| try list.append(gpa, @intCast(it.run));
            }
            pen += g.advance * s + label.spacing;
        }
    }
    return box;
}

// ---- symbol-placement: line / line-center ----------------------------------

/// One anchor found along a line: tile-local world position and the local
/// tangent angle (radians, atan2(dy, dx) in the tile's y-down frame).
pub const Placement = struct {
    x: f64,
    y: f64,
    angle: f32,
};

pub const LineOpts = struct {
    /// Spec symbol-spacing: reference px between anchors.
    spacing_px: f64 = 250,
    /// Reference px per tile-local world unit at the build's zoom. Arc
    /// length is measured in px because spacing is: the same line yields
    /// more anchors as the view zooms in (layout/line.zig does this for
    /// dashes through the same channel).
    px_per_unit: f64,
    /// Spec "line-center": one anchor at each part's arc midpoint instead of
    /// a spaced walk.
    center: bool = false,
    /// Spec text-max-angle, degrees: skip an anchor whose window turns by
    /// more than this in total. 0 disables the test.
    max_angle_deg: f32 = 0,
    /// The arc window that test measures, reference px — the label's own
    /// width. 0 with a max angle set measures the two segments at the anchor.
    window_px: f64 = 0,
    /// Tile ownership: anchors outside [0, tile_span) in the tile's own frame
    /// belong to the neighbour. Half-open, so a symbol on the seam is drawn
    /// by exactly one side — no gap, no double (tile57's rule; without it
    /// every tile boundary draws its buffer-zone symbols twice).
    tile_span: f64 = 0,
};

const Pt = struct { x: f64, y: f64 };

/// Point and (un-normalized) tangent at arc distance `d` px along the walk.
/// `from` is the segment of the last call: the walk only goes forward.
fn atArc(pts: []const Pt, arc: []const f64, d: f64, from: *usize) ?Placement {
    if (pts.len < 2) return null;
    const total = arc[arc.len - 1];
    const dd = std.math.clamp(d, 0, total);
    var i: usize = from.*;
    while (i + 1 < pts.len) : (i += 1) {
        if (dd <= arc[i + 1] or i + 2 == pts.len) {
            from.* = i;
            const seg = arc[i + 1] - arc[i];
            const t: f64 = if (seg > 1e-12) (dd - arc[i]) / seg else 0;
            const dx = pts[i + 1].x - pts[i].x;
            const dy = pts[i + 1].y - pts[i].y;
            return .{
                .x = pts[i].x + t * dx,
                .y = pts[i].y + t * dy,
                .angle = @floatCast(std.math.atan2(dy, dx)),
            };
        }
    }
    return null;
}

/// Total absolute turn (radians) of the polyline inside the arc window
/// centered on `d`. The spec states text-max-angle as the change "between
/// adjacent characters"; measuring the label's whole window is the same test
/// for the curvature that actually breaks a label, and needs no per-glyph
/// placement pass. `from` is the first segment of the last window: the walk
/// only goes forward.
fn turnWithin(pts: []const Pt, arc: []const f64, d: f64, window: f64, from: *usize) f64 {
    const lo = d - window * 0.5;
    const hi = d + window * 0.5;
    var total: f64 = 0;
    var prev: ?f64 = null;
    while (from.* + 1 < pts.len and arc[from.* + 1] < lo) from.* += 1;
    for (from.*..pts.len - 1) |i| {
        if (arc[i] > hi) break;
        const dx = pts[i + 1].x - pts[i].x;
        const dy = pts[i + 1].y - pts[i].y;
        if (dx == 0 and dy == 0) continue;
        const a = std.math.atan2(dy, dx);
        if (prev) |p| {
            var turn = a - p;
            while (turn > std.math.pi) turn -= 2 * std.math.pi;
            while (turn < -std.math.pi) turn += 2 * std.math.pi;
            total += @abs(turn);
        }
        prev = a;
    }
    return total;
}

/// The most anchors along one part. A line of a stranger can go over the
/// whole range of 32 bits, which is a walk of 10^10 steps with nothing to
/// draw. A part with more gets one anchor at its midpoint.
const max_anchors: f64 = 65536;

/// Walk a feature's parts by arc length and collect symbol anchors: the
/// spec's symbol-placement "line" (every symbol-spacing px) and
/// "line-center" (one anchor per part, at its midpoint).
///
/// The first anchor of a spaced walk sits half a spacing in, so a decorated
/// boundary starts inside its own run rather than on the endpoint; a part too
/// short for even that still gets one anchor at its midpoint, which is what
/// keeps short restricted-area edges decorated.
pub fn placeAlongLine(
    gpa: std.mem.Allocator,
    parts: []const []const mvt.Point,
    extent: u32,
    tile_span: f64,
    opts: LineOpts,
    out: *std.ArrayList(Placement),
) std.mem.Allocator.Error!void {
    if (extent == 0 or !(opts.px_per_unit > 0)) return;
    const scale = tile_span / @as(f64, @floatFromInt(extent));
    const eps = tile_span * 1e-12;

    var pts: std.ArrayList(Pt) = .empty;
    defer pts.deinit(gpa);
    var arc: std.ArrayList(f64) = .empty;
    defer arc.deinit(gpa);

    for (parts) |part| {
        if (part.len < 2) continue;
        pts.clearRetainingCapacity();
        for (part) |ip| {
            const w = Pt{
                .x = @as(f64, @floatFromInt(ip.x)) * scale,
                .y = @as(f64, @floatFromInt(ip.y)) * scale,
            };
            if (pts.items.len > 0) {
                const p = pts.items[pts.items.len - 1];
                if (@abs(p.x - w.x) <= eps and @abs(p.y - w.y) <= eps) continue;
            }
            try pts.append(gpa, w);
        }
        if (pts.items.len < 2) continue;

        arc.clearRetainingCapacity();
        try arc.ensureUnusedCapacity(gpa, pts.items.len);
        arc.appendAssumeCapacity(0);
        var total: f64 = 0;
        for (pts.items[1..], 0..) |q, k| {
            const p = pts.items[k];
            total += std.math.hypot(q.x - p.x, q.y - p.y) * opts.px_per_unit;
            arc.appendAssumeCapacity(total);
        }
        if (!(total > 0)) continue;

        const spacing = @max(1.0, opts.spacing_px);
        // Anchors this part offers, by arc distance.
        const one = opts.center or total < spacing * 0.5 or total / spacing > max_anchors;
        var d: f64 = if (one) total * 0.5 else spacing * 0.5;
        const step: f64 = if (one) std.math.inf(f64) else spacing;
        var seg: usize = 0;
        var turn_seg: usize = 0;
        while (d <= total) : (d += step) {
            const p = atArc(pts.items, arc.items, d, &seg) orelse break;
            if (opts.tile_span > 0) {
                // Half-open ownership in the tile's own frame.
                if (p.x < 0 or p.x >= opts.tile_span or p.y < 0 or p.y >= opts.tile_span) continue;
            }
            if (opts.max_angle_deg > 0) {
                const window = if (opts.window_px > 0) opts.window_px else spacing;
                const limit = @as(f64, opts.max_angle_deg) * std.math.pi / 180.0;
                if (turnWithin(pts.items, arc.items, d, window, &turn_seg) > limit) continue;
            }
            try out.append(gpa, p);
        }
    }
}

/// Screen-space collision grid: place-or-reject for symbol boxes projected
/// to reference px at build time. Cheap and exact enough for one scene; a
/// rotation-aware frame-rate placement pass is later work (DESIGN.md).
pub const Collider = struct {
    const CELL: f32 = 64;
    gpa: std.mem.Allocator,
    cells: std.AutoHashMap(u64, std.ArrayList(Box)),
    /// Every recorded box as center + half extents. The slack scan reads all
    /// of them, not just the cells a box covers: a distant box still
    /// converges onto this one after enough zoom out.
    recorded: std.ArrayList(Extents),
    /// The recorded boxes that are not in `cells`: each one covers more than
    /// `max_cells` of them.
    wide: std.ArrayList(Box) = .empty,

    const Extents = struct { cx: f32, cy: f32, hx: f32, hy: f32, firm: bool };

    pub const PlaceResult = struct {
        placed: bool,
        /// Zoom levels the view can zoom out below the build zoom before the
        /// box first touches an already recorded neighbor. null when nothing
        /// is recorded yet. Measured only for a placed box.
        slack: ?f32 = null,
    };

    pub fn init(gpa: std.mem.Allocator) Collider {
        return .{
            .gpa = gpa,
            .cells = std.AutoHashMap(u64, std.ArrayList(Box)).init(gpa),
            .recorded = .empty,
        };
    }

    fn key(cx: i32, cy: i32) u64 {
        return (@as(u64, @bitCast(@as(i64, cx))) << 32) ^ @as(u32, @bitCast(cy));
    }

    fn overlaps(a: Box, b: Box) bool {
        if (!a.firm and !b.firm) return false;
        return a.x0 < b.x1 and b.x0 < a.x1 and a.y0 < b.y1 and b.y0 < a.y1;
    }

    /// The most cells that one box is recorded in: a square of 2,048 px. A box
    /// of `max_box_px` has 10^9 of them.
    const max_cells = 1024;

    const Cells = struct { x0: i32, y0: i32, x1: i32, y1: i32 };

    /// The cells that a walkable box covers, or null for a wide one.
    fn cellsOf(box: Box) ?Cells {
        const c = Cells{
            .x0 = @intFromFloat(@floor(box.x0 / CELL)),
            .y0 = @intFromFloat(@floor(box.y0 / CELL)),
            .x1 = @intFromFloat(@floor(box.x1 / CELL)),
            .y1 = @intFromFloat(@floor(box.y1 / CELL)),
        };
        const w = @max(0, @as(i64, c.x1) - c.x0 + 1);
        const h = @max(0, @as(i64, c.y1) - c.y0 + 1);
        return if (w * h > max_cells) null else c;
    }

    /// True when no recorded box overlaps `box`.
    fn fits(self: *const Collider, box: Box) bool {
        for (self.wide.items) |b| {
            if (overlaps(box, b)) return false;
        }
        const c = cellsOf(box) orelse {
            const cx = (box.x0 + box.x1) * 0.5;
            const cy = (box.y0 + box.y1) * 0.5;
            const hx = (box.x1 - box.x0) * 0.5;
            const hy = (box.y1 - box.y0) * 0.5;
            for (self.recorded.items) |r| {
                if (!box.firm and !r.firm) continue;
                if (@abs(cx - r.cx) < hx + r.hx and @abs(cy - r.cy) < hy + r.hy) return false;
            }
            return true;
        };
        var cy = c.y0;
        while (cy <= c.y1) : (cy += 1) {
            var cx = c.x0;
            while (cx <= c.x1) : (cx += 1) {
                const cell = self.cells.get(key(cx, cy)) orelse continue;
                for (cell.items) |b| {
                    if (overlaps(box, b)) return false;
                }
            }
        }
        return true;
    }

    /// Record `box`, which `place` took, so later placements collide with it.
    pub fn record(self: *Collider, box: Box) !void {
        if (cellsOf(box)) |c| {
            var cy = c.y0;
            while (cy <= c.y1) : (cy += 1) {
                var cx = c.x0;
                while (cx <= c.x1) : (cx += 1) {
                    const gop = try self.cells.getOrPut(key(cx, cy));
                    if (!gop.found_existing) gop.value_ptr.* = .empty;
                    try gop.value_ptr.append(self.gpa, box);
                }
            }
        } else try self.wide.append(self.gpa, box);
        try self.recorded.append(self.gpa, .{
            .cx = (box.x0 + box.x1) * 0.5,
            .cy = (box.y0 + box.y1) * 0.5,
            .hx = (box.x1 - box.x0) * 0.5,
            .hy = (box.y1 - box.y0) * 0.5,
            .firm = box.firm,
        });
    }

    /// Zoom levels until `box` first touches a recorded box as the view
    /// zooms out, or null with nothing recorded. Anchors converge on screen
    /// as 2^(z - Z) while a box holds its screen size, so a pair whose
    /// centers are `d` px apart with combined half extents `need` on the
    /// separating axis touches at z = Z - log2(d / need). Both axes must
    /// close before boxes overlap, so the wider axis ratio governs a pair,
    /// and the nearest pair governs the box.
    fn slackLevels(self: *const Collider, box: Box) ?f32 {
        if (self.recorded.items.len == 0) return null;
        const cx = (box.x0 + box.x1) * 0.5;
        const cy = (box.y0 + box.y1) * 0.5;
        const hx = (box.x1 - box.x0) * 0.5;
        const hy = (box.y1 - box.y0) * 0.5;
        var min_ratio = std.math.floatMax(f32);
        for (self.recorded.items) |r| {
            const rx = @abs(cx - r.cx) / @max(hx + r.hx, 1e-3);
            const ry = @abs(cy - r.cy) / @max(hy + r.hy, 1e-3);
            min_ratio = @min(min_ratio, @max(rx, ry));
        }
        return @max(0.0, @log2(min_ratio));
    }

    /// True (and records the box) when `box` fits without overlap.
    /// `ignore_placement` boxes never block others: check but don't record.
    /// The largest box the grid will walk, in reference px.
    ///
    /// icon-size and text-size are style expressions, and the spec requires
    /// the arithmetic operators to produce NaN and Infinity exactly as IEEE
    /// does -- ["/", 1, 0] IS Infinity, and the conformance suite checks it.
    /// So a non-finite box is reachable from a perfectly valid style, and
    /// fits()/record() convert its corners with @intFromFloat, which is
    /// illegal behavior for NaN or for anything outside i32.
    ///
    /// A finite but enormous box costs just as much: the cell walk runs one
    /// iteration and allocates one hash entry per CELL-sized square, so a
    /// 1e9 px box asks for about 10^14 of them and never returns.
    ///
    /// A symbol that large or that ill-defined has no placement worth
    /// computing, so it is refused rather than clamped -- clamping would
    /// silently collide it against things it does not really cover.
    const max_box_px: f32 = 1 << 20;

    fn walkable(box: Box) bool {
        for ([_]f32{ box.x0, box.y0, box.x1, box.y1 }) |v| {
            // NaN fails this comparison, which is the point.
            if (!(@abs(v) <= max_box_px)) return false;
        }
        return true;
    }

    pub fn place(self: *Collider, box: Box, allow_overlap: bool, ignore_placement: bool) !bool {
        if (!walkable(box)) return false;
        if (!allow_overlap and !self.fits(box)) return false;
        if (!ignore_placement) try self.record(box);
        return true;
    }

    /// place(), and for an admitted box also its zoom-out slack. The caller
    /// turns the slack into a zmin gate so the box hides itself before it
    /// can reach a neighbor.
    pub fn placeWithSlack(self: *Collider, box: Box, allow_overlap: bool, ignore_placement: bool) !PlaceResult {
        if (!walkable(box)) return .{ .placed = false };
        if (!allow_overlap and !self.fits(box)) return .{ .placed = false };
        const slack = self.slackLevels(box);
        if (!ignore_placement) try self.record(box);
        return .{ .placed = true, .slack = slack };
    }

    pub fn deinit(self: *Collider) void {
        var it = self.cells.valueIterator();
        while (it.next()) |cell| cell.deinit(self.gpa);
        self.cells.deinit();
        self.recorded.deinit(self.gpa);
        self.wide.deinit(self.gpa);
    }
};

// ---- tests -----------------------------------------------------------------

test "codepoints: each broken byte is one U+FFFD, and good text is as it was" {
    const Case = struct { bytes: []const u8, want: []const u21 };
    const R = std.unicode.replacement_character;
    const cases = [_]Case{
        .{ .bytes = "a\xc3\xa9\xe2\x82\xac\xf0\x9f\x8c\x8a", .want = &.{ 'a', 0xE9, 0x20AC, 0x1F30A } },
        .{ .bytes = "\xff", .want = &.{R} }, // can start no sequence
        .{ .bytes = "\x80a", .want = &.{ R, 'a' } }, // a continuation byte alone
        .{ .bytes = "\xf8\x88", .want = &.{ R, R } },
        .{ .bytes = "\xc3", .want = &.{R} }, // cut before its second byte
        .{ .bytes = "\xc3a", .want = &.{ R, 'a' } }, // a wrong second byte
        .{ .bytes = "\xed\xa0\x80", .want = &.{ R, R, R } }, // a surrogate
        .{ .bytes = "\xc0\x80", .want = &.{ R, R } }, // an overlong NUL
    };
    for (cases) |c| {
        var it = Codepoints{ .text = c.bytes };
        for (c.want) |w| try std.testing.expectEqual(@as(?u21, w), it.next());
        try std.testing.expectEqual(@as(?u21, null), it.next());
    }
}

test "icon quads: centered, scaled, rotated, map-aligned" {
    var quads: std.ArrayList(types.Quad) = .empty;
    defer quads.deinit(std.testing.allocator);
    const icon = sprites.Icon{ .u0 = 0, .v0 = 0, .u1 = 0.5, .v1 = 0.5, .w = 32, .h = 16, .pixel_ratio = 2 };
    const box = try layoutIcon(std.testing.allocator, icon, 2.0, .{}, .{ .x = 0.5, .y = 0.5, .map_align = true }, &quads);
    try std.testing.expectEqual(@as(usize, 6), quads.items.len);
    // 32px/ratio2*size2 = 32 wide, 16 tall, centered
    try std.testing.expectApproxEqAbs(@as(f32, -16), box.x0, 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 16), box.x1, 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, -8), box.y0, 1e-5);
    try std.testing.expect(quads.items[0].flags & types.Flags.map_align != 0);
    // rotation turns the offsets, not the anchor
    var rq: std.ArrayList(types.Quad) = .empty;
    defer rq.deinit(std.testing.allocator);
    _ = try layoutIcon(std.testing.allocator, icon, 2.0, .{}, .{ .x = 0.5, .y = 0.5, .rotate_deg = 90 }, &rq);
    try std.testing.expectApproxEqAbs(quads.items[0].ox, rq.items[0].oy, 1e-4);
    try std.testing.expectApproxEqAbs(quads.items[0].x, rq.items[0].x, 1e-6);
}

test "wrapLines: hard breaks, greedy wrap, and an unsplittable word" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var atlas = try glyphs.GlyphAtlas.init(std.testing.allocator, glyphs.default_width);
    defer atlas.deinit();
    // Nothing is in the atlas, so every codepoint advances half an em: at
    // scale 1 that is 12 px a character.
    var out: [max_lines][]const u8 = undefined;

    // 60 px = five characters to a line.
    var n = wrapLines(.{ .text = "aa bb cc dd" }, &atlas, 1.0, 60, &out);
    try std.testing.expectEqual(@as(usize, 2), n);
    try std.testing.expectEqualStrings("aa bb", out[0]);
    try std.testing.expectEqualStrings("cc dd", out[1]);

    // A hard break always breaks, wrap limit or not.
    n = wrapLines(.{ .text = "aa\nbb" }, &atlas, 1.0, 0, &out);
    try std.testing.expectEqual(@as(usize, 2), n);
    try std.testing.expectEqualStrings("aa", out[0]);
    try std.testing.expectEqualStrings("bb", out[1]);

    // A word wider than the limit keeps its own line rather than splitting.
    n = wrapLines(.{ .text = "aaaaaaaa bb" }, &atlas, 1.0, 60, &out);
    try std.testing.expectEqual(@as(usize, 2), n);
    try std.testing.expectEqualStrings("aaaaaaaa", out[0]);
    try std.testing.expectEqualStrings("bb", out[1]);

    // max_width 0 never wraps.
    n = wrapLines(.{ .text = "aa bb cc dd" }, &atlas, 1.0, 0, &out);
    try std.testing.expectEqual(@as(usize, 1), n);
}

test "tangentQ round-trips an angle into /256 turns" {
    try std.testing.expectEqual(@as(u8, 0), tangentQ(0));
    try std.testing.expectEqual(@as(u8, 64), tangentQ(std.math.pi * 0.5));
    try std.testing.expectEqual(@as(u8, 128), tangentQ(std.math.pi));
    // Negative angles wrap into [0, 1) turns rather than saturating at 0.
    try std.testing.expectEqual(@as(u8, 192), tangentQ(-std.math.pi * 0.5));
}

// A horizontal line 4 world units long. px_per_unit 100 makes it 400 px, so
// symbol-spacing 100 px puts anchors at arc 50, 150, 250, 350.
fn testLine(a: std.mem.Allocator, pts: []const [2]i32) ![]const []const mvt.Point {
    const part = try a.alloc(mvt.Point, pts.len);
    for (pts, 0..) |p, i| part[i] = .{ .x = p[0], .y = p[1] };
    const parts = try a.alloc([]const mvt.Point, 1);
    parts[0] = part;
    return parts;
}

test "placeAlongLine: spaced walk, tangent, and the short-line midpoint" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // extent 4096 over a tile_span of 4 world units: 1024 units per world unit.
    const parts = try testLine(a, &.{ .{ 0, 2048 }, .{ 4096, 2048 } });

    var out: std.ArrayList(Placement) = .empty;
    try placeAlongLine(a, parts, 4096, 4.0, .{
        .spacing_px = 100,
        .px_per_unit = 100,
    }, &out);
    try std.testing.expectEqual(@as(usize, 4), out.items.len);
    try std.testing.expectApproxEqAbs(@as(f64, 0.5), out.items[0].x, 1e-9); // 50 px in
    try std.testing.expectApproxEqAbs(@as(f64, 1.5), out.items[1].x, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 2.0), out.items[0].y, 1e-9);
    for (out.items) |p| try std.testing.expectApproxEqAbs(@as(f32, 0), p.angle, 1e-6);

    // Zooming in doubles the arc length in px, so the same line takes twice
    // the anchors: spacing is a SCREEN distance, not a geometry one.
    out.clearRetainingCapacity();
    try placeAlongLine(a, parts, 4096, 4.0, .{ .spacing_px = 100, .px_per_unit = 200 }, &out);
    try std.testing.expectEqual(@as(usize, 8), out.items.len);

    // A line too short for even the half-spacing lead-in still decorates,
    // once, at its midpoint.
    out.clearRetainingCapacity();
    try placeAlongLine(a, parts, 4096, 4.0, .{ .spacing_px = 10000, .px_per_unit = 100 }, &out);
    try std.testing.expectEqual(@as(usize, 1), out.items.len);
    try std.testing.expectApproxEqAbs(@as(f64, 2.0), out.items[0].x, 1e-9);

    // line-center: one anchor per part at its arc midpoint.
    out.clearRetainingCapacity();
    try placeAlongLine(a, parts, 4096, 4.0, .{ .spacing_px = 100, .px_per_unit = 100, .center = true }, &out);
    try std.testing.expectEqual(@as(usize, 1), out.items.len);
    try std.testing.expectApproxEqAbs(@as(f64, 2.0), out.items[0].x, 1e-9);
}

test "placeAlongLine: tangent follows the segment, tile ownership is half-open" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // Straight down the tile: tangent is +pi/2 in the y-down frame.
    const down = try testLine(a, &.{ .{ 2048, 0 }, .{ 2048, 4096 } });
    var out: std.ArrayList(Placement) = .empty;
    try placeAlongLine(a, down, 4096, 4.0, .{ .spacing_px = 100, .px_per_unit = 100 }, &out);
    try std.testing.expect(out.items.len > 0);
    for (out.items) |p| try std.testing.expectApproxEqAbs(@as(f32, std.math.pi * 0.5), p.angle, 1e-6);

    // Geometry in the buffer overhang (negative x) belongs to the neighbour
    // when ownership is on: without the test the seam draws it twice.
    const over = try testLine(a, &.{ .{ -2048, 2048 }, .{ 0, 2048 } });
    out.clearRetainingCapacity();
    try placeAlongLine(a, over, 4096, 4.0, .{ .spacing_px = 100, .px_per_unit = 100, .tile_span = 4.0 }, &out);
    try std.testing.expectEqual(@as(usize, 0), out.items.len);
    out.clearRetainingCapacity();
    try placeAlongLine(a, over, 4096, 4.0, .{ .spacing_px = 100, .px_per_unit = 100 }, &out);
    try std.testing.expect(out.items.len > 0); // ownership off: the walk still finds them
}

test "placeAlongLine: text-max-angle skips a hairpin" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // Out and back: a 180-degree turn at the midpoint.
    const hairpin = try testLine(a, &.{ .{ 0, 2048 }, .{ 4096, 2048 }, .{ 0, 2050 } });
    var out: std.ArrayList(Placement) = .empty;
    try placeAlongLine(a, hairpin, 4096, 4.0, .{
        .spacing_px = 100,
        .px_per_unit = 100,
        .center = true,
        .max_angle_deg = 30,
        .window_px = 200,
    }, &out);
    try std.testing.expectEqual(@as(usize, 0), out.items.len);
    // The same midpoint places once the limit admits the turn.
    out.clearRetainingCapacity();
    try placeAlongLine(a, hairpin, 4096, 4.0, .{
        .spacing_px = 100,
        .px_per_unit = 100,
        .center = true,
        .max_angle_deg = 0,
    }, &out);
    try std.testing.expectEqual(@as(usize, 1), out.items.len);
}

test "collider: placeWithSlack measures zoom-out room to the nearest neighbor" {
    var c = Collider.init(std.testing.allocator);
    defer c.deinit();
    // Nothing recorded yet: placed, no slack to report.
    const first = try c.placeWithSlack(.{ .x0 = 0, .y0 = 0, .x1 = 10, .y1 = 10 }, false, false);
    try std.testing.expect(first.placed);
    try std.testing.expect(first.slack == null);
    // Centers 30 px apart on x, combined half extents 10: the pair touches
    // after log2(30/10) levels of zoom out.
    const second = try c.placeWithSlack(.{ .x0 = 30, .y0 = 0, .x1 = 40, .y1 = 10 }, false, false);
    try std.testing.expect(second.placed);
    try std.testing.expectApproxEqAbs(@log2(@as(f32, 3.0)), second.slack.?, 1e-4);
    // An overlapping box is still rejected, and reports no slack.
    const rejected = try c.placeWithSlack(.{ .x0 = 5, .y0 = 5, .x1 = 15, .y1 = 15 }, false, false);
    try std.testing.expect(!rejected.placed);
    try std.testing.expect(rejected.slack == null);
    // The nearest neighbor governs: 30 px to the second box, 60 to the first.
    const third = try c.placeWithSlack(.{ .x0 = 60, .y0 = 0, .x1 = 70, .y1 = 10 }, false, false);
    try std.testing.expectApproxEqAbs(@log2(@as(f32, 3.0)), third.slack.?, 1e-4);
    // A pair separated on y measures on y: 40 px apart, half extents 10.
    const above = try c.placeWithSlack(.{ .x0 = 0, .y0 = 40, .x1 = 10, .y1 = 50 }, false, false);
    try std.testing.expectApproxEqAbs(@log2(@as(f32, 4.0)), above.slack.?, 1e-4);
}

test "collider: overlap rejected, allow-overlap passes, ignored boxes don't block" {
    var c = Collider.init(std.testing.allocator);
    defer c.deinit();
    try std.testing.expect(try c.place(.{ .x0 = 0, .y0 = 0, .x1 = 10, .y1 = 10 }, false, false));
    try std.testing.expect(!try c.place(.{ .x0 = 5, .y0 = 5, .x1 = 15, .y1 = 15 }, false, false));
    try std.testing.expect(try c.place(.{ .x0 = 5, .y0 = 5, .x1 = 15, .y1 = 15 }, true, true));
    try std.testing.expect(try c.place(.{ .x0 = 20, .y0 = 0, .x1 = 30, .y1 = 10 }, false, false));
    // an ignore-placement box was not recorded: this spot is free
    try std.testing.expect(try c.place(.{ .x0 = 12, .y0 = 12, .x1 = 14, .y1 = 14 }, false, false));
}

test "Collider: a non-finite or enormous box is rejected, not converted" {
    var c = Collider.init(std.testing.allocator);
    defer c.deinit();

    // icon-size and text-size are style expressions with no clamp on the way
    // in, and the spec REQUIRES the arithmetic operators to produce NaN and
    // Infinity the way IEEE does ("/" by zero, ln of a negative). So a box
    // can arrive non-finite, and fits()/record() convert its corners to i32.
    const nan = std.math.nan(f32);
    const inf = std.math.inf(f32);
    const bad = [_]Box{
        .{ .x0 = nan, .y0 = 0, .x1 = 1, .y1 = 1 },
        .{ .x0 = 0, .y0 = nan, .x1 = 1, .y1 = 1 },
        .{ .x0 = -inf, .y0 = -inf, .x1 = inf, .y1 = inf },
        .{ .x0 = -1e30, .y0 = -1e30, .x1 = 1e30, .y1 = 1e30 },
        // Finite and in i32 range, but spanning 3e13 cells: the cell walk
        // would allocate one hash entry per cell.
        .{ .x0 = -1e9, .y0 = -1e9, .x1 = 1e9, .y1 = 1e9 },
    };
    for (bad) |b| try std.testing.expect(!try c.place(b, false, false));

    // A real box still places, and still collides.
    try std.testing.expect(try c.place(.{ .x0 = 0, .y0 = 0, .x1 = 10, .y1 = 10 }, false, false));
    try std.testing.expect(!try c.place(.{ .x0 = 5, .y0 = 5, .x1 = 15, .y1 = 15 }, false, false));
    try std.testing.expect(try c.place(.{ .x0 = 100, .y0 = 100, .x1 = 110, .y1 = 110 }, false, false));
}

test "placeAlongLine: extreme tile coordinates do not run the anchor walk forever" {
    const a = std.testing.allocator;
    var out: std.ArrayList(Placement) = .empty;
    defer out.deinit(a);

    // MVT geometry deltas are wrapping i32 (mvt.zig says so, deliberately, so
    // a hostile tile cannot panic the decoder). Nothing clamps them to the
    // layer extent, so a two-point line can span the whole i32 range. The
    // anchor walk steps by symbol-spacing along the arc.
    const part = [_]mvt.Point{
        .{ .x = -2147483648, .y = -2147483648 },
        .{ .x = 2147483647, .y = 2147483647 },
    };
    const parts = [_][]const mvt.Point{&part};

    try placeAlongLine(a, &parts, 4096, 512, .{
        .spacing_px = 250,
        .px_per_unit = 1,
        .tile_span = 512,
    }, &out);

    // The walk must be bounded by the tile, not by the coordinate range.
    // Only anchors inside the tile are kept, but the loop visits every step
    // along the arc whether it keeps it or not -- so the count here is the
    // symptom, and the run time is the actual cost.
    try std.testing.expect(out.items.len < 100_000);
}
