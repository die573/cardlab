# Architecture

## Dependency direction

`cardlab-core` is pure Zig domain logic. It does not depend on presentation,
browser APIs, networking, a database, or platform randomness. The CLI and WASM
adapter import core. The web host communicates only through the WASM message
boundary. The reserved future server would import the same core.

Shared `Card`, `CardMask`, `Deck`, `Rng`, calculation, and experiment primitives
are independent of poker and blackjack. The games remain separate domains.

## Domain boundaries

CardLab uses distinct types and modules for:

- true game state;
- player-visible observation;
- legal-action results and action intents;
- immutable event history and replay;
- ranges, equity, and simulation;
- EV analysis and its `CalculationType`;
- policy distributions and deterministic sampling;
- training snapshots and presentation.

A policy consumes `PlayerObservation`, legal actions, and CardLab RNG. The web
host never receives future deck order and never substitutes JavaScript rules or
strategy for a missing engine operation.

## Determinism contract

The current algorithm identifier is `cardlab-rng-v1`. Its sequence is owned by
CardLab in `cardlab-core/src/rng.zig`. A sequence change requires a new algorithm
identifier. Persisted stochastic work records the identifier and original seed.

Integer shuffling and rejection-sampled bounded integers avoid platform PRNGs.
Equivalent initial configuration, algorithm, seed, and command sequence must
produce equivalent logical events on native and WASM builds.

## WebAssembly boundary

The implemented adapter exports `alloc`, `free`, `engine_create`,
`engine_destroy`, `engine_dispatch`, `engine_response_ptr`, and
`engine_response_len`. Requests are UTF-8 messages:

```text
cardlab-message-v1|operation|payload
```

Responses are JSON containing the protocol version and either operation data or
a structured error. Internal Zig layouts never cross the ABI. Stateful poker
and blackjack live behind an opaque engine handle.

Long independent browser workloads use workers, each with its own WASM engine.
The host reports progress/cancellation; statistical merge semantics remain in
the Zig/domain layer.

## Presentation boundary

`cardlab-web` owns navigation, accessible markup, rendering, local preferences,
and worker orchestration. It may format engine results but must not evaluate a
hand, infer a legal action, compute equity/EV, deal a card, settle a pot, or
choose an AI action. Opponent advancement calls the Zig `poker.policy` route.

## Multiplayer boundary

Multiplayer is not part of this release. A future authoritative server would
own deck order, legality, pots, showdown, and payouts. Clients would submit only
intents. Public/private event-channel separation is required before any network
implementation begins.
