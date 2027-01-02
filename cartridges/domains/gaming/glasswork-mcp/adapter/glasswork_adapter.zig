// SPDX-License-Identifier: MPL-2.0
// Copyright (c) 2026 Jonathan D.A. Jewell (hyperpolymath) <j.d.a.jewell@open.ac.uk>

// glasswork-mcp — adapter bridge placeholder.
//
// The adapter layer does not currently build across the tree (see
// docs/known-issues/adapters.adoc). This file declares the intended
// surface only: forward invoke calls to the FFI dispatch. It is not
// wired into any host yet and must not be described as working.

const std = @import("std");

pub const cartridge_name = "glasswork-mcp";
pub const protocols = [_][]const u8{ "MCP", "REST", "GraphQL" };

test "adapter declares the cartridge identity" {
    try std.testing.expectEqualStrings("glasswork-mcp", cartridge_name);
    try std.testing.expectEqual(@as(usize, 3), protocols.len);
}
