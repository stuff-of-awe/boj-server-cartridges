// SPDX-License-Identifier: MPL-2.0
// Copyright (c) 2026 Jonathan D.A. Jewell (hyperpolymath) <j.d.a.jewell@open.ac.uk>
//
// local_files_ffi.zig: list a folder, read a file, search names, search text.
// Reading only. Nothing here writes, runs a program or uses the network.
//
// Off until LOCAL_FILES_ROOTS names a folder: label=/absolute/path, with ":"
// between several. A caller gives a label and a path relative to that folder.
//
// Every file and folder is opened by `openChecked` and by nothing else. The
// rules are in policy.zig, the kernel call that enforces them in beneath.zig.
//
// A refusal returns RC_SUCCESS with {"ok":false,...}. boj-invoke drops the body
// of any other return code, so this is the only way the caller sees the reason.

const std = @import("std");
const builtin = @import("builtin");
pub const shim = @import("cartridge_shim.zig");
pub const policy = @import("policy.zig");
pub const beneath = @import("beneath.zig");

const Allocator = std.mem.Allocator;
const Value = std.json.Value;

const NAME: [*:0]const u8 = "local-files-mcp";
const VERSION: [*:0]const u8 = "0.1.0";

const MAX_BODY = 60 * 1024; // boj-invoke has a 64 KiB buffer
const DEFAULT_READ = 32 * 1024;
const MAX_READ = 48 * 1024;
const PAGE = 500; // entries in one answer to list_folder
const MAX_ENTRIES = 200_000; // entries of one folder that will be sorted
const MAX_RESULTS = 200;
const MAX_QUERY = 256;
const SNIPPET = 200;
const SCAN = 1024 * 1024; // text is searched this much at a time
const SEARCH_NS = 20 * std.time.ns_per_s; // under the bridge's and the host's limits

// ── Opening ──────────────────────────────────────────────────────────

const Refusal = struct { code: []const u8, detail: []const u8 };

fn refusal(d: policy.Decision) Refusal {
    return .{ .code = @tagName(d), .detail = switch (d) {
        .open => unreachable,
        .off => "No folder is named in LOCAL_FILES_ROOTS, so this cartridge is off.",
        .unknown_folder => "There is no folder with that name. local_files_status lists the names.",
        .protected => "The path names a secret file or a key store. Those are never opened.",
        .outside => "The path must stay inside the named folder: no leading slash, no \"..\", no links, no other mounted file system.",
        .not_plain => "It is not what was asked for: a folder, or an ordinary file that has only this one name.",
    } };
}

fn openFailure(e: beneath.OpenError) Refusal {
    return switch (e) {
        error.Outside, error.BadPath => refusal(.outside),
        error.NotFound => .{ .code = "not_found", .detail = "There is nothing at that path." },
        error.Unreadable => .{ .code = "unreadable", .detail = "It could not be opened for reading." },
        error.Unsupported => .{ .code = "unsupported", .detail = "This system lacks openat2 (Linux 5.6), which keeps the caller inside the folder. Nothing was opened." },
    };
}

const Opened = struct { fd: i32, size: u64 };
const Access = union(enum) { opened: Opened, refused: Refusal };
const Spelling = enum { from_caller, from_listing };

/// Only in the tests: lets them change the folder at the worst moment, just
/// before the open. Everything checked earlier is out of date by then.
pub var worst_moment: ?*const fn () void = null;

/// The one way to a file or folder. `rel` comes from the caller, or from a
/// listing made a moment ago. The last check is on the open file itself, and
/// the same open file is then read, so nothing can be swapped in between.
fn openChecked(root: i32, rel: []const u8, want: beneath.Kind, spelling: Spelling) Access {
    const unprotected = !policy.hasProtected(rel);
    const before = policy.decide(true, true, unprotected, policy.relativeOk(rel), true);
    if (before != .open) return .{ .refused = refusal(before) };
    if (spelling == .from_caller) {
        const same = beneath.spelledAsListed(root, rel) catch |e| return .{ .refused = openFailure(e) };
        if (!same) return .{ .refused = openFailure(error.NotFound) };
    }
    if (builtin.is_test) if (worst_moment) |change| change();
    const fd = beneath.open(root, rel, want == .folder) catch |e| return .{ .refused = openFailure(e) };
    const st = beneath.stat(fd) orelse {
        beneath.close(fd);
        return .{ .refused = openFailure(error.Unreadable) };
    };
    // A second name (hard link) could belong to a secret, or lie outside the folder.
    const plain = beneath.kind(st) == want and (want == .folder or st.nlink == 1);
    const after = policy.decide(true, true, unprotected, true, plain);
    if (after != .open) {
        beneath.close(fd);
        return .{ .refused = refusal(after) };
    }
    return .{ .opened = .{ .fd = fd, .size = st.size } };
}

