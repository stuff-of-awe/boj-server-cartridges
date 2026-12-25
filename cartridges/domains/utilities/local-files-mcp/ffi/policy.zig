// SPDX-License-Identifier: MPL-2.0
// Copyright (c) 2026 Jonathan D.A. Jewell (hyperpolymath) <j.d.a.jewell@open.ac.uk>
//
// policy.zig: what may be opened. Pure functions, no file access.

const std = @import("std");

/// Same order and meaning as `decide` in abi/LocalFilesMcp/Permission.idr.
pub const Decision = enum(u8) { open = 0, off = 1, unknown_folder = 2, protected = 3, outside = 4, not_plain = 5 };

/// `configured`: the operator has named at least one folder.
/// `named`: the folder asked for is one of them.
/// `unprotected`: no part of the path is on the list of secrets below.
/// `inside`: the kernel reached the path without leaving the folder or following a link.
/// `plain`: it is what was asked for, a folder or an ordinary file with one name.
pub fn decide(configured: bool, named: bool, unprotected: bool, inside: bool, plain: bool) Decision {
    if (!configured) return .off;
    if (!named) return .unknown_folder;
    if (!unprotected) return .protected;
    if (!inside) return .outside;
    if (!plain) return .not_plain;
    return .open;
}

// ── Named folders ────────────────────────────────────────────────────

pub const Folder = struct { label: []const u8, path: []const u8 };

fn labelOk(s: []const u8) bool {
    if (s.len == 0 or s.len > 32) return false;
    for (s) |c| if (!std.ascii.isLower(c) and !std.ascii.isDigit(c) and c != '-' and c != '_') return false;
    return true;
}

/// Read `label=/absolute/path:label=/absolute/path`. One bad entry spoils the
/// whole setting: a guess about what the operator meant could open too much.
pub fn parseFolders(a: std.mem.Allocator, setting: []const u8) error{ BadSetting, OutOfMemory }![]const Folder {
    var out: std.ArrayList(Folder) = .empty;
    if (setting.len == 0) return out.items;
    var it = std.mem.splitScalar(u8, setting, ':');
    while (it.next()) |entry| {
        const eq = std.mem.indexOfScalar(u8, entry, '=') orelse return error.BadSetting;
        const f: Folder = .{ .label = entry[0..eq], .path = entry[eq + 1 ..] };
        if (!labelOk(f.label) or f.path.len < 2 or f.path[0] != '/') return error.BadSetting;
        for (out.items) |o| if (std.mem.eql(u8, o.label, f.label)) return error.BadSetting;
        try out.append(a, f);
    }
    return out.items;
}

/// True when `path` is `root` or below it. Both must already be resolved.
pub fn isUnder(root: []const u8, path: []const u8) bool {
    if (!std.mem.startsWith(u8, path, root)) return false;
    return path.len == root.len or std.mem.endsWith(u8, root, "/") or path[root.len] == '/';
}

/// True for a folder that is never opened, whoever names it: a system folder,
/// a folder that holds whole homes or drives, a home itself, or one with
/// secrets in its own path. `real` and `home` are resolved paths.
pub fn tooWide(real: []const u8, home: ?[]const u8) bool {
    if (home) |h| if (isUnder(real, h)) return true;
    for ([_][]const u8{
        "/bin",  "/boot", "/dev",  "/etc", "/lib", "/lib32", "/lib64", "/opt", "/proc",
        "/root", "/run",  "/sbin", "/sys", "/usr", "/var",
    }) |p| if (isUnder(p, real)) return true;
    if (hasProtected(real[1..])) return true;
    var parts: [6][]const u8 = undefined;
    var n: usize = 0;
    var it = std.mem.tokenizeScalar(u8, real, '/');
    while (it.next()) |p| : (n += 1) if (n < parts.len) {
        parts[n] = p;
    };
    if (n < 2) return true; // "/", "/home", "/tmp", "/srv"
    if (std.mem.eql(u8, parts[0], "home")) return n < 3;
    // Folders that WSL shares between all its systems, with their control sockets.
    if (std.mem.eql(u8, parts[0], "mnt") and (std.mem.eql(u8, parts[1], "wsl") or std.mem.eql(u8, parts[1], "wslg"))) return true;
    // A Windows drive under WSL: the drive, its Windows folders, Users, and each home.
    if (std.mem.eql(u8, parts[0], "mnt") and parts[1].len == 1) {
        if (n < 3) return true;
        for ([_][]const u8{ "Windows", "ProgramData", "Program Files", "Program Files (x86)" }) |w|
            if (std.ascii.eqlIgnoreCase(parts[2], w)) return true;
        if (std.ascii.eqlIgnoreCase(parts[2], "Users")) return n < 5 or std.ascii.eqlIgnoreCase(parts[4], "AppData");
    }
    return false;
}

