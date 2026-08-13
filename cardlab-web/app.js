import { CardLabClient, CardLabProtocolError } from "./wasm-client.js";
import { AnalysisWorkerPool } from "./worker-pool.js";
import { normalizeRoute, payload, modes, metrics, policies, actionName } from "./ui-model.js";

const $ = (selector, root = document) => root.querySelector(selector);
const $$ = (selector, root = document) => [...root.querySelectorAll(selector)];
const state = { client: null, poker: null, blackjack: null, history: [], replay: 0, job: null, stats: { requests: 0, success: 0, errors: 0, worker: 0 }, activity: [], settings: loadSettings() };

function loadSettings() { try { return { mode: "BEGINNER", seed: "0", metrics: metrics, ...JSON.parse(localStorage.getItem("cardlab.settings") || "{}") }; } catch { return { mode: "BEGINNER", seed: "0", metrics }; } }
function saveSettings() { localStorage.setItem("cardlab.settings", JSON.stringify(state.settings)); }
function textNode(tag, text, className) { const node = document.createElement(tag); node.textContent = text; if (className) node.className = className; return node; }
function setResult(target, title, detail = "", kind = "success") { target.replaceChildren(textNode("b", title), textNode("p", detail)); target.className = `result ${kind}`; }
function jsonResult(target, title, data) { target.replaceChildren(textNode("b", title), textNode("pre", JSON.stringify(data, null, 2))); target.className = "result success"; }
function toast(message, kind = "") { const node = textNode("div", message, `toast ${kind}`); $("#toast-region").append(node); setTimeout(() => node.remove(), 4500); }
function record(operation, ok) { state.stats.requests++; state.stats[ok ? "success" : "errors"]++; state.activity.unshift(`${new Date().toLocaleTimeString()} — ${operation} — ${ok ? "success" : "error"}`); state.activity.length = Math.min(12, state.activity.length); renderStats(); }
function unsupported(error) { return error instanceof CardLabProtocolError && ["UnknownOperation", "unknown_operation"].includes(error.code); }
function call(operation, request = "") { if (!state.client) throw new Error("Zig WebAssembly engine is not available"); try { const result = state.client.dispatch(operation, request); record(operation, true); return result; } catch (error) { record(operation, false); throw error; } }
function capabilityError(target, error, feature) { if (unsupported(error)) setResult(target, `${feature} adapter unavailable`, "The domain is implemented in Zig core, but this WASM binary does not export this operation yet.", "empty"); else setResult(target, "Engine error", error.message || String(error), "error"); }

function route() { const name = normalizeRoute(location.hash); $$(".page").forEach(page => page.hidden = page.dataset.page !== name); $$(`[data-route]`).forEach(link => { const active = link.dataset.route === name; link.classList.toggle("active", active); if (active) link.setAttribute("aria-current", "page"); else link.removeAttribute("aria-current"); }); $("#primary-nav").classList.remove("open"); $("#menu-toggle").setAttribute("aria-expanded", "false"); if (name === "best-hands") loadBestHands(); if (name === "hand-history") loadHistory(); }

function cardElement(value, hidden = false) { const node = textNode("div", hidden ? "" : value || "?", `card ${hidden ? "back" : !value ? "empty" : /[dh♥♦]$/i.test(value) ? "red" : ""}`); node.setAttribute("aria-label", hidden ? "Hidden card" : value || "Empty card"); return node; }
function cardsFrom(value) { if (!value) return []; if (Array.isArray(value)) return value.map(card => typeof card === "string" ? card : card?.card).filter(Boolean); return String(value).split(/[ ,]+/).filter(Boolean); }
function renderCards(container, cards, target = 5) { container.replaceChildren(...cards.map(card => cardElement(card))); while (container.children.length < target) container.append(cardElement(null)); }

