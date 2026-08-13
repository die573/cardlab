# cardlab-web

Framework-free browser host for CardLab 0.1.0-alpha.1. JavaScript owns routing,
accessible rendering, local preferences, WASM memory transport, and worker
orchestration. Rules, evaluation, equity, EV, policies, CFR, and dealing remain
in Zig.

## Prerequisites

- Zig 0.16.0
- Node.js/npm only for the static development server and frontend checks

No npm install is required in this repository.

## Build and run

From the repository root in PowerShell:

```powershell
zig build web
npx --yes http-server zig-out/web -p 4173 -c-1
```

Open `http://127.0.0.1:4173/`. Do not open `index.html` through `file://`;
WebAssembly fetching and module workers require an HTTP origin in common
browsers.

`zig build web` compiles the current Zig adapter and installs the runnable SPA,
including `cardlab.wasm`, beneath `zig-out/web/`.

For frontend-only development, an optional manual workflow is:

```powershell
zig build wasm
Copy-Item zig-out/bin/web/cardlab.wasm cardlab-web/cardlab.wasm -Force
npx --yes http-server cardlab-web -p 4173 -c-1
```

The generated `cardlab-web/cardlab.wasm` is ignored and is not a source file.
Release verification should use the packaged `zig build web` workflow.

## Frontend checks

```console
node --check cardlab-web/app.js
node --check cardlab-web/wasm-client.js
node --check cardlab-web/worker-pool.js
node --check cardlab-web/analysis-worker.js
node cardlab-web/ui-model.test.mjs
```

## Protocol and current surface

Requests use:

```text
cardlab-message-v1|operation|payload
```

The loaded adapter supports ping, poker evaluation/ranges/equity, stateful poker
and baseline policies, history/replay, stateful blackjack and solving, CFR,
training metadata, and best-hands data. Unknown operations produce explicit UI
errors; JavaScript does not recreate missing domain behavior.

Each analysis worker owns a separate WASM engine and reports item progress and
cancellation. Merge semantics for statistical experiments remain a domain
concern.

## Known browser limitations

- Random, Passive, and Aggressive poker policies are exposed. Equity, Pot Odds,
  Range Aware, and Rule Based browser policy adapters remain pending.
- UI and protocol formats are alpha and may change.
- No multiplayer transport exists.
