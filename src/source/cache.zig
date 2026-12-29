//! The tile cache: what a retained Map keeps resident, and the worker pool
//! that fills it. Decode never runs on the render thread — the Map asks for
//! a tile set, workers fetch and decode off-thread, and the Map adopts
//! finished tiles at a frame boundary (DESIGN.md, Performance invariants:
//! "a frame never allocates on the render thread").
//!
//! Shape ported from lookout-marine src/raster.zig (Layer's request queue,
//! polled workers with backoff, coarse age-bucket eviction, and the rule that
//! a request the queue refuses must leave NO trace in the cache or the tile is
//! lost for good). Polled rather than condition-waited for the reason recorded
//! there: Zig 0.16's std.Thread.Condition lives behind an Io this layer does
//! not take, and a queue that fills during a pan and empties at anchor does
//! not justify hand-rolling one per platform.
//!
//! THE PARKING RULE (lookout-maplibre concerns.md C33, and why `not_ready`
//! exists): a tile request a source cannot answer YET — an archive still
//! opening, a host resource provider that has not responded — must never be
//! remembered as "this tile is empty". maplibre-native's cache did exactly
//! that and the missing tiles stayed missing for the session. Here the slot
//! is dropped instead, so the next frame asks again.
//!
//! THREADING. The cache's slot table belongs to the OWNER thread: `want`,
//! `get`, `tick` and eviction all run there and take no lock. Workers touch
//! only the request and result queues, under `mu`. The allocator must be
//! thread-safe (workers decode into their own arenas from it).

const std = @import("std");
const Allocator = std.mem.Allocator;
const coord = @import("coord.zig");
const mvt = @import("mvt.zig");
const mlt = @import("mlt.zig");
const pmtiles = @import("pmtiles.zig");
const png = @import("../util/png.zig");
const webp = @import("../util/webp.zig");
const libpng = @import("../util/libpng.zig");
const Lock = @import("../util/lock.zig").Lock;
const sleepMs = @import("../util/lock.zig").sleepMs;

/// The spec's `encoding` hint on a vector source: "mvt" (default) or the
/// "mlt" tile57 bakes.
pub const Encoding = enum {
    mvt,
    mlt,

    pub fn parse(s: ?[]const u8) Encoding {
        const name = s orelse return .mvt;
        return if (std.mem.eql(u8, name, "mlt")) .mlt else .mvt;
    }
};

/// What a source says about one tile.
pub const Fetch = union(enum) {
    /// Decompressed tile bytes, owned by the allocator the fetch was given.
    bytes: []u8,
    /// The source genuinely has no tile here. Cacheable.
    empty,
    /// Not answerable yet — ask again. NEVER cacheable (the parking rule).
    not_ready,
    /// The source could not get the tile this time. The cache asks again
    /// after a wait that grows, and never in each frame.
    failed,
    /// The source got the tile and cannot use it, and each new request gives
    /// the same bytes. Cacheable.
    unusable,
};

/// What a source's tiles decode INTO. A vector source yields a decoded
/// mvt.Tile; a raster source yields an RGBA image drawn as world-space quads
/// (lookout's rationale, raster.zig: a raster tile IS a textured quad, so it
/// needs no pipeline of its own).
pub const Kind = enum { vector, raster };

/// A place tiles come from. `fetch` runs on a WORKER thread and may block.
pub const Source = struct {
    ptr: ?*anyopaque = null,
    fetch: *const fn (ptr: ?*anyopaque, gpa: Allocator, id: coord.TileId) Fetch,
    kind: Kind = .vector,
    encoding: Encoding = .mvt,
    minzoom: u8 = 0,
    maxzoom: u8 = 22,
    /// Pixels per tile, as the style's `tileSize` declares.
    ///
    /// charttable's world is 512 px per tile, so a 256-px source covers the
    /// same ground in half the pixels and has to be sampled one zoom level
    /// deeper to look the same. Ignoring this draws those tiles at half
    /// resolution -- visibly soft, and worse the further out you go.
    tile_size: u32 = 512,
    /// The source's data coverage in world fractions {x0, y0, x1, y1}
    /// (x0 < x1, y0 < y1), or null for the whole world. Bounds what the map
    /// ASKS for: a view zoomed far outside a source's zoom band is clamped
    /// into the band, and without bounds that means band-zoom tiles across
    /// the entire viewport -- for a small raster sheet, hundreds of asks
    /// that can only ever answer "no tile there".
    bounds: ?[4]f64 = null,
    /// For a vector source whose tiles depend on more than their square: which of up to
    /// 16 pictures a view shows, by the latitude of its middle and its exact zoom (of
    /// 512 px tiles). The map asks for each tile with this number (`TileId.variant`).
    /// When the number changes, the tiles of the old one stay on the screen until those
    /// of the new one are there. The call comes on the thread of the map, some times in
    /// each update, so it must be cheap.
    variant: ?*const fn (ptr: ?*anyopaque, lat: f64, zoom: f64) u4 = null,

    pub fn variantAt(self: Source, lat: f64, zoom: f64) u4 {
        const f = self.variant orelse return 0;
        return if (self.kind == .vector) f(self.ptr, lat, zoom) else 0;
    }

    /// How many zoom levels deeper than the build zoom this source is
    /// sampled: 1 for a 256-px source, 0 for 512.
    pub fn zoomOffset(self: Source) i32 {
        return switch (self.tile_size) {
            0, 512 => 0,
            256 => 1,
            128 => 2,
            1024 => -1,
            else => 0,
        };
    }
};

/// A decoded raster tile: RGBA8, w*h*4, owned by the slot's arena and valid
/// while the tile is resident.
pub const Image = struct {
    w: u32,
    h: u32,
    rgba: []const u8,
};

/// A decoder of the host for the raster tiles that charttable cannot read,
/// such as JPEG. `decode` runs on the worker threads, on several at the same
/// time. It allocates the pixels from `arena`, and gives null for a picture
/// that it cannot read. `ptr` must live until `Cache.deinit`.
pub const Decoder = struct {
    /// The longest side of a raster tile, from this decoder or from the ones
    /// of charttable. A file names its size in its first
    /// bytes, so a broken one of a few bytes could ask for gigabytes.
    pub const max_dim: u32 = 4096;

    ptr: ?*anyopaque = null,
    decode: *const fn (ptr: ?*anyopaque, arena: Allocator, bytes: []const u8) ?Image,
};

/// What a resident slot holds.
pub const Payload = union(enum) {
    none,
    vector: *mvt.Tile,
    raster: Image,
};

/// Adapter: a pmtiles archive as a Source. `Reader.getCompressed` guards its
/// own lazy directory state, so one reader serves every worker.
pub const PmtilesSource = struct {
    reader: *pmtiles.Reader,

    fn fetch(ptr: ?*anyopaque, gpa: Allocator, id: coord.TileId) Fetch {
        const self: *PmtilesSource = @ptrCast(@alignCast(ptr.?));
        const bytes = self.reader.getTile(gpa, id.z, id.x, id.y) catch return .failed;
        return if (bytes) |b| .{ .bytes = b } else .empty;
    }

    /// The decoder the ARCHIVE declares, when it declares one. A pmtiles
    /// header names its tile type, which is more authoritative than a style
    /// that simply omits `encoding` (tile57's generated styles do).
    pub fn headerEncoding(self: *const PmtilesSource) ?Encoding {
        return switch (self.reader.header.tile_type) {
            .mlt => .mlt,
            .mvt => .mvt,
            else => null,
        };
    }

    pub fn source(self: *PmtilesSource, encoding: Encoding, maxzoom: u8) Source {
        const deepest = @min(maxzoom, self.reader.header.max_zoom, max_key_zoom);
        return .{
            .ptr = self,
            .fetch = fetch,
            .kind = .vector,
            .encoding = encoding,
            // A broken header can have its zooms upside down.
            .minzoom = @min(self.reader.header.min_zoom, deepest),
            .maxzoom = deepest,
        };
    }

    /// The same archive read as a RASTER source: its tiles are PNG images
    /// (pmtiles TileType.png), decoded by util/png.zig.
    pub fn rasterSource(self: *PmtilesSource, maxzoom: u8) Source {
        const deepest = @min(maxzoom, self.reader.header.max_zoom, max_key_zoom);
        return .{
            .ptr = self,
            .fetch = fetch,
            .kind = .raster,
            .minzoom = @min(self.reader.header.min_zoom, deepest),
            .maxzoom = deepest,
        };
    }
};

