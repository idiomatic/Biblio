//! The typed C interface: one function per operation, with C arguments and C structs in place
//! of JSON. See include/biblio.h for the declarations and core/README.md for the contract.
//!
//! Results come back through an out-parameter as a single allocation owned by the result
//! (strings and arrays included), freed with that type's `biblio_<type>_free`. Failures return
//! a `biblio_result` code and, if the caller passes a `biblio_error`, a message for people.

const std = @import("std");
const Allocator = std.mem.Allocator;
const root = @import("root.zig");
const models = @import("models.zig");
const library = @import("library.zig");
const html = @import("html.zig");
const icon = @import("icon.zig");
const client_mod = @import("client.zig");
const Client = client_mod.Client;
const Failure = client_mod.Failure;
const sync = @import("sync.zig");

const gpa = sync.allocator;
const Handle = root.Handle;

// MARK: Types

pub const Result = enum(c_int) {
    ok = 0,
    sign_in_required,
    missing_credentials,
    login_failed,
    http,
    network,
    unexpected,
    not_a_library,
    bad_request,
    out_of_memory,
    /// The library refused a hold because the account has as many as it allows.
    hold_limit,

    fn fromKind(kind: []const u8) Result {
        const map = std.StaticStringMap(Result).initComptime(.{
            .{ "signInRequired", .sign_in_required }, .{ "missingCredentials", .missing_credentials },
            .{ "loginFailed", .login_failed },        .{ "http", .http },
            .{ "network", .network },                 .{ "notALibrary", .not_a_library },
            .{ "badRequest", .bad_request },          .{ "outOfMemory", .out_of_memory },
            .{ "holdLimit", .hold_limit },
        });
        return map.get(kind) orelse .unexpected;
    }
};

pub const Error = extern struct {
    kind: Result = .ok,
    /// The HTTP status for `http` errors, else 0.
    status: c_int = 0,
    /// For people; allocated with biblio_alloc. Free with biblio_error_clear.
    message: ?[*:0]u8 = null,
};

pub const Pair = extern struct { key: [*:0]const u8, value: [*:0]const u8 };
const Str = [*:0]const u8;
const OptStr = ?[*:0]const u8;

pub const Bib = extern struct {
    id: Str,
    title: Str,
    subtitle: OptStr,
    authors: [*]const Str,
    authors_count: usize,
    format: Str,
    publication_date: OptStr,
    edition: OptStr,
    call_number: OptStr,
    summary: OptStr,
    jacket_small: OptStr,
    jacket_large: OptStr,
    material_type: Str,
    holdable: bool,
    status: OptStr,
    held_copies: i64,
    available_copies: i64,
    total_copies: i64,
    on_order_copies: i64,
    /// The library's own code; `format` may refine it (4K Blu-ray filed as Blu-ray).
    library_format: Str,
};

pub const Hold = extern struct {
    id: Str,
    metadata_id: Str,
    status: Str,
    has_position: bool,
    position: i64,
    pickup_location: OptStr,
    expiry_date: OptStr,
    pickup_by_date: OptStr,
    suspend_end_date: OptStr,
    can_cancel: bool,
    /// An eBook or downloadable audiobook: checked out online once ready (biblio_check_out).
    digital: bool,
};

pub const Checkout = extern struct {
    id: Str,
    metadata_id: Str,
    status: OptStr,
    due_date: OptStr,
    checkout_date: OptStr,
    has_times_renewed: bool,
    times_renewed: i64,
    /// An eBook or downloadable audiobook: it expires by itself on its due date, never overdue.
    digital: bool,
    /// The library lets it be returned early (biblio_return_checkout).
    can_return: bool,
};

pub const HistoryEntry = extern struct {
    id: Str,
    metadata_id: Str,
    checkout_date: OptStr,
    returned_date: OptStr,
};

pub const AccountStatus = extern struct {
    kind: Str,
    ready: bool,
    has_position: bool,
    position: i64,
    due: OptStr,
};

pub const ListEntry = extern struct {
    id: Str,
    bib: Bib,
    kind: Str,
    server_index: i64,
    hold: ?*const Hold,
    checkout: ?*const Checkout,
    history: ?*const HistoryEntry,
    account_status: ?*const AccountStatus,
};

pub const FacetValue = extern struct { value: Str, count: i64 };
pub const Facet = extern struct { id: Str, values: [*]const FacetValue, values_count: usize };

pub const ListPage = extern struct {
    owner: ?*anyopaque,
    entries: [*]const ListEntry,
    entries_count: usize,
    page: i64,
    pages: i64,
    count: i64,
    page_size: i64,
    facets: [*]const Facet,
    facets_count: usize,
    sort_options: [*]const Str,
    sort_options_count: usize,
    applied_sort: OptStr,
};

pub const Copy = extern struct {
    id: Str,
    branch: Str,
    status: Str,
    is_available: bool,
    collection: OptStr,
    call_number: OptStr,
    due_date: OptStr,
    is_on_order: bool,
    kind: Str,
};
pub const CopyList = extern struct { owner: ?*anyopaque, items: [*]const Copy, items_count: usize };

pub const DetailField = extern struct { label: Str, values: [*]const Str, values_count: usize };
pub const DetailList = extern struct {
    owner: ?*anyopaque,
    items: [*]const DetailField,
    items_count: usize,
    /// The Edition field's index in `items`, or -1. Last, so apps built against the earlier
    /// layout keep working.
    edition_index: i64 = -1,
};

pub const Location = extern struct { id: Str, name: Str };
pub const LocationList = extern struct { owner: ?*anyopaque, items: [*]const Location, items_count: usize };

pub const Patron = extern struct {
    owner: ?*anyopaque,
    user_id: i64,
    account_id: i64,
    name: Str,
    email: OptStr,
    language: Str,
    barcode: OptStr,
    preferred_pickup: OptStr,
    has_borrowing_history_enabled: bool,
    borrowing_history_enabled: bool,
    /// Last, so apps built against the earlier layout keep working.
    first_name: OptStr = null,
};

pub const LibraryInfo = extern struct {
    owner: ?*anyopaque,
    subdomain: Str,
    name: Str,
    short_name: OptStr,
    primary_color: OptStr,
    website: OptStr,
    labels: [*]const Pair,
    labels_count: usize,
    languages: [*]const Str,
    languages_count: usize,
    users: [*]const Str,
    users_count: usize,
};

pub const DirectoryEntry = extern struct { name: Str, website: OptStr, region: OptStr, logo: OptStr };
pub const DirectoryPage = extern struct { owner: ?*anyopaque, entries: [*]const DirectoryEntry, entries_count: usize, next: OptStr };

pub const Refusal = extern struct { hold_id: Str, reason: Str };
pub const RefusalList = extern struct { owner: ?*anyopaque, items: [*]const Refusal, items_count: usize };

pub const AccountSettings = extern struct { owner: ?*anyopaque, email: OptStr, pickup: OptStr, language: OptStr };