function renderPoker(data) {
  state.poker = data; const board = cardsFrom(data.board || data.community); renderCards($("#community"), board, 5); $("#poker-pot").textContent = `Pot ${data.pot ?? data.pot_total ?? "—"}`;
  const heroCards = cardsFrom(data.hero_cards || data.hole || data.players?.[0]?.hole); const hero = $(".seat.hero"); $$(".card", hero).forEach(n => n.remove()); hero.append(...(heroCards.length ? heroCards : [null, null]).map(card => cardElement(card)));
  const legal = data.legal || data.legal_actions || {}; const host = $("#poker-actions"); host.replaceChildren();
  if (data.actor != null && data.actor !== 0) {
    const advance = textNode("button", `Advance opponent (seat ${data.actor})`);
    advance.className = "primary";
    advance.addEventListener("click", advanceOpponent);
    host.append(advance);
    return;
  }
  const actions = [["fold","Fold","fold"],["check","Check","check"],["call","Call","call"],["bet","Bet","bet"],["raise","Raise","raise"],["all_in","All-in","allin"]];
  for (const [key,label,wire] of actions) if (legal[key] === true || legal.includes?.(key)) { const button = textNode("button", label); button.addEventListener("click", () => pokerAction(wire)); host.append(button); }
}
function pokerState() { try { renderPoker(call("poker.state", `viewer=0;visibility=${visibilityName(state.settings.mode)}`)); } catch (error) { toast(error.message, "error"); } }
function pokerAction(action) { const actor=state.poker?.actor; if(actor==null) return toast("No poker actor is available.","error"); let encoded = action; if (["bet","raise"].includes(action)) { const amount = prompt(`${actionName(action)} to:`); if (!amount) return; encoded = `${action}:${amount}`; } try { call("poker.action", `seat=${actor};action=${encoded}`); pokerState(); } catch (error) { toast(error.message, "error"); } }
function advanceOpponent() {
  try {
    renderPoker(call("poker.policy",`policy=passive;viewer=0;visibility=player`));
  } catch(error) { toast(error.message,"error"); }
}
function visibilityName(mode) { return mode === "EXAM" ? "player" : mode === "BEGINNER" ? "training" : "player"; }

function renderBlackjack(data) {
  state.blackjack = data;
  const dealerHost=$("#dealer-cards"); dealerHost.replaceChildren(cardElement(data.dealer_up || null), cardElement(null, true));
  const current=data.hands?.[data.current_hand || 0] || {}; renderCards($("#player-cards"), cardsFrom(current.cards || data.player_cards || data.player), 2);
  const total=current.total ?? data.player_total; $("#player-total").textContent = total != null ? `${current.soft ?? data.soft ? "Soft" : "Hard"} ${total}` : data.phase || "Active round";
  const legal = data.legal || data.legal_actions || []; const host = $("#blackjack-actions"); host.replaceChildren();
  for (const action of ["hit","stand","double","split","surrender"]) if (legal[action] === true || legal.includes?.(action)) { const button = textNode("button", actionName(action)); button.addEventListener("click", () => blackjackAction(action)); host.append(button); }
  jsonResult($("#blackjack-output"), data.phase === "settled" ? "Round settled" : "Round state", data);
}
function blackjackState() { try { renderBlackjack(call("blackjack.state")); } catch (error) { capabilityError($("#blackjack-output"), error, "Blackjack"); } }
function blackjackAction(action) { try { call("blackjack.action", `action=${action}`); blackjackState(); } catch (error) { toast(error.message, "error"); } }

function loadBestHands() {
  const host = $("#hand-ranking"); if (host.dataset.loaded) return; host.dataset.loaded = "true";
  try { const data = call("best-hands"); const items = data.hands || data.categories || []; if (!items.length) throw new Error("Engine returned no hierarchy"); host.replaceChildren(...items.map((item,index) => { const article = document.createElement("article"); article.className = "panel"; article.append(textNode("span", String(index + 1).padStart(2,"0"), "rank"), textNode("h2", item.name || item.category), textNode("p", item.description || ""), textNode("small", item.tie_break || item.tie_breaking || "")); return article; })); }
  catch (error) { host.replaceChildren(); const box = textNode("div", "", "notice"); box.append(textNode("b", "Best Hands adapter unavailable"), textNode("p", "The educational hierarchy is owned by Zig core and is not duplicated in this JavaScript host.")); host.append(box); }
}
function loadHistory() { try { const data = call("poker.history"); state.history = data.events || data.history || []; state.replay = state.history.length; renderHistory(); } catch (error) { if (!unsupported(error)) capabilityError($("#history-list"), error, "History"); } }
function renderHistory() { const host = $("#history-list"); if (!state.history.length) return setResult(host,"No hand loaded","Deal a poker hand first.","empty"); host.replaceChildren(...state.history.map((event,i) => textNode("div", `${i + 1}. ${event.type || event.kind || JSON.stringify(event)}`))); $("#replay-label").textContent = `Event ${state.replay} / ${state.history.length}`; }
function replayTo(index) { if (!state.history.length) return; state.replay = Math.max(0, Math.min(state.history.length, index)); try { const result = call("poker.replay", `event=${state.replay}`); renderPoker(result.state || result); } catch (error) { toast(error.message,"error"); } renderHistory(); }