/// Many pmtiles archives behind ONE source: a whole chart library, which is
/// what a plotter actually opens. `Key.source` has seven bits, so a library
/// cannot be one source per archive — and should not be anyway, since the
/// style names a single source and every layer draws from it.
///
/// Two things make this cheap over thousands of archives:
///   * the reader memory-maps and decodes its directories lazily, so an
///     untouched archive costs address space and nothing else;
///   * every probe is culled by the archive's own header bounds and zoom
///     band first, so a tile asks the handful of cells that could hold it.
///
/// Ordering is FINEST FIRST (deepest max_zoom, then narrowest bounds), and
/// the first archive with the tile wins. That is a crude stand-in for real
/// multi-cell compositing: tile57 solves overlap with a baked ownership
/// partition, and without one two cells covering the same water will show
/// a seam wherever the finer one stops. Good enough to fly a library
/// around; not the answer for a chart plotter.
pub const PmtilesLibrary = struct {
    gpa: Allocator,
    entries: std.ArrayListUnmanaged(Entry) = .empty,
    kind: Kind = .vector,
    encoding: ?Encoding = null,

    pub const Entry = struct {
        reader: *pmtiles.Reader,
        min_lon_e7: i32,
        min_lat_e7: i32,
        max_lon_e7: i32,
        max_lat_e7: i32,
        min_zoom: u8,
        max_zoom: u8,
    };

    pub fn init(gpa: Allocator) PmtilesLibrary {
        return .{ .gpa = gpa };
    }

    /// The library does NOT own the readers; the caller opened them and must
    /// keep them alive and close them.
    pub fn deinit(self: *PmtilesLibrary) void {
        self.entries.deinit(self.gpa);
        self.* = undefined;
    }

    pub fn add(self: *PmtilesLibrary, reader: *pmtiles.Reader) Allocator.Error!void {
        const h = reader.header;
        try self.entries.append(self.gpa, .{
            .reader = reader,
            .min_lon_e7 = h.min_lon_e7,
            .min_lat_e7 = h.min_lat_e7,
            .max_lon_e7 = h.max_lon_e7,
            .max_lat_e7 = h.max_lat_e7,
            .min_zoom = h.min_zoom,
            .max_zoom = h.max_zoom,
        });
        // Finest first: the deepest archive that covers a tile answers it.
        std.mem.sort(Entry, self.entries.items, {}, struct {
            fn lt(_: void, a: Entry, b: Entry) bool {
                if (a.max_zoom != b.max_zoom) return a.max_zoom > b.max_zoom;
                return area(a) < area(b); // a tighter cell is the larger scale
            }
            fn area(e: Entry) i64 {
                const w: i64 = @as(i64, e.max_lon_e7) - e.min_lon_e7;
                const h2: i64 = @as(i64, e.max_lat_e7) - e.min_lat_e7;
                return @max(0, w) * @max(0, h2);
            }
        }.lt);
    }

    pub fn count(self: *const PmtilesLibrary) usize {
        return self.entries.items.len;
    }

    /// The decoder every archive agrees on, from their headers. Mixed
    /// libraries fall back to mvt, which is the spec default.
    pub fn headerEncoding(self: *const PmtilesLibrary) ?Encoding {
        var seen: ?Encoding = null;
        for (self.entries.items) |e| {
            const enc: Encoding = switch (e.reader.header.tile_type) {
                .mlt => .mlt,
                .mvt => .mvt,
                else => continue,
            };
            if (seen) |s| {
                if (s != enc) return null;
            } else seen = enc;
        }
        return seen;
    }

    pub fn deepestZoom(self: *const PmtilesLibrary) u8 {
        var z: u8 = 0;
        for (self.entries.items) |e| z = @max(z, e.max_zoom);
        return @min(z, max_key_zoom);
    }

    /// Does the archive's box overlap the tile's at all?
    fn overlaps(e: Entry, id: coord.TileId) bool {
        if (id.z < e.min_zoom or id.z > e.max_zoom) return false;
        const rect = id.worldRect();
        const nw = coord.worldToLonLat(.{ rect.x0, rect.y0 });
        const se = coord.worldToLonLat(.{ rect.x1, rect.y1 });
        const t_min_lon: i32 = @intFromFloat(@floor(nw[0] * 1e7));
        const t_max_lon: i32 = @intFromFloat(@ceil(se[0] * 1e7));
        // worldToLonLat is y-down, so the NW corner is the HIGHER latitude.
        const t_max_lat: i32 = @intFromFloat(@ceil(nw[1] * 1e7));
        const t_min_lat: i32 = @intFromFloat(@floor(se[1] * 1e7));
        return t_min_lon <= e.max_lon_e7 and t_max_lon >= e.min_lon_e7 and
            t_min_lat <= e.max_lat_e7 and t_max_lat >= e.min_lat_e7;
    }

    const Box = struct { min_lon: i32, min_lat: i32, max_lon: i32, max_lat: i32 };

    fn tileBox(id: coord.TileId) Box {
        const rect = id.worldRect();
        const nw = coord.worldToLonLat(.{ rect.x0, rect.y0 });
        const se = coord.worldToLonLat(.{ rect.x1, rect.y1 });
        // worldToLonLat is y-down, so the NW corner is the HIGHER latitude.
        return .{
            .min_lon = @intFromFloat(@floor(nw[0] * 1e7)),
            .max_lon = @intFromFloat(@ceil(se[0] * 1e7)),
            .min_lat = @intFromFloat(@floor(se[1] * 1e7)),
            .max_lat = @intFromFloat(@ceil(nw[1] * 1e7)),
        };
    }

    /// Can this archive FILL the tile — is the whole tile inside its bounds?
    /// This is the test that makes quilting work. A harbor cell holds z8
    /// tiles too, but each covers only that harbor, so letting it answer a
    /// zoomed-out tile paints one small rectangle of chart in an ocean of
    /// nothing. Only a cell that spans the tile can serve it; scale then
    /// falls out on its own, because at a coarse zoom the cells that span a
    /// tile ARE the overview charts.
    fn containsTile(e: Entry, id: coord.TileId) bool {
        if (id.z < e.min_zoom or id.z > e.max_zoom) return false;
        const t = tileBox(id);
        return t.min_lon >= e.min_lon_e7 and t.max_lon <= e.max_lon_e7 and
            t.min_lat >= e.min_lat_e7 and t.max_lat <= e.max_lat_e7;
    }

    /// Does it hold the tile's CENTER? The fallback for a tile that straddles
    /// a cell boundary and so fits inside none of them.
    fn holdsCenter(e: Entry, id: coord.TileId) bool {
        if (id.z < e.min_zoom or id.z > e.max_zoom) return false;
        const rect = id.worldRect();
        const c = coord.worldToLonLat(.{ (rect.x0 + rect.x1) * 0.5, (rect.y0 + rect.y1) * 0.5 });
        const lon: i32 = @intFromFloat(c[0] * 1e7);
        const lat: i32 = @intFromFloat(c[1] * 1e7);
        return lon >= e.min_lon_e7 and lon <= e.max_lon_e7 and
            lat >= e.min_lat_e7 and lat <= e.max_lat_e7;
    }

    const Pass = enum { fills, center, touches };

    fn admits(e: Entry, id: coord.TileId, pass: Pass) bool {
        return switch (pass) {
            .fills => containsTile(e, id),
            .center => holdsCenter(e, id) and !containsTile(e, id),
            .touches => overlaps(e, id) and !holdsCenter(e, id),
        };
    }

    /// Candidates a single tile may draw from. Far more than a real tile
    /// ever needs after the bounds filter; a library that somehow exceeds it
    /// just tries the first this many.
    const MAX_CANDIDATES = 64;

    /// How well an archive's COMPILATION SCALE suits this zoom. A cell's
    /// max_zoom is its scale: tile57 bakes native scale only, so an overview
    /// (US1) tops out around z7 and a harbor cell (US5) around z16.
    ///
    /// The right chart for a zoom is the one COMPILED for it — the smallest
    /// max_zoom that still reaches this zoom. Taking the finest available
    /// instead is what broke the zoomed-out view: a harbor cell answered a
    /// z8 tile and painted one small rectangle of chart into an empty ocean,
    /// because its data covers a fifteenth of a degree and the tile spans
    /// one and a half.
    fn scaleFit(e: Entry, z: u8) u32 {
        return @as(u32, e.max_zoom) - @as(u32, z); // admits() already gated z <= max_zoom
    }

    fn fetch(ptr: ?*anyopaque, gpa: Allocator, id: coord.TileId) Fetch {
        const self: *PmtilesLibrary = @ptrCast(@alignCast(ptr.?));
        // Cells that can FILL the tile first, then the one holding its
        // center, then anything that merely reaches it. Within a pass, the
        // chart compiled closest to this zoom wins, ties going to the
        // tighter cell.
        var damaged = false;
        for ([3]Pass{ .fills, .center, .touches }) |pass| {
            var cand: [MAX_CANDIDATES]Entry = undefined;
            var n: usize = 0;
            for (self.entries.items) |e| {
                if (!admits(e, id, pass)) continue;
                cand[n] = e;
                n += 1;
                if (n == cand.len) break;
            }
            const list = cand[0..n];
            std.mem.sort(Entry, list, id.z, struct {
                fn lt(z: u8, a: Entry, b: Entry) bool {
                    const fa = scaleFit(a, z);
                    const fb = scaleFit(b, z);
                    if (fa != fb) return fa < fb;
                    return boxArea(a) < boxArea(b);
                }
            }.lt);
            for (list) |e| {
                const bytes = e.reader.getTile(gpa, id.z, id.x, id.y) catch {
                    damaged = true;
                    continue;
                };
                if (bytes) |b| {
                    if (b.len > 0) return .{ .bytes = b };
                    gpa.free(b);
                }
            }
        }
        // "Empty" says that no archive has a tile here. An archive that has
        // one and cannot read it must not look like open water.
        return if (damaged) .failed else .empty;
    }

    fn boxArea(e: Entry) i64 {
        const w: i64 = @as(i64, e.max_lon_e7) - e.min_lon_e7;
        const h: i64 = @as(i64, e.max_lat_e7) - e.min_lat_e7;
        return @max(0, w) * @max(0, h);
    }

    pub fn source(self: *PmtilesLibrary) Source {
        return .{
            .ptr = self,
            .fetch = fetch,
            .kind = self.kind,
            .encoding = self.headerEncoding() orelse .mvt,
            .minzoom = 0,
            .maxzoom = self.deepestZoom(),
        };
    }
};