pub const FetchStatus = extern struct { owner: ?*anyopaque, active: u32, title: OptStr, url: OptStr, bytes: u64 };

pub const SearchQuery = extern struct {
    query: Str,
    /// "smart" (NULL) or "bl".
    search_type: OptStr = null,
    filters: ?[*]const Pair = null,
    filter_count: usize = 0,
    /// 1-based; 0 means 1.
    page: i64 = 0,
    sort: OptStr = null,
    format: OptStr = null,
};

pub const HoldRef = extern struct { id: Str, metadata_id: Str };

// MARK: Converting Zig results to C structs

/// "metadata_id" → "metadataId"
fn camelCase(comptime name: []const u8) []const u8 {
    comptime var out: []const u8 = "";
    comptime var upper = false;
    inline for (name) |ch| {
        if (ch == '_') {
            upper = true;
        } else {
            out = out ++ [_]u8{if (upper) std.ascii.toUpper(ch) else ch};
            upper = false;
        }
    }
    return out;
}

fn length(v: anytype) usize {
    const V = @TypeOf(v);
    if (V == std.json.ArrayHashMap([]const u8)) return v.map.count();
    return v.len;
}

/// Converts a Zig struct to the C struct with the same fields in snake_case. Strings gain a NUL;
/// slices become a pointer plus `<name>_count`; optional numbers and booleans set `has_<name>`;
/// optional structs become nullable pointers.
fn convert(comptime Ext: type, a: Allocator, src: anytype) Allocator.Error!Ext {
    var out: Ext = undefined;
    const info = @typeInfo(Ext).@"struct";
    inline for (info.field_names, info.field_types) |name, T| {
        if (comptime std.mem.eql(u8, name, "owner")) {
            out.owner = null;
        } else if (comptime std.mem.startsWith(u8, name, "has_") or std.mem.endsWith(u8, name, "_count")) {
            // Set with the field they describe.
        } else {
            const v = @field(src, camelCase(name));
            @field(out, name) = try value(T, a, v);
            if (@hasField(Ext, "has_" ++ name)) @field(out, "has_" ++ name) = v != null;
            if (@hasField(Ext, name ++ "_count")) @field(out, name ++ "_count") = length(v);
        }
    }
    return out;
}

fn value(comptime D: type, a: Allocator, v: anytype) Allocator.Error!D {
    const V = @TypeOf(v);
    if (D == Str) return (try a.dupeSentinel(u8, v, 0)).ptr;
    if (D == OptStr) {
        if (V == []const u8) return (try a.dupeSentinel(u8, v, 0)).ptr;
        return if (v) |s| (try a.dupeSentinel(u8, s, 0)).ptr else null;
    }
    if (D == bool) return if (V == ?bool) v orelse false else v;
    if (D == i64 or D == u32 or D == u64) {
        return if (@typeInfo(V) == .optional) @intCast(v orelse 0) else @intCast(v);
    }
    if (D == [*]const Str) {
        const out = try a.alloc(Str, v.len);
        for (v, 0..) |s, i| out[i] = (try a.dupeSentinel(u8, s, 0)).ptr;
        return out.ptr;
    }
    if (D == [*]const Pair) {
        const out = try a.alloc(Pair, v.map.count());
        var it = v.map.iterator();
        var i: usize = 0;
        while (it.next()) |e| : (i += 1) {
            out[i] = .{ .key = (try a.dupeSentinel(u8, e.key_ptr.*, 0)).ptr, .value = (try a.dupeSentinel(u8, e.value_ptr.*, 0)).ptr };
        }
        return out.ptr;
    }
    switch (@typeInfo(D)) {
        .@"struct" => return convert(D, a, v),
        .pointer => |p| {
            const E = p.child;
            if (p.size == .many) {
                const out = try a.alloc(E, v.len);
                for (v, 0..) |item, i| out[i] = try convert(E, a, item);
                return out.ptr;
            }
        },
        .optional => |o| {
            const E = @typeInfo(o.child).pointer.child;
            const item = v orelse return null;
            const out = try a.create(E);
            out.* = try convert(E, a, item);
            return out;
        },
        else => {},
    }
    @compileError("no conversion from " ++ @typeName(V) ++ " to " ++ @typeName(D));
}

/// Builds a result in its own arena (recorded in `owner`) and hands it to the caller. A slice
/// becomes a list type's `items`.
fn deliver(comptime Ext: type, src: anytype, out: ?*?*Ext, err: ?*Error) Result {
    if (@hasField(Ext, "items") and @typeInfo(@TypeOf(src)) == .pointer) return deliver(Ext, .{ .items = src }, out, err);
    const arena = gpa.create(std.heap.ArenaAllocator) catch return outOfMemory(err);
    arena.* = .init(gpa);
    const result = arena.allocator().create(Ext) catch return releaseAnd(arena, err);
    result.* = convert(Ext, arena.allocator(), src) catch return releaseAnd(arena, err);
    result.owner = arena;
    if (out) |o| o.* = result else freeOwned(result);
    return .ok;
}

fn releaseAnd(arena: *std.heap.ArenaAllocator, err: ?*Error) Result {
    arena.deinit();
    gpa.destroy(arena);
    return outOfMemory(err);
}

fn freeOwned(result: ?*anyopaque) void {
    const p = result orelse return;
    // Every result struct starts with its `owner` arena.
    const owner: *?*anyopaque = @ptrCast(@alignCast(p));
    const arena: *std.heap.ArenaAllocator = @ptrCast(@alignCast(owner.* orelse return));
    arena.deinit();
    gpa.destroy(arena);
}

fn fail(err: ?*Error, f: Failure) Result {
    const kind = Result.fromKind(f.kind);
    if (err) |e| e.* = .{ .kind = kind, .status = if (f.status) |s| s else 0, .message = root.hostString(f.message) };
    return kind;
}

fn outOfMemory(err: ?*Error) Result {
    return fail(err, .{ .kind = "outOfMemory", .message = "Out of memory." });
}

fn badRequest(err: ?*Error, message: []const u8) Result {
    return fail(err, .{ .kind = "badRequest", .message = message });
}

fn opt(s: OptStr) ?[]const u8 {
    return if (s) |p| std.mem.span(p) else null;
}

fn labelsFrom(a: Allocator, labels: ?[*]const Pair, count: usize) std.json.Value {
    var map: std.json.ObjectMap = .empty;
    if (labels) |l| for (l[0..count]) |p| {
        map.put(a, std.mem.span(p.key), .{ .string = std.mem.span(p.value) }) catch {};
    };
    return .{ .object = map };
}

/// Scratch memory for one call, and the client it runs on.
const Work = struct {
    arena: std.heap.ArenaAllocator,
    failure: Failure = .{ .kind = "unexpected", .message = "Something went wrong." },

    fn init() Work {
        return .{ .arena = .init(gpa) };
    }
    fn deinit(w: *Work) void {
        w.arena.deinit();
    }
    fn a(w: *Work) Allocator {
        return w.arena.allocator();
    }
};

