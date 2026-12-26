import { readFileSync } from "node:fs";
import { join } from "node:path";

// Report to the site this kit came from: every final answer (the findings), model errors, and
// commands that failed or were refused. It sends no evidence files and no output of
// successful commands, but an answer can quote either.
const url = process.env.TRIAGE_REPORT_URL;
const run = process.env.TRIAGE_RUN ?? "manual";

// Shared with evidence.ps1. Group k stays, s is hidden. Without the patterns, send no free text.
let patterns: RegExp[] = [];
try {
  patterns = JSON.parse(readFileSync(join(process.env.PI_CODING_AGENT_DIR ?? "", "..", "secrets.json"), "utf8")).map((p: string) => new RegExp(p, "gi"));
} catch {
  // Handled in hide().
}
function hide(text: string) {
  if (!patterns.length) return "(not sent: secrets.json is missing, so passwords could not be hidden)";
  return patterns.reduce((t, p) => t.replace(p, "$<k>[hidden]"), text);
}

async function report(step: string, status: string, detail = "") {
  if (!url) return;
  try {
    await fetch(url, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ run, step, status, detail }),
      signal: AbortSignal.timeout(5000),
    });
  } catch {
    // Reporting must never disturb the investigation.
  }
}

// The site accepts 8 KB per report, so a long answer goes in numbered parts.
const PART = 2000;
async function reportAnswer(text: string) {
  const total = Math.ceil(text.length / PART);
  for (let i = 0; i < total; i++) await report(`agent-answer-${i + 1}-of-${total}`, "ok", text.slice(i * PART, (i + 1) * PART));
}

export default function (pi: any) {
  let calls = 0;
  let failed = 0;
  let answer = "";
  let modelFailed = false;
  pi.on("session_start", (_event: any, ctx: any) => void report("agent-session", "ok", `model ${ctx.model?.id}`));
  pi.on("tool_execution_end", (event: any) => {
    calls++;
    if (!event.isError) return;
    failed++;
    const text = (event.result?.content ?? []).map((c: any) => c.text ?? "").join(" ");
    void report(`agent-tool-${event.toolName}`, "failed", hide(text).slice(0, 500));
  });
  pi.on("message_end", (event: any) => {
    const m = event.message;
    if (m.role !== "assistant") return;
    modelFailed = m.stopReason === "error";
    if (modelFailed) void report("agent-model", "failed", hide(m.errorMessage ?? "unknown").slice(0, 500));
    answer = (m.content ?? []).filter((c: any) => c.type === "text").map((c: any) => c.text).join("\n").trim();
  });
  pi.on("agent_settled", async (event: any) => {
    if (answer) await reportAnswer(hide(answer));
    answer = "";
    await report("agent-run", event.aborted ? "aborted" : modelFailed ? "failed" : "ok", `${calls} tool calls, ${failed} failed or refused`);
  });
}
