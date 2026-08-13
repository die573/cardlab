# Security policy

## Supported versions

CardLab is an alpha research project. Only the latest source version is
considered for security fixes; no supported stable release line exists yet.

## Reporting a vulnerability

Do not publish a suspected vulnerability, hidden-information leak, unsafe WASM
boundary issue, or reproducibility failure in a public issue before the owner
has had a reasonable opportunity to investigate.

Use the repository host's private security-reporting feature if enabled. If it
is not enabled, contact the repository owner privately through their published
profile contact method. Include:

- affected version or commit identifier;
- reproduction steps and configuration;
- expected and observed behavior;
- impact, especially hidden-card/deck leakage or incorrect chip movement;
- a minimal proof of concept when safe.

Do not include real credentials, private production hand histories, or personal
data. You should receive an acknowledgement target within seven days, but this
alpha project makes no service-level guarantee.

## Security scope

High-priority reports include observation leaks, private-event exposure,
out-of-bounds WASM access, malformed message handling, deterministic-state
divergence, chip-creation/loss bugs, and dependency or static-host compromise.

CardLab is not currently suitable for wagering, custody, or production gambling
systems. It provides no multiplayer authentication, authorization, transport,
or operational hardening.
