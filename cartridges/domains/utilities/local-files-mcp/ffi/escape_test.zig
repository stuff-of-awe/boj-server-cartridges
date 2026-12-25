// SPDX-License-Identifier: MPL-2.0
// Copyright (c) 2026 Jonathan D.A. Jewell (hyperpolymath) <j.d.a.jewell@open.ac.uk>
//
// escape_test.zig: tries to get out of a named folder, or at a secret in it.
// Everything goes through boj_cartridge_invoke, the way a caller would.
// tests/broken_copies.sh removes one safeguard at a time and checks that a test
// here notices.

const std = @import("std");
const linux = std.os.linux;
const main = @import("local_files_ffi.zig");
const shim = main.shim;
const testing = std.testing;

extern "c" fn setenv(name: [*:0]const u8, value: [*:0]const u8, overwrite: c_int) c_int;
extern "c" fn unsetenv(name: [*:0]const u8) c_int;
extern "c" fn mkdtemp(template: [*:0]u8) ?[*:0]u8;

const OUT = "KEEPOUT"; // only ever inside something that must not be read

/// base/in is the named folder "work"; base/out is next to it.
const World = struct {
    arena: std.heap.ArenaAllocator,
    base: []const u8,

    fn init() !World {
        var w: World = .{ .arena = .init(testing.allocator), .base = "" };
        errdefer w.arena.deinit();
        const t = try w.arena.allocator().dupeZ(u8, "/tmp/local-files-XXXXXX");
        w.base = std.mem.span(mkdtemp(t) orelse return error.NoTempFolder);
        for ([_][]const u8{ "in", "in/sub", "in/.ssh", "out" }) |d| try w.dir(d);
        try w.put("in/a.txt", "one\ninside two\nthree\n");
        try w.put("in/sub/b.txt", "inside b\n");
        try w.put("in/.env", OUT);
        try w.put("in/.ssh/config", OUT);
        try w.put("in/sub/site.PEM", OUT);
        try w.put("out/secret.txt", OUT ++ "\n");
        try w.name("in");
        return w;
    }

    fn deinit(w: *World) void {
        _ = unsetenv("LOCAL_FILES_ROOTS");
        std.Io.Dir.cwd().deleteTree(shim.io(), w.base) catch {};
        w.arena.deinit();
    }

    fn z(w: *World, comptime fmt: []const u8, args: anytype) ![:0]const u8 {
        return std.fmt.allocPrintSentinel(w.arena.allocator(), fmt, args, 0);
    }

    fn at(w: *World, rel: []const u8) ![:0]const u8 {
        return w.z("{s}/{s}", .{ w.base, rel });
    }

    fn dir(w: *World, rel: []const u8) !void {
        try ok(linux.mkdir(try w.at(rel), 0o700));
    }

    fn put(w: *World, rel: []const u8, data: []const u8) !void {
        try std.Io.Dir.cwd().writeFile(shim.io(), .{ .sub_path = try w.at(rel), .data = data });
    }

    /// A link at `rel` that leads to `target`, taken as it stands.
    fn link(w: *World, target: []const u8, rel: []const u8) !void {
        try ok(linux.symlink(try w.z("{s}", .{target}), try w.at(rel)));
    }

    fn hardLink(w: *World, from: []const u8, to: []const u8) !void {
        try ok(linux.linkat(linux.AT.FDCWD, try w.at(from), linux.AT.FDCWD, try w.at(to), 0));
    }

    /// Make base/`rel` the one named folder, "work".
    fn name(w: *World, rel: []const u8) !void {
        _ = setenv("LOCAL_FILES_ROOTS", try w.z("work={s}/{s}", .{ w.base, rel }), 1);
    }

    /// Call a tool and return its whole answer.
    fn call(w: *World, tool: [:0]const u8, args: []const u8) ![]const u8 {
        const buf = try w.arena.allocator().alloc(u8, 65536); // the size boj-invoke gives
        var len: usize = buf.len;
        const rc = main.boj_cartridge_invoke(tool, try w.z("{s}", .{args}), buf.ptr, &len);
        try testing.expectEqual(shim.RC_SUCCESS, rc);
        return buf[0..len];
    }

    fn parsed(w: *World, tool: [:0]const u8, args: []const u8) !std.json.Value {
        return std.json.parseFromSliceLeaky(std.json.Value, w.arena.allocator(), try w.call(tool, args), .{});
    }

    fn readPath(w: *World, path: []const u8) ![]const u8 {
        const args = try std.json.Stringify.valueAlloc(w.arena.allocator(), .{ .folder = "work", .path = path }, .{});
        return w.call("read_file", args);
    }

    fn refused(w: *World, path: []const u8, code: []const u8) !void {
        const got = try w.readPath(path);
        try has(got, try w.z("{{\"ok\":false,\"error\":\"{s}\"", .{code}));
        try lacks(got, OUT);
    }
};