function renderStatic() {
  const modeHost = $("#mode-cards"); for (const [mode,description] of Object.entries(modes)) { const button = document.createElement("button"); button.dataset.mode = mode; button.classList.toggle("active", mode === state.settings.mode); button.append(textNode("span", String(Object.keys(modes).indexOf(mode)+1).padStart(2,"0")), textNode("h2", actionName(mode)), textNode("p", description)); button.addEventListener("click", () => setMode(mode)); modeHost.append(button); }
  const policyHost = $("#policy-grid"); for (const policy of policies) {
    const article = document.createElement("article"); article.append(textNode("h2", `${policy} Policy`), textNode("p", "Receives PlayerObservation, legal actions, and deterministic CardLab RNG only."));
    const wire=policy.toLowerCase();
    if (["random","passive","aggressive"].includes(wire)) { const button=textNode("button","Apply to current actor"); button.addEventListener("click",()=>runPokerPolicy(wire)); article.append(button); }
    else article.append(textNode("small","Browser adapter pending"));
    policyHost.append(article);
  }
  const modeSettings = $("#mode-settings"); for (const mode of Object.keys(modes)) { const label = document.createElement("label"), input = document.createElement("input"); input.type="radio"; input.name="mode"; input.value=mode; input.checked=mode===state.settings.mode; label.append(input,textNode("span",actionName(mode))); modeSettings.append(label); }
  const metricHost = $("#metric-settings"); for (const metric of metrics) { const label=document.createElement("label"), input=document.createElement("input"); input.type="checkbox"; input.value=metric; input.checked=state.settings.metrics.includes(metric); label.append(input,document.createTextNode(metric)); metricHost.append(label); }
  $("#settings-form [name=seed]").value=state.settings.seed; $("#settings-seed").textContent=state.settings.seed;
}
function setMode(mode) { state.settings.mode=mode; saveSettings(); $$('[data-mode]').forEach(node => node.classList.toggle("active",node.dataset.mode===mode)); const radio=$(`#mode-settings input[value="${mode}"]`); if(radio) radio.checked=true; toast(`${actionName(mode)} training mode selected`); try { call("training.metadata",`mode=${mode};visibility=${visibilityName(mode)}`); } catch {} }
function runPokerPolicy(policy) { try { const data=call("poker.policy",`policy=${policy};viewer=0;visibility=player`); renderPoker(data); setResult($("#ai-output"),`${actionName(policy)} policy acted`,`The action was sampled and applied by the Zig policy engine.`,"success"); } catch(error) { capabilityError($("#ai-output"),error,"Poker policy"); } }
function renderStats() { $("#stat-requests").textContent=state.stats.requests; $("#stat-success").textContent=state.stats.success; $("#stat-errors").textContent=state.stats.errors; $("#stat-worker").textContent=state.stats.worker; const list=$("#activity-list"); list.replaceChildren(...(state.activity.length ? state.activity.map(item=>textNode("li",item)) : [textNode("li","No operations yet.")])); }

