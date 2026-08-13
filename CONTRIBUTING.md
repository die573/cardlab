# Contributing to CardLab

CardLab welcomes issue reports and proposed changes, subject to the licensing
status below. Before investing substantial work, coordinate with the repository
owner because this alpha has no open-source license grant and interfaces may
change.

## Development principles

- Implement all game rules, evaluation, equity, EV, policy, simulation, and CFR
  logic in Zig. JavaScript is presentation and host code only.
- Preserve true-state, observation, legality, events, simulation, EV, policy,
  and presentation boundaries.
- Never give policies opponent hidden cards or future deck order.
- Use CardLab RNG for every reproducible stochastic path and record algorithm
  plus seed.
- Prefer reference-correct implementations and tests before optimization.
- Do not add external poker/blackjack rules or solver libraries.

## Local checks

```console
zig build test
zig build
zig build wasm
node --check cardlab-web/app.js
node --check cardlab-web/wasm-client.js
node --check cardlab-web/worker-pool.js
node --check cardlab-web/analysis-worker.js
node cardlab-web/ui-model.test.mjs
```

Format changed Zig files with `zig fmt`. Keep unrelated user changes intact.
Add focused Zig tests for domain behavior and deterministic golden cases where
appropriate. Documentation must distinguish implemented behavior from plans.

## Changes and reviews

Keep changes narrowly scoped and explain domain assumptions, determinism impact,
visibility implications, tests, and known limits. Do not claim unrestricted
Hold'em solving or exactness for model-dependent estimates.

## Licensing of contributions

There is currently no general license grant for this repository. Submission of
a patch does not by itself establish a contribution license or transfer rights.
The owner and contributor must agree to acceptable contribution terms before a
change is incorporated. See [LICENSE.md](LICENSE.md).