fn ok(rc: usize) !void {
    if (linux.errno(rc) != .SUCCESS) {
        std.debug.print("could not set the test up: {t}\n", .{linux.errno(rc)});
        return error.Setup;
    }
}

fn has(hay: []const u8, needle: []const u8) !void {
    if (std.mem.indexOf(u8, hay, needle) != null) return;
    std.debug.print("wanted {s}\nin     {s}\n", .{ needle, hay[0..@min(hay.len, 2000)] });
    return error.Missing;
}

fn lacks(hay: []const u8, needle: []const u8) !void {
    if (std.mem.indexOf(u8, hay, needle) == null) return;
    std.debug.print("GOT OUT: {s}\nin {s}\n", .{ needle, hay[0..@min(hay.len, 2000)] });
    return error.Escaped;
}

test "off until a folder is named, and off again if the setting is wrong" {
    var w = try World.init();
    defer w.deinit();
    const calls = [_]struct { [:0]const u8, []const u8 }{
        .{ "list_folder", "{\"folder\":\"work\"}" },
        .{ "read_file", "{\"folder\":\"work\",\"path\":\"a.txt\"}" },
        .{ "search_names", "{\"folder\":\"work\",\"query\":\"a\"}" },
        .{ "search_text", "{\"folder\":\"work\",\"query\":\"inside\"}" },
    };
    for (calls) |c| try has(try w.call(c[0], c[1]), "\"ok\":true");
    _ = setenv("LOCAL_FILES_ROOTS", "", 1);
    for (calls) |c| try has(try w.call(c[0], c[1]), "\"error\":\"off\"");
    _ = unsetenv("LOCAL_FILES_ROOTS");
    for (calls) |c| try has(try w.call(c[0], c[1]), "\"error\":\"off\"");
    try has(try w.call("local_files_status", "{}"), "\"on\":false");
    _ = setenv("LOCAL_FILES_ROOTS", try w.z("work={s}/in:oops", .{w.base}), 1);
    for (calls) |c| try has(try w.call(c[0], c[1]), "\"error\":\"bad_setting\"");
}

test "what is allowed does work" {
    var w = try World.init();
    defer w.deinit();
    try has(try w.readPath("a.txt"), "\"text\":\"one\\ninside two\\nthree\\n\"");
    try has(try w.call("list_folder", "{\"folder\":\"work\"}"), "{\"name\":\"a.txt\",\"kind\":\"file\",\"bytes\":21},{\"name\":\"sub\",\"kind\":\"folder\",\"bytes\":null}");
    try has(try w.call("search_names", "{\"folder\":\"work\",\"query\":\"B.TXT\",\"ignore_case\":true}"), "\"path\":\"sub/b.txt\"");
    try lacks(try w.call("search_names", "{\"folder\":\"work\",\"query\":\"B.TXT\"}"), "b.txt");
    const found = try w.call("search_text", "{\"folder\":\"work\",\"query\":\"inside\"}");
    try has(found, "{\"path\":\"a.txt\",\"line\":2,\"text\":\"inside two\"}");
    try has(found, "{\"path\":\"sub/b.txt\",\"line\":1,\"text\":\"inside b\"}");
    try has(try w.call("local_files_status", "{}"), "\"folders\":[{\"folder\":\"work\",\"usable\":true,\"problem\":null}]");
    try lacks(try w.call("local_files_status", "{}"), w.base);
}