/// How many sources one Cache can hold, fixed by the width of `Key.source`.
pub const max_sources: usize = 1 << @bitSizeOf(@FieldType(Key, "source"));

/// The deepest zoom that has room in a `Key` for its x and y.
const max_key_zoom: u8 = Key.max_zoom;

/// One cached tile, addressed by source index and tile id. 64 bits so the
/// slot table keys on a scalar.
pub const Key = packed struct(u64) {
    /// A one, then the z bits of x, then the z bits of y. The place of the one tells
    /// z, so the level takes no bits of its own.
    tile: u53,
    variant: u4,
    source: u7,

    /// The deepest level whose x and y fit.
    pub const max_zoom = 26;

    pub fn of(source: usize, id: coord.TileId) Key {
        std.debug.assert(id.z <= max_zoom and id.x >> @intCast(id.z) == 0 and id.y >> @intCast(id.z) == 0);
        const z: u6 = @intCast(id.z);
        return .{
            .source = @intCast(source),
            .tile = @intCast(((@as(u64, 1) << z | id.x) << z) | id.y),
            .variant = id.variant,
        };
    }

    pub fn tileId(self: Key) coord.TileId {
        const z: u6 = @intCast((@bitSizeOf(u53) - 1 - @clz(self.tile)) / 2);
        const low = (@as(u64, 1) << z) - 1;
        const tile: u64 = self.tile;
        return .{ .z = z, .x = @intCast(tile >> z & low), .y = @intCast(tile & low), .variant = self.variant };
    }

    pub fn pack(self: Key) u64 {
        return @bitCast(self);
    }
};

pub const State = enum {
    /// Queued or in a worker's hands.
    loading,
    /// Decoded and resident.
    ready,
    /// The source has nothing here.
    empty,
    /// The source did not get the tile, or its bytes do not decode.
    failed,
};

const Slot = struct {
    state: State,
    payload: Payload = .none,
    arena: ?*std.heap.ArenaAllocator = null,
    bytes: usize = 0,
    /// `tick` count at last `want`, for the eviction sweep.
    used: u64 = 0,
    /// A failed fetch goes to the source again when `now_ms` is `retry_ms`.
    /// The slot stays `failed` meanwhile, so the view keeps its answer.
    retry_ms: f64 = std.math.inf(f64),
    fails: u5 = 0,
    asking: bool = false,
    /// `Cache.epochs` of the source that gave this answer.
    epoch: u32 = 0,
    /// The source has changed since. The slot keeps its answer until the next
    /// one is here.
    stale: bool = false,
};

const Result = struct {
    key: u64,
    state: State,
    payload: Payload = .none,
    arena: ?*std.heap.ArenaAllocator = null,
    bytes: usize = 0,
    /// `Cache.epochs` of the source when a worker took the request.
    epoch: u32 = 0,
    /// The source did not get the tile. Bytes that do not decode are not
    /// `lost`: they would be the same bytes again.
    lost: bool = false,
};

/// The time from a failed fetch to the next one: `retry_first_ms`, then
/// twice as long each time, up to `retry_most_ms`.
const retry_first_ms: f64 = 1_000;
const retry_most_ms: f64 = 60_000;

pub const Options = struct {
    /// Resident decoded bytes to keep. A z14 ENC tile decodes to a few
    /// hundred KB; this holds a screenful plus a pan's worth of history.
    budget_bytes: usize = 96 * 1024 * 1024,
    /// Decode threads. Fetch blocks on I/O, so more than a couple pays.
    workers: usize = 3,
    /// Requests queued or in flight at once. A bound keeps a fast pan from
    /// queueing thousands of tiles the view has already left.
    max_inflight: usize = 64,
};

