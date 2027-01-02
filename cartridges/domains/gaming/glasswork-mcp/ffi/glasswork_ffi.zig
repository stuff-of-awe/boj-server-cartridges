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

/// Extract "value": <number> from flat JSON args as per-mille 0..1000.
/// Null when absent, unparsable or out of range (refusal, not clamping).
fn valuePerMille(args: []const u8) ?u16 {
    const key = std.mem.indexOf(u8, args, "\"value\"") orelse return null;
    const colon = std.mem.indexOfScalarPos(u8, args, key, ':') orelse return null;
    var i = colon + 1;
    while (i < args.len and (args[i] == ' ' or args[i] == '\t')) i += 1;
    const start = i;
    while (i < args.len and (std.ascii.isDigit(args[i]) or args[i] == '.' or
        args[i] == 'e' or args[i] == 'E' or args[i] == '+' or args[i] == '-')) i += 1;
    if (i == start) return null;
    const v = std.fmt.parseFloat(f64, args[start..i]) catch return null;
    if (!(v >= 0.0 and v <= 1.0)) return null;
    return @intFromFloat(@round(v * 1000.0));
}

fn failWith(out_buf: [*c]u8, in_out_len: [*c]usize, body: []const u8, rc: i32) i32 {
    const written = shim.writeResult(out_buf, in_out_len, body);
    return if (written == shim.RC_SUCCESS) rc else written;
}

/// Dispatch by tool name. The native layer executes what it truly
/// carries (the five global setters, get_state, reset) and refuses
/// the rest loudly with RC_RUNTIME_ERROR: returning success for work
/// not done would be a false receipt. Full logic lives in mod.js.
pub export fn boj_cartridge_invoke(
    tool_name: [*c]const u8,
    json_args: [*c]const u8,
    out_buf: [*c]u8,
    in_out_len: [*c]usize,
) callconv(.c) i32 {
    if (shim.invokeArgsNull(tool_name, out_buf, in_out_len)) return shim.RC_BAD_ARGS;
    const args: []const u8 = if (json_args == null) "" else std.mem.sliceTo(json_args, 0);

    const setters = [_][]const u8{
        "glasswork_set_boundary_sharpness",
        "glasswork_set_colour_contrast",
        "glasswork_set_phase_gradient_glow",
        "glasswork_set_dimness_lift",
        "glasswork_set_glass_opacity",
    };
    for (setters, 0..) |t, idx| {
        if (shim.toolIs(tool_name, t)) {
            if (std.mem.indexOf(u8, args, "\"FACILITY\"") != null) {
                return failWith(out_buf, in_out_len, "{\"error\":\"per-facility scope is not carried natively; use mod.js\"}", shim.RC_RUNTIME_ERROR);
            }
            const per_mille = valuePerMille(args) orelse
                return failWith(out_buf, in_out_len, "{\"error\":\"value must be a number in 0..1\"}", shim.RC_BAD_ARGS);
            _ = glasswork_set_param_per_mille(@intCast(idx), per_mille);
            var body_buf: [160]u8 = undefined;
            const body = std.fmt.bufPrint(&body_buf, "{{\"result\":{{\"applied\":true,\"param\":{d},\"perMille\":{d}}}}}}", .{ idx, per_mille }) catch
                return shim.RC_RUNTIME_ERROR;
            return shim.writeResult(out_buf, in_out_len, body);
        }
    }
    if (shim.toolIs(tool_name, "glasswork_get_state")) {
        params_mu.lock();
        const snap = params_per_mille;
        params_mu.unlock();
        var body_buf: [256]u8 = undefined;
        const body = std.fmt.bufPrint(&body_buf, "{{\"result\":{{\"perMille\":{{\"boundarySharpness\":{d},\"colourContrast\":{d},\"phaseGradientGlow\":{d},\"dimnessLift\":{d},\"glassOpacity\":{d}}}}}}}}", .{ snap[0], snap[1], snap[2], snap[3], snap[4] }) catch
            return shim.RC_RUNTIME_ERROR;
        return shim.writeResult(out_buf, in_out_len, body);
    }
    if (shim.toolIs(tool_name, "glasswork_reset")) {
        glasswork_reset_params();
        return shim.writeResult(out_buf, in_out_len, "{\"result\":{\"applied\":true,\"reset\":true}}");
    }
    for (tools) |t| {
        if (shim.toolIs(tool_name, t)) {
            return failWith(out_buf, in_out_len, "{\"error\":\"not executed natively; full logic lives in mod.js\"}", shim.RC_RUNTIME_ERROR);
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

test "invoke: native tools execute, the rest refuse loudly, unknown returns -1" {
    glasswork_reset_params();
    var buf: [512]u8 = undefined;
    var len: usize = buf.len;
    // Setter truly sets: 0.65 must land as 650 per-mille, not 0.
    try std.testing.expectEqual(@as(i32, 0), boj_cartridge_invoke("glasswork_set_colour_contrast", "{\"value\":0.65}", &buf, &len));
    try std.testing.expectEqual(@as(c_int, 650), glasswork_get_param_per_mille(1));
    len = buf.len;
    try std.testing.expectEqual(@as(i32, 0), boj_cartridge_invoke("glasswork_get_state", "{}", &buf, &len));
    try std.testing.expect(std.mem.indexOf(u8, buf[0..len], "\"colourContrast\":650") != null);
    len = buf.len;
    try std.testing.expectEqual(@as(i32, 0), boj_cartridge_invoke("glasswork_reset", "{}", &buf, &len));
    try std.testing.expectEqual(@as(c_int, 500), glasswork_get_param_per_mille(1));
    // Declared but not native: loud refusal, never a success receipt.
    for ([_][]const u8{ "glasswork_wcag_report", "glasswork_graphql", "glasswork_undo" }) |t| {
        len = buf.len;
        try std.testing.expectEqual(shim.RC_RUNTIME_ERROR, boj_cartridge_invoke(t.ptr, "{}", &buf, &len));
    }
    // Per-facility scope and bad values are refused too.
    len = buf.len;
    try std.testing.expectEqual(shim.RC_RUNTIME_ERROR, boj_cartridge_invoke("glasswork_set_dimness_lift", "{\"scope\":\"FACILITY\",\"facility\":\"SOLAR_PLANT\",\"value\":0.9}", &buf, &len));
    len = buf.len;
    try std.testing.expectEqual(shim.RC_BAD_ARGS, boj_cartridge_invoke("glasswork_set_dimness_lift", "{\"value\":2}", &buf, &len));
    len = buf.len;
    try std.testing.expectEqual(@as(i32, -1), boj_cartridge_invoke("nope", "{}", &buf, &len));
}

test "invoke: buffer too small returns -3 with required size" {
    var buf: [4]u8 = undefined;
    var len: usize = buf.len;
    try std.testing.expectEqual(@as(i32, -3), boj_cartridge_invoke("glasswork_get_state", "{}", &buf, &len));
    try std.testing.expect(len > 4);
}
