// SPDX-License-Identifier: MPL-2.0
// Copyright (c) 2026 Jonathan D.A. Jewell (hyperpolymath) <j.d.a.jewell@open.ac.uk>
//
// beneath.zig: open things below a folder and nowhere else (Linux 5.6 or later).
//
// openat2 walks the path and applies the rules in one step inside the kernel,
// so there is no moment between a check and a use in which a file could be
// swapped. There is no fallback: where openat2 is missing, nothing opens.

const std = @import("std");
const linux = std.os.linux;

pub const Statx = linux.Statx;

pub const OpenError = error{ Outside, NotFound, Unreadable, Unsupported, BadPath };

const How = extern struct { flags: u64, mode: u64, resolve: u64 };
const RESOLVE_NO_XDEV = 0x01; // no other file system mounted inside the folder
const RESOLVE_NO_MAGICLINKS = 0x02; // no /proc/self/fd and the like
const RESOLVE_NO_SYMLINKS = 0x04; // no links at all, wherever they point
const RESOLVE_BENEATH = 0x08; // no "..", no absolute path, no way up and out

fn bits(o: linux.O) u64 {
    return @as(u32, @bitCast(o));
}

fn check(rc: usize) OpenError!i32 {
    return switch (linux.errno(rc)) {
        .SUCCESS => @intCast(rc),
        .XDEV, .LOOP => error.Outside,
        .NOENT, .NOTDIR => error.NotFound,
        .NOSYS, .INVAL, .@"2BIG", .PERM => error.Unsupported,
        .NAMETOOLONG => error.BadPath,
        else => error.Unreadable,
    };
}

/// Open `rel` ("" is the folder itself) for reading. NONBLOCK keeps a named
/// pipe from holding the call up; the caller then refuses it by its kind.
pub fn open(root: i32, rel: []const u8, directory: bool) OpenError!i32 {
    var buf: [4096]u8 = undefined;
    const path = std.fmt.bufPrintZ(&buf, "{s}", .{if (rel.len == 0) "." else rel}) catch return error.BadPath;
    const how: How = .{
        .flags = bits(.{ .ACCMODE = .RDONLY, .CLOEXEC = true, .NONBLOCK = true, .NOCTTY = true, .DIRECTORY = directory }),
        .mode = 0,
        .resolve = RESOLVE_BENEATH | RESOLVE_NO_SYMLINKS | RESOLVE_NO_MAGICLINKS | RESOLVE_NO_XDEV,
    };
    var tries: usize = 0;
    while (true) : (tries += 1) {
        const rc = linux.syscall4(.openat2, @intCast(root), @intFromPtr(path.ptr), @intFromPtr(&how), @sizeOf(How));
        // AGAIN: something was being renamed meanwhile and the kernel could not be sure.
        const e = linux.errno(rc);
        if ((e == .AGAIN or e == .INTR) and tries < 16) continue;
        return check(rc);
    }
}

/// Open the folder the operator named. Links are followed here, because the
/// operator chose the path; `realPath` then says where it led.
pub fn openRoot(path: []const u8) OpenError!i32 {
    var buf: [4096]u8 = undefined;
    const z = std.fmt.bufPrintZ(&buf, "{s}", .{path}) catch return error.BadPath;
    return check(linux.openat(linux.AT.FDCWD, z, .{ .PATH = true, .DIRECTORY = true, .CLOEXEC = true }, 0));
}

pub fn close(fd: i32) void {
    _ = linux.close(fd);
}

/// Where an open file really is, as the kernel tells it.
pub fn realPath(fd: i32, buf: []u8) ?[]const u8 {
    var name: [64]u8 = undefined;
    const link = std.fmt.bufPrintZ(&name, "/proc/self/fd/{d}", .{fd}) catch return null;
    const rc = linux.readlinkat(linux.AT.FDCWD, link, buf.ptr, buf.len);
    if (linux.errno(rc) != .SUCCESS or rc == 0 or rc >= buf.len or buf[0] != '/') return null;
    return buf[0..rc];
}