pub const Cache = struct {
    gpa: Allocator,
    opts: Options,
    sources: std.ArrayListUnmanaged(Source) = .empty,
    /// The workers read it with no lock: `setDecoder` refuses a change after
    /// the first source, and no worker runs before that.
    decoder: ?Decoder = null,
    /// Owner-thread only.
    slots: std.AutoHashMapUnmanaged(u64, Slot) = .empty,
    resident: usize = 0,
    /// Pictures that a new answer took the place of. A scene borrows the pixels
    /// of its raster tiles, so they stay until `freeRetired`.
    retired: std.ArrayListUnmanaged(*std.heap.ArenaAllocator) = .empty,
    ticks: u64 = 0,
    /// The clock of the host, as `advance` counts it.
    now_ms: f64 = 0,
    /// Bumps whenever the resident set changes, so a Map can tell "something
    /// landed" from "nothing happened" without walking the table.
    generation: u64 = 0,

    mu: Lock = .{},
    reqs: std.ArrayListUnmanaged(u64) = .empty,
    results: std.ArrayListUnmanaged(Result) = .empty,
    inflight: usize = 0,
    /// Counts the times that a source forgot its tiles. A result with an older
    /// number is a tile of what the source was before.
    epochs: [max_sources]u32 = @splat(0),
    /// The places that a removed source gave back.
    unused: std.StaticBitSet(max_sources) = .empty,
    stop: bool = false,
    threads: std.ArrayListUnmanaged(std.Thread) = .empty,

    pub fn init(gpa: Allocator, opts: Options) Cache {
        return .{ .gpa = gpa, .opts = opts };
    }

    /// Stops the workers, then frees every resident tile. Safe with workers
    /// mid-flight: their results are drained and released.
    pub fn deinit(self: *Cache) void {
        self.mu.lock();
        self.stop = true;
        self.mu.unlock();
        for (self.threads.items) |t| t.join();
        self.threads.deinit(self.gpa);

        for (self.results.items) |r| self.freeResult(r);
        self.results.deinit(self.gpa);
        self.reqs.deinit(self.gpa);

        var it = self.slots.valueIterator();
        while (it.next()) |s| self.freeSlot(s);
        self.slots.deinit(self.gpa);
        self.freeRetired();
        self.retired.deinit(self.gpa);
        self.sources.deinit(self.gpa);
        self.* = undefined;
    }

    fn freeSlot(self: *Cache, s: *Slot) void {
        if (s.arena) |ar| {
            ar.deinit();
            self.gpa.destroy(ar);
        }
        if (s.payload == .vector) self.gpa.destroy(s.payload.vector);
        s.arena = null;
        s.payload = .none;
    }

    /// Free the pictures that a new answer took the place of. Call it when no
    /// scene from before that answer is left.
    pub fn freeRetired(self: *Cache) void {
        for (self.retired.items) |ar| {
            ar.deinit();
            self.gpa.destroy(ar);
        }
        self.retired.clearRetainingCapacity();
    }

    fn freeResult(self: *Cache, r: Result) void {
        if (r.arena) |ar| {
            ar.deinit();
            self.gpa.destroy(ar);
        }
        if (r.payload == .vector) self.gpa.destroy(r.payload.vector);
    }

    /// Set the decoder for the pictures that charttable cannot read. It must
    /// come before the first source, so that no worker sees it change and no
    /// tile failed for the lack of it.
    pub fn setDecoder(self: *Cache, decoder: ?Decoder) error{HasSources}!void {
        if (self.sources.items.len > 0) return error.HasSources;
        self.decoder = decoder;
    }

    pub fn addSource(self: *Cache, src: Source) error{ OutOfMemory, TooManySources }!usize {
        self.mu.lock(); // a worker reads the list
        defer self.mu.unlock();
        if (self.unused.findFirstSet()) |i| {
            self.unused.unset(i);
            self.sources.items[i] = src;
            return i;
        }
        const i = self.sources.items.len;
        // The index has to fit in Key.source in every optimization mode: a cut one
        // shares its cache keys with another source.
        if (i >= max_sources) return error.TooManySources;
        try self.sources.append(self.gpa, src);
        return i;
    }

    /// Ask for a tile. Returns its state now: `.loading` covers both "just
    /// queued" and "a worker has it". A request the queue refuses leaves no
    /// slot behind, so the next frame asks again.
    pub fn want(self: *Cache, key: Key) State {
        const k = key.pack();
        if (self.slots.getPtr(k)) |s| {
            s.used = self.ticks;
            if (!s.asking and self.now_ms >= s.retry_ms) s.asking = self.enqueue(k);
            return s.state;
        }
        if (!self.enqueue(k)) return .loading;
        self.slots.put(self.gpa, k, .{ .state = .loading, .used = self.ticks }) catch {
            return .loading;
        };
        self.ensureWorkers();
        return .loading;
    }

    /// Another way to the same tiles. The tiles stay.
    pub fn replaceSource(self: *Cache, i: usize, src: Source) void {
        self.mu.lock();
        defer self.mu.unlock();
        self.sources.items[i] = src;
    }

    /// Other tiles behind the same source, such as one more chart in a library.
    /// Each tile is asked for again when a view wants it, also one that the
    /// source did not have. Until the new answer is here, the old one stays, so
    /// the picture does not blink.
    pub fn refreshSource(self: *Cache, i: usize, src: Source) void {
        self.replaceSource(i, src);
        self.dropRequests(i);
        var it = self.slots.iterator();
        while (it.next()) |kv| {
            if (@as(Key, @bitCast(kv.key_ptr.*)).source != i) continue;
            const s = kv.value_ptr;
            s.stale = true;
            s.asking = false;
            s.retry_ms = 0;
            s.fails = 0;
        }
        self.generation += 1;
    }

    /// True while the view waits for the tile: the first answer, or a new one
    /// after `refreshSource`.
    pub fn isPending(self: *const Cache, key: Key) bool {
        const s = self.slots.getPtr(key.pack()) orelse return true;
        return s.state == .loading or s.stale;
    }

    /// Changes when the tile has an answer from a source that was refreshed.
    /// Geometry built from the tile is good for one value. Null: no slot.
    pub fn tileEpoch(self: *const Cache, key: Key) ?u32 {
        const s = self.slots.getPtr(key.pack()) orelse return null;
        return s.epoch;
    }

    /// Take a source away. Its tiles go, a tile on its way is dropped when it
    /// lands, and the next `addSource` gets its place.
    pub fn removeSource(self: *Cache, i: usize) void {
        if (!self.hasSource(i)) return;
        self.forget(i);
        self.mu.lock();
        defer self.mu.unlock();
        self.sources.items[i] = .{ .fetch = fetchNothing };
        self.unused.set(i);
    }

    pub fn hasSource(self: *const Cache, i: usize) bool {
        return i < self.sources.items.len and !self.unused.isSet(i);
    }

    fn fetchNothing(_: ?*anyopaque, _: Allocator, _: coord.TileId) Fetch {
        return .empty;
    }

    /// Drop the requests of a source, and each answer that is on its way.
    fn dropRequests(self: *Cache, i: usize) void {
        self.mu.lock();
        defer self.mu.unlock();
        self.epochs[i] +%= 1;
        var n: usize = 0;
        for (self.reqs.items) |k| {
            if (@as(Key, @bitCast(k)).source == i) continue;
            self.reqs.items[n] = k;
            n += 1;
        }
        self.reqs.shrinkRetainingCapacity(n);
    }

    fn forget(self: *Cache, i: usize) void {
        const of = struct {
            fn source(k: u64) usize {
                return @as(Key, @bitCast(k)).source;
            }
        }.source;
        self.dropRequests(i);
        // Removing invalidates the iterator, so each pass takes one.
        while (true) {
            var it = self.slots.keyIterator();
            const k = while (it.next()) |k| {
                if (of(k.*) == i) break k.*;
            } else break;
            var slot = self.slots.fetchRemove(k).?.value;
            self.resident -|= slot.bytes;
            self.freeSlot(&slot);
        }
        self.generation += 1;
    }

    /// The decoded VECTOR tile, or null while it is loading, empty, failed,
    /// or a raster.
    pub fn get(self: *Cache, key: Key) ?*const mvt.Tile {
        const s = self.slots.getPtr(key.pack()) orelse return null;
        s.used = self.ticks;
        return switch (s.payload) {
            .vector => |t| t,
            else => null,
        };
    }

    /// True when the slot holds decoded content of either kind.
    pub fn isResident(self: *Cache, key: Key) bool {
        const s = self.slots.getPtr(key.pack()) orelse return false;
        s.used = self.ticks;
        return s.payload != .none;
    }

    /// What KIND of content a key's source yields, for a caller sorting
    /// resident tiles into vector and raster.
    pub fn sourceKind(self: *const Cache, key: Key) Kind {
        if (key.source >= self.sources.items.len) return .vector;
        return self.sources.items[key.source].kind;
    }

    /// The decoded RASTER image. Borrowed: valid until the tile is evicted.
    pub fn getRaster(self: *Cache, key: Key) ?Image {
        const s = self.slots.getPtr(key.pack()) orelse return null;
        s.used = self.ticks;
        return switch (s.payload) {
            .raster => |img| img,
            else => null,
        };
    }

    pub fn state(self: *const Cache, key: Key) ?State {
        const s = self.slots.getPtr(key.pack()) orelse return null;
        return s.state;
    }

    /// Tiles still loading. Zero means every tile asked for this frame has an
    /// answer — the honest half of `idle()`.
    pub fn pending(self: *const Cache) usize {
        var n: usize = 0;
        var it = self.slots.valueIterator();
        while (it.next()) |s| {
            if (s.state == .loading) n += 1;
        }
        return n;
    }

    pub fn residentBytes(self: *const Cache) usize {
        return self.resident;
    }

    /// Move the clock of the retries forward.
    pub fn advance(self: *Cache, ms: f64) void {
        if (ms > 0) self.now_ms += ms;
    }

    /// Adopt finished tiles and evict down to budget. Owner thread, once a
    /// frame. Returns true when anything landed (the frame has new content).
    pub fn tick(self: *Cache) bool {
        self.ticks += 1;
        var landed = false;
        while (true) {
            self.mu.lock();
            const maybe = self.results.pop();
            if (maybe != null) self.inflight -|= 1;
            self.mu.unlock();
            const r = maybe orelse break;

            const old = r.epoch != self.epochs[@as(Key, @bitCast(r.key)).source];
            const s = (if (old) null else self.slots.getPtr(r.key)) orelse {
                // Evicted or forgotten while in flight: drop what came back.
                self.freeResult(r);
                continue;
            };
            if (r.state == .loading) {
                // The parking rule: an unanswerable request is forgotten, not
                // remembered as empty, so the next frame asks again.
                // A slot with a failed fetch stays, and `want` asks again.
                self.freeResult(r);
                if (s.asking) s.asking = false else _ = self.slots.remove(r.key);
                continue;
            }
            s.asking = false;
            if (s.payload == .raster and !r.lost) {
                self.retired.ensureUnusedCapacity(self.gpa, 1) catch {
                    // The old picture stays, and `want` asks again.
                    self.freeResult(r);
                    continue;
                };
            }
            s.stale = false;
            if (r.lost) {
                const wait = retry_first_ms * @as(f64, @floatFromInt(@as(u32, 1) << s.fails));
                s.retry_ms = self.now_ms + @min(wait, retry_most_ms);
                if (wait < retry_most_ms) s.fails += 1;
                // The view has this answer, or the one from before a refresh.
                if (s.state != .loading) continue;
            } else {
                s.retry_ms = std.math.inf(f64);
                s.fails = 0;
            }
            self.resident -|= s.bytes;
            if (s.payload == .raster) {
                if (s.arena) |ar| self.retired.appendAssumeCapacity(ar);
                s.arena = null;
            }
            self.freeSlot(s);
            s.state = r.state;
            s.payload = r.payload;
            s.arena = r.arena;
            s.bytes = r.bytes;
            s.used = self.ticks;
            s.epoch = r.epoch;
            self.resident += r.bytes;
            landed = true;
        }
        if (landed) self.generation += 1;
        self.evict();
        return landed;
    }

    /// Drop least-recently-wanted tiles until the cache is back under budget.
    /// Tiles wanted THIS tick are never dropped — evicting one would just
    /// re-request it next frame, forever.
    fn evict(self: *Cache) void {
        if (self.resident <= self.opts.budget_bytes) return;
        var freed = false;
        var age: u64 = 2;
        while (self.resident > self.opts.budget_bytes and age < 4096) : (age *= 2) {
            // Removing invalidates the iterator, so each pass takes one
            // victim and rescans. A widening age bucket beats a full sort:
            // the table holds a screenful, not a library.
            while (self.resident > self.opts.budget_bytes) {
                var victim: ?u64 = null;
                var it = self.slots.iterator();
                while (it.next()) |kv| {
                    const s = kv.value_ptr;
                    if (s.state != .ready) continue;
                    if (self.ticks -| s.used < age) continue;
                    victim = kv.key_ptr.*;
                    break;
                }
                const k = victim orelse break;
                // The whole slot goes, not just its tile: one left behind
                // would answer "empty" forever and the tile never returns.
                const kv = self.slots.fetchRemove(k) orelse break;
                var slot = kv.value;
                self.resident -|= slot.bytes;
                self.freeSlot(&slot);
                freed = true;
            }
        }
        if (freed) self.generation += 1;
    }

    /// Forget everything resident (a style change invalidates decodes only if
    /// the source list changed; this is the source-level reset).
    pub fn clear(self: *Cache) void {
        var it = self.slots.valueIterator();
        while (it.next()) |s| self.freeSlot(s);
        self.slots.clearRetainingCapacity();
        self.resident = 0;
        self.generation += 1;
    }

    fn enqueue(self: *Cache, k: u64) bool {
        self.mu.lock();
        defer self.mu.unlock();
        if (self.inflight + self.reqs.items.len >= self.opts.max_inflight) return false;
        self.reqs.append(self.gpa, k) catch return false;
        return true;
    }

    fn ensureWorkers(self: *Cache) void {
        if (self.threads.items.len >= self.opts.workers) return;
        while (self.threads.items.len < self.opts.workers) {
            const t = std.Thread.spawn(.{}, workerMain, .{self}) catch |e| {
                // Without a worker no tile ever lands and the map silently
                // stays blank — say so rather than leaving an empty view to
                // explain itself.
                std.log.warn("tile cache: worker spawn failed ({t})", .{e});
                return;
            };
            self.threads.append(self.gpa, t) catch {
                self.mu.lock();
                self.stop = true;
                self.mu.unlock();
                t.join();
                return;
            };
        }
    }

    fn workerMain(self: *Cache) void {
        var idle_ms: u32 = 1;
        while (true) {
            self.mu.lock();
            if (self.stop) {
                self.mu.unlock();
                return;
            }
            const maybe = self.reqs.pop();
            if (maybe) |_| self.inflight += 1;
            var src: ?Source = null;
            var epoch: u32 = 0;
            if (maybe) |k| {
                const i = @as(Key, @bitCast(k)).source;
                if (i < self.sources.items.len) src = self.sources.items[i];
                epoch = self.epochs[i];
            }
            self.mu.unlock();
            const k = maybe orelse {
                sleepMs(idle_ms);
                if (idle_ms < 32) idle_ms *= 2;
                continue;
            };
            idle_ms = 1;

            var res: Result = if (src) |s| self.load(k, s) else .{ .key = k, .state = .failed };
            res.epoch = epoch;
            self.mu.lock();
            const posted = if (self.results.append(self.gpa, res)) true else |_| false;
            // `tick` decrements inflight for every result it drains, so a
            // result that never got posted must decrement here instead.
            if (!posted) self.inflight -|= 1;
            self.mu.unlock();
            if (!posted) self.freeResult(res);
        }
    }

    /// Fetch + decode one tile on a worker. Everything the decode allocates
    /// lives in the tile's own arena, so adopting is a pointer move and
    /// eviction is one `arena.deinit`.
    fn load(self: *Cache, k: u64, src: Source) Result {
        const key: Key = @bitCast(k);
        const ar = self.gpa.create(std.heap.ArenaAllocator) catch
            return .{ .key = k, .state = .failed };
        ar.* = std.heap.ArenaAllocator.init(self.gpa);
        var keep = false;
        defer if (!keep) {
            ar.deinit();
            self.gpa.destroy(ar);
        };
        const a = ar.allocator();

        const got = src.fetch(src.ptr, a, key.tileId());
        switch (got) {
            .empty => return .{ .key = k, .state = .empty },
            .failed => return .{ .key = k, .state = .failed, .lost = true },
            .unusable => return .{ .key = k, .state = .failed },
            // `.loading` is how a parked request reaches `tick`, which drops
            // the slot rather than caching it.
            .not_ready => return .{ .key = k, .state = .loading },
            .bytes => {},
        }
        if (src.kind == .raster) {
            const img = self.decodeImage(a, got.bytes) orelse
                return .{ .key = k, .state = .failed };
            keep = true;
            return .{
                .key = k,
                .state = .ready,
                .payload = .{ .raster = img },
                .arena = ar,
                .bytes = ar.queryCapacity(),
            };
        }

        const tile = self.gpa.create(mvt.Tile) catch
            return .{ .key = k, .state = .failed };
        var keep_tile = false;
        defer if (!keep_tile) self.gpa.destroy(tile);

        tile.* = switch (src.encoding) {
            .mvt => mvt.decode(a, got.bytes) catch return .{ .key = k, .state = .failed },
            .mlt => mlt.decode(a, got.bytes) catch return .{ .key = k, .state = .failed },
        };
        keep = true;
        keep_tile = true;
        return .{
            .key = k,
            .state = .ready,
            .payload = .{ .vector = tile },
            .arena = ar,
            .bytes = ar.queryCapacity(),
        };
    }

    /// The picture of a raster tile. PNG and WebP are decoded here. The
    /// decoder of the host gets each other kind, and a WebP when the build has
    /// no libwebp. With libpng it gets a PNG only when that is interlaced and
    /// has 16 bits.
    fn decodeImage(self: *const Cache, a: Allocator, bytes: []const u8) ?Image {
        if (webp.looksLikeWebp(bytes)) {
            // Elevation tiles in particular are usually WebP.
            if (webp.decodeWithin(a, bytes, Decoder.max_dim)) |i| {
                return .{ .w = i.w, .h = i.h, .rgba = i.rgba };
            } else |e| if (e != error.Unsupported) return null;
        } else if (png.looksLikePng(bytes)) {
            if (libpng.have) {
                // Measured about 1.6x our own reader on a real palette tile,
                // and it reads the shapes ours declines.
                if (libpng.decodeWithin(a, bytes, Decoder.max_dim)) |i| {
                    return .{ .w = i.w, .h = i.h, .rgba = i.rgba };
                } else |e| if (e != error.Unsupported) return null;
            } else if (png.readWithin(a, bytes, Decoder.max_dim)) |i| {
                return .{ .w = i.w, .h = i.h, .rgba = i.rgba };
            } else |e| if (e != error.Unsupported) return null;
        }
        const d = self.decoder orelse return null;
        const img = d.decode(d.ptr, a, bytes) orelse return null;
        // The upload reads w * h * 4 bytes, whatever the decoder gave.
        if (img.w == 0 or img.h == 0 or img.w > Decoder.max_dim or img.h > Decoder.max_dim) return null;
        if (img.rgba.len != @as(usize, img.w) * img.h * 4) return null;
        return img;
    }
};