// ── Paths from the caller ────────────────────────────────────────────

pub const MAX_PATH = 4000; // the kernel's own limit is 4096

/// A path relative to a named folder: valid text, no leading slash, and no
/// empty, "." or ".." part. "" is the folder itself.
pub fn relativeOk(path: []const u8) bool {
    if (path.len == 0) return true;
    if (path.len > MAX_PATH or !std.unicode.utf8ValidateSlice(path)) return false;
    if (std.mem.indexOfScalar(u8, path, 0) != null) return false;
    var it = std.mem.splitScalar(u8, path, '/');
    while (it.next()) |p| {
        if (p.len == 0 or std.mem.eql(u8, p, ".") or std.mem.eql(u8, p, "..")) return false;
    }
    return true;
}

/// Key stores, browser profiles and secret files. Any part of a path that
/// matches, in any mix of capitals, closes the whole path. This knows names,
/// not contents: a password inside notes.txt is not protected.
const PROTECTED = [_][]const u8{
    ".ssh",    ".gnupg",   ".aws",            ".azure", ".kube",
    ".docker", ".mozilla", ".password-store", "gcloud", "user data",
    "firefox", "keyrings", ".doors", ".config", // gh and others keep tokens there
    ".git", // so can .git/config
    ".env",
    ".env.*",
    "*.env",
    ".envrc",
    ".netrc",
    "_netrc",
    ".npmrc",
    ".git-credentials",
    ".pypirc",
    ".pgpass",
    ".my.cnf",
    ".htpasswd",
    ".vault-token",
    ".*_history",
    "*.kdbx",
    "*.pem",
    "*.key",
    "*.pfx",
    "*.p12",
    "*.ppk",
    "*.jks",
    "*.keystore",
    "*.gpg",
    "*.ovpn",
    "*.tfstate",
    "*.tfstate.*",
    "*.tfvars",
    "id_rsa*",
    "id_ed25519*",
    "id_ecdsa*",
    "id_dsa*",
    "credentials",
    "credentials.json",
    "credentials.toml",
    "secrets.json",
    "secrets.toml",
    "secrets.yaml",
    "secrets.yml",
};

/// Match `name` against a lower-case pattern in which `*` stands for any run.
fn glob(pattern: []const u8, name: []const u8) bool {
    var p: usize = 0;
    var n: usize = 0;
    var star: ?usize = null;
    var mark: usize = 0;
    while (n < name.len) {
        if (p < pattern.len and pattern[p] == '*') {
            star = p;
            mark = n;
            p += 1;
        } else if (p < pattern.len and pattern[p] == std.ascii.toLower(name[n])) {
            p += 1;
            n += 1;
        } else if (star) |s| {
            p = s + 1;
            mark += 1;
            n = mark;
        } else return false;
    }
    while (p < pattern.len and pattern[p] == '*') p += 1;
    return p == pattern.len;
}

/// Editors leave copies such as `key.pem~`, `.key.pem.swp` and `#key.pem#`.
fn withoutCopySuffix(name: []const u8) []const u8 {
    var s = std.mem.trim(u8, name, "#");
    outer: while (true) {
        for ([_][]const u8{ "~", ".bak", ".old", ".orig", ".save", ".swp", ".swo", ".tmp" }) |x| {
            if (s.len > x.len and std.ascii.endsWithIgnoreCase(s, x)) {
                s = s[0 .. s.len - x.len];
                continue :outer;
            }
        }
        return s;
    }
}

pub fn isProtected(name: []const u8) bool {
    const bare = withoutCopySuffix(name);
    for (PROTECTED) |p| if (glob(p, name) or glob(p, bare)) return true;
    return false;
}

