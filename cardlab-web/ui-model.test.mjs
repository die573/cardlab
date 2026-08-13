import assert from "node:assert/strict";
import { normalizeRoute, payload, routes } from "./ui-model.js";
assert.equal(normalizeRoute("#range-lab"), "range-lab");
assert.equal(normalizeRoute("#not-real"), "play-poker");
assert.equal(new Set(routes).size, 12);
assert.equal(payload({ hero: "As,Ah", board: "", trials: 10 }), "hero=As,Ah;trials=10");
for (const file of ["index.html", "styles.css", "app.js"]) {
  const source = await (await import("node:fs/promises")).readFile(new URL(file, import.meta.url), "utf8");
  assert.doesNotMatch(source, /â|Â|Ã|�/, `${file} contains mojibake`);
}
console.log("CardLab UI model tests passed");
