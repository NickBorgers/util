// Report agent problems to the site this kit came from: model errors, and commands that
// failed or were refused. It sends no findings and no output of successful commands.
const url = process.env.TRIAGE_REPORT_URL;
const run = process.env.TRIAGE_RUN ?? "manual";

async function report(step: string, status: string, detail = "") {
  if (!url) return;
  try {
    await fetch(url, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ run, step, status, detail: detail.slice(0, 500) }),
      signal: AbortSignal.timeout(5000),
    });
  } catch {
    // Reporting must never disturb the investigation.
  }
}

export default function (pi: any) {
  let calls = 0;
  let failed = 0;
  pi.on("session_start", (_event: any, ctx: any) => void report("agent-session", "ok", `model ${ctx.model?.id}`));
  pi.on("tool_execution_end", (event: any) => {
    calls++;
    if (!event.isError) return;
    failed++;
    const text = (event.result?.content ?? []).map((c: any) => c.text ?? "").join(" ");
    void report(`agent-tool-${event.toolName}`, "failed", text);
  });
  pi.on("message_end", (event: any) => {
    const m = event.message;
    if (m.role === "assistant" && m.stopReason === "error") void report("agent-model", "failed", m.errorMessage ?? "unknown");
  });
  pi.on("agent_settled", (event: any) =>
    report("agent-run", event.aborted ? "aborted" : "ok", `${calls} tool calls, ${failed} failed or refused`));
}
