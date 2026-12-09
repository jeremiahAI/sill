# `encoder-mode`

**Checks:** Two losses within ten seconds enter low-latency mode, a lone or old event does not,
sixty clean seconds leave, switches are at least thirty seconds apart, forced settings never
switch, and an unavailable probe always selects normal. Virtual monotonic time, no encoder.

**Compiles:** Sources/SillHost/EncoderMode.swift with main.swift, Foundation only.
