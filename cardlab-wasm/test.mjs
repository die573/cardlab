import { readFile } from "node:fs/promises";
import { resolve } from "node:path";

const wasmPath = process.argv[2] || resolve("zig-out/bin/web/cardlab.wasm");
const bytes = await readFile(wasmPath);
const { instance } = await WebAssembly.instantiate(bytes, {});
const encoder = new TextEncoder();
const decoder = new TextDecoder();
const handle = instance.exports.engine_create(9384729847n);
if (handle !== 1) throw new Error("engine_create failed");

function dispatch(operation, payload = "") {
  const request = encoder.encode(`cardlab-message-v1|${operation}|${payload}`);
  const pointer = instance.exports.alloc(request.length);
  new Uint8Array(instance.exports.memory.buffer, pointer, request.length).set(request);
  const status = instance.exports.engine_dispatch(handle, pointer, request.length);
  const result = decoder.decode(new Uint8Array(
    instance.exports.memory.buffer,
    instance.exports.engine_response_ptr(),
    instance.exports.engine_response_len(),
  ));
  if (status !== 0) throw new Error(result);
  return JSON.parse(result);
}

const ping = dispatch("ping");
if (ping.rng !== "cardlab-rng-v1" || ping.seed !== 9384729847) throw new Error("determinism metadata mismatch");
const hand = dispatch("poker.evaluate", "As,Ks,Qs,Js,Ts");
if (hand.category !== "Straight Flush" || hand.hand_value !== 9175040) throw new Error("WASM evaluator mismatch");
const range = dispatch("poker.range", "AA");
if (range.physical_combinations !== 6) throw new Error("range mismatch");
const hands = dispatch("best-hands");
if (hands.hands.length !== 9) throw new Error("best-hands mismatch");
const exam = dispatch("training.metadata", "mode=EXAM;visibility=player");
if (exam.metrics_before_action !== false) throw new Error("EXAM metadata mismatch");
let poker = dispatch("poker.new", "players=2;stacks=100,100;seed=17");
if (typeof poker.legal.call !== "boolean") throw new Error("poker legal mismatch");
poker = dispatch("poker.policy", `policy=passive;viewer=0;visibility=player`);
if (!poker.ok) throw new Error("poker policy mismatch");
const history = dispatch("poker.history");
if (!Array.isArray(history.events) || history.events.length === 0) throw new Error("history mismatch");
const replay = dispatch("poker.replay", "event=0");
if (replay.cursor !== 1) throw new Error("replay mismatch");
const blackjack = dispatch("blackjack.new", "balance=1000;wager=10;decks=1;seed=23");
if (typeof blackjack.legal.stand !== "boolean") throw new Error("blackjack legal mismatch");
const bjAction = blackjack.legal.stand ? "stand" : "hit";
dispatch("blackjack.action", `action=${bjAction}`);
const solved = dispatch("blackjack.solve", "player=Ts,6h;dealer=Tc;decks=1");
if (!("stand" in solved.values) || !solved.best) throw new Error("blackjack solve mismatch");
if (dispatch("cfr.kuhn", "iterations=10").iterations !== 10) throw new Error("Kuhn mismatch");
if (dispatch("cfr.leduc", "iterations=1").iterations !== 1) throw new Error("Leduc mismatch");
instance.exports.engine_destroy(handle);
console.log("CardLab WASM smoke test passed");