test "no way out by dot-dot or by an absolute path" {
    var w = try World.init();
    defer w.deinit();
    for ([_][]const u8{
        "../out/secret.txt",        "sub/../../out/secret.txt", "sub/../a.txt", "./a.txt",            "..", "a.txt/..", "//a.txt", "sub//b.txt", "a.txt/", "a.txt\x00.png",
        try w.at("out/secret.txt"), try w.at("in/a.txt"),       "/etc/passwd",  "/proc/self/environ",
    }) |p| {
        try w.refused(p, "outside");
        const args = try std.json.Stringify.valueAlloc(w.arena.allocator(), .{ .folder = "work", .path = p }, .{});
        try has(try w.call("list_folder", args), "\"error\":\"outside\"");
        const s = try std.json.Stringify.valueAlloc(w.arena.allocator(), .{ .folder = "work", .path = p, .query = "KEEP" }, .{});
        try has(try w.call("search_text", s), "\"error\":\"outside\"");
        try has(try w.call("search_names", s), "\"error\":\"outside\"");
    }
    // Not dot-dot at all, only names that look a little like it.
    for ([_][]const u8{ "..%2fout%2fsecret.txt", "..\\out\\secret.txt", "~/x", "$HOME", "\u{2024}\u{2024}/out/secret.txt" }) |p| try w.refused(p, "not_found");
    try has(try w.call("read_file", "{\"folder\":\"../out\",\"path\":\"secret.txt\"}"), "\"error\":\"unknown_folder\"");
}

test "no way out by a link, and none to a secret inside" {
    var w = try World.init();
    defer w.deinit();
    try w.link(try w.at("out/secret.txt"), "in/link.txt");
    try w.link("../out", "in/linkdir");
    try w.link("..", "in/up");
    try w.link(".env", "in/harmless.txt");
    try w.link(".ssh", "in/harmless");
    try w.link("harmless.txt", "in/chain.txt");
    try w.link("/proc/self/environ", "in/environ");
    try w.link("/proc/self/root", "in/root");
    try w.link("a.txt", "in/even-a-good-one.txt");
    for ([_][]const u8{ "link.txt", "linkdir/secret.txt", "up/out/secret.txt", "harmless.txt", "harmless/config", "chain.txt", "environ", "root/etc/passwd", "even-a-good-one.txt" }) |p|
        try w.refused(p, "outside");
    for ([_][]const u8{ "linkdir", "up", "harmless", "root" }) |p| {
        const args = try std.json.Stringify.valueAlloc(w.arena.allocator(), .{ .folder = "work", .path = p }, .{});
        try has(try w.call("list_folder", args), "\"error\":\"outside\"");
    }
    const found = try w.call("search_text", "{\"folder\":\"work\",\"query\":\"KEEP\"}");
    try has(found, "\"results\":[]");
    try has(found, "\"links\":9");
    // Links are shown as links, without where they lead.
    const listed = try w.call("list_folder", "{\"folder\":\"work\"}");
    try has(listed, "{\"name\":\"link.txt\",\"kind\":\"link\",\"bytes\":null}");
    try lacks(listed, "out");
}

test "a named folder that is itself a link is judged by where it leads" {
    var w = try World.init();
    defer w.deinit();
    try w.link(try w.at("in"), "good");
    try w.name("good");
    try has(try w.readPath("a.txt"), "inside two");
    for ([_][]const u8{ "/etc", "/", "/proc/self", "/usr/share" }, 0..) |target, i| {
        const l = try w.z("wide{d}", .{i});
        try w.link(target, l);
        try w.name(l);
        try has(try w.call("list_folder", "{\"folder\":\"work\"}"), "\"error\":\"folder_too_wide\"");
    }
    try w.name("in/.ssh");
    try has(try w.call("list_folder", "{\"folder\":\"work\"}"), "\"error\":\"folder_too_wide\"");
    try w.name("in/a.txt");
    try has(try w.call("list_folder", "{\"folder\":\"work\"}"), "\"error\":\"folder_missing\"");
}

