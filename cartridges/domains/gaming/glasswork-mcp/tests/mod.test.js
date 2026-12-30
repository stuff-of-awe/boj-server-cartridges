// SPDX-License-Identifier: MPL-2.0
// Copyright (c) 2026 Jonathan D.A. Jewell (hyperpolymath) <j.d.a.jewell@open.ac.uk>
import { test } from "node:test";
import assert from "node:assert/strict";
import { handleTool, executeGraphQL, contrastRatio } from "../mod.js";

test("state lists eleven facilities with WCAG verdicts", async () => {
  const r = await handleTool("glasswork_get_state");
  assert.equal(r.status, 200);
  assert.equal(r.data.facilities.length, 11);
  for (const f of r.data.facilities) {
    assert.ok(f.contrastAgainstBackground >= 1);
    assert.equal(typeof f.passes.AA_4_5_TO_1, "boolean");
  }
});

test("granular setter returns a receipt and changes only its parameter", async () => {
  const before = (await handleTool("glasswork_get_state")).data;
  const r = await handleTool("glasswork_set_phase_gradient_glow", { value: 0.8 });
  assert.equal(r.status, 200);
  assert.match(r.data.receipt, /^[0-9a-f]{64}$/);
  assert.equal(r.data.state.phaseGradientGlow, 0.8);
  assert.equal(r.data.state.boundarySharpness, before.boundarySharpness);
});

test("per-facility scope does not move the global value", async () => {
  const r = await handleTool("glasswork_set_dimness_lift", {
    scope: "FACILITY",
    facility: "SOLAR_PLANT",
    value: 0.9,
  });
  assert.equal(r.status, 200);
  const solar = r.data.state.facilities.find((f) => f.facility === "SOLAR_PLANT");
  assert.equal(solar.params.dimnessLift, 0.9);
  assert.notEqual(r.data.state.dimnessLift, 0.9);
});

test("unknown facility and bad hex are refused", async () => {
  assert.equal((await handleTool("glasswork_set_facility_colour", { facility: "NOPE", hex: "#ffffff" })).status, 400);
  assert.equal((await handleTool("glasswork_set_facility_colour", { facility: "SOLAR_PLANT", hex: "red" })).status, 400);
});

test("auto-fix brings every facility to AA", async () => {
  await handleTool("glasswork_set_dimness_lift", { value: 0 });
  const r = await handleTool("glasswork_auto_fix_contrast", { level: "AA_4_5_TO_1" });
  assert.equal(r.status, 200);
  for (const f of r.data.state.facilities) assert.ok(f.passes.AA_4_5_TO_1, f.facility);
});

test("vision simulation changes displayed colour and report follows it", async () => {
  const normal = (await handleTool("glasswork_wcag_report", {})).data;
  await handleTool("glasswork_simulate_vision", { kind: "DEUTERANOPIA" });
  const sim = (await handleTool("glasswork_wcag_report", {})).data;
  assert.equal(sim.vision, "DEUTERANOPIA");
  assert.notDeepEqual(sim.facilities.map((f) => f.colour), normal.facilities.map((f) => f.colour));
  await handleTool("glasswork_simulate_vision", { kind: "NORMAL" });
});

test("receipts chain, log reads back, undo restores", async () => {
  await handleTool("glasswork_reset");
  const a = await handleTool("glasswork_set_boundary_sharpness", { value: 0.6 });
  const b = await handleTool("glasswork_set_boundary_sharpness", { value: 0.7 });
  assert.notEqual(a.data.receipt, b.data.receipt);
  const log = (await handleTool("glasswork_command_log")).data;
  assert.ok(log.receipts.includes(a.data.receipt));
  const undone = await handleTool("glasswork_undo", { receipt: b.data.receipt });
  assert.equal(undone.data.state.boundarySharpness, 0.6);
});

test("GraphQL mutation and query execute against the schema fields", () => {
  const r = executeGraphQL(
    "mutation { setColourContrast(value: 0.65) { applied receipt } wcagReport(level: AA_4_5_TO_1) { facility } }",
  );
  assert.equal(r.errors, undefined);
  assert.equal(r.data.setColourContrast.applied, true);
  assert.equal(r.data.wcagReport.facilities.length, 11);
});

test("contrast ratio arithmetic: black on white is 21", () => {
  assert.ok(Math.abs(contrastRatio([0, 0, 0], [255, 255, 255]) - 21) < 0.01);
});

test("unknown tool is 404", async () => {
  assert.equal((await handleTool("glasswork_nope")).status, 404);
});