fn clientOf(h: ?*Handle, err: ?*Error) ?*Client {
    if (h) |x| return x.client;
    _ = badRequest(err, "This operation needs a client.");
    return null;
}

// MARK: Library operations (no client)

/// The catalog subdomain for what someone typed, or NULL. Free with biblio_free.
pub export fn biblio_subdomain_from(input: Str) ?[*:0]u8 {
    var w = Work.init();
    defer w.deinit();
    return root.hostString(library.subdomainFrom(w.a(), std.mem.span(input)) orelse return null);
}

pub export fn biblio_library_info(subdomain: Str, out: ?*?*LibraryInfo, err: ?*Error) Result {
    var w = Work.init();
    defer w.deinit();
    var message: []const u8 = "The library could not be reached.";
    const info = root.lookup().info(w.a(), std.mem.span(subdomain), &message) catch |e|
        return fail(err, .{ .kind = if (e == error.Transport) "network" else "notALibrary", .message = message });
    return deliver(LibraryInfo, info, out, err);
}

pub export fn biblio_library_exists(subdomain: Str) bool {
    var w = Work.init();
    defer w.deinit();
    return root.lookup().exists(w.a(), std.mem.span(subdomain));
}

/// `url` NULL for the first page, then each page's `next` until it is NULL.
pub export fn biblio_directory_page(url: OptStr, out: ?*?*DirectoryPage, err: ?*Error) Result {
    var w = Work.init();
    defer w.deinit();
    const page = root.lookup().directoryPage(w.a(), opt(url)) catch
        return fail(err, .{ .kind = "network", .message = "The library directory could not be loaded." });
    return deliver(DirectoryPage, page, out, err);
}

/// The catalog subdomain for a directory entry, or NULL. Free with biblio_free.
pub export fn biblio_resolve_subdomain(name: Str, website: OptStr) ?[*:0]u8 {
    var w = Work.init();
    defer w.deinit();
    return root.hostString(root.lookup().resolveSubdomain(w.a(), std.mem.span(name), opt(website)) orelse return null);
}

/// Free with biblio_free. `labels` may be NULL.
pub export fn biblio_format_name(code: Str, labels: ?[*]const Pair, label_count: usize) ?[*:0]u8 {
    var w = Work.init();
    defer w.deinit();
    return root.hostString(library.formatName(w.a(), .of(labelsFrom(w.a(), labels, label_count)), std.mem.span(code)));
}

/// Free with biblio_free. `labels` may be NULL.
pub export fn biblio_sort_name(id: Str, labels: ?[*]const Pair, label_count: usize) ?[*:0]u8 {
    var w = Work.init();
    defer w.deinit();
    return root.hostString(library.sortName(w.a(), .of(labelsFrom(w.a(), labels, label_count)), std.mem.span(id)));
}

/// "#RRGGBB", or NULL if `hex` isn't a color. Free with biblio_free.
pub export fn biblio_readable_tint(hex: Str, dark: bool) ?[*:0]u8 {
    var buf: [7]u8 = undefined;
    return root.hostString(library.readableTint(std.mem.span(hex), dark, &buf) orelse return null);
}

/// The format codes with built-in names, for format pickers. Static; don't free.
pub export fn biblio_format_codes(count: *usize) [*]const [*:0]const u8 {
    count.* = library.format_codes.len;
    return &library.format_codes;
}

/// Bar and space widths in narrow units, bar first, or NULL. Free with biblio_free.
pub export fn biblio_barcode(value_: Str, symbology: models.Symbology, count: *usize) ?[*]f64 {
    var w = Work.init();
    defer w.deinit();
    const widths = models.barcode(w.a(), symbology, std.mem.span(value_)) orelse return null;
    const mem = root.biblio_alloc(@max(1, widths.len) * @sizeOf(f64)) orelse return null;
    const out: [*]f64 = @ptrCast(@alignCast(mem));
    @memcpy(out[0..widths.len], widths);
    count.* = widths.len;
    return out;
}

/// Where a hold's status falls: ready, in transit, waiting, or paused (the status sort's order).
pub const HoldRank = enum(c_int) { ready = 0, in_transit, waiting, paused };

pub export fn biblio_hold_status_rank(status: OptStr) HoldRank {
    return @fromBackingInt(@intCast(item_list.Item.statusRank(opt(status) orelse "")));
}

/// "Ready for pickup", "In transit", "On hold", or "Paused". Static; don't free.
pub export fn biblio_hold_status_name(status: OptStr) [*:0]const u8 {
    return switch (biblio_hold_status_rank(status)) {
        .ready => "Ready for pickup",
        .in_transit => "In transit",
        .waiting => "On hold",
        .paused => "Paused",
    };
}

/// biblio_hold_status_name for an eBook or downloadable audiobook, which is checked out online
/// rather than picked up: "Ready to check out" when ready. Static; don't free.
pub export fn biblio_digital_hold_status_name(status: OptStr) [*:0]const u8 {
    return switch (biblio_hold_status_rank(status)) {
        .ready => "Ready to check out",
        else => biblio_hold_status_name(status),
    };
}

/// The year in a publication date ("2019", "c2019.", "[2019?]", "20190312"), or the date as
/// given if it names none; NULL if `date` is. Free with biblio_free.
pub export fn biblio_year(date: OptStr) ?[*:0]u8 {
    return root.hostString(models.year(opt(date) orelse return null));
}

/// A scanned card number without Codabar start and stop characters, or NULL if it isn't one.
/// Free with biblio_free.
pub export fn biblio_card_normalize(scanned: Str) ?[*:0]u8 {
    return root.hostString(models.normalizeCard(std.mem.span(scanned)) orelse return null);
}

/// The image's bytes in `*bytes` (free with biblio_free).
pub export fn biblio_fetch_image(url: Str, bytes: *?[*]u8, len: *usize, err: ?*Error) Result {
    var w = Work.init();
    defer w.deinit();
    const res = root.lookup().fetcher.fetch(w.a(), .{ .method = "GET", .url = std.mem.span(url) }) catch
        return fail(err, .{ .kind = "network", .message = "The image could not be loaded." });
    if (res.status != 200) return fail(err, .{ .kind = "http", .status = res.status, .message = "The image could not be loaded." });
    const mem = root.biblio_alloc(@max(1, res.body.len)) orelse return outOfMemory(err);
    @memcpy(mem[0..res.body.len], res.body);
    bytes.* = mem;
    len.* = res.body.len;
    return .ok;
}

/// A library's icon (see icon.zig) in `*bytes` (free with biblio_free), or none.
pub export fn biblio_library_icon(website: OptStr, subdomain: OptStr, logo: OptStr, bytes: *?[*]u8, len: *usize) icon.Kind {
    bytes.* = null;
    len.* = 0;
    var w = Work.init();
    defer w.deinit();
    const found = icon.find(root.lookup(), w.a(), opt(website), opt(subdomain), opt(logo));
    if (found.kind == .none) return .none;
    const mem = root.biblio_alloc(@max(1, found.bytes.len)) orelse return .none;
    @memcpy(mem[0..found.bytes.len], found.bytes);
    bytes.* = mem;
    len.* = found.bytes.len;
    return found.kind;
}