// ---- tests -----------------------------------------------------------------

const testing = std.testing;

// A source backed by a fixed table of encoded tiles, so the cache's own
// behavior is under test rather than a decoder's.
const FakeSource = struct {
    tiles: std.AutoHashMapUnmanaged(u64, []const u8) = .empty,
    /// While set, every fetch parks instead of answering.
    park: bool = false,
    /// While set, every fetch fails.
    fail: std.atomic.Value(bool) = .init(false),
    fetches: std.atomic.Value(u32) = .init(0),

    fn fetch(ptr: ?*anyopaque, gpa: Allocator, id: coord.TileId) Fetch {
        const self: *FakeSource = @ptrCast(@alignCast(ptr.?));
        _ = self.fetches.fetchAdd(1, .monotonic);
        if (self.park) return .not_ready;
        if (self.fail.load(.monotonic)) return .failed;
        const bytes = self.tiles.get(coord.zxyToTileId(id.z, id.x, id.y)) orelse return .empty;
        return .{ .bytes = gpa.dupe(u8, bytes) catch return .failed };
    }

    fn source(self: *FakeSource) Source {
        return .{ .ptr = self, .fetch = fetch, .encoding = .mvt };
    }
};

/// The smallest MVT that decodes: one layer, no features.
fn emptyLayerTile(a: Allocator, name: []const u8) ![]const u8 {
    var buf: std.ArrayListUnmanaged(u8) = .empty;
    // layer 3 (length-delimited): { version=15:2, name=1:name, extent=5:4096 }
    var layer: std.ArrayListUnmanaged(u8) = .empty;
    defer layer.deinit(a);
    try layer.appendSlice(a, &.{ 15 << 3 | 0, 2 }); // version = 2
    try layer.appendSlice(a, &.{ 1 << 3 | 2, @intCast(name.len) });
    try layer.appendSlice(a, name);
    try layer.appendSlice(a, &.{ 5 << 3 | 0, 0x80, 0x20 }); // extent = 4096
    try buf.appendSlice(a, &.{ 3 << 3 | 2, @intCast(layer.items.len) });
    try buf.appendSlice(a, layer.items);
    return buf.items;
}

