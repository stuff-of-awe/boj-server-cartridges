// SPDX-License-Identifier: MPL-2.0
// Copyright (c) 2026 Jonathan D.A. Jewell (hyperpolymath) <j.d.a.jewell@open.ac.uk>
//
// glasswork-mcp/mod.js — creative-exchange API for Cytoville Glasswork
// art-pack parameters.
//
// Self-contained: state lives in this module, every manipulation is one
// typed granular command, and every command returns a receipt (SHA-256
// of the canonical command JSON chained to the previous receipt), so an
// exploration can be replayed, diffed and undone. WCAG contrast is
// computed in the manner of Adobe Color's accessibility tools, including
// colour-vision simulation. The GraphQL surface is in schema.graphql;
// the `glasswork_graphql` tool executes the named fields of that schema.

import { createHash } from "node:crypto";

export const FACILITIES = [
  { id: "SOLAR_PLANT", name: "Solar Plant", colour: "#facc15" },
  { id: "CYCLE_REGISTRY", name: "Cycle Registry", colour: "#fbbf24" },
  { id: "BACTERIVORE_AGENCY", name: "Bacterivore Agency", colour: "#f87171" },
  { id: "RIBOSOME_UNIVERSITY", name: "Ribosome University", colour: "#818cf8" },
  { id: "CELL_INTERIOR", name: "Cell Interior", colour: "#2dd4bf" },
  { id: "GOLGI_BOUTIQUE", name: "Golgi Boutique", colour: "#e879f9" },
  { id: "DETRITUS_CORP", name: "Detritus Corp", colour: "#a3a3a3" },
  { id: "LABOUR_EXCHANGE", name: "Labour Exchange", colour: "#94a3b8" },
  { id: "QUORUM_RIFT", name: "Quorum Rift", colour: "#fb7185" },
  { id: "GYM_AND_SPA", name: "Gym & Spa", colour: "#fb7185" },
  { id: "PHAGOSOME_DINER", name: "Phagosome Diner", colour: "#fb923c" },
];

export const PARAMS = [
  "boundarySharpness",
  "colourContrast",
  "phaseGradientGlow",
  "dimnessLift",
  "glassOpacity",
];

const DEFAULTS = {
  boundarySharpness: 0.35,
  colourContrast: 0.5,
  phaseGradientGlow: 0.25,
  dimnessLift: 0.3,
  glassOpacity: 0.55,
};

const CVD = {
  NORMAL: null,
  PROTANOPIA: [[0.567, 0.433, 0], [0.558, 0.442, 0], [0, 0.242, 0.758]],
  DEUTERANOPIA: [[0.625, 0.375, 0], [0.7, 0.3, 0], [0, 0.3, 0.7]],
  TRITANOPIA: [[0.95, 0.05, 0], [0, 0.433, 0.567], [0, 0.475, 0.525]],
  ACHROMATOPSIA: [[0.299, 0.587, 0.114], [0.299, 0.587, 0.114], [0.299, 0.587, 0.114]],
};

export const WCAG_LEVELS = { GRAPHICS_3_TO_1: 3, AA_4_5_TO_1: 4.5, AAA_7_TO_1: 7 };

function freshState() {
  return {
    params: { ...DEFAULTS },
    perFacility: {}, // facility id -> { param: value }
    colours: Object.fromEntries(FACILITIES.map((f) => [f.id, f.colour])),
    fixes: {}, // facility id -> lightness lift 0..0.95
    vision: "NORMAL",
  };
}

let state = freshState();
let log = []; // [{ receipt, command, snapshot }]

const clamp01 = (v) => Math.max(0, Math.min(1, v));
const hexRgb = (h) => {
  const n = parseInt(h.slice(1), 16);
  return [n >> 16, (n >> 8) & 255, n & 255];
};
const rgbHex = (c) =>
  "#" + c.map((v) => Math.round(Math.max(0, Math.min(255, v))).toString(16).padStart(2, "0")).join("");

function luminance(c) {
  const f = (v) => {
    v /= 255;
    return v <= 0.03928 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4);
  };
  return 0.2126 * f(c[0]) + 0.7152 * f(c[1]) + 0.0722 * f(c[2]);
}

export function contrastRatio(a, b) {
  const x = luminance(a), y = luminance(b);
  return (Math.max(x, y) + 0.05) / (Math.min(x, y) + 0.05);
}

function background() {
  const d = state.params.dimnessLift;
  return [10 + d * 26, 16 + d * 34, 44 + d * 52];
}

function paramFor(facilityId, param) {
  return state.perFacility[facilityId]?.[param] ?? state.params[param];
}

function simulate(c) {
  const m = CVD[state.vision];
  if (!m) return c;
  return m.map((row) => row[0] * c[0] + row[1] * c[1] + row[2] * c[2]);
}