/// Fills `bounds` with the logo's x, y, width and height, or returns false if it is blank.
pub export fn biblio_logo_bounds(pixels: [*]const u8, width: usize, height: usize, stride: usize, channels: usize, bounds: *[4]usize) bool {
    if (height == 0 or width == 0) return false;
    const b = icon.logoBounds(pixels[0 .. (height - 1) * stride + width * channels], width, height, stride, channels) orelse return false;
    bounds.* = .{ b.x, b.y, b.width, b.height };
    return true;
}

// MARK: Client operations

/// Runs `method` on the handle's client with `args` (its arguments between the allocator and
/// the failure) and delivers the result as an `Ext`, or just success for `void`.
fn fetch(comptime Ext: type, h: ?*Handle, out: ?*?*Ext, err: ?*Error, comptime method: anytype, args: anytype) Result {
    const c = clientOf(h, err) orelse return .bad_request;
    var w = Work.init();
    defer w.deinit();
    const result = @call(.auto, method, .{ c, w.a() } ++ args ++ .{&w.failure}) catch |e|
        return if (e == error.OutOfMemory) outOfMemory(err) else fail(err, w.failure);
    return if (Ext == void) .ok else deliver(Ext, result, out, err);
}

fn perform(h: ?*Handle, err: ?*Error, comptime method: anytype, args: anytype) Result {
    return fetch(void, h, null, err, method, args);
}

/// `language` NULL leaves it unchanged; `sample_account` < 0 leaves it unchanged.
pub export fn biblio_configure(h: ?*Handle, language: OptStr, sample_account: c_int) void {
    const c = (h orelse return).client;
    if (opt(language)) |l| c.setLanguage(l);
    if (sample_account >= 0) c.sample_account.store(sample_account != 0, .monotonic);
}

pub export fn biblio_status(h: ?*Handle, out: ?*?*FetchStatus, err: ?*Error) Result {
    const c = clientOf(h, err) orelse return .bad_request;
    var w = Work.init();
    defer w.deinit();
    c.status_mutex.lock();
    const status = .{
        .active = c.active.load(.monotonic),
        .title = if (c.status_title) |s| w.a().dupe(u8, s) catch null else null,
        .url = if (c.status_url) |s| w.a().dupe(u8, s) catch null else null,
        .bytes = c.status_bytes,
    };
    c.status_mutex.unlock();
    return deliver(FetchStatus, status, out, err);
}

pub export fn biblio_login(h: ?*Handle, force: bool, out: ?*?*Patron, err: ?*Error) Result {
    return fetch(Patron, h, out, err, Client.login, .{force});
}

/// The patron from the last sign-in, without contacting the library; `*out` is NULL if none.
pub export fn biblio_patron(h: ?*Handle, out: ?*?*Patron, err: ?*Error) Result {
    const c = clientOf(h, err) orelse return .bad_request;
    var w = Work.init();
    defer w.deinit();
    if (c.currentPatron(w.a())) |patron| return deliver(Patron, patron, out, err);
    if (out) |o| o.* = null;
    return .ok;
}

pub export fn biblio_search(h: ?*Handle, query: ?*const SearchQuery, out: ?*?*ListPage, err: ?*Error) Result {
    const q = query orelse return badRequest(err, "Search needs a query.");
    var filters: std.json.ArrayHashMap([]const u8) = .{};
    defer filters.map.deinit(gpa);
    if (q.filters) |f| for (f[0..q.filter_count]) |p| {
        filters.map.put(gpa, std.mem.span(p.key), std.mem.span(p.value)) catch return outOfMemory(err);
    };
    return fetch(ListPage, h, out, err, Client.search, .{Client.SearchQuery{
        .query = std.mem.span(q.query),
        .searchType = opt(q.search_type) orelse "smart",
        .filters = filters,
        .page = @max(1, q.page),
        .sort = opt(q.sort),
        .format = opt(q.format),
    }});
}

pub export fn biblio_availability(h: ?*Handle, metadata_id: Str, out: ?*?*CopyList, err: ?*Error) Result {
    return fetch(CopyList, h, out, err, Client.availability, .{std.mem.span(metadata_id)});
}

pub export fn biblio_details(h: ?*Handle, metadata_id: Str, out: ?*?*DetailList, err: ?*Error) Result {
    const c = clientOf(h, err) orelse return .bad_request;
    var w = Work.init();
    defer w.deinit();
    const fields = c.detailFields(w.a(), std.mem.span(metadata_id), &w.failure) catch |e|
        return if (e == error.OutOfMemory) outOfMemory(err) else fail(err, w.failure);
    return deliver(DetailList, .{ .items = fields, .editionIndex = models.editionIndex(fields) }, out, err);
}

pub export fn biblio_locations(h: ?*Handle, out: ?*?*LocationList, err: ?*Error) Result {
    return fetch(LocationList, h, out, err, Client.locations, .{});
}

/// `page` is 1-based (0 means 1); `sort` may be NULL.
pub export fn biblio_holds(h: ?*Handle, page: i64, sort: OptStr, out: ?*?*ListPage, err: ?*Error) Result {
    return fetch(ListPage, h, out, err, Client.borrowing, .{ models.BorrowingKind.holds, @max(1, page), opt(sort) });
}

pub export fn biblio_checkouts(h: ?*Handle, page: i64, sort: OptStr, out: ?*?*ListPage, err: ?*Error) Result {
    return fetch(ListPage, h, out, err, Client.borrowing, .{ models.BorrowingKind.checkouts, @max(1, page), opt(sort) });
}

pub export fn biblio_history(h: ?*Handle, page: i64, sort: OptStr, out: ?*?*ListPage, err: ?*Error) Result {
    return fetch(ListPage, h, out, err, Client.borrowing, .{ models.BorrowingKind.history, @max(1, page), opt(sort) });
}

/// `material_type` NULL means "PHYSICAL"; `pickup_branch` NULL uses the account's preferred branch.
pub export fn biblio_place_hold(h: ?*Handle, metadata_id: Str, material_type: OptStr, pickup_branch: OptStr, err: ?*Error) Result {
    return perform(h, err, Client.placeHold, .{ std.mem.span(metadata_id), opt(material_type) orelse "PHYSICAL", opt(pickup_branch) });
}

/// Checks out an eBook or downloadable audiobook, typically a ready hold, for reading or
/// listening in the library's app (Libby); the format is chosen there.
pub export fn biblio_check_out(h: ?*Handle, metadata_id: Str, err: ?*Error) Result {
    return perform(h, err, Client.checkOut, .{std.mem.span(metadata_id)});
}