/// Spin the owner side until `pred` holds or the budget runs out.
fn settle(cache: *Cache, pred: *const fn (*Cache) bool) bool {
    var spins: usize = 0;
    while (spins < 2000) : (spins += 1) {
        _ = cache.tick();
        if (pred(cache)) return true;
        sleepMs(1);
    }
    return false;
}

test "cache: a wanted tile decodes off-thread and lands resident" {
    const a = testing.allocator;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    var fake = FakeSource{};
    defer fake.tiles.deinit(a);
    const bytes = try emptyLayerTile(arena.allocator(), "areas");
    try fake.tiles.put(a, coord.zxyToTileId(3, 4, 2), bytes);

    var cache = Cache.init(a, .{ .workers = 2 });
    defer cache.deinit();
    const si = try cache.addSource(fake.source());

    const key = Key.of(si, .{ .z = 3, .x = 4, .y = 2 });
    try testing.expectEqual(State.loading, cache.want(key));
    try testing.expectEqual(@as(usize, 1), cache.pending());

    const Pred = struct {
        fn ready(c: *Cache) bool {
            return c.pending() == 0;
        }
    };
    try testing.expect(settle(&cache, Pred.ready));
    try testing.expectEqual(State.ready, cache.state(key).?);
    const tile = cache.get(key).?;
    try testing.expectEqual(@as(usize, 1), tile.layers.len);
    try testing.expectEqualStrings("areas", tile.layers[0].name);
    try testing.expect(cache.residentBytes() > 0);
    try testing.expect(cache.generation > 0);

    // A tile the source does not have caches as empty: asking again is free,
    // and never turns into a fetch.
    const gone = Key.of(si, .{ .z = 3, .x = 0, .y = 0 });
    _ = cache.want(gone);
    try testing.expect(settle(&cache, Pred.ready));
    try testing.expectEqual(State.empty, cache.state(gone).?);
    const after = fake.fetches.load(.monotonic);
    _ = cache.want(gone);
    _ = cache.tick();
    try testing.expectEqual(after, fake.fetches.load(.monotonic));
}

test "cache: a parked request is never remembered as empty" {
    const a = testing.allocator;
    var fake = FakeSource{ .park = true };
    defer fake.tiles.deinit(a);

    var cache = Cache.init(a, .{ .workers = 1 });
    defer cache.deinit();
    const si = try cache.addSource(fake.source());
    const key = Key.of(si, .{ .z = 3, .x = 4, .y = 2 });

    _ = cache.want(key);
    const Pred = struct {
        fn forgotten(c: *Cache) bool {
            return c.slots.count() == 0;
        }
    };
    // The slot is dropped, not cached: the source said "not yet".
    try testing.expect(settle(&cache, Pred.forgotten));
    try testing.expect(cache.state(key) == null);

    // So the next frame asks again — this is the whole point of the rule.
    const before = fake.fetches.load(.monotonic);
    _ = cache.want(key);
    var spins: usize = 0;
    while (spins < 500 and fake.fetches.load(.monotonic) == before) : (spins += 1) {
        _ = cache.tick();
        sleepMs(1);
    }
    try testing.expect(fake.fetches.load(.monotonic) > before);
}

test "cache: a failed fetch is asked again, each time after a longer wait" {
    const a = testing.allocator;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    var fake = FakeSource{ .fail = .init(true) };
    defer fake.tiles.deinit(a);
    try fake.tiles.put(a, coord.zxyToTileId(3, 4, 2), try emptyLayerTile(arena.allocator(), "areas"));
    var cache = Cache.init(a, .{ .workers = 1 });
    defer cache.deinit();
    const si = try cache.addSource(fake.source());
    const key = Key.of(si, .{ .z = 3, .x = 4, .y = 2 });

    const Pred = struct {
        fn answered(c: *Cache) bool {
            var it = c.slots.valueIterator();
            const s = it.next() orelse return false;
            return s.state != .loading and !s.asking;
        }
    };
    _ = cache.want(key);
    try testing.expect(settle(&cache, Pred.answered));
    try testing.expectEqual(State.failed, cache.want(key));
    const waits = [_]f64{ 1_000, 2_000, 4_000, 8_000, 16_000, 32_000, 60_000, 60_000, 60_000 };
    for (waits, 1..) |wait, n| {
        cache.advance(wait - 1);
        try testing.expectEqual(State.failed, cache.want(key));
        try testing.expect(Pred.answered(&cache));
        try testing.expectEqual(@as(u32, @intCast(n)), fake.fetches.load(.monotonic));
        cache.advance(1);
        // The view keeps its answer while the source looks again.
        try testing.expectEqual(State.failed, cache.want(key));
        try testing.expectEqual(@as(usize, 0), cache.pending());
        try testing.expect(settle(&cache, Pred.answered));
    }
    fake.fail.store(false, .monotonic);
    cache.advance(60_000);
    _ = cache.want(key);
    try testing.expect(settle(&cache, Pred.answered));
    try testing.expectEqual(State.ready, cache.want(key));
}

