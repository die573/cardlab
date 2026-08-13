# Changelog

All notable changes are recorded here. CardLab is pre-1.0; incompatible changes
may occur between alpha releases.

## [0.1.0-alpha.1] - 2026-08-13

### Added

- Pure Zig card, mask, deterministic RNG, and deck primitives.
- Reference poker evaluator and educational best-hand data.
- Full-table deterministic No-Limit Hold'em state machine, events, replay,
  visibility-safe observations, side pots, showdown, and payouts.
- Weighted range parser plus exact and deterministic Monte Carlo equity.
- Poker analysis and seven observation-only policy families.
- Configurable blackjack round engine, exact composition-aware EV, generated
  strategy, and seeded comparison simulation.
- Kuhn CFR and restricted fixed-limit Leduc CFR.
- Training modes, decision-review snapshots, experiment parser, and statistics.
- Native research CLI and `cardlab-message-v1` WebAssembly adapter.
- Responsive browser SPA and cancellable worker pool.

### Known limitations

- No multiplayer implementation.
- Blackjack split EV does not recurse through arbitrary resplit trees.
- Leduc is an explicit abstraction, not solved unrestricted Hold'em.
- Several advanced policy types are not yet exposed through the browser route.
- Public APIs, serialization, and compatibility guarantees are not stable.