function bindForms() {
  $("#evaluate-form").addEventListener("submit", event => { event.preventDefault(); const target=$("#evaluate-output"); setResult(target,"Evaluating…","Zig is selecting the best five cards.","empty"); try { const cards=new FormData(event.currentTarget).get("cards").trim().split(/\\s+/); const data=call("poker.evaluate",cards.join(",")); target.replaceChildren(textNode("h3",data.category||"Evaluated hand"),textNode("p",`Machine value ${data.hand_value ?? "—"}`)); const row=document.createElement("div"); row.className="best-five"; row.append(...cardsFrom(data.best_five).map(card=>cardElement(card))); target.append(row); target.className="result success"; } catch(error){ capabilityError(target,error,"Evaluator"); } });
  $$("[data-hand]").forEach(button=>button.addEventListener("click",()=>{ $("#evaluate-form [name=cards]").value=button.dataset.hand; $("#evaluate-form").requestSubmit(); }));
  $("#range-form").addEventListener("submit",event=>{event.preventDefault();const target=$("#range-output");try{const data=call("poker.range",new FormData(event.currentTarget).get("range").trim());target.replaceChildren(textNode("h3",`${data.physical_combinations ?? data.combinations ?? 0} combinations`),textNode("p",`Total weight: ${data.total_weight ?? "—"}`),textNode("code",data.notation||""));target.className="result success";}catch(error){capabilityError(target,error,"Range parser");}});
  $("#equity-form").addEventListener("submit",event=>{event.preventDefault();const form=Object.fromEntries(new FormData(event.currentTarget));const target=$("#equity-output");setResult(target,"Calculating…","Long calculations run inside Zig.","empty");setTimeout(()=>{try{jsonResult(target,"Equity result",call("poker.equity",payload(form)));}catch(error){capabilityError(target,error,"Equity");}},0);});
  $("#poker-new").addEventListener("submit",event=>{event.preventDefault();const form=Object.fromEntries(new FormData(event.currentTarget));try{call("poker.new",`players=2;stacks=${form.stack},${form.stack};button=0;sb=5;bb=10;ante=0;seed=${form.seed}`);pokerState();}catch(error){toast(unsupported(error)?"Stateful poker is not exported by this WASM build yet.":error.message,"error");}});
  $("#blackjack-new").addEventListener("submit",event=>{event.preventDefault();const form=Object.fromEntries(new FormData(event.currentTarget));try{call("blackjack.new",`balance=1000;wager=${form.wager};decks=${form.decks};seed=${form.seed}`);blackjackState();}catch(error){capabilityError($("#blackjack-output"),error,"Blackjack");}});
  $("#batch-form").addEventListener("submit",event=>{event.preventDefault();const form=Object.fromEntries(new FormData(event.currentTarget));const items=form.payloads.split(/\\r?\\n/).map(x=>x.trim()).filter(Boolean);const pool=new AnalysisWorkerPool();const job=pool.run({operation:form.operation,payloads:items,seed:Number(state.settings.seed),onProgress:(done,total)=>{$("#job-count").textContent=`${done} / ${total}`;$("#job-progress").style.width=`${done/total*100}%`;}});state.job={...job,pool};$("#cancel-job").disabled=false;$("#job-status").textContent="Running";job.promise.then(results=>{state.stats.worker+=results.length;renderStats();jsonResult($("#batch-output"),`${results.length} items complete`,results);$("#job-status").textContent="Complete";}).catch(error=>setResult($("#batch-output"),error.name==="AbortError"?"Cancelled":"Worker error",error.message,error.name==="AbortError"?"empty":"error")).finally(()=>{$("#cancel-job").disabled=true;pool.destroy();state.job=null;});});
  $("#cancel-job").addEventListener("click",()=>state.job?.cancel());
  $$(".cfr-form").forEach(form=>form.addEventListener("submit",event=>{event.preventDefault();const game=form.dataset.game,target=$("pre",form);target.textContent="Training in Zig…";setTimeout(()=>{try{target.textContent=JSON.stringify(call(`cfr.${game}`,`iterations=${new FormData(form).get("iterations")}`),null,2);}catch(error){target.textContent=unsupported(error)?"This CFR adapter is not present in the current WASM binary.":error.message;}},0);}));
  $("#settings-form").addEventListener("submit",event=>{event.preventDefault();const form=new FormData(event.currentTarget);state.settings={mode:form.get("mode"),seed:form.get("seed"),metrics:form.getAll("metric")};saveSettings();$("#settings-seed").textContent=state.settings.seed;setMode(state.settings.mode);toast("Preferences saved locally");});
  $$("#metric-settings input").forEach(input=>input.name="metric");
  $("#reset-settings").addEventListener("click",()=>{localStorage.removeItem("cardlab.settings");location.reload();});
}

window.addEventListener("hashchange",route); $("#menu-toggle").addEventListener("click",()=>{const nav=$("#primary-nav"),open=nav.classList.toggle("open");$("#menu-toggle").setAttribute("aria-expanded",String(open));}); $("#theme-toggle").addEventListener("click",()=>document.body.classList.toggle("contrast")); $$('[data-go]').forEach(button=>button.addEventListener("click",()=>location.hash=button.dataset.go));
[["#replay-first",()=>0],["#replay-prev",()=>state.replay-1],["#replay-next",()=>state.replay+1],["#replay-last",()=>state.history.length]].forEach(([selector,value])=>$(selector).addEventListener("click",()=>replayTo(value())));
renderStatic(); bindForms(); route(); renderStats();
try { state.client=await CardLabClient.load("cardlab.wasm",BigInt(state.settings.seed)); const ping=call("ping"); const status=$("#engine-status");status.classList.add("ready");status.lastChild.textContent=` ${ping.rng || "CardLab RNG"} · seed ${ping.seed ?? state.settings.seed}`;$("#settings-rng").textContent=ping.rng||"CardLab RNG"; }
catch(error){const status=$("#engine-status");status.classList.add("error");status.lastChild.textContent=" Engine unavailable";toast(`WASM unavailable: ${error.message}`,"error");}
window.addEventListener("beforeunload",()=>{state.job?.pool.destroy();state.client?.destroy();});