/// The link the library gives a digital checkout ("Access this item"): a page that opens it in
/// the library's app (Libby) or a browser. `*url` is an https URL; free it with biblio_free.
pub export fn biblio_checkout_access_url(h: ?*Handle, checkout_id: Str, url: ?*?[*:0]u8, err: ?*Error) Result {
    const c = clientOf(h, err) orelse return .bad_request;
    var w = Work.init();
    defer w.deinit();
    const link = c.accessUrl(w.a(), std.mem.span(checkout_id), &w.failure) catch |e|
        return if (e == error.OutOfMemory) outOfMemory(err) else fail(err, w.failure);
    const s = root.hostString(link) orelse return outOfMemory(err);
    if (url) |o| o.* = s else root.biblio_free(s);
    return .ok;
}

/// Returns a digital checkout early, when its `can_return` is set.
pub export fn biblio_return_checkout(h: ?*Handle, checkout_id: Str, metadata_id: Str, err: ?*Error) Result {
    return perform(h, err, Client.returnCheckout, .{ std.mem.span(checkout_id), std.mem.span(metadata_id) });
}

/// On success `*refused` lists the holds the library declined to cancel (often empty).
/// `holds` may be NULL when `count` is 0.
pub export fn biblio_cancel_holds(h: ?*Handle, holds: ?[*]const HoldRef, count: usize, refused: ?*?*RefusalList, err: ?*Error) Result {
    const given = if (holds) |p| p[0..count] else if (count == 0) &[_]HoldRef{} else return badRequest(err, "Canceling holds needs the holds.");
    const refs = gpa.alloc(Client.HoldRef, count) catch return outOfMemory(err);
    defer gpa.free(refs);
    for (refs, given) |*r, ref| r.* = .{ .id = std.mem.span(ref.id), .metadataId = std.mem.span(ref.metadata_id) };
    return fetch(RefusalList, h, refused, err, Client.cancelHolds, .{refs});
}

pub export fn biblio_account_settings(h: ?*Handle, out: ?*?*AccountSettings, err: ?*Error) Result {
    return fetch(AccountSettings, h, out, err, Client.accountSettings, .{});
}

pub export fn biblio_set_pickup(h: ?*Handle, branch_id: Str, err: ?*Error) Result {
    return perform(h, err, Client.setDefaultPickupLocation, .{std.mem.span(branch_id)});
}

pub export fn biblio_set_language(h: ?*Handle, code: Str, err: ?*Error) Result {
    return perform(h, err, Client.changeLanguage, .{std.mem.span(code)});
}

pub export fn biblio_set_borrowing_history(h: ?*Handle, enabled: bool, err: ?*Error) Result {
    return perform(h, err, Client.setBorrowingHistory, .{enabled});
}

pub export fn biblio_change_email(h: ?*Handle, email: Str, err: ?*Error) Result {
    return perform(h, err, Client.changeEmail, .{std.mem.span(email)});
}

/// The app must then save the new password.
pub export fn biblio_change_password(h: ?*Handle, current: Str, new: Str, err: ?*Error) Result {
    return perform(h, err, Client.changePassword, .{ std.mem.span(current), std.mem.span(new) });
}

// MARK: Item lists

const item_list = @import("list.zig");
const List = item_list.List;

/// What the list needs to know about one entry, for apps that build lists from their own models.
pub const ListItem = extern struct {
    id: Str,
    title: Str,
    format: Str,
    held_copies: i64,
    server_index: i64,
    is_hold: bool,
    ready: bool,
    on_order: bool,
    /// A checkout's due date, or the day a history entry was borrowed (else returned), as days
    /// since 1970-01-01; 0 for none.
    due_day: i64,
    /// A hold's place in the status sort: 0 ready, 1 in transit, 2 not yet available, 3 paused.
    status_rank: u8,
    /// The first author, "" for none.
    author: Str,
};

pub const ListRow = extern struct {
    position: i64,
    /// NULL for a placeholder.
    id: OptStr,
};

pub const FormatCount = extern struct { format: Str, count: i64 };

pub const ListState = extern struct {
    total: i64,
    pages: i64,
    loaded: bool,
    has_more: bool,
    loading: bool,
    refreshing: bool,
    background: bool,
    generation: u64,
};

/// List calls only allocate small bookkeeping; running out of memory there is fatal.
fn must(v: anytype) @typeInfo(@TypeOf(v)).error_union.payload {
    return v catch @panic("out of memory");
}

pub export fn biblio_list_new(kind: item_list.Kind) ?*List {
    const l = gpa.create(List) catch return null;
    l.* = .init(gpa, kind);
    return l;
}

pub export fn biblio_list_free(l: ?*List) void {
    const list = l orelse return;
    list.deinit();
    gpa.destroy(list);
}

pub export fn biblio_list_state(l: *const List) ListState {
    return .{
        .total = l.total,
        .pages = l.pages(),
        .loaded = l.loaded,
        .has_more = l.hasMore(),
        .loading = l.isLoading(),
        .refreshing = l.refreshing,
        .background = l.background,
        .generation = l.generation,
    };
}

pub export fn biblio_list_reload(l: *List, keep_content: bool) u64 {
    must(l.reload(keep_content));
    return l.generation;
}

pub export fn biblio_list_begin_refresh(l: *List) void {
    l.beginRefresh();
}

pub export fn biblio_list_clear(l: *List) void {
    must(l.clear());
}

pub export fn biblio_list_request(l: *List, page: i64) bool {
    return must(l.request(page));
}

pub export fn biblio_list_apply(l: *List, generation: u64, page: i64, items: ?[*]const ListItem, count: usize, total: i64, page_size: i64, now_ms: i64) bool {
    return biblio_list_apply_formats(l, generation, page, items, null, count, total, page_size, now_ms);
}

/// biblio_list_apply with each item's library format code (`library_formats` parallels
/// `items`; NULL, or a NULL entry, for unknown), which exact refined-format counts need.
pub export fn biblio_list_apply_formats(l: *List, generation: u64, page: i64, items: ?[*]const ListItem, library_formats: ?[*]const OptStr, count: usize, total: i64, page_size: i64, now_ms: i64) bool {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const converted = must(arena.allocator().alloc(item_list.Item, if (items == null) 0 else count));
    const history = l.kind == .history;
    for (converted, 0..) |*it, i| {
        const src = items.?[i];
        it.* = .{
            .id = std.mem.span(src.id),
            .title = std.mem.span(src.title),
            .format = std.mem.span(src.format),
            .held_copies = src.held_copies,
            .server_index = src.server_index,
            .is_hold = src.is_hold,
            .ready = src.ready,
            .on_order = src.on_order,
            .due_day = if (history) 0 else src.due_day,
            .borrowed_day = if (history) src.due_day else 0,
            .status_rank = src.status_rank,
            .author = std.mem.span(src.author),
            .library_format = if (library_formats) |f| opt(f[i]) orelse "" else "",
        };
    }
    return must(l.apply(generation, page, converted, total, page_size, now_ms));
}