const Root = union(enum) { fd: i32, refused: Refusal };

const bad_setting: Refusal = .{ .code = "bad_setting", .detail = "LOCAL_FILES_ROOTS is not label=/absolute/path[:label=/absolute/path]. Nothing is open until it is mended." };

fn folders(a: Allocator) ![]const policy.Folder {
    return policy.parseFolders(a, shim.getenv("LOCAL_FILES_ROOTS") orelse "");
}

fn openFolder(f: policy.Folder) Root {
    const fd = beneath.openRoot(f.path) catch |e| return .{ .refused = switch (e) {
        error.Unsupported => openFailure(e),
        else => .{ .code = "folder_missing", .detail = "The named folder does not exist or cannot be opened." },
    } };
    var real_buf: [4096]u8 = undefined;
    var home_buf: [4096]u8 = undefined;
    // Checked on the open folder: this is where it is, not where its name says.
    const wide = if (beneath.realPath(fd, &real_buf)) |real| policy.tooWide(real, homePath(&home_buf)) else true;
    if (wide) {
        beneath.close(fd);
        return .{ .refused = .{ .code = "folder_too_wide", .detail = "The named folder is a system folder, a home, a drive or a key store. Name a folder made for this." } };
    }
    return .{ .fd = fd };
}

fn homePath(buf: []u8) ?[]const u8 {
    const fd = beneath.openRoot(shim.getenv("HOME") orelse return null) catch return null;
    defer beneath.close(fd);
    return beneath.realPath(fd, buf);
}

fn enter(a: Allocator, label: []const u8) !Root {
    const all = folders(a) catch |e| switch (e) {
        error.BadSetting => return .{ .refused = bad_setting },
        else => return e,
    };
    const found = for (all) |f| {
        if (std.mem.eql(u8, f.label, label)) break f;
    } else null;
    const d = policy.decide(all.len > 0, found != null, true, true, true);
    return if (d == .open) openFolder(found.?) else .{ .refused = refusal(d) };
}

// ── Answers and arguments ────────────────────────────────────────────

fn encode(a: Allocator, v: anytype) ![]const u8 {
    return std.json.Stringify.valueAlloc(a, v, .{});
}

fn failure(a: Allocator, r: Refusal) ![]const u8 {
    return encode(a, .{ .ok = false, .@"error" = r.code, .detail = r.detail });
}

const Bad = error{BadArgs};

/// Refuse an argument this tool does not have, rather than ignore it.
fn only(args: Value, comptime names: []const []const u8) Bad!void {
    var it = args.object.iterator();
    next: while (it.next()) |e| {
        inline for (names) |n| if (std.mem.eql(u8, n, e.key_ptr.*)) continue :next;
        return error.BadArgs;
    }
}

fn text(args: Value, key: []const u8) Bad!?[]const u8 {
    const v = args.object.get(key) orelse return null;
    return if (v == .string) v.string else error.BadArgs;
}

fn number(args: Value, key: []const u8, default: u64, max: u64) Bad!u64 {
    const v = args.object.get(key) orelse return default;
    if (v != .integer or v.integer < 0 or v.integer > max) return error.BadArgs;
    return @intCast(v.integer);
}

fn flag(args: Value, key: []const u8, default: bool) Bad!bool {
    const v = args.object.get(key) orelse return default;
    return if (v == .bool) v.bool else error.BadArgs;
}

fn join(a: Allocator, dir: []const u8, name: []const u8) ![]const u8 {
    return if (dir.len == 0) a.dupe(u8, name) else std.fmt.allocPrint(a, "{s}/{s}", .{ dir, name });
}

