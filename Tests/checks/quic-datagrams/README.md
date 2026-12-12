# `quic-datagrams`

**Checks:** The exact step2-contract.md GF(256) vector and four field values; generation negotiation;
video header offsets, bounds, tail and flags; parity sized per frame from the binomial tail at the
measured loss (residual target, tighter for recovery and keyframes, keyframe floor, half-block cap); units and data-before-parity packet order; exhaustive
up-to-R erasures for small frames and seeded random per-block erasures for large keyframes;
types 5/6, 10,000 shuffled reliable events via stream/copy/both with predecessors and duplicates;
ordered exactly-once apply, all counters, click-before-move, and the 256-record hold limit.

**Compiles:** `StreamMessage.swift`, `Input.swift`, `QUICChannels.swift`, `QUICDatagrams.swift`,
`QUICReedSolomon.swift`, `QUICInput.swift` and this check's `main.swift`, using Foundation only.

Run `Tests/checks/run-all.sh quic-datagrams`, or add `--mutants`. Every mutation must compile
and then fail the check; a stale target or compiler error is a failing mutation run, not a catch.
The packet reassembler in the check independently groups blocks, solves erasures and trims the
last data packet. Device frame scheduling/loss deadlines belong to the Android implementation.

Wire authority: `~/Code/sill-quic-spikes/step2/step2-contract.md` §§1–3.
Like quic-channels, the folder is discovered by run-all.sh/list.sh and CI; mutants.py additionally
enters CI's generated mutation matrix once these files are tracked.
