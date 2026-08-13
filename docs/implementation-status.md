# Implementation status

Status for **CardLab 0.1.0-alpha.1**. "Implemented" means source and Zig tests
exist; it does not imply a stable public API or production readiness.

## Core and poker

- Card, card mask, deterministic RNG/deck, five/seven-card evaluator: complete.
- No-Limit Hold'em state machine for 2-9 seats: implemented, including blind and
  heads-up order, antes, minimum/full/partial raises, all-ins, pots, showdown,
  ties, odd chips, and chip-conservation tests.
- Immutable events, event hashes, history/replay, and observation visibility:
  implemented.
- Physical-combination ranges, notation, weights, and blockers: implemented.
- Exact and Monte Carlo equity with seeded reproducibility and uncertainty
  statistics: implemented.
- Made hands, draws, pot odds, required equity, SPR, blockers, and explicitly
  model-based action EV: implemented.
- Seven observation-only policy families: implemented in core. The browser
  adapter currently exposes Random, Passive, and Aggressive sampling.

## Blackjack

- Configurable 1-8 deck rules, H17/S17, rational natural payout, double rules,
  DAS, split/resplit controls, surrender, peek, and penetration: implemented.
- Deterministic round engine with legal actions, multiple split hands, events,
  settlement, and payouts: implemented.
- Exact composition-aware stand/hit/double recursion and initial-split EV:
  implemented. Arbitrary recursive resplit EV trees are not yet solved.
- Generated hard/soft/pair strategy cells with action EVs and best-action gap:
  implemented; no static strategy chart is the source.
- Seeded action/rules/policy comparisons and mergeable statistics: implemented.

## CFR, experiments, and training

- Kuhn CFR: implemented.
- Leduc CFR: implemented for a documented six-card fixed-limit abstraction. It
  is not an unrestricted No-Limit Hold'em solution.
- Allocation-free portable TOML subset for poker equity and blackjack action/
  rules experiments: implemented; it is intentionally not full TOML.
- Beginner, Intermediate, Advanced, and Exam assistance rules, per-metric
  visibility, and owned future-card-safe review snapshots: implemented.

## Interfaces

- Native CLI commands for evaluation, ranges, equity, simulation, blackjack
  solving/strategy/simulation, CFR, and experiment files: implemented.
- `cardlab-message-v1` WASM ABI: implemented with opaque engine handles and JSON
  responses. Operations cover ping, evaluation, ranges, equity, stateful poker,
  policy advancement, history/replay, stateful blackjack, blackjack solving,
  CFR, training metadata, and best-hands data.
- Responsive framework-free SPA: implemented. Every navigation section routes;
  unsupported adapter actions are labelled rather than calculated in JS.
- Web Worker partitioning, progress, and cancellation: implemented for
  independent dispatched workloads.

## Not implemented or intentionally limited

- Public or private multiplayer server and network protocol.
- A solved unrestricted No-Limit Hold'em game.
- Recursive blackjack resplit EV, insurance, and even money.
- Browser adapters for Equity, Pot Odds, Range Aware, and Rule Based policies.
- Full TOML syntax and long-term persistence schema stability.
- Production security, accessibility, browser-compatibility, and performance
  certification. Alpha users must validate these for their environment.
- Guaranteed native/WASM performance or stable benchmark targets.

No external poker/blackjack rules library, solver library, or strategy database
is used.