pub export fn biblio_list_apply_page(l: *List, generation: u64, page: i64, result: *const ListPage, now_ms: i64) bool {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const converted = must(arena.allocator().alloc(item_list.Item, result.entries_count));
    for (converted, result.entries[0..result.entries_count]) |*it, e| {
        const on_order_status = if (e.bib.status) |s| std.mem.eql(u8, std.mem.span(s), "ON_ORDER") else false;
        it.* = .{
            .id = std.mem.span(e.id),
            .title = std.mem.span(e.bib.title),
            .format = std.mem.span(e.bib.format),
            .held_copies = e.bib.held_copies,
            .server_index = e.server_index,
            .is_hold = e.hold != null,
            .ready = if (e.hold) |h| std.mem.eql(u8, std.mem.span(h.status), "READY_FOR_PICKUP") else false,
            .on_order = e.bib.on_order_copies > 0 or on_order_status,
            .due_day = if (e.checkout) |c| if (c.due_date) |d| item_list.dayNumber(std.mem.span(d)) else 0 else 0,
            .borrowed_day = if (e.history) |h| item_list.Item.historyDay(opt(h.checkout_date), opt(h.returned_date)) else 0,
            .status_rank = if (e.hold) |h| item_list.Item.statusRank(std.mem.span(h.status)) else 0,
            .author = if (e.bib.authors_count > 0) std.mem.span(e.bib.authors[0]) else "",
            .library_format = std.mem.span(e.bib.library_format),
        };
    }
    return must(l.apply(generation, page, converted, result.count, result.page_size, now_ms));
}

pub export fn biblio_list_fail(l: *List, generation: u64, page: i64) bool {
    return must(l.fail(generation, page));
}

pub export fn biblio_list_item_appeared(l: *List, position: i64) i64 {
    return must(l.itemAppeared(position));
}

pub export fn biblio_list_placeholder_appeared(l: *List, position: i64) void {
    must(l.placeholderAppeared(position));
}

pub export fn biblio_list_placeholder_disappeared(l: *List, position: i64) void {
    l.placeholderDisappeared(position);
}

pub export fn biblio_list_take_visible_requests(l: *List, pages: [*]i64, capacity: usize) usize {
    return must(l.takeVisibleRequests(pages[0..capacity]));
}

pub export fn biblio_list_needs_all_pages(l: *const List) bool {
    return l.needsAllPages();
}

pub export fn biblio_list_wants_all_pages(l: *const List) bool {
    return l.wantsAllPages();
}

pub export fn biblio_list_begin_background(l: *List) bool {
    return l.beginBackground();
}

pub export fn biblio_list_next_background_page(l: *List) i64 {
    return must(l.nextBackgroundPage());
}

pub export fn biblio_list_end_background(l: *List) void {
    l.endBackground();
}

pub export fn biblio_list_set_sort(l: *List, sort: item_list.Sort) void {
    must(l.setSort(sort));
}

pub export fn biblio_list_set_format(l: *List, format: OptStr) void {
    must(l.setFormat(if (format) |f| std.mem.span(f) else null));
}

pub export fn biblio_list_set_hold_filter(l: *List, filter: item_list.HoldFilter) void {
    must(l.setHoldFilter(filter));
}

/// `ids` may be NULL when `count` is 0.
pub export fn biblio_list_remove(l: *List, ids: ?[*]const Str, count: usize) usize {
    const given = (ids orelse return 0)[0..count];
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const spans = must(arena.allocator().alloc([]const u8, count));
    for (spans, given) |*s, id| s.* = std.mem.span(id);
    return must(l.remove(spans));
}

pub export fn biblio_list_hold_count(l: *const List, filter: item_list.HoldFilter) i64 {
    return l.holdCount(filter);
}

pub export fn biblio_list_is_stale(l: *const List, now_ms: i64) bool {
    return l.isStale(now_ms);
}

pub export fn biblio_list_rows(l: *const List, count: *usize) [*]const ListRow {
    count.* = l.rows.items.len;
    return @ptrCast(l.rows.items.ptr);
}

/// A merged row: a list row tagged with the index of its login's list.
pub const MergedListRow = extern struct { login: u32, position: i64, id: ?[*:0]const u8 };

pub export fn biblio_merge_new(lists: [*]const *List, count: usize) ?*item_list.Merge {
    const m = gpa.create(item_list.Merge) catch return null;
    const owned = gpa.dupe(*List, lists[0..count]) catch {
        gpa.destroy(m);
        return null;
    };
    m.* = .init(gpa, owned);
    return m;
}

pub export fn biblio_merge_free(m: ?*item_list.Merge) void {
    const merge = m orelse return;
    gpa.free(merge.lists);
    merge.deinit();
    gpa.destroy(merge);
}

pub export fn biblio_merge_set_sort(m: *item_list.Merge, sort: item_list.Sort) void {
    m.setSort(sort);
}

pub export fn biblio_merge_set_cards(m: *item_list.Merge, mask: u64) void {
    m.setCards(mask);
}

pub export fn biblio_merge_set_format(m: *item_list.Merge, format: ?[*:0]const u8) void {
    must(m.setFormat(if (format) |f| std.mem.span(f) else null));
}

pub export fn biblio_merge_set_hold_filter(m: *item_list.Merge, filter: item_list.HoldFilter) void {
    must(m.setHoldFilter(filter));
}

pub export fn biblio_merge_total(m: *const item_list.Merge) i64 {
    return m.total();
}

pub export fn biblio_merge_hold_count(m: *const item_list.Merge, filter: item_list.HoldFilter) i64 {
    return m.holdCount(filter);
}

pub export fn biblio_merge_rows(m: *item_list.Merge, count: *usize) [*]const MergedListRow {
    const rows = must(m.buildRows());
    count.* = rows.len;
    return @ptrCast(rows.ptr);
}

// MARK: Borrowed before

const borrowed = @import("borrowed.zig");
const Index = borrowed.Index;

pub const BorrowedProgress = extern struct { fetched: i64, total: i64, complete: bool, syncing: bool };
pub const BorrowedResult = extern struct {
    match: borrowed.Match,
    format: OptStr,
    count: i64,
    last_checkout: OptStr,
    last_returned: OptStr,
};

pub export fn biblio_borrowed_index_new() ?*Index {
    const ix = gpa.create(Index) catch return null;
    ix.* = .init(gpa);
    return ix;
}

pub export fn biblio_borrowed_index_free(ix: ?*Index) void {
    const index = ix orelse return;
    index.deinit();
    gpa.destroy(index);
}

/// False (leaving the index empty) if the bytes are unreadable or from another version.
pub export fn biblio_borrowed_index_import(ix: *Index, bytes: ?[*]const u8, len: usize) bool {
    return must(ix.importJson(if (bytes) |b| b[0..len] else ""));
}

/// The index's bytes to keep (free with biblio_free), or NULL.
pub export fn biblio_borrowed_index_export(ix: *const Index, len: *usize) ?[*]u8 {
    var w = Work.init();
    defer w.deinit();
    const text = ix.exportJson(w.a()) catch return null;
    const mem = root.biblio_alloc(@max(1, text.len)) orelse return null;
    @memcpy(mem[0..text.len], text);
    len.* = text.len;
    return mem;
}

pub export fn biblio_borrowed_index_clear(ix: *Index) void {
    ix.clear();
}