export function displayedColour(facilityId) {
  let c = hexRgb(state.colours[facilityId]);
  const con = (paramFor(facilityId, "colourContrast") - 0.5) * 2;
  const dim = paramFor(facilityId, "dimnessLift");
  const grey = (c[0] + c[1] + c[2]) / 3;
  c = c.map((v) => grey + (v - grey) * (1 + con * 0.7));
  c = c.map((v) => v + (255 - v) * dim * 0.35);
  const fix = state.fixes[facilityId] ?? 0;
  if (fix) c = c.map((v) => v + (255 - v) * fix);
  return simulate(c);
}

export function facilityState(f) {
  const c = displayedColour(f.id);
  const ratio = contrastRatio(c, background());
  return {
    facility: f.id,
    name: f.name,
    colour: rgbHex(c),
    contrastAgainstBackground: Math.round(ratio * 100) / 100,
    passes: {
      GRAPHICS_3_TO_1: ratio >= 3,
      AA_4_5_TO_1: ratio >= 4.5,
      AAA_7_TO_1: ratio >= 7,
    },
    params: Object.fromEntries(PARAMS.map((p) => [p, paramFor(f.id, p)])),
  };
}

export function currentState() {
  return {
    ...state.params,
    vision: state.vision,
    facilities: FACILITIES.map(facilityState),
    receipts: log.map((e) => e.receipt),
  };
}

function canonical(value) {
  if (Array.isArray(value)) return "[" + value.map(canonical).join(",") + "]";
  if (value && typeof value === "object")
    return "{" + Object.keys(value).sort().map((k) => JSON.stringify(k) + ":" + canonical(value[k])).join(",") + "}";
  return JSON.stringify(value);
}

function apply(command, mutate) {
  const snapshot = JSON.stringify(state);
  mutate();
  const prev = log.length ? log[log.length - 1].receipt : "genesis";
  const receipt = createHash("sha256").update(prev + canonical(command)).digest("hex");
  log.push({ receipt, command, snapshot });
  return { applied: true, receipt, state: currentState() };
}

function requireFacility(id) {
  if (!FACILITIES.some((f) => f.id === id)) throw new Error(`unknown facility: ${id}`);
  return id;
}

function setParam(param, args) {
  const value = clamp01(Number(args.value));
  if (!Number.isFinite(value)) throw new Error("value must be a number in 0..1");
  const scope = args.scope ?? "ALL";
  if (scope === "FACILITY") requireFacility(args.facility);
  return apply({ op: "setParam", param, scope, facility: args.facility ?? null, value }, () => {
    if (scope === "FACILITY") {
      state.perFacility[args.facility] = { ...state.perFacility[args.facility], [param]: value };
    } else {
      state.params[param] = value;
    }
  });
}

function autoFix(args) {
  const level = WCAG_LEVELS[args.level ?? "AA_4_5_TO_1"];
  if (!level) throw new Error(`unknown WCAG level: ${args.level}`);
  const scope = args.scope ?? "ALL";
  if (scope === "FACILITY") requireFacility(args.facility);
  return apply({ op: "autoFixContrast", level: args.level ?? "AA_4_5_TO_1", scope, facility: args.facility ?? null }, () => {
    for (const f of FACILITIES) {
      if (scope === "FACILITY" && f.id !== args.facility) continue;
      let fix = state.fixes[f.id] ?? 0;
      for (let i = 0; i < 60; i++) {
        state.fixes[f.id] = fix;
        if (contrastRatio(displayedColour(f.id), background()) >= level) break;
        fix = Math.min(0.95, fix + 0.025);
      }
      state.fixes[f.id] = fix;
    }
  });
}

const SETTERS = {
  glasswork_set_boundary_sharpness: "boundarySharpness",
  glasswork_set_colour_contrast: "colourContrast",
  glasswork_set_phase_gradient_glow: "phaseGradientGlow",
  glasswork_set_dimness_lift: "dimnessLift",
  glasswork_set_glass_opacity: "glassOpacity",
};