test "cache: a tile that does not decode is not asked again" {
    const a = testing.allocator;
    var fake = FakeSource{};
    defer fake.tiles.deinit(a);
    try fake.tiles.put(a, coord.zxyToTileId(3, 4, 2), "\xff\xff\xff");
    var cache = Cache.init(a, .{ .workers = 1 });
    defer cache.deinit();
    const key = Key.of(try cache.addSource(fake.source()), .{ .z = 3, .x = 4, .y = 2 });
    _ = cache.want(key);
    const Pred = struct {
        fn done(c: *Cache) bool {
            return c.pending() == 0;
        }
    };
    try testing.expect(settle(&cache, Pred.done));
    cache.advance(1e9);
    try testing.expectEqual(State.failed, cache.want(key));
    try testing.expectEqual(@as(usize, 0), cache.reqs.items.len);
}

test "cache: a damaged entry of an archive in a library is a failure, not an empty tile" {
    const a = testing.allocator;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const archive = try pmtiles.testBuildArchive(arena.allocator(), &.{
        .{ .z = 1, .x = 0, .y = 0, .payload = "a tile" },
    }, .{ .tile_comp = .gzip });
    var reader = try pmtiles.Reader.init(a, archive);
    defer reader.deinit();
    reader.header.min_lon_e7 = -1_800_000_000;
    reader.header.max_lon_e7 = 1_800_000_000;
    reader.header.min_lat_e7 = -850_000_000;
    reader.header.max_lat_e7 = 850_000_000;
    var lib = PmtilesLibrary.init(a);
    defer lib.deinit();
    try lib.add(&reader);
    const src = lib.source();

    const good = src.fetch(src.ptr, arena.allocator(), .{ .z = 1, .x = 0, .y = 0 });
    try testing.expectEqualStrings("a tile", good.bytes);
    archive[reader.header.tile_data_offset] = 0; // The first byte of the gzip mark.
    try testing.expect(src.fetch(src.ptr, arena.allocator(), .{ .z = 1, .x = 0, .y = 0 }) == .failed);
    try testing.expect(src.fetch(src.ptr, arena.allocator(), .{ .z = 1, .x = 1, .y = 1 }) == .empty);
}

/// Reads a picture of its own: the first bytes of a JPEG, then the width and
/// the height divided by 256. A cut one has no size.
const FakeDecoder = struct {
    calls: std.atomic.Value(u32) = .init(0),
    lie: bool = false,

    fn decode(ptr: ?*anyopaque, arena: Allocator, bytes: []const u8) ?Image {
        const self: *FakeDecoder = @ptrCast(@alignCast(ptr.?));
        _ = self.calls.fetchAdd(1, .monotonic);
        if (bytes.len != 5 or !std.mem.startsWith(u8, bytes, "\xff\xd8\xff")) return null;
        const w = @as(u32, bytes[3]) * 256;
        const h = @as(u32, bytes[4]) * 256;
        const px = arena.alloc(u8, w * h * 4) catch return null;
        @memset(px, 0x40);
        return .{ .w = w, .h = h, .rgba = if (self.lie) px[0..px.len -| 1] else px };
    }
};

test "cache: the decoder of the host reads the pictures that charttable does not" {
    const a = testing.allocator;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const good_png = try png.encode(arena.allocator(), &.{ 1, 2, 3, 255 }, 1, 1);
    var deep: [libpng.gray16_interlaced.len / 2]u8 = undefined;
    const Case = struct { bytes: []const u8, size: u32, asks: u32 };
    const cases = [_]Case{
        .{ .bytes = "\xff\xd8\xff\x01\x01", .size = 256, .asks = 1 },
        .{ .bytes = "\xff\xd8\xff\x02\x02", .size = 512, .asks = 1 },
        .{ .bytes = "\xff\xd8\xff\x02", .size = 0, .asks = 1 }, // cut
        .{ .bytes = "\xff\xd8\xff\x00\x00", .size = 0, .asks = 1 }, // no pixels
        .{ .bytes = "<html>", .size = 0, .asks = 1 },
        .{ .bytes = good_png, .size = 1, .asks = 0 },
        .{ .bytes = good_png[0 .. good_png.len / 2], .size = 0, .asks = 0 }, // a damaged PNG
        .{ .bytes = try std.fmt.hexToBytes(&deep, libpng.gray16_interlaced), .size = 0, .asks = 1 },
    };
    for ([_]?FakeDecoder{ .{}, .{ .lie = true }, null }) |maybe| {
        for (cases) |c| {
            var fake = FakeSource{};
            defer fake.tiles.deinit(a);
            try fake.tiles.put(a, coord.zxyToTileId(3, 4, 2), c.bytes);
            var cache = Cache.init(a, .{ .workers = 1 });
            defer cache.deinit();
            var decoder = maybe orelse FakeDecoder{};
            if (maybe != null) try cache.setDecoder(.{ .ptr = &decoder, .decode = FakeDecoder.decode });
            var src = fake.source();
            src.kind = .raster;
            const key = Key.of(try cache.addSource(src), .{ .z = 3, .x = 4, .y = 2 });
            _ = cache.want(key);
            const Pred = struct {
                fn done(cc: *Cache) bool {
                    return cc.pending() == 0;
                }
            };
            try testing.expect(settle(&cache, Pred.done));
            // charttable reads the PNG itself in each of the three rounds.
            const reads = c.size > 0 and (c.asks == 0 or (maybe != null and !maybe.?.lie));
            try testing.expectEqual(if (reads) State.ready else State.failed, cache.state(key).?);
            if (reads) try testing.expectEqual(c.size, cache.getRaster(key).?.w);
            try testing.expectEqual(if (maybe == null) 0 else c.asks, decoder.calls.load(.monotonic));
            try testing.expectError(error.HasSources, cache.setDecoder(null));
        }
    }
}

test "cache: eviction drops the least recently wanted and keeps this tick's" {
    const a = testing.allocator;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    var fake = FakeSource{};
    defer fake.tiles.deinit(a);
    for (0..8) |i| {
        const bytes = try emptyLayerTile(arena.allocator(), "areas");
        try fake.tiles.put(a, coord.zxyToTileId(3, @intCast(i), 0), bytes);
    }

    // A budget of one byte: every tick evicts everything not wanted right now.
    var cache = Cache.init(a, .{ .workers = 2, .budget_bytes = 1 });
    defer cache.deinit();
    const si = try cache.addSource(fake.source());

    const Pred = struct {
        fn ready(c: *Cache) bool {
            return c.pending() == 0;
        }
    };
    for (0..8) |i| {
        _ = cache.want(Key.of(si, .{ .z = 3, .x = @intCast(i), .y = 0 }));
    }
    try testing.expect(settle(&cache, Pred.ready));
    // Everything landed, then aged out: the cache holds nothing over budget.
    var spins: usize = 0;
    while (spins < 100 and cache.residentBytes() > cache.opts.budget_bytes) : (spins += 1) {
        _ = cache.tick();
    }
    try testing.expect(cache.residentBytes() <= cache.opts.budget_bytes);
}

