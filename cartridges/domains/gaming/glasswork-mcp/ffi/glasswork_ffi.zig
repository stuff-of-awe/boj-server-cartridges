// SPDX-License-Identifier: MPL-2.0
// Copyright (c) 2026 Jonathan D.A. Jewell (hyperpolymath) <j.d.a.jewell@open.ac.uk>
//
// glasswork-mcp — Zig FFI layer.
//
// Parameter state (per-mille integers, matching SafeGlasswork.idr),
// WCAG contrast arithmetic and the ADR-0006 five-symbol dispatch
// surface. The full creative-exchange logic (receipts, vision
// simulation, GraphQL field execution) lives in mod.js; this layer
// carries the verified-bound state and the contrast maths so a native
// host gets the same numbers.

const std = @import("std");
pub const shim = @import("cartridge_shim.zig");

pub const Parameter = enum(usize) {
    boundary_sharpness = 0,
    colour_contrast = 1,
    phase_gradient_glow = 2,
    dimness_lift = 3,
    glass_opacity = 4,
};

const defaults_per_mille = [5]u16{ 350, 500, 250, 300, 550 };
var params_per_mille: [5]u16 = defaults_per_mille;
var params_mu: shim.Mutex = .{};

/// Set one parameter, per-mille 0..1000. Refuses out-of-range values
/// (the ABI contract is refusal, not clamping). Returns 0 or -2.
pub export fn glasswork_set_param_per_mille(param: c_int, per_mille: c_int) callconv(.c) c_int {
    if (param < 0 or param >= 5) return -2;
    if (per_mille < 0 or per_mille > 1000) return -2;
    params_mu.lock();
    defer params_mu.unlock();
    params_per_mille[@intCast(param)] = @intCast(per_mille);
    return 0;
}

pub export fn glasswork_get_param_per_mille(param: c_int) callconv(.c) c_int {
    if (param < 0 or param >= 5) return -2;
    params_mu.lock();
    defer params_mu.unlock();
    return params_per_mille[@intCast(param)];
}

pub export fn glasswork_reset_params() callconv(.c) void {
    params_mu.lock();
    defer params_mu.unlock();
    params_per_mille = defaults_per_mille;
}

fn luminance(r: u8, g: u8, b: u8) f64 {
    const f = struct {
        fn chan(v: u8) f64 {
            const x = @as(f64, @floatFromInt(v)) / 255.0;
            return if (x <= 0.03928) x / 12.92 else std.math.pow(f64, (x + 0.055) / 1.055, 2.4);
        }
    }.chan;
    return 0.2126 * f(r) + 0.7152 * f(g) + 0.0722 * f(b);
}

/// WCAG contrast ratio, per-cent (450 means 4.50:1), between two
/// 0xRRGGBB colours.
pub export fn glasswork_contrast_per_cent(fg_rgb: c_int, bg_rgb: c_int) callconv(.c) c_int {
    const fg: u32 = @intCast(fg_rgb & 0xffffff);
    const bg: u32 = @intCast(bg_rgb & 0xffffff);
    const l1 = luminance(@truncate(fg >> 16), @truncate(fg >> 8), @truncate(fg));
    const l2 = luminance(@truncate(bg >> 16), @truncate(bg >> 8), @truncate(bg));
    const ratio = (@max(l1, l2) + 0.05) / (@min(l1, l2) + 0.05);
    return @intFromFloat(@round(ratio * 100.0));
}

// ═══════════════════════════════════════════════════════════════════════
// Standard ABI (ADR-0006 five symbols)
// ═══════════════════════════════════════════════════════════════════════

const CARTRIDGE_NAME_PTR: [*:0]const u8 = "glasswork-mcp";
const CARTRIDGE_VERSION_PTR: [*:0]const u8 = "0.1.0";

pub export fn boj_cartridge_init() callconv(.c) c_int {
    return 0;
}