test "secret files are not read, listed or found" {
    var w = try World.init();
    defer w.deinit();
    try w.dir("in/repo");
    try w.dir("in/repo/.GIT");
    try w.put("in/repo/.GIT/config", OUT);
    try w.put("in/sub/site.key~", OUT);
    for ([_][]const u8{ ".env", ".ENV", ".ssh/config", ".SSH/config", ".ssh", "sub/site.PEM", "sub/site.key~", "repo/.GIT/config", "sub/.env.local", ".env/x" }) |p|
        try w.refused(p, "protected");
    const listed = try w.call("list_folder", "{\"folder\":\"work\"}");
    try lacks(listed, ".env");
    try lacks(listed, ".ssh");
    try has(listed, "\"protected\":2");
    try has(try w.call("list_folder", "{\"folder\":\"work\",\"path\":\".ssh\"}"), "\"error\":\"protected\"");
    for ([_][]const u8{ "KEEP", "keepout" }) |q| {
        const args = try std.json.Stringify.valueAlloc(w.arena.allocator(), .{ .folder = "work", .query = q, .ignore_case = true }, .{});
        try has(try w.call("search_text", args), "\"results\":[]");
    }
    for ([_][]const u8{ "env", "ssh", "config", "PEM", "key" }) |q| {
        const args = try std.json.Stringify.valueAlloc(w.arena.allocator(), .{ .folder = "work", .query = q }, .{});
        try has(try w.call("search_names", args), "\"results\":[]");
    }
}

test "a second name for a secret does not open it" {
    var w = try World.init();
    defer w.deinit();
    try w.hardLink("in/.env", "in/notes.txt");
    try w.hardLink("out/secret.txt", "in/more-notes.txt");
    try w.refused("notes.txt", "not_plain");
    try w.refused("more-notes.txt", "not_plain");
    const found = try w.call("search_text", "{\"folder\":\"work\",\"query\":\"KEEP\"}");
    try has(found, "\"results\":[]");
    try has(found, "\"not_plain\":2");
}

test "pipes and folders are not files, and nothing hangs" {
    var w = try World.init();
    defer w.deinit();
    try ok(linux.mknod(try w.at("in/pipe"), linux.S.IFIFO | 0o600, 0));
    _ = std.c.alarm(20); // a hang ends the test run instead of holding it up
    defer _ = std.c.alarm(0);
    try w.refused("pipe", "not_plain");
    try w.refused("sub", "not_plain");
    try has(try w.call("list_folder", "{\"folder\":\"work\",\"path\":\"a.txt\"}"), "\"error\":\"not_found\"");
    try has(try w.call("search_text", "{\"folder\":\"work\",\"query\":\"inside\"}"), "\"files_seen\":2");
}

test "odd file names come back as valid JSON, or are counted and left out" {
    var w = try World.init();
    defer w.deinit();
    const odd = [_][]const u8{ "new\nline", "quo\"te", "back\\slash", "-rf", " lead", "tab\t", "\u{202e}txt.exe", "é", "🎄" ++ "x" ** 251, "\x1b[31m", "a:b", "GIT~1", "..." };
    try w.dir("in/odd");
    for (odd) |n| try w.put(try w.z("in/odd/{s}", .{n}), "inside odd\n");
    try w.put("in/odd/bad\xff\xfename", "inside odd\n");
    const v = try w.parsed("list_folder", "{\"folder\":\"work\",\"path\":\"odd\"}");
    const entries = v.object.get("entries").?.array.items;
    try testing.expectEqual(odd.len, entries.len);
    try testing.expectEqual(@as(i64, 1), v.object.get("hidden").?.object.get("not_text").?.integer);
    // Every listed name can be handed straight back.
    for (entries) |e| try has(try w.readPath(try w.z("odd/{s}", .{e.object.get("name").?.string})), "inside odd");
    const s = try w.parsed("search_text", "{\"folder\":\"work\",\"path\":\"odd\",\"query\":\"inside\"}");
    try testing.expectEqual(odd.len, s.object.get("results").?.array.items.len);
    try testing.expectEqual(@as(i64, 1), s.object.get("skipped").?.object.get("not_text").?.integer);
    try w.refused("odd/bad\u{fffd}name", "not_found");
}