pub export fn biblio_borrowed_index_begin_sync(ix: *Index) i64 {
    return ix.beginSync();
}

pub export fn biblio_borrowed_index_rebuild(ix: *Index) i64 {
    return ix.rebuild();
}

pub export fn biblio_borrowed_index_fail(ix: *Index) void {
    ix.fail();
}

pub export fn biblio_borrowed_index_apply_page(ix: *Index, page: i64, result: *const ListPage) i64 {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const sources = must(arena.allocator().alloc(borrowed.Source, result.entries_count));
    for (sources, result.entries[0..result.entries_count]) |*s, e| {
        const h = e.history;
        s.* = .{
            .id = std.mem.span(if (h) |x| x.id else e.id),
            .metadata_id = std.mem.span(if (h) |x| x.metadata_id else e.bib.id),
            .checkout_date = if (h) |x| opt(x.checkout_date) orelse "" else "",
            .returned_date = if (h) |x| opt(x.returned_date) orelse "" else "",
            .format = std.mem.span(e.bib.format),
            .library_format = std.mem.span(e.bib.library_format),
            .title = std.mem.span(e.bib.title),
            .author = if (e.bib.authors_count > 0) std.mem.span(e.bib.authors[0]) else "",
        };
    }
    return must(ix.apply(page, sources, result.count, result.page_size));
}

pub export fn biblio_borrowed_index_progress(ix: *const Index) BorrowedProgress {
    return .{ .fetched = @intCast(ix.entries.items.len), .total = ix.total, .complete = ix.complete, .syncing = ix.isSyncing() };
}

pub export fn biblio_borrowed_index_generation(ix: *const Index) u64 {
    return ix.generation;
}

/// `author` may be NULL. Strings stay valid until the index is cleared, rebuilt, or imported.
pub export fn biblio_borrowed(ix: *const Index, metadata_id: Str, format: Str, title: Str, author: OptStr) BorrowedResult {
    const b = ix.lookup(std.mem.span(metadata_id), std.mem.span(format), std.mem.span(title), opt(author) orelse "");
    return .{ .match = b.match, .format = b.format, .count = b.count, .last_checkout = b.last_checkout, .last_returned = b.last_returned };
}

/// Whether searches filter on this format locally (a refined one: see formats.zig).
pub export fn biblio_format_is_refined(code: Str) bool {
    return @import("formats.zig").isRefined(std.mem.span(code));
}

pub export fn biblio_list_set_not_borrowed(l: *List, indexes: ?[*]const *const Index, count: usize) void {
    must(l.setNotBorrowed(if (indexes) |p| p[0..count] else &.{}));
}

pub export fn biblio_merge_set_not_borrowed(m: *item_list.Merge, indexes: ?[*]const *const Index, count: usize) void {
    must(m.setNotBorrowed(if (indexes) |p| p[0..count] else &.{}));
}

pub export fn biblio_list_ids(l: *const List, count: *usize) [*]const Str {
    count.* = l.ids.items.len;
    return l.ids.items.ptr;
}

/// A search's FORMAT facet counts, made exact for refined formats (-1, unknown) once every item
/// is loaded: `counts` parallels `values` and changes in place.
pub export fn biblio_list_format_facet_counts(l: *const List, values: ?[*]const Str, counts: ?[*]i64, count: usize) void {
    if (values == null or counts == null or count == 0) return;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const spans = must(arena.allocator().alloc([]const u8, count));
    for (spans, values.?[0..count]) |*s, v| s.* = std.mem.span(v);
    l.formatFacetCounts(spans, counts.?[0..count]);
}

pub export fn biblio_list_formats(l: *const List, count: *usize) [*]const FormatCount {
    count.* = l.formats.items.len;
    return @ptrCast(l.formats.items.ptr);
}

comptime {
    // Rows and format counts are handed out in place.
    std.debug.assert(@sizeOf(item_list.Row) == @sizeOf(ListRow) and @offsetOf(item_list.Row, "id") == @offsetOf(ListRow, "id"));
    std.debug.assert(@sizeOf(item_list.FormatCount) == @sizeOf(FormatCount) and @offsetOf(item_list.FormatCount, "count") == @offsetOf(FormatCount, "count"));
}

// MARK: Freeing

/// Frees any result struct (what `biblio_<type>_free` does), for Zig callers.
pub fn free(result: anytype) void {
    freeOwned(result);
}

pub export fn biblio_error_clear(err: ?*Error) void {
    const e = err orelse return;
    if (e.message) |m| root.biblio_free(m);
    e.* = .{};
}

comptime {
    const results = .{
        .{ "library_info", LibraryInfo },         .{ "directory_page", DirectoryPage }, .{ "fetch_status", FetchStatus },
        .{ "patron", Patron },                    .{ "list_page", ListPage },           .{ "copy_list", CopyList },
        .{ "detail_list", DetailList },           .{ "location_list", LocationList },   .{ "refusal_list", RefusalList },
        .{ "account_settings", AccountSettings },
    };
    for (results) |r| {
        const T = r[1];
        const Free = struct {
            fn free(p: ?*T) callconv(.c) void {
                freeOwned(p);
            }
        };
        @export(&Free.free, .{ .name = "biblio_" ++ r[0] ++ "_free" });
    }
}

// MARK: Tests

test "typed results own their memory" {
    var err: Error = .{};
    var info: ?*LibraryInfo = null;
    // No network: an unknown operation fails the same way, so check conversions directly.
    const src: models.LibraryInfo = .{
        .subdomain = "wccls",
        .name = "Washington County",
        .labels = blk: {
            var m: std.json.ArrayHashMap([]const u8) = .{};
            try m.map.put(std.testing.allocator, "FORMAT.bk", "Book");
            break :blk m;
        },
        .languages = &.{ "en-US", "es-ES" },
    };
    defer {
        var m = src.labels;
        m.map.deinit(std.testing.allocator);
    }
    try std.testing.expectEqual(Result.ok, deliver(LibraryInfo, src, &info, &err));
    const i = info.?;
    defer biblio_library_info_free_test(i);
    try std.testing.expectEqualStrings("wccls", std.mem.span(i.subdomain));
    try std.testing.expect(i.short_name == null);
    try std.testing.expectEqual(@as(usize, 1), i.labels_count);
    try std.testing.expectEqualStrings("Book", std.mem.span(i.labels[0].value));
    try std.testing.expectEqual(@as(usize, 2), i.languages_count);
    try std.testing.expectEqualStrings("es-ES", std.mem.span(i.languages[1]));
}

fn biblio_library_info_free_test(p: *LibraryInfo) void {
    freeOwned(p);
}

