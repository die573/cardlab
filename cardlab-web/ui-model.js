export const routes = ["play-poker","play-blackjack","learn","best-hands","range-lab","equity-lab","simulation-lab","ai-lab","cfr-lab","hand-history","statistics","settings"];
export const modes = {
  BEGINNER: "Explanations and metrics before actions", INTERMEDIATE: "Selected metrics with less guidance",
  ADVANCED: "Recommendations revealed after decisions", EXAM: "No assistance; decisions recorded",
};
export const metrics = ["Best hand","Draws","Equity","Pot odds","Required equity","SPR","Opponent range","Combination count","Blockers","Action EV","AI distribution"];
export const policies = ["Random","Passive","Aggressive","Equity","Pot Odds","Range Aware","Rule Based"];
export function normalizeRoute(hash) { const route = String(hash || "").replace(/^#/, ""); return routes.includes(route) ? route : routes[0]; }
export function payload(fields) { return Object.entries(fields).filter(([,v]) => v !== "" && v != null).map(([k,v]) => `${k}=${v}`).join(";"); }
export function actionName(value) { return String(value).replace(/_/g," ").replace(/\\b\\w/g, c => c.toUpperCase()); }