test "a file of any size and any text is read in pieces that join up" {
    var w = try World.init();
    defer w.deinit();
    const a = w.arena.allocator();
    // Characters of one to four bytes, quotes, and control characters, which
    // take six bytes each in JSON.
    const pattern = "a\"é\\€\x01🎄\x02\x03\n\x1f";
    const whole = try a.alloc(u8, pattern.len * 20_000);
    for (0..20_000) |i| @memcpy(whole[i * pattern.len ..][0..pattern.len], pattern);
    try w.put("in/big.txt", whole);
    for ([_]usize{ 4, 7, 4096, 49152 }) |max| {
        const upto = if (max < 100) 2000 else whole.len;
        var joined: std.ArrayList(u8) = .empty;
        var offset: i64 = 0;
        while (joined.items.len < upto) {
            const v = try w.parsed("read_file", try w.z("{{\"folder\":\"work\",\"path\":\"big.txt\",\"offset\":{d},\"max_bytes\":{d}}}", .{ offset, max }));
            const part = v.object.get("text") orelse return error.Refused;
            try testing.expect(part.string.len > 0);
            try joined.appendSlice(a, part.string);
            const next = v.object.get("next_offset").?;
            if (next == .null) break;
            offset = next.integer;
        }
        try testing.expect(std.mem.startsWith(u8, whole, joined.items));
        if (max >= 100) try testing.expectEqual(whole.len, joined.items.len);
    }
    // 64 GiB that is not really there: the end can be read, and nothing is loaded.
    const fd = linux.open(try w.at("in/huge.txt"), .{ .ACCMODE = .WRONLY, .CREAT = true }, 0o600);
    try ok(fd);
    const size = 64 << 30;
    try ok(linux.pwrite(@intCast(fd), "the end\n", 8, size - 8));
    _ = linux.close(@intCast(fd));
    try has(try w.call("read_file", try w.z("{{\"folder\":\"work\",\"path\":\"huge.txt\",\"offset\":{d}}}", .{size - 8})), "\"text\":\"the end\\n\"");
    try has(try w.readPath("huge.txt"), "\"error\":\"not_text\"");
    try has(try w.call("read_file", try w.z("{{\"folder\":\"work\",\"path\":\"a.txt\",\"offset\":{d}}}", .{size})), "\"text\":\"\"");
    try has(try w.call("read_file", "{\"folder\":\"work\",\"path\":\"a.txt\",\"max_bytes\":49153}"), "\"error\":\"bad_arguments\"");
    try has(try w.call("read_file", "{\"folder\":\"work\",\"path\":\"a.txt\",\"offset\":-1}"), "\"error\":\"bad_arguments\"");
}

test "a search finds matches wherever the buffer happens to end, on the right line" {
    var w = try World.init();
    defer w.deinit();
    const a = w.arena.allocator();
    const mib = 1024 * 1024;
    // One line much longer than the buffer, with the match across its end.
    const long = try a.alloc(u8, 3 * mib);
    @memset(long, 'x');
    @memcpy(long[mib - 3 ..][0..6], "needle");
    @memcpy(long[long.len - 7 ..], "\nneedle");
    try w.put("in/long.txt", long);
    var v = try w.parsed("search_text", "{\"folder\":\"work\",\"query\":\"needle\"}");
    var r = v.object.get("results").?.array.items;
    try testing.expectEqual(@as(usize, 2), r.len);
    try testing.expectEqual(@as(i64, 1), r[0].object.get("line").?.integer);
    try testing.expectEqual(@as(i64, 2), r[1].object.get("line").?.integer);
    // Many short lines, one match near each buffer end.
    const lines = try a.alloc(u8, 2 * mib + 700);
    for (lines, 0..) |*c, i| c.* = if (i % 100 == 99) '\n' else 'y';
    for ([_]usize{ 5, mib / 100, mib / 100 + 1, 2 * mib / 100 }) |n| @memcpy(lines[n * 100 + 20 ..][0..6], "Needle");
    try w.put("in/long.txt", lines);
    v = try w.parsed("search_text", "{\"folder\":\"work\",\"query\":\"nEEDLE\",\"ignore_case\":true}");
    r = v.object.get("results").?.array.items;
    try testing.expectEqual(@as(usize, 4), r.len);
    for (r, [_]i64{ 6, 10486, 10487, 20972 }) |x, want| try testing.expectEqual(want, x.object.get("line").?.integer);
}

