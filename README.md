# CardLab

**Version: 0.1.0-alpha.1**

CardLab is a correctness-first poker and blackjack education, simulation, AI,
and research engine. Game rules, evaluation, equity, EV, policies, simulation,
and training logic are implemented in Zig. The browser JavaScript is a host and
presentation layer only.

This is an alpha release: the core is substantial and tested, but APIs, message
formats, CLI output, and persisted data may change before 1.0.

CardLab targets **Zig 0.16.0**, pinned in `.zigversion`. It does not use Python,
PokerKit, OpenSpiel, RLCard, or an external poker/blackjack solver database.

## Implemented in this alpha

- Compact cards, 64-bit masks, deterministic deck, and `cardlab-rng-v1`.
- Reference five/seven-card poker evaluation and best-five explanations.
- Deterministic 2-9 player No-Limit Hold'em state machine with blinds, antes,
  minimum raises, partial all-ins, side pots, ties, odd chips, and conservation.
- Immutable poker events, replay, true-state/player-observation separation, and
  visibility policies.
- Weighted 1,326-combination ranges, blockers, exact enumeration, and seeded
  Monte Carlo equity.
- Poker analysis metrics and model-labelled EV estimates.
- Observation-only Random, Passive, Aggressive, Equity, Pot Odds, Range Aware,
  and Rule Based policies.
- Configurable blackjack round engine, composition-aware recursive EV solver,
  generated strategy tables, and seeded comparison experiments.
- Kuhn CFR and a documented fixed-limit Leduc abstraction.
- Training modes, metric visibility, and future-card-safe decision snapshots.
- Native research CLI, versioned WASM adapter, responsive browser SPA, and
  cancellable Web Worker pool.

See [implementation status](docs/implementation-status.md) for precise limits.

## Repository layout

```text
cardlab-core/    Pure Zig domain logic
cardlab-cli/     Native terminal research interface
cardlab-wasm/    Versioned message adapter importing cardlab-core
cardlab-web/     Framework-free browser host and presentation
cardlab-server/  Reserved design boundary; multiplayer is not implemented
docs/            Architecture, status, and release notes
```

## Build and test

```console
zig version
zig build test
zig build
zig build web
```

Installed artifacts are written beneath `zig-out/`. The complete runnable
browser package is written to `zig-out/web/`.

Examples:

```console
zig build run -- poker evaluate As Ks Qs Js Ts
zig build run -- poker range "22+,AQs+,AKo" --json
zig build run -- poker equity As Ah --range=QQ+ --simulations=100000 --seed=42
zig build run -- blackjack solve Ts 6h Tc --s17
zig build run -- cfr kuhn --iterations=10000
```

Run `zig build run -- help` for the complete command list. Cards use rank then
suit: ranks `2`-`9`, `T`, `J`, `Q`, `K`, `A`; suits `c`, `d`, `h`, `s`.

## Browser

Build the complete browser package and serve it over HTTP:

```powershell
zig build web
npx --yes http-server zig-out/web -p 4173 -c-1
```

Open `http://127.0.0.1:4173/`. Details and frontend checks are in
[cardlab-web/README.md](cardlab-web/README.md).

## Central invariant

CardLab keeps separate: true state, player observation, legal actions, immutable
events, possible outcomes, action value, policy output, and presentation. An AI
receives an observation by default; a UI never decides rules.

## Project policies

- Contributions: [CONTRIBUTING.md](CONTRIBUTING.md)
- Security reports: [SECURITY.md](SECURITY.md)
- Release history: [CHANGELOG.md](CHANGELOG.md)
- Licensing status: [LICENSE.md](LICENSE.md)

The repository is currently **source-available with no license grant** pending
the owner's license selection. Do not assume permission to copy, redistribute,
modify, or use the code beyond rights provided by applicable law.