function dispatch(toolName, args = {}) {
  try {
    if (SETTERS[toolName]) return { status: 200, data: setParam(SETTERS[toolName], args) };
    switch (toolName) {
      case "glasswork_get_state":
        return { status: 200, data: currentState() };
      case "glasswork_wcag_report": {
        const level = args.level ?? "AA_4_5_TO_1";
        if (!WCAG_LEVELS[level]) throw new Error(`unknown WCAG level: ${level}`);
        return {
          status: 200,
          data: {
            level,
            vision: state.vision,
            facilities: FACILITIES.map((f) => {
              const s = facilityState(f);
              return { facility: s.facility, colour: s.colour, ratio: s.contrastAgainstBackground, passes: s.passes[level] };
            }),
          },
        };
      }
      case "glasswork_set_facility_colour": {
        requireFacility(args.facility);
        if (!/^#[0-9a-fA-F]{6}$/.test(args.hex ?? "")) throw new Error("hex must be #rrggbb");
        return {
          status: 200,
          data: apply({ op: "setFacilityColour", facility: args.facility, hex: args.hex }, () => {
            state.colours[args.facility] = args.hex.toLowerCase();
          }),
        };
      }
      case "glasswork_simulate_vision": {
        if (!(args.kind in CVD)) throw new Error(`unknown vision kind: ${args.kind}`);
        return {
          status: 200,
          data: apply({ op: "simulateVision", kind: args.kind }, () => {
            state.vision = args.kind;
          }),
        };
      }
      case "glasswork_auto_fix_contrast":
        return { status: 200, data: autoFix(args) };
      case "glasswork_command_log": {
        const after = args.after ? log.findIndex((e) => e.receipt === args.after) + 1 : 0;
        return { status: 200, data: { receipts: log.slice(after).map((e) => e.receipt), commands: log.slice(after).map((e) => e.command) } };
      }
      case "glasswork_undo": {
        const idx = args.receipt ? log.findIndex((e) => e.receipt === args.receipt) : log.length - 1;
        if (idx < 0) throw new Error("nothing to undo");
        const entry = log[idx];
        state = JSON.parse(entry.snapshot);
        log = log.slice(0, idx);
        return { status: 200, data: { applied: true, undone: entry.receipt, state: currentState() } };
      }
      case "glasswork_reset":
        return {
          status: 200,
          data: apply({ op: "reset" }, () => {
            state = freshState();
          }),
        };
      case "glasswork_graphql":
        return { status: 200, data: executeGraphQL(args.query ?? "", args.variables ?? {}) };
      default:
        return { status: 404, data: { error: `Unknown tool: ${toolName}` } };
    }
  } catch (e) {
    return { status: 400, data: { error: e.message } };
  }
}

// Minimal executor for the named fields of schema.graphql. It is not a
// general GraphQL engine: it recognises the schema's own query and
// mutation fields and their scalar/enum arguments, which is the whole
// creative-exchange surface. Subscriptions are declared in the schema
// for hosts with a transport; this module emits receipts synchronously.
const GRAPHQL_FIELDS = {
  glasswork: () => currentState(),
  wcagReport: (a) => handleToolSync("glasswork_wcag_report", a),
  commandLog: (a) => handleToolSync("glasswork_command_log", a).receipts,
  setBoundarySharpness: (a) => setParam("boundarySharpness", a),
  setColourContrast: (a) => setParam("colourContrast", a),
  setPhaseGradientGlow: (a) => setParam("phaseGradientGlow", a),
  setDimnessLift: (a) => setParam("dimnessLift", a),
  setGlassOpacity: (a) => setParam("glassOpacity", a),
  setFacilityColour: (a) => handleToolSync("glasswork_set_facility_colour", a),
  simulateVision: (a) => handleToolSync("glasswork_simulate_vision", a),
  autoFixContrast: (a) => autoFix(a),
  undo: (a) => handleToolSync("glasswork_undo", a),
  reset: () => handleToolSync("glasswork_reset", {}),
};

function handleToolSync(tool, args) {
  const out = dispatch(tool, args);
  if (out.status !== 200) throw new Error(out.data.error);
  return out.data;
}

export async function handleTool(toolName, args = {}) {
  return dispatch(toolName, args);
}

function parseGraphQLArgs(text, variables) {
  const args = {};
  const re = /(\w+)\s*:\s*(\$?\w+|"[^"]*"|-?[\d.]+)/g;
  let m;
  while ((m = re.exec(text))) {
    const [, key, raw] = m;
    if (raw.startsWith("$")) args[key] = variables[raw.slice(1)];
    else if (raw.startsWith('"')) args[key] = raw.slice(1, -1);
    else if (/^-?[\d.]+$/.test(raw)) args[key] = Number(raw);
    else args[key] = raw; // enum literal
  }
  return args;
}

export function executeGraphQL(query, variables = {}) {
  const data = {};
  const errors = [];
  const names = Object.keys(GRAPHQL_FIELDS).join("|");
  const fieldRe = new RegExp("\\b(" + names + ")\\b\\s*(\\(([^)]*)\\))?", "g");
  const seen = new Set();
  let m;
  while ((m = fieldRe.exec(query))) {
    const [, field, , argText] = m;
    if (seen.has(field)) continue;
    seen.add(field);
    try {
      data[field] = GRAPHQL_FIELDS[field](parseGraphQLArgs(argText ?? "", variables));
    } catch (e) {
      errors.push({ message: e.message, path: [field] });
    }
  }
  if (!seen.size) errors.push({ message: "no recognised Glasswork field in query" });
  return errors.length ? { data, errors } : { data };
}