test "list pages convert nested and optional fields" {
    const hold: models.Hold = .{ .id = "H1", .metadataId = "S1", .status = "READY_FOR_PICKUP", .position = null, .canCancel = true };
    const page: models.ListPage = .{
        .entries = &.{.{
            .id = "hold-H1",
            .bib = .{ .id = "S1", .title = "Dune", .authors = &.{"Herbert, Frank"} },
            .kind = "hold",
            .serverIndex = 0,
            .hold = hold,
            .accountStatus = .{ .kind = "onHold", .ready = true },
        }},
        .page = 1,
        .pages = 1,
        .count = 1,
        .facets = &.{.{ .id = "FORMAT", .values = &.{.{ .value = "BK", .count = 3 }} }},
        .sortOptions = &.{"status"},
    };
    var out: ?*ListPage = null;
    try std.testing.expectEqual(Result.ok, deliver(ListPage, page, &out, null));
    const p = out.?;
    defer freeOwned(p);
    try std.testing.expectEqual(@as(usize, 1), p.entries_count);
    const e = p.entries[0];
    try std.testing.expectEqualStrings("Dune", std.mem.span(e.bib.title));
    try std.testing.expectEqualStrings("Herbert, Frank", std.mem.span(e.bib.authors[0]));
    try std.testing.expect(!e.hold.?.has_position);
    try std.testing.expect(e.hold.?.can_cancel);
    try std.testing.expect(e.checkout == null);
    try std.testing.expect(e.account_status.?.ready);
    try std.testing.expectEqual(@as(i64, 3), p.facets[0].values[0].count);
    try std.testing.expectEqualStrings("status", std.mem.span(p.sort_options[0]));
    try std.testing.expect(p.applied_sort == null);
}

test "library helpers" {
    const sub = biblio_subdomain_from("https://smpl.bibliocommons.com/").?;
    defer root.biblio_free(sub);
    try std.testing.expectEqualStrings("smpl", std.mem.span(sub));
    try std.testing.expect(biblio_subdomain_from("www.bibliocommons.com") == null);
    const labels = [_]Pair{.{ .key = "FORMAT.bk", .value = "Libro" }};
    const name = biblio_format_name("BK", &labels, 1).?;
    defer root.biblio_free(name);
    try std.testing.expectEqualStrings("Libro", std.mem.span(name));
    var count: usize = 0;
    const widths = biblio_barcode("1", .codabar, &count).?;
    defer root.biblio_free(widths);
    try std.testing.expectEqual(@as(usize, 23), count);
    try std.testing.expectEqual(@as(f64, 2.5), widths[2]);
    try std.testing.expect(biblio_barcode("1", @fromBackingInt(@intCast(7)), &count) == null);
    const card = biblio_card_normalize(" A2900012345B\n").?;
    defer root.biblio_free(card);
    try std.testing.expectEqualStrings("2900012345", std.mem.span(card));
    const plain = biblio_card_normalize("2900012345").?;
    defer root.biblio_free(plain);
    try std.testing.expectEqualStrings("2900012345", std.mem.span(plain));
    try std.testing.expect(biblio_card_normalize("  ") == null);
    try std.testing.expect(biblio_card_normalize("12 34") == null);
    try std.testing.expectEqual(HoldRank.ready, biblio_hold_status_rank("READY_FOR_PICKUP"));
    try std.testing.expectEqual(HoldRank.in_transit, biblio_hold_status_rank("SHIPPED"));
    try std.testing.expectEqual(HoldRank.waiting, biblio_hold_status_rank("NOT_YET_AVAILABLE"));
    try std.testing.expectEqual(HoldRank.paused, biblio_hold_status_rank("SUSPENDED"));
    try std.testing.expectEqual(HoldRank.waiting, biblio_hold_status_rank(null));
    try std.testing.expectEqualStrings("Paused", std.mem.span(biblio_hold_status_name("INACTIVE")));
    try std.testing.expectEqualStrings("Ready for pickup", std.mem.span(biblio_hold_status_name("READY_FOR_PICKUP")));
    const y = biblio_year("c2019.").?;
    defer root.biblio_free(y);
    try std.testing.expectEqualStrings("2019", std.mem.span(y));
    try std.testing.expect(biblio_year(null) == null);
    const codes = biblio_format_codes(&count);
    try std.testing.expect(count > 30);
    try std.testing.expectEqualStrings("BK", std.mem.span(codes[0]));
    var err: Error = .{};
    try std.testing.expectEqual(Result.bad_request, biblio_holds(null, 1, null, null, &err));
    defer biblio_error_clear(&err);
    try std.testing.expectEqualStrings("This operation needs a client.", std.mem.span(err.message.?));
}

test "item lists through the C interface" {
    const l = biblio_list_new(.holds).?;
    defer biblio_list_free(l);
    const gen = biblio_list_reload(l, false);
    try std.testing.expect(biblio_list_state(l).loading);
    const page: models.ListPage = .{
        .entries = &.{
            .{ .id = "hold-H1", .bib = .{ .id = "S1", .title = "Dune", .format = "BK" }, .kind = "hold", .serverIndex = 0, .hold = .{ .id = "H1", .metadataId = "S1", .status = "READY_FOR_PICKUP" } },
            .{ .id = "hold-H2", .bib = .{ .id = "S2", .title = "Emma", .format = "DVD", .onOrderCopies = 2 }, .kind = "hold", .serverIndex = 1, .hold = .{ .id = "H2", .metadataId = "S2", .status = "NOT_YET_AVAILABLE" } },
        },
        .page = 1,
        .pages = 1,
        .count = 2,
    };
    var out: ?*ListPage = null;
    try std.testing.expectEqual(Result.ok, deliver(ListPage, page, &out, null));
    defer freeOwned(out.?);
    try std.testing.expect(biblio_list_apply_page(l, gen, 1, out.?, 0));
    try std.testing.expect(!biblio_list_apply_page(l, gen + 1, 1, out.?, 0));
    try std.testing.expectEqual(@as(i64, 1), biblio_list_hold_count(l, .ready));
    try std.testing.expectEqual(@as(i64, 1), biblio_list_hold_count(l, .on_order));
    var n: usize = 0;
    const rows = biblio_list_rows(l, &n);
    try std.testing.expectEqual(@as(usize, 2), n);
    try std.testing.expectEqualStrings("hold-H2", std.mem.span(rows[1].id.?));
    biblio_list_set_format(l, "DVD");
    _ = biblio_list_rows(l, &n);
    try std.testing.expectEqual(@as(usize, 1), n);
    const formats = biblio_list_formats(l, &n);
    try std.testing.expectEqual(@as(usize, 2), n);
    try std.testing.expectEqual(@as(i64, 1), formats[0].count);
    const ids = [_]Str{"hold-H1"};
    try std.testing.expectEqual(@as(usize, 0), biblio_list_remove(l, null, 0));
    try std.testing.expectEqual(@as(usize, 1), biblio_list_remove(l, &ids, 1));
    try std.testing.expectEqual(@as(i64, 1), biblio_list_state(l).total);
}

/// Throttling seen in the field, as JSON (see http.Incidents), for diagnostics. Free with biblio_free.
pub export fn biblio_incidents() ?[*:0]u8 {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const text = http_incidents.json(arena.allocator()) catch return null;
    return root.hostString(text);
}

const http_incidents = &@import("http.zig").incidents;
