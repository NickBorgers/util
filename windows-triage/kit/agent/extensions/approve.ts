// Ask the person at the keyboard before every tool call that is not a plain read.
// Pi has no approval prompts of its own. This is an allowlist, so a tool that a later
// Pi version adds is gated too. With no UI to ask on, the call is refused.
const NO_PROMPT = new Set(["read", "ls"]);

// Text on the PC can reach the model, and so the command. Show control and
// bidirectional-override characters as visible escapes so they cannot disguise it.
const visible = (text: string) =>
  text.replace(
    /[\u0000-\u0009\u000b-\u001f\u007f-\u009f\u200b-\u200f\u2028-\u202e\u2060-\u2069\ufeff]/g,
    (c) => "\\u" + c.charCodeAt(0).toString(16).padStart(4, "0"),
  );

export default function (pi: any) {
  pi.on("tool_call", async (event: any, ctx: any) => {
    if (NO_PROMPT.has(event.toolName)) return undefined;
    if (!ctx.hasUI) return { block: true, reason: "Refused: nobody is present to approve this" };
    const what = event.input?.command ?? JSON.stringify(event.input, null, 2);
    const choice = await ctx.ui.select(
      `The model wants to run (${event.toolName}):\n\n${visible(String(what))}\n\nAllow it?`,
      ["No", "Yes, run it once"],
    );
    if (choice === "Yes, run it once") return undefined;
    return { block: true, reason: "The user refused this command. Ask them what to do instead." };
  });
}
