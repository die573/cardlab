export class CardLabProtocolError extends Error {
  constructor(operation, code, message) { super(message || code); this.name = "CardLabProtocolError"; this.operation = operation; this.code = code; }
}

export class CardLabClient {
  static protocol = "cardlab-message-v1";
  constructor(instance, seed = 0n) {
    this.instance = instance; this.encoder = new TextEncoder(); this.decoder = new TextDecoder();
    this.handle = instance.exports.engine_create(BigInt(seed));
    if (!this.handle) throw new Error("Unable to create CardLab engine");
  }
  static async load(url = "cardlab.wasm", seed = 0n) {
    const response = await fetch(url, { cache: "no-cache" });
    if (!response.ok) throw new Error(`Unable to load ${url}: HTTP ${response.status}`);
    const { instance } = await WebAssembly.instantiate(await response.arrayBuffer(), {});
    return new CardLabClient(instance, seed);
  }
  dispatch(operation, payload = "") {
    if (!this.handle) throw new Error("CardLab engine was destroyed");
    if (String(payload).includes("|")) throw new Error("Payload cannot contain protocol delimiters");
    const request = this.encoder.encode(`${CardLabClient.protocol}|${operation}|${payload}`);
    const pointer = this.instance.exports.alloc(request.length);
    if (!pointer) throw new Error("CardLab request exceeds WASM buffer capacity");
    try {
      new Uint8Array(this.instance.exports.memory.buffer, pointer, request.length).set(request);
      const status = this.instance.exports.engine_dispatch(this.handle, pointer, request.length);
      const output = this.decoder.decode(new Uint8Array(this.instance.exports.memory.buffer, this.instance.exports.engine_response_ptr(), this.instance.exports.engine_response_len()));
      let parsed;
      try { parsed = JSON.parse(output || '{"error":{"code":"empty_response","message":"Engine returned no response"}}'); }
      catch { throw new CardLabProtocolError(operation, "invalid_json", "Engine returned invalid JSON"); }
      const error = parsed.error;
      if (status !== 0 || error) {
        const code = typeof error === "string" ? error : error?.code || `status_${status}`;
        const message = typeof error === "string" ? error : error?.message || code;
        throw new CardLabProtocolError(operation, code, message);
      }
      if (parsed.protocol && parsed.protocol !== CardLabClient.protocol) throw new CardLabProtocolError(operation, "protocol_mismatch", `Expected ${CardLabClient.protocol}`);
      return parsed;
    } finally { this.instance.exports.free(pointer, request.length); }
  }
  destroy() { if (this.handle) this.instance.exports.engine_destroy(this.handle); this.handle = 0; }
}
