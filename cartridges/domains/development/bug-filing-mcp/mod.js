// SPDX-License-Identifier: MPL-2.0
// Copyright (c) 2026 Jonathan D.A. Jewell (hyperpolymath) <j.d.a.jewell@open.ac.uk>
//
// bug-filing-mcp/mod.js — autonomous bug-report filing.
//
// Wraps the real feedback-o-tron engine via its localhost HTTP intake
// (http://127.0.0.1:49722; run the engine with FEEDBACK_A_TRON_HTTP=1).
// If the engine fell back because 49722 was occupied, it listens on
// 17322 instead and announces that loudly; this cartridge mirrors that
// pair: try 49722, on connection refused try 17322 exactly once, log
// loudly, never hop to a random port.
// Override the backend with BUG_FILING_BACKEND_URL (exact, no fallback).
//
// v0.2 tools (the interactive loop): research_feedback (avoid duplicates,
// get the repo's template questions) -> synthesize_feedback (intent-gated,
// template-hydrated draft + open questions) -> submit_feedback (validated
// template_data, multi-forge dispatch).
//
// This is the boj-side packaging of the engine for the autonomous bug-reporting
// pipeline (feedback-o-tron/docs/AUTONOMOUS-BUG-PIPELINE.adoc, contract C4 dispatch
// under D0 = new wrapping cartridge). It is NOT feedback-mcp (an unrelated
// in-memory sentiment counter).

const PRIMARY_URL = "http://127.0.0.1:49722";
const FALLBACK_URL = "http://127.0.0.1:17322";
const OVERRIDE_URL = process.env["BUG_FILING_BACKEND_URL"];
const TIMEOUT_MS = 30_000;

function isConnectionRefused(e) {
  const code = e?.cause?.code ?? e?.code;
  return code === "ECONNREFUSED" || /ECONNREFUSED|connection refused/i.test(e?.message ?? "");
}

async function postOnce(baseUrl, path, payload) {
  const ctrl = new AbortController();
  const t = setTimeout(() => ctrl.abort(), TIMEOUT_MS);
  try {
    const r = await fetch(`${baseUrl}${path}`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(payload ?? {}),
      signal: ctrl.signal,
    });
    const data = await r.json().catch(() => ({ error: "non-JSON response from bug-filing backend" }));
    return { status: r.status, data };
  } finally {
    clearTimeout(t);
  }
}

async function post(path, payload) {
  const bases = OVERRIDE_URL ? [OVERRIDE_URL] : [PRIMARY_URL, FALLBACK_URL];
  for (let i = 0; i < bases.length; i++) {
    try {
      return await postOnce(bases[i], path, payload);
    } catch (e) {
      if (e.name === "AbortError") {
        return { status: 504, data: { error: "bug-filing backend (feedback-o-tron) timed out" } };
      }
      if (isConnectionRefused(e) && i + 1 < bases.length) {
        console.error(
          `bug-filing-mcp: FALLING BACK ONCE from ${bases[i]} to ${bases[i + 1]} ` +
          `(connection refused; feedback-o-tron announces 17322 when 49722 was occupied)`,
        );
        continue;
      }
      return {
        status: 503,
        data: {
          error: `bug-filing backend unavailable: ${e.message}. ` +
            `Start feedback-o-tron with FEEDBACK_A_TRON_HTTP=1 (listening on ${bases.join(" or ")}).`,
        },
      };
    }
  }
}

export async function handleTool(toolName, args) {
  switch (toolName) {
    case "research_feedback":
      return post("/api/v1/research_feedback", args ?? {});
    case "synthesize_feedback":
      return post("/api/v1/synthesize_feedback", args ?? {});
    case "submit_feedback":
      return post("/api/v1/submit_feedback", args ?? {});
    default:
      return { status: 404, data: { error: `Unknown tool: ${toolName}` } };
  }
}
