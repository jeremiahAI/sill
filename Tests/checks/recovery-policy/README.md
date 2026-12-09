# `recovery-policy`

**Checks:** Tokens are acknowledged only for a complete nonempty connected audience, including
clients withheld for image transfer, keyframe waits, eviction or not-ready connections. Exhaustive
subsets of four clients and the recovery/keyframe decision matrix: a remote pacing drop can use
a refresh only in low-latency mode, while joining and other interruptions require a keyframe.

**Compiles:** Sources/SillHost/RecoveryPolicy.swift and EncoderMode.swift with main.swift,
Foundation only; no encoder or sockets.
