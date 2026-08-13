import { CardLabClient } from "./wasm-client.js";
const cancelled = new Set();
self.onmessage = async ({ data }) => {
  if (data.type === "cancel") { cancelled.add(data.jobId); return; }
  if (data.type !== "run") return;
  const { jobId, wasmUrl, seed, operation, payloads } = data;
  let client;
  try {
    client = await CardLabClient.load(wasmUrl, BigInt(seed));
    const results = [];
    for (let index = 0; index < payloads.length; index += 1) {
      if (cancelled.delete(jobId)) { self.postMessage({ type: "cancelled", jobId }); return; }
      results.push(client.dispatch(operation, payloads[index]));
      self.postMessage({ type: "progress", jobId, completed: index + 1, total: payloads.length });
      await new Promise(resolve => setTimeout(resolve, 0));
    }
    self.postMessage({ type: "complete", jobId, results });
  } catch (error) { self.postMessage({ type: "error", jobId, error: String(error?.message || error) }); }
  finally { client?.destroy(); cancelled.delete(jobId); }
};