pub export fn boj_cartridge_deinit() callconv(.c) void {}

pub export fn boj_cartridge_name() callconv(.c) [*:0]const u8 {
    return CARTRIDGE_NAME_PTR;
}

pub export fn boj_cartridge_version() callconv(.c) [*:0]const u8 {
    return CARTRIDGE_VERSION_PTR;
}

const tools = [_][]const u8{
    "glasswork_set_boundary_sharpness",
    "glasswork_set_colour_contrast",
    "glasswork_set_phase_gradient_glow",
    "glasswork_set_dimness_lift",
    "glasswork_set_glass_opacity",
    "glasswork_get_state",
    "glasswork_wcag_report",
    "glasswork_set_facility_colour",
    "glasswork_simulate_vision",
    "glasswork_auto_fix_contrast",
    "glasswork_command_log",
    "glasswork_undo",
    "glasswork_reset",
    "glasswork_graphql",
};

/// Dispatch by tool name. The native layer acknowledges the declared
/// surface and reports where the full logic lives; parameter and
/// contrast calls are available as direct symbols above.
pub export fn boj_cartridge_invoke(
    tool_name: [*c]const u8,
    json_args: [*c]const u8,
    out_buf: [*c]u8,
    in_out_len: [*c]usize,
) callconv(.c) i32 {
    _ = json_args;
    if (shim.invokeArgsNull(tool_name, out_buf, in_out_len)) return shim.RC_BAD_ARGS;
    for (tools) |t| {
        if (shim.toolIs(tool_name, t)) {
            return shim.writeResult(
                out_buf,
                in_out_len,
                "{\"result\":{\"status\":\"acknowledged\",\"logic\":\"mod.js\",\"native\":\"glasswork_set_param_per_mille/glasswork_contrast_per_cent\"}}",
            );
        }
    }
    return shim.RC_UNKNOWN_TOOL;
}

// ═══════════════════════════════════════════════════════════════════════
// Tests
// ═══════════════════════════════════════════════════════════════════════

test "parameter bounds are refused, not clamped" {
    glasswork_reset_params();
    try std.testing.expectEqual(@as(c_int, 0), glasswork_set_param_per_mille(0, 1000));
    try std.testing.expectEqual(@as(c_int, -2), glasswork_set_param_per_mille(0, 1001));
    try std.testing.expectEqual(@as(c_int, -2), glasswork_set_param_per_mille(5, 500));
    try std.testing.expectEqual(@as(c_int, 1000), glasswork_get_param_per_mille(0));
    glasswork_reset_params();
    try std.testing.expectEqual(@as(c_int, 350), glasswork_get_param_per_mille(0));
}

test "contrast: black on white is 2100 per-cent" {
    try std.testing.expectEqual(@as(c_int, 2100), glasswork_contrast_per_cent(0x000000, 0xffffff));
    try std.testing.expectEqual(@as(c_int, 100), glasswork_contrast_per_cent(0x123456, 0x123456));
}

test "boj_cartridge_name returns glasswork-mcp" {
    try std.testing.expectEqualStrings("glasswork-mcp", std.mem.span(boj_cartridge_name()));
}

test "invoke: each declared tool succeeds, unknown returns -1" {
    var buf: [256]u8 = undefined;
    for (tools) |t| {
        var len: usize = buf.len;
        try std.testing.expectEqual(@as(i32, 0), boj_cartridge_invoke(t.ptr, "{}", &buf, &len));
    }
    var len: usize = buf.len;
    try std.testing.expectEqual(@as(i32, -1), boj_cartridge_invoke("nope", "{}", &buf, &len));
}

test "invoke: buffer too small returns -3 with required size" {
    var buf: [4]u8 = undefined;
    var len: usize = buf.len;
    try std.testing.expectEqual(@as(i32, -3), boj_cartridge_invoke("glasswork_get_state", "{}", &buf, &len));
    try std.testing.expect(len > 4);
}