/// A name that is not valid text cannot be put in the answer.
fn sayable(name: []const u8) bool {
    return std.unicode.utf8ValidateSlice(name);
}

// ── Tools ────────────────────────────────────────────────────────────

fn status(a: Allocator, args: Value) ![]const u8 {
    try only(args, &.{});
    const Row = struct { folder: []const u8, usable: bool, problem: ?[]const u8 };
    const all = folders(a) catch |e| switch (e) {
        error.BadSetting => return failure(a, bad_setting),
        else => return e,
    };
    const rows = try a.alloc(Row, all.len);
    for (all, rows) |f, *row| row.* = switch (openFolder(f)) {
        .fd => |fd| blk: {
            beneath.close(fd);
            break :blk .{ .folder = f.label, .usable = true, .problem = null };
        },
        .refused => |r| .{ .folder = f.label, .usable = false, .problem = r.detail },
    };
    return encode(a, .{ .ok = true, .on = all.len > 0, .read_only = true, .folders = rows });
}

fn lessThan(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

fn listFolder(a: Allocator, args: Value) ![]const u8 {
    try only(args, &.{ "folder", "path", "after" });
    const label = try text(args, "folder") orelse return error.BadArgs;
    const path = try text(args, "path") orelse "";
    const after = try text(args, "after") orelse "";
    const root = switch (try enter(a, label)) {
        .fd => |fd| fd,
        .refused => |r| return failure(a, r),
    };
    defer beneath.close(root);
    const dir = switch (openChecked(root, path, .folder, .from_caller)) {
        .opened => |o| o.fd,
        .refused => |r| return failure(a, r),
    };
    defer beneath.close(dir);

    var names: std.ArrayList([]const u8) = .empty;
    var protected: usize = 0;
    var unsayable: usize = 0;
    var it: beneath.Entries = .{ .fd = dir };
    while (it.next() catch return failure(a, openFailure(error.Unreadable))) |e| {
        if (policy.isProtected(e.name)) {
            protected += 1;
        } else if (!sayable(e.name)) {
            unsayable += 1;
        } else if (std.mem.lessThan(u8, after, e.name)) {
            if (names.items.len == MAX_ENTRIES) return failure(a, .{ .code = "too_many", .detail = "The folder holds more entries than can be sorted here. Use search_names." });
            try names.append(a, try a.dupe(u8, e.name));
        }
    }
    std.mem.sort([]const u8, names.items, {}, lessThan);

    const Row = struct { name: []const u8, kind: []const u8, bytes: ?u64 };
    var rows: std.ArrayList(Row) = .empty;
    for (names.items[0..@min(names.items.len, PAGE)]) |n| {
        const st = beneath.statEntry(dir, n); // null: it went away meanwhile
        const k: beneath.Kind = if (st) |s| beneath.kind(s) else .other;
        try rows.append(a, .{ .name = n, .kind = @tagName(k), .bytes = if (k == .file) st.?.size else null });
    }
    var shown = rows.items.len;
    while (true) : (shown /= 2) {
        const body = try encode(a, .{
            .ok = true,
            .entries = rows.items[0..shown],
            .next_after = if (shown < names.items.len and shown > 0) names.items[shown - 1] else null,
            .hidden = .{ .protected = protected, .not_text = unsayable },
        });
        if (body.len <= MAX_BODY) return body;
    }
}

/// The longest start of `s` that does not end inside a character.
fn wholeCharacters(s: []const u8) []const u8 {
    var i = s.len;
    while (i > 0 and s.len - i < 4) {
        i -= 1;
        if (s[i] & 0xc0 == 0x80) continue; // a later byte of some character
        const need = std.unicode.utf8ByteSequenceLength(s[i]) catch return s;
        return if (i + need > s.len) s[0..i] else s;
    }
    return s;
}

fn readFile(a: Allocator, args: Value) ![]const u8 {
    try only(args, &.{ "folder", "path", "offset", "max_bytes" });
    const label = try text(args, "folder") orelse return error.BadArgs;
    const path = try text(args, "path") orelse return error.BadArgs;
    const offset = try number(args, "offset", 0, std.math.maxInt(i64) - MAX_READ);
    const max: usize = @intCast(try number(args, "max_bytes", DEFAULT_READ, MAX_READ));
    if (path.len == 0 or max < 4) return error.BadArgs;
    const root = switch (try enter(a, label)) {
        .fd => |fd| fd,
        .refused => |r| return failure(a, r),
    };
    defer beneath.close(root);
    const file = switch (openChecked(root, path, .file, .from_caller)) {
        .opened => |o| o,
        .refused => |r| return failure(a, r),
    };
    defer beneath.close(file.fd);

    const buf = try a.alloc(u8, max);
    var got: usize = 0;
    while (got < max) {
        const n = beneath.read(file.fd, buf[got..], offset + got) orelse return failure(a, openFailure(error.Unreadable));
        if (n == 0) break;
        got += n;
    }
    const at_end = got < max;
    var part = if (at_end) buf[0..got] else wholeCharacters(buf[0..got]);
    if (std.mem.indexOfScalar(u8, part, 0) != null or !std.unicode.utf8ValidateSlice(part))
        return failure(a, .{ .code = "not_text", .detail = "This part of the file is not UTF-8 text, or the offset falls inside a character." });
    while (true) : (part = wholeCharacters(part[0 .. part.len / 2])) {
        const next = offset + part.len;
        const more = !at_end or part.len < got;
        const body = try encode(a, .{ .ok = true, .text = part, .offset = offset, .next_offset = if (more) next else null, .file_bytes = file.size });
        if (body.len <= MAX_BODY) return body;
    }
}

// ── Searching ────────────────────────────────────────────────────────

const Skipped = struct { protected: usize = 0, links: usize = 0, not_plain: usize = 0, not_text: usize = 0, unreadable: usize = 0 };

pub const Search = struct {
    a: Allocator,
    root: i32,
    query: []const u8,
    ignore_case: bool,
    in_text: bool,
    deadline: u64,
    buf: []u8 = &.{},
    results: std.ArrayList(Result) = .empty,
    results_bytes: usize = 0,
    files: usize = 0,
    skipped: Skipped = .{},
    stopped: ?[]const u8 = null,

    const Result = struct { path: []const u8, line: ?u64, text: ?[]const u8 };

    fn find(s: *const Search, hay: []const u8, from: usize) ?usize {
        return if (s.ignore_case) std.ascii.indexOfIgnoreCasePos(hay, from, s.query) else std.mem.indexOfPos(u8, hay, from, s.query);
    }

    fn late(s: *Search) bool {
        if (s.stopped == null and beneath.now() > s.deadline) s.stopped = "time";
        return s.stopped != null;
    }

    fn add(s: *Search, r: Result) !void {
        s.results_bytes += (try encode(s.a, r)).len + 1;
        if (s.results_bytes > MAX_BODY - 1024) {
            s.stopped = "size";
            return;
        }
        try s.results.append(s.a, .{ .path = try s.a.dupe(u8, r.path), .line = r.line, .text = if (r.text) |t| try s.a.dupe(u8, t) else null });
        if (s.results.items.len == MAX_RESULTS) s.stopped = "results";
    }

    pub fn walk(s: *Search, start: []const u8) !void {
        const gpa = std.heap.smp_allocator;
        var stack: std.ArrayList([]const u8) = .empty;
        defer {
            for (stack.items) |d| gpa.free(d);
            stack.deinit(gpa);
        }
        try stack.append(gpa, try gpa.dupe(u8, start));
        var here = std.heap.ArenaAllocator.init(gpa);
        defer here.deinit();
        while (stack.pop()) |dir| {
            defer gpa.free(dir);
            if (s.late()) return;
            _ = here.reset(.retain_capacity);
            try s.visit(here.allocator(), gpa, &stack, dir);
            if (s.stopped != null) return;
        }
    }

    const Entry = struct { path: []const u8, name: []const u8, kind: beneath.Kind };

    fn before(_: void, x: Entry, y: Entry) bool {
        return std.mem.lessThan(u8, x.name, y.name);
    }

    fn visit(s: *Search, a: Allocator, gpa: Allocator, stack: *std.ArrayList([]const u8), dir: []const u8) !void {
        const fd = switch (openChecked(s.root, dir, .folder, .from_listing)) {
            .opened => |o| o.fd,
            .refused => {
                s.skipped.unreadable += 1;
                return;
            },
        };
        defer beneath.close(fd);
        var entries: std.ArrayList(Entry) = .empty;
        var it: beneath.Entries = .{ .fd = fd };
        while (it.next() catch {
            s.skipped.unreadable += 1;
            return;
        }) |e| {
            if (policy.isProtected(e.name)) {
                s.skipped.protected += 1;
                continue;
            }
            if (!sayable(e.name)) {
                s.skipped.not_text += 1;
                continue;
            }
            const k = e.kind orelse if (beneath.statEntry(fd, e.name)) |st| beneath.kind(st) else .other;
            const path = try join(a, dir, e.name);
            try entries.append(a, .{ .path = path, .name = path[path.len - e.name.len ..], .kind = k });
        }
        std.mem.sort(Entry, entries.items, {}, before);
        for (entries.items) |e| {
            if (!s.in_text and s.find(e.name, 0) != null) try s.add(.{ .path = e.path, .line = null, .text = null });
            if (e.kind == .link) s.skipped.links += 1;
            if (e.kind == .file) {
                s.files += 1;
                if (s.in_text) try s.file(e.path);
            }
            if (s.stopped != null) return;
        }
        // Last in, first out: put them on backwards to visit them in order.
        var i = entries.items.len;
        while (i > 0) {
            i -= 1;
            if (entries.items[i].kind == .folder) try stack.append(gpa, try gpa.dupe(u8, entries.items[i].path));
        }
    }

    /// Search one file, a buffer at a time, so its size does not matter. A line
    /// longer than the buffer is searched in overlapping pieces.
    fn file(s: *Search, path: []const u8) !void {
        const f = switch (openChecked(s.root, path, .file, .from_listing)) {
            .opened => |o| o,
            .refused => |r| {
                if (std.mem.eql(u8, r.code, "not_plain")) s.skipped.not_plain += 1 else s.skipped.unreadable += 1;
                return;
            },
        };
        defer beneath.close(f.fd);
        var offset: u64 = 0;
        var kept: usize = 0; // bytes at the start of buf carried over from before
        var line: u64 = 1;
        var told: u64 = 0; // the last line reported, so that each is reported once
        while (true) {
            if (s.late()) return;
            const n = beneath.read(f.fd, s.buf[kept..], offset) orelse {
                s.skipped.unreadable += 1;
                return;
            };
            const have = s.buf[0 .. kept + n];
            if (offset == 0 and std.mem.indexOfScalar(u8, have[0..@min(have.len, 8192)], 0) != null) {
                s.skipped.not_text += 1;
                return;
            }
            offset += n;
            // Search up to the last whole line. At the end, or with no line end
            // in a full buffer, search it all.
            const last = std.mem.lastIndexOfScalar(u8, have, '\n');
            const cut_line = n > 0 and last == null and have.len == s.buf.len;
            const upto = if (n == 0 or cut_line) have.len else if (last) |l| l + 1 else 0;
            var at: usize = 0;
            var counted: usize = 0;
            while (s.find(have[0..upto], at)) |hit| {
                line += std.mem.count(u8, have[counted..hit], "\n");
                counted = hit;
                if (line != told) {
                    told = line;
                    try s.add(.{ .path = path, .line = line, .text = try snippet(s.a, have[0..upto], hit, s.query.len) });
                    if (s.stopped != null) return;
                }
                at = std.mem.indexOfScalarPos(u8, have[0..upto], hit, '\n') orelse upto;
            }
            if (n == 0) return;
            line += std.mem.count(u8, have[counted..upto], "\n");
            const keep_from = if (cut_line) upto - (s.query.len - 1) else upto;
            kept = have.len - keep_from;
            std.mem.copyForwards(u8, s.buf[0..kept], have[keep_from..]);
        }
    }
};

/// The line around a match, cut to SNIPPET bytes, with anything that is not
/// text shown as "?".
fn snippet(a: Allocator, hay: []const u8, hit: usize, len: usize) ![]const u8 {
    const start = if (std.mem.lastIndexOfScalar(u8, hay[0..hit], '\n')) |i| i + 1 else 0;
    const end = std.mem.indexOfScalarPos(u8, hay, hit, '\n') orelse hay.len;
    const from = @max(start, hit -| SNIPPET / 4);
    const out = try a.dupe(u8, hay[from..@min(end, @max(from + SNIPPET, hit + len))]);
    var i: usize = 0;
    while (i < out.len) {
        const n = std.unicode.utf8ByteSequenceLength(out[i]) catch 0;
        if (n == 0 or i + n > out.len or !std.unicode.utf8ValidateSlice(out[i .. i + n]) or out[i] == 0) {
            out[i] = '?';
            i += 1;
        } else i += n;
    }
    return std.mem.trimEnd(u8, out, "\r");
}

fn search(a: Allocator, args: Value, in_text: bool) ![]const u8 {
    try only(args, &.{ "folder", "path", "query", "ignore_case" });
    const label = try text(args, "folder") orelse return error.BadArgs;
    const path = try text(args, "path") orelse "";
    const query = try text(args, "query") orelse return error.BadArgs;
    if (query.len == 0 or query.len > MAX_QUERY or std.mem.indexOfAny(u8, query, "\n\x00") != null) return error.BadArgs;
    const root = switch (try enter(a, label)) {
        .fd => |fd| fd,
        .refused => |r| return failure(a, r),
    };
    defer beneath.close(root);
    switch (openChecked(root, path, .folder, .from_caller)) {
        .opened => |o| beneath.close(o.fd),
        .refused => |r| return failure(a, r),
    }
    var s: Search = .{
        .a = a,
        .root = root,
        .query = query,
        .ignore_case = try flag(args, "ignore_case", false),
        .in_text = in_text,
        .deadline = beneath.now() + SEARCH_NS,
    };
    if (in_text) s.buf = try a.alloc(u8, SCAN);
    try s.walk(path);
    return encode(a, .{ .ok = true, .results = s.results.items, .stopped_early = s.stopped, .files_seen = s.files, .skipped = s.skipped });
}

// ── The five symbols (ADR-0006) ──────────────────────────────────────

export fn boj_cartridge_init() callconv(.c) c_int {
    return 0;
}

export fn boj_cartridge_deinit() callconv(.c) void {}

export fn boj_cartridge_name() callconv(.c) [*:0]const u8 {
    return NAME;
}

export fn boj_cartridge_version() callconv(.c) [*:0]const u8 {
    return VERSION;
}

pub export fn boj_cartridge_invoke(tool_name: [*c]const u8, json_args: [*c]const u8, out_buf: [*c]u8, in_out_len: [*c]usize) callconv(.c) i32 {
    if (shim.invokeArgsNull(tool_name, out_buf, in_out_len)) return shim.RC_BAD_ARGS;
    var arena = std.heap.ArenaAllocator.init(std.heap.smp_allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const raw: []const u8 = if (json_args == null) "{}" else std.mem.sliceTo(json_args, 0);
    const args = std.json.parseFromSliceLeaky(Value, a, raw, .{}) catch return shim.RC_BAD_ARGS;
    if (args != .object) return shim.RC_BAD_ARGS;

    const result = if (shim.toolIs(tool_name, "local_files_status"))
        status(a, args)
    else if (shim.toolIs(tool_name, "list_folder"))
        listFolder(a, args)
    else if (shim.toolIs(tool_name, "read_file"))
        readFile(a, args)
    else if (shim.toolIs(tool_name, "search_names"))
        search(a, args, false)
    else if (shim.toolIs(tool_name, "search_text"))
        search(a, args, true)
    else
        return shim.RC_UNKNOWN_TOOL;

    const body = result catch |e| switch (e) {
        error.BadArgs => failure(a, .{ .code = "bad_arguments", .detail = "An argument is missing, unknown, or has the wrong type or range." }) catch return shim.RC_RUNTIME_ERROR,
        else => return shim.RC_RUNTIME_ERROR,
    };
    return shim.writeResult(out_buf, in_out_len, body);
}

test {
    _ = policy;
    _ = @import("escape_test.zig");
}