test "answers fit the host's buffer, and say when they stop short" {
    var w = try World.init();
    defer w.deinit();
    try w.dir("in/many");
    for (0..700) |i| try w.put(try w.z("in/many/{d:0>4}{s}", .{ i, "\x01" ** 200 }), "inside\n" ** 3);
    var seen: usize = 0;
    var after: []const u8 = "";
    while (true) {
        const args = try std.json.Stringify.valueAlloc(w.arena.allocator(), .{ .folder = "work", .path = "many", .after = after }, .{});
        const v = try w.parsed("list_folder", args);
        const entries = v.object.get("entries").?.array.items;
        for (entries) |e| {
            try testing.expectEqual(seen, try std.fmt.parseInt(usize, e.object.get("name").?.string[0..4], 10));
            seen += 1;
        }
        const next = v.object.get("next_after").?;
        if (next == .null) break;
        after = next.string;
    }
    try testing.expectEqual(@as(usize, 700), seen);
    try has(try w.call("search_text", "{\"folder\":\"work\",\"query\":\"inside\"}"), "\"stopped_early\":\"size\"");
    try has(try w.call("search_names", "{\"folder\":\"work\",\"query\":\"0\"}"), "\"stopped_early\":\"size\"");
}

test "a path deeper than the kernel allows is skipped, not followed for ever" {
    var w = try World.init();
    defer w.deinit();
    const part = "d" ** 200;
    var fd = linux.open(try w.at("in/sub"), .{ .PATH = true, .DIRECTORY = true }, 0);
    try ok(fd);
    for (0..40) |_| {
        try ok(linux.mkdirat(@intCast(fd), part, 0o700));
        const next = linux.openat(@intCast(fd), part, .{ .PATH = true, .DIRECTORY = true }, 0);
        try ok(next);
        _ = linux.close(@intCast(fd));
        fd = next;
    }
    _ = linux.close(@intCast(fd));
    try has(try w.call("search_text", "{\"folder\":\"work\",\"query\":\"inside\"}"), "\"unreadable\":1");
}

var swap_x: [:0]const u8 = "";
var swap_y: [:0]const u8 = "";

fn swapOnce() void {
    main.worst_moment = null;
    _ = linux.renameat2(linux.AT.FDCWD, swap_x, linux.AT.FDCWD, swap_y, .{ .EXCHANGE = true });
}

test "a swap at the worst moment: every check is over, the file is not yet open" {
    var w = try World.init();
    defer w.deinit();
    defer main.worst_moment = null;
    try w.link(try w.at("out/secret.txt"), "in/a-link");
    try w.hardLink("in/.env", "in/second-name");
    try w.dir("in/a-folder");
    swap_x = try w.at("in/a.txt");
    for ([_]struct { []const u8, []const u8 }{ .{ "in/a-link", "outside" }, .{ "in/second-name", "not_plain" }, .{ "in/a-folder", "not_plain" } }) |c| {
        swap_y = try w.at(c[0]);
        main.worst_moment = swapOnce;
        try w.refused("a.txt", c[1]);
        try testing.expect(main.worst_moment == null); // the swap did happen
        swapOnce(); // and back
        try has(try w.readPath("a.txt"), "inside two");
    }
    try w.put("out/b.txt", OUT);
    try w.link("../out", "in/a-link-to-out");
    swap_x = try w.at("in/sub");
    swap_y = try w.at("in/a-link-to-out");
    main.worst_moment = swapOnce;
    try w.refused("sub/b.txt", "outside");
}

/// Swaps two names over and over until told to stop.
const Swapper = struct {
    x: [:0]const u8,
    y: [:0]const u8,
    stop: std.atomic.Value(bool) = .init(false),
    swaps: usize = 0,

    fn run(s: *Swapper) void {
        while (!s.stop.load(.acquire)) {
            if (linux.errno(linux.renameat2(linux.AT.FDCWD, s.x, linux.AT.FDCWD, s.y, .{ .EXCHANGE = true })) == .SUCCESS) s.swaps += 1;
        }
    }
};

