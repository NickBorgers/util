// Some gateways (LiteLLM with ollama_chat) stream every tool call of a reply as number 0. Pi
// then joins their arguments into one call that cannot be parsed. Give each call its own number.
// Pi's docs call event.data read-only because changes affect parsing. That is the point here,
// so test this again when you change the pinned Pi version.
export default function (pi: any) {
  let owner = new Map<number, string>(); // number in use -> tool call id
  let moved = new Map<number, number>(); // number received -> number to use

  // Start again for each request. Chunk ids do not help: this gateway changes them every chunk.
  pi.on("before_provider_request", () => {
    owner = new Map();
    moved = new Map();
  });
  pi.on("provider_stream_event", (event: any) => {
    const chunk = event.data;
    if (!Array.isArray(chunk?.choices)) return;
    for (const call of chunk.choices[0]?.delta?.tool_calls ?? []) {
      const received = call.index ?? 0;
      if (call.id) {
        let use = [...owner].find(([, id]) => id === call.id)?.[0] ?? received;
        while (owner.has(use) && owner.get(use) !== call.id) use++;
        owner.set(use, call.id);
        moved.set(received, use);
      }
      call.index = moved.get(received) ?? received;
    }
  });
}
