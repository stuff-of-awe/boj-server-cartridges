// SPDX-License-Identifier: MPL-2.0
// Copyright (c) 2026 Jonathan D.A. Jewell (hyperpolymath) <j.d.a.jewell@open.ac.uk>
//
// ADR-0006 invoke shim: return-code constants and buffer helpers for
// the five-symbol cartridge ABI. NOTE: the repository expects this
// file byte-identical to the canonical shim in
// cartridges/templates/gossamer-mcp/ffi/cartridge_shim.zig. This copy
// was written from the ADR-0006 contract in
// docs/cartridge-authoring.adoc because the canonical file could not
// be copied in the environment that authored this cartridge; sync it
// with tools/sync_cartridge_shim.sh before merge.

const std = @import("std");

pub const RC_OK: i32 = 0;
pub const RC_UNKNOWN_TOOL: i32 = -1;
pub const RC_BAD_ARGS: i32 = -2;
pub const RC_BUFFER_TOO_SMALL: i32 = -3;
pub const RC_RUNTIME_ERROR: i32 = -4;
pub const RC_INVARIANT: i32 = -5;
pub const RC_DENIED: i32 = -6;

/// Spinlock mutex: std.Thread.Mutex is gone in Zig 0.16, and the
/// canonical shim carries its own. Same lock/unlock surface.
pub const Mutex = struct {
    locked: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),

    pub fn lock(self: *Mutex) void {
        while (self.locked.cmpxchgWeak(false, true, .acquire, .monotonic) != null) {
            std.atomic.spinLoopHint();
        }
    }

    pub fn unlock(self: *Mutex) void {
        self.locked.store(false, .release);
    }
};

pub fn invokeArgsNull(
    tool_name: [*c]const u8,
    out_buf: [*c]u8,
    in_out_len: [*c]usize,
) bool {
    return tool_name == null or out_buf == null or in_out_len == null;
}

pub fn toolIs(tool_name: [*c]const u8, expected: []const u8) bool {
    if (tool_name == null) return false;
    return std.mem.eql(u8, std.mem.span(tool_name), expected);
}

/// Write `body` into the caller-owned buffer. On success returns RC_OK
/// and sets *in_out_len to bytes written (excluding any NUL). If the
/// buffer is too small, sets *in_out_len to the size required and
/// returns RC_BUFFER_TOO_SMALL.
pub fn writeResult(out_buf: [*c]u8, in_out_len: [*c]usize, body: []const u8) i32 {
    const capacity = in_out_len[0];
    if (capacity < body.len) {
        in_out_len[0] = body.len;
        return RC_BUFFER_TOO_SMALL;
    }
    @memcpy(out_buf[0..body.len], body);
    in_out_len[0] = body.len;
    return RC_OK;
}

test "writeResult reports required size" {
    var buf: [4]u8 = undefined;
    var len: usize = buf.len;
    try std.testing.expectEqual(RC_BUFFER_TOO_SMALL, writeResult(&buf, &len, "123456"));
    try std.testing.expectEqual(@as(usize, 6), len);
}

test "toolIs matches exact names only" {
    try std.testing.expect(toolIs("glasswork_get_state", "glasswork_get_state"));
    try std.testing.expect(!toolIs("glasswork_get_state2", "glasswork_get_state"));
}