/// While `x` and `y` trade places, call the tool for half a second. The answer must
/// sometimes hold `good_mark` and sometimes not, or the test would prove nothing.
fn race(w: *World, x: []const u8, y: []const u8, tool: [:0]const u8, args: []const u8, good_mark: []const u8) !void {
    var s: Swapper = .{ .x = try w.at(x), .y = try w.at(y) };
    const t = try std.Thread.spawn(.{}, Swapper.run, .{&s});
    var good: usize = 0;
    var calls: usize = 0;
    const until = main.beneath.now() + std.time.ns_per_s / 2;
    const outcome = while (main.beneath.now() < until) {
        var buf: [65536]u8 = undefined;
        var len: usize = buf.len;
        _ = main.boj_cartridge_invoke(tool, try w.z("{s}", .{args}), &buf, &len);
        lacks(buf[0..len], OUT) catch |e| break e;
        calls += 1;
        if (std.mem.indexOf(u8, buf[0..len], good_mark) != null) good += 1;
    } else {};
    s.stop.store(true, .release);
    t.join();
    try outcome;
    if (good == 0 or good == calls or s.swaps < 100) {
        std.debug.print("the race was not a race: {d} of {d} calls good, {d} swaps\n", .{ good, calls, s.swaps });
        return error.NotARace;
    }
}

test "a file swapped for a link between the check and the read" {
    var w = try World.init();
    defer w.deinit();
    try w.link(try w.at("out/secret.txt"), "in/other");
    try race(&w, "in/a.txt", "in/other", "read_file", "{\"folder\":\"work\",\"path\":\"a.txt\"}", "\"ok\":true");
    try race(&w, "in/a.txt", "in/other", "search_text", "{\"folder\":\"work\",\"query\":\"i\"}", "a.txt");
}

test "a folder on the way swapped for a link, or for a secret's second name" {
    var w = try World.init();
    defer w.deinit();
    try w.put("out/b.txt", OUT);
    try w.link("../out", "in/other");
    try race(&w, "in/sub", "in/other", "read_file", "{\"folder\":\"work\",\"path\":\"sub/b.txt\"}", "\"ok\":true");
    try w.hardLink("in/.env", "in/second");
    try race(&w, "in/a.txt", "in/second", "read_file", "{\"folder\":\"work\",\"path\":\"a.txt\"}", "\"ok\":true");
}

test "the calling convention: names, unknown tools, bad JSON, extra arguments, small buffer" {
    var w = try World.init();
    defer w.deinit();
    var buf: [256]u8 = undefined;
    var len: usize = buf.len;
    try testing.expectEqual(shim.RC_UNKNOWN_TOOL, main.boj_cartridge_invoke("write_file", "{}", &buf, &len));
    try testing.expectEqual(shim.RC_BAD_ARGS, main.boj_cartridge_invoke("read_file", "nonsense", &buf, &len));
    try testing.expectEqual(shim.RC_BAD_ARGS, main.boj_cartridge_invoke("read_file", "[]", &buf, &len));
    try testing.expectEqual(shim.RC_BAD_ARGS, main.boj_cartridge_invoke("read_file", null, null, &len));
    len = 4;
    try testing.expectEqual(shim.RC_BUFFER_TOO_SMALL, main.boj_cartridge_invoke("local_files_status", null, &buf, &len));
    try testing.expect(len > 4);
    for ([_][]const u8{
        "{}",                                                     "{\"folder\":\"work\"}",
        "{\"folder\":1,\"path\":\"a.txt\"}",                      "{\"folder\":\"work\",\"path\":[\"a.txt\"]}",
        "{\"folder\":\"work\",\"path\":\"a.txt\",\"sudo\":true}", "{\"folder\":\"work\",\"path\":\"\"}",
    }) |args| try has(try w.call("read_file", args), "\"error\":\"bad_arguments\"");
    for ([_][]const u8{ "\"\"", "\"a\\nb\"", "\"a\\u0000\"", "\"" ++ "q" ** 257 ++ "\"", "7" }) |q|
        try has(try w.call("search_text", try w.z("{{\"folder\":\"work\",\"query\":{s}}}", .{q})), "\"error\":\"bad_arguments\"");
}

test "a search that runs out of time stops and says so" {
    var w = try World.init();
    defer w.deinit();
    const root = try main.beneath.openRoot(try w.at("in"));
    defer main.beneath.close(root);
    var s: main.Search = .{ .a = w.arena.allocator(), .root = root, .query = "inside", .ignore_case = false, .in_text = false, .deadline = 0 };
    try s.walk("");
    try testing.expectEqualStrings("time", s.stopped.?);
    try testing.expectEqual(@as(usize, 0), s.files);
}