fn statAt(fd: i32, name: [*:0]const u8, flags: u32) ?Statx {
    var st: Statx = undefined;
    const rc = linux.statx(fd, name, flags, .{ .TYPE = true, .NLINK = true, .SIZE = true }, &st);
    if (linux.errno(rc) != .SUCCESS or !st.mask.TYPE or !st.mask.NLINK or !st.mask.SIZE) return null;
    return st;
}

/// Facts about the open file itself, whatever its name now leads to.
pub fn stat(fd: i32) ?Statx {
    return statAt(fd, "", linux.AT.EMPTY_PATH);
}

/// Facts about one entry of an open folder. A link is described, not followed.
pub fn statEntry(dir: i32, name: []const u8) ?Statx {
    var buf: [256]u8 = undefined;
    const z = std.fmt.bufPrintZ(&buf, "{s}", .{name}) catch return null;
    return statAt(dir, z, linux.AT.SYMLINK_NOFOLLOW);
}

pub const Kind = enum { file, folder, link, other };

pub fn kind(st: Statx) Kind {
    return switch (st.mode & linux.S.IFMT) {
        linux.S.IFREG => .file,
        linux.S.IFDIR => .folder,
        linux.S.IFLNK => .link,
        else => .other,
    };
}

pub fn read(fd: i32, buf: []u8, offset: u64) ?usize {
    while (true) {
        const rc = linux.pread(fd, buf.ptr, buf.len, @intCast(offset));
        switch (linux.errno(rc)) {
            .SUCCESS => return rc,
            .INTR => continue,
            else => return null,
        }
    }
}

/// The entries of an open folder, without "." and "..".
pub const Entries = struct {
    fd: i32,
    buf: [32 * 1024]u8 align(8) = undefined,
    pos: usize = 0,
    len: usize = 0,

    pub const Entry = struct { name: []const u8, kind: ?Kind };

    pub fn next(e: *Entries) error{Unreadable}!?Entry {
        while (true) {
            if (e.pos >= e.len) {
                const rc = linux.getdents64(e.fd, &e.buf, e.buf.len);
                if (linux.errno(rc) != .SUCCESS) return error.Unreadable;
                if (rc == 0) return null;
                e.pos = 0;
                e.len = rc;
            }
            const d = std.mem.bytesToValue(linux.dirent64, e.buf[e.pos..][0..@sizeOf(linux.dirent64)]);
            const at = e.pos + @offsetOf(linux.dirent64, "name");
            e.pos += d.reclen;
            const name = std.mem.sliceTo(e.buf[at..e.pos], 0);
            if (std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) continue;
            return .{ .name = name, .kind = switch (d.type) {
                linux.DT.REG => .file,
                linux.DT.DIR => .folder,
                linux.DT.LNK => .link,
                linux.DT.UNKNOWN => null,
                else => .other,
            } };
        }
    }
};

/// True when every part of `rel` is spelled as its folder lists it. Some file
/// systems answer to other spellings, such as GIT~1 for .git on a Windows
/// drive, and the list of secrets would not know those.
pub fn spelledAsListed(root: i32, rel: []const u8) OpenError!bool {
    if (rel.len == 0) return true;
    var start: usize = 0;
    while (true) {
        const end = std.mem.indexOfScalarPos(u8, rel, start, '/') orelse rel.len;
        const dir = try open(root, if (start == 0) "" else rel[0 .. start - 1], true);
        defer close(dir);
        var it: Entries = .{ .fd = dir };
        const found = while (try it.next()) |e| {
            if (std.mem.eql(u8, e.name, rel[start..end])) break true;
        } else false;
        if (!found) return false;
        if (end == rel.len) return true;
        start = end + 1;
    }
}

pub fn now() u64 {
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC, &ts);
    return @as(u64, @intCast(ts.sec)) * std.time.ns_per_s + @as(u64, @intCast(ts.nsec));
}