pub fn hasProtected(path: []const u8) bool {
    var it = std.mem.splitScalar(u8, path, '/');
    while (it.next()) |p| if (isProtected(p)) return true;
    return false;
}

// ── Tests ────────────────────────────────────────────────────────────

const testing = std.testing;

test "decide: every row agrees with the table printed by the Idris2 proof" {
    // decision_table.txt is written by abi/Table.idr; tests/integration_test.sh
    // checks that it is current. Row: five facts as 0 or 1, then the result.
    var rows: usize = 0;
    var it = std.mem.tokenizeScalar(u8, @embedFile("decision_table.txt"), '\n');
    while (it.next()) |row| : (rows += 1) {
        try testing.expectEqual(@as(usize, 7), row.len);
        var f: [5]bool = undefined;
        for (&f, row[0..5]) |*x, c| x.* = c == '1';
        try testing.expectEqual(row[6] - '0', @intFromEnum(decide(f[0], f[1], f[2], f[3], f[4])));
    }
    try testing.expectEqual(@as(usize, 32), rows);
}

test "parseFolders: off when empty, and one bad entry spoils all" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqual(@as(usize, 0), (try parseFolders(a, "")).len);
    const two = try parseFolders(a, "work=/srv/work:notes=/srv/my notes");
    try testing.expectEqualStrings("/srv/my notes", two[1].path);
    for ([_][]const u8{ "/srv/work", "work=srv", "work=", "work=/", "=/srv/a", "Work=/srv/a", "a=/srv/a:", "a=/srv/a:a=/srv/b", "a=/srv/a:/srv/b", " a=/srv/a" }) |bad|
        try testing.expectError(error.BadSetting, parseFolders(a, bad));
}

test "tooWide: systems, homes and drives are refused, a project folder is not" {
    const home = "/home/me";
    for ([_][]const u8{
        "/",                 "/home",               "/home/me",                      "/home/other",             "/tmp",            "/etc/ssl",
        "/usr/share/doc",    "/proc/self",          "/root/work",                    "/home/me/.ssh",           "/home/me/.aws/x", "/mnt/c",
        "/mnt/c/Users",      "/mnt/c/Users/me",     "/mnt/c/users/me/appdata/Local", "/mnt/c/Windows/System32", "/var/lib/x",      "/mnt/wsl/x",
        "/mnt/wslg/runtime", "/home/me/.config/gh",
    }) |p| testing.expect(tooWide(p, home)) catch |e| {
        std.debug.print("not refused: {s}\n", .{p});
        return e;
    };
    for ([_][]const u8{ "/home/me/work", "/mnt/c/Users/me/work", "/mnt/d/projects", "/srv/work", "/tmp/x" }) |p|
        try testing.expect(!tooWide(p, home));
    try testing.expect(tooWide("/data/people", "/data/people/me"));
}

test "relativeOk" {
    for ([_][]const u8{ "", "a", "a/b c/d.txt", "...", "a..b", "~", "é/ü" }) |p| try testing.expect(relativeOk(p));
    for ([_][]const u8{ "/", "/a", "..", ".", "../a", "a/..", "a/../b", "a/./b", "a//b", "a/", "a\x00b", "\xff" }) |p| try testing.expect(!relativeOk(p));
    try testing.expect(!relativeOk("a" ** (MAX_PATH + 1)));
}

test "isProtected: any capitals, copies made by editors, and no more than that" {
    for ([_][]const u8{
        ".env",   ".ENV",     ".env.local", "prod.env",  ".Ssh",          "ID_RSA_old",  "site.pem", "site.PEM~",      ".site.pem.swp",
        "#.env#", ".env.bak", ".git",       "User Data", ".bash_history", "x.tfstate.1", "a.kdbx",   ".site.key.bak~", ".Config",
    }) |n| testing.expect(isProtected(n)) catch |e| {
        std.debug.print("not protected: {s}\n", .{n});
        return e;
    };
    for ([_][]const u8{ "a.txt", "environment", "env", ".gitignore", ".github", "keynote.txt", "key", "pem", "secrets.rs", "history" }) |n|
        try testing.expect(!isProtected(n));
    try testing.expect(hasProtected("a/.SSH/config"));
    try testing.expect(!hasProtected("a/b/c"));
}
