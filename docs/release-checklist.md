# Release checklist

Checklist for CardLab **0.1.0-alpha.1**. This document does not automate a
release and does not authorize publishing artifacts.

## Scope and metadata

- [ ] Confirm version and date in README and CHANGELOG.
- [ ] Confirm implementation-status claims against source and tests.
- [ ] Confirm known limitations are prominent and accurate.
- [ ] Confirm owner accepts the current no-license-grant status or replaces
      `LICENSE.md` with the selected license before distribution.
- [ ] Confirm contribution and security contact paths are usable.

## Native and core verification

- [ ] Install/use Zig 0.16.0 and confirm `zig version`.
- [ ] Run `zig fmt --check` on tracked Zig sources.
- [ ] Run `zig build test`.
- [ ] Run `zig build`.
- [ ] Smoke-test representative CLI commands with fixed seeds and JSON output.
- [ ] Review deterministic golden results and native/WASM equivalence evidence.

## WASM and browser verification

- [ ] Run `zig build web`.
- [ ] Run all frontend checks documented in `cardlab-web/README.md`.
- [ ] Serve `zig-out/web` over HTTP; do not test through `file://`.
- [ ] Smoke-test ping, evaluator, range, equity, stateful poker, Zig policy
      advancement, history/replay, blackjack, CFR, and best-hands routes.
- [ ] Test worker progress, cancellation, error, empty, and loading states.
- [ ] Test keyboard navigation, narrow/mobile layout, high contrast, and reduced
      motion with at least one current browser.
- [ ] Confirm no JavaScript domain calculation or opponent action selection.

## Safety and packaging

- [ ] Scan text assets for mojibake, secrets, local absolute paths, and private
      data.
- [ ] Confirm no external runtime CDN or solver/rules dependency was introduced.
- [ ] Confirm WASM responses use `cardlab-message-v1` structured errors.
- [ ] Confirm player-view observations do not expose opponent holes or deck/RNG.
- [ ] Confirm release artifacts contain the intended freshly built WASM binary.
- [ ] Record checksums and build environment if artifacts will be distributed.

## Handoff

- [ ] Summarize tests, unverified items, and environment-specific failures.
- [ ] Obtain owner approval for the alpha designation and release notes.
- [ ] Do not initialize Git, create tags, publish, upload, or deploy unless the
      owner separately requests and authorizes those actions.
