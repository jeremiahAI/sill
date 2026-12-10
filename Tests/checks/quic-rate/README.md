# `quic-rate`

**Checks:** The section 6.1 exact 41-byte feedback vector and parser bounds; steady, growing and
falling delay; received-rate gating; report loss, duplicates and clock/sequence wraps; silence,
loss and rate bounds; and the live-bitrate/frame-admission policy, spacing, floors, recovery
headroom and restoration. Times and reports are supplied by the check; no clocks, sockets or
video encoder are opened.

**Compiles:** The production `Sources/SillHost/QUICRate.swift` and this check's `main.swift`
directly with swiftc, using Foundation only.

Run `Tests/checks/run-all.sh quic-rate`. The full run-all.sh discovers this executable run.sh
automatically, like quic-datagrams.

`Scripts/encoder-check/run.sh encoder-rate` additionally compiles the real HEVCEncoder
against stand-in VideoToolbox to check live properties, actual frame admission, restoration,
and that admission drops do not provoke the encoder's slow-state replacement.
