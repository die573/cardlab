# cardlab-wasm

Thin, versioned WebAssembly message adapter importing `cardlab-core`.

Exports: `alloc`, `free`, `engine_create`, `engine_destroy`,
`engine_dispatch`, `engine_response_ptr`, and `engine_response_len`.
Commands begin with `cardlab-message-v1`; responses are JSON. Internal Zig
struct layouts never cross the ABI.

Requests are UTF-8 strings in the form:

```text
cardlab-message-v1|operation|key=value;key=value
```

`engine_dispatch` returns zero on success. Read the JSON response using
`engine_response_ptr` and `engine_response_len`. Errors use
`{protocol:cardlab-message-v1,ok:false,error:{code:...,message:...}}`.

Supported operations:

- `ping`
- `poker.evaluate`, `poker.range`, `poker.equity`
- `poker.new`, `poker.state`, `poker.legal`, `poker.action`
- `poker.policy`, `poker.history`, `poker.replay`
- `blackjack.new`, `blackjack.state`, `blackjack.legal`, `blackjack.action`, `blackjack.solve`
- `cfr.kuhn`, `cfr.leduc`
- `training.metadata`, `best-hands`

Examples:

```text
cardlab-message-v1|poker.evaluate|As,Ks,Qs,Js,Ts
cardlab-message-v1|poker.new|players=2;stacks=100,100;seed=17
cardlab-message-v1|poker.action|seat=0;action=call;viewer=0;visibility=player
cardlab-message-v1|poker.policy|policy=passive;viewer=0;visibility=player
cardlab-message-v1|blackjack.solve|player=Ts,6h;dealer=Tc;decks=1
cardlab-message-v1|cfr.leduc|iterations=100
```

The policy route supports `random`, `passive`, and `aggressive`. It observes
only the current actor's player view, samples through CardLab RNG, and applies
the result through core rules. CFR routes solve their named educational games;
they are not unrestricted Hold'em solvers. Adapter limits are returned by
`ping`; buffers and state are fixed-capacity for wasm32 predictability.