test "cache: a removed source takes its tiles, and its place is free" {
    const a = testing.allocator;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    var one = FakeSource{};
    defer one.tiles.deinit(a);
    var two = FakeSource{};
    defer two.tiles.deinit(a);
    const id = coord.TileId{ .z = 3, .x = 4, .y = 2 };
    try one.tiles.put(a, coord.zxyToTileId(3, 4, 2), try emptyLayerTile(arena.allocator(), "one"));
    try two.tiles.put(a, coord.zxyToTileId(3, 4, 2), try emptyLayerTile(arena.allocator(), "two"));

    var cache = Cache.init(a, .{ .workers = 1 });
    defer cache.deinit();
    const other = try cache.addSource(two.source());
    const i = try cache.addSource(one.source());
    const Settled = struct {
        fn pred(c: *Cache) bool {
            return c.pending() == 0;
        }
    };
    _ = cache.want(Key.of(i, id));
    _ = cache.want(Key.of(other, id));
    try testing.expect(settle(&cache, Settled.pred));
    try testing.expectEqualStrings("one", cache.get(Key.of(i, id)).?.layers[0].name);

    cache.removeSource(i);
    try testing.expect(!cache.hasSource(i));
    try testing.expect(cache.state(Key.of(i, id)) == null);
    try testing.expect(cache.get(Key.of(other, id)) != null);

    // The next source has the place, and none of the tiles.
    try testing.expectEqual(i, try cache.addSource(two.source()));
    _ = cache.want(Key.of(i, id));
    try testing.expect(settle(&cache, Settled.pred));
    try testing.expectEqualStrings("two", cache.get(Key.of(i, id)).?.layers[0].name);
}

test "cache: a tile that was on its way when its source went does not land" {
    const a = testing.allocator;
    var cache = Cache.init(a, .{ .workers = 0 });
    defer cache.deinit();
    var fake = FakeSource{};
    defer fake.tiles.deinit(a);
    const i = try cache.addSource(fake.source());
    const key = Key.of(i, .{ .z = 3, .x = 4, .y = 2 });
    const late = Result{ .key = key.pack(), .state = .empty, .epoch = cache.epochs[i] };

    cache.removeSource(i);
    _ = try cache.addSource(fake.source());
    try testing.expectEqual(State.loading, cache.want(key));
    try cache.results.append(a, late);
    _ = cache.tick();
    try testing.expectEqual(State.loading, cache.state(key).?);
}

test "Key round-trips a tile id through 64 bits" {
    const far = (1 << Key.max_zoom) - 1;
    const id = coord.TileId{ .z = Key.max_zoom, .x = far, .y = far - 1, .variant = 11 };
    const k = Key.of(5, id);
    try testing.expectEqual(id, k.tileId());
    try testing.expectEqual(5, k.source);
    try testing.expectEqual(@as(usize, 8), @sizeOf(Key));
    // The four corners of each level, with the last source and the last variant.
    var seen = std.AutoHashMap(u64, void).init(testing.allocator);
    defer seen.deinit();
    var tiles: usize = 0;
    for (0..Key.max_zoom + 1) |z| {
        const last = (@as(u32, 1) << @intCast(z)) - 1;
        for ([_][2]u32{ .{ 0, 0 }, .{ last, 0 }, .{ 0, last }, .{ last, last } }, 0..) |xy, i| {
            if (z == 0 and i > 0) break;
            const at = coord.TileId{ .z = @intCast(z), .x = xy[0], .y = xy[1], .variant = 15 };
            const key = Key.of(max_sources - 1, at);
            try testing.expectEqual(at, key.tileId());
            try testing.expectEqual(max_sources - 1, key.source);
            try seen.put(key.pack(), {});
            tiles += 1;
        }
    }
    try testing.expectEqual(tiles, seen.count());
}

test "Encoding follows the source's spec hint" {
    try testing.expectEqual(Encoding.mvt, Encoding.parse(null));
    try testing.expectEqual(Encoding.mvt, Encoding.parse("mvt"));
    try testing.expectEqual(Encoding.mlt, Encoding.parse("mlt"));
    try testing.expectEqual(Encoding.mvt, Encoding.parse("something else"));
}

test "cache: a refreshed source is asked again, and the old answer stays until then" {
    const a = testing.allocator;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const bytes = try emptyLayerTile(arena.allocator(), "areas");
    var old = FakeSource{};
    defer old.tiles.deinit(a);
    try old.tiles.put(a, coord.zxyToTileId(3, 4, 2), bytes);
    var next = FakeSource{ .fail = .init(true) };
    defer next.tiles.deinit(a);
    try next.tiles.put(a, coord.zxyToTileId(3, 4, 2), bytes);
    try next.tiles.put(a, coord.zxyToTileId(3, 0, 0), bytes);

    var cache = Cache.init(a, .{ .workers = 1 });
    defer cache.deinit();
    const si = try cache.addSource(old.source());
    const here = Key.of(si, .{ .z = 3, .x = 4, .y = 2 });
    const gone = Key.of(si, .{ .z = 3, .x = 0, .y = 0 });
    const both = [_]Key{ here, gone };
    const Wait = struct {
        fn answered(c: *Cache, keys: []const Key) !void {
            for (0..2000) |_| {
                _ = c.tick();
                var left: usize = 0;
                for (keys) |k| {
                    _ = c.want(k);
                    if (c.isPending(k)) left += 1;
                }
                if (left == 0) return;
                sleepMs(1);
            }
            return error.NoAnswer;
        }
    };
    try Wait.answered(&cache, &both);
    try testing.expectEqual(State.empty, cache.state(gone).?);
    const held = cache.residentBytes();
    const epoch = cache.tileEpoch(here).?;

    // The new source fails at first: the view keeps what it has.
    cache.refreshSource(si, next.source());
    try testing.expect(cache.isPending(here) and cache.isPending(gone));
    try testing.expect(cache.get(here) != null);
    try Wait.answered(&cache, &both);
    try testing.expect(cache.get(here) != null);
    try testing.expectEqual(State.empty, cache.state(gone).?);
    try testing.expectEqual(epoch, cache.tileEpoch(here).?);

    // And it is asked again after the wait.
    next.fail.store(false, .monotonic);
    cache.advance(retry_first_ms);
    for (0..2000) |_| {
        _ = cache.want(here);
        _ = cache.want(gone);
        _ = cache.tick();
        if (cache.state(gone).? == .ready and cache.tileEpoch(here).? != epoch) break;
        sleepMs(1);
    }
    try testing.expectEqual(State.ready, cache.state(gone).?);
    try testing.expect(cache.tileEpoch(here).? != epoch);
    try testing.expectEqual(held * 2, cache.residentBytes());
}

test "cache: the pixels of a refreshed picture stay until the scene lets them go" {
    const a = testing.allocator;
    const Picture = struct {
        fn fetch(_: ?*anyopaque, gpa: Allocator, _: coord.TileId) Fetch {
            return .{ .bytes = gpa.dupe(u8, "picture") catch return .failed };
        }
        fn decode(_: ?*anyopaque, gpa: Allocator, _: []const u8) ?Image {
            const px = gpa.dupe(u8, &.{ 1, 2, 3, 255 }) catch return null;
            return .{ .w = 1, .h = 1, .rgba = px };
        }
    };
    var cache = Cache.init(a, .{ .workers = 1 });
    defer cache.deinit();
    try cache.setDecoder(.{ .ptr = null, .decode = Picture.decode });
    const src = Source{ .fetch = Picture.fetch, .kind = .raster };
    const si = try cache.addSource(src);
    const key = Key.of(si, .{ .z = 3, .x = 4, .y = 2 });
    var old: []const u8 = &.{};
    for (0..2) |round| {
        for (0..2000) |_| {
            _ = cache.want(key);
            _ = cache.tick();
            if (!cache.isPending(key)) break;
            sleepMs(1);
        }
        const now = cache.getRaster(key).?.rgba;
        if (round == 1) try testing.expect(now.ptr != old.ptr);
        old = if (round == 0) now else old;
        if (round == 0) cache.refreshSource(si, src);
    }
    // The testing allocator would fail this read on memory that is gone.
    try testing.expectEqualSlices(u8, &.{ 1, 2, 3, 255 }, old);
    try testing.expectEqual(@as(usize, 1), cache.retired.items.len);
    cache.freeRetired();
    try testing.expectEqual(@as(usize, 0), cache.retired.items.len);
}
