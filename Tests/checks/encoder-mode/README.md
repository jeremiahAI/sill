# `encoder-mode`

**Checks:** Two losses within ten seconds enter low-latency mode, a lone or old event does not,
sixty clean seconds leave, switches are at least thirty seconds apart, forced settings never
switch, and an unavailable probe always selects normal. Virtual monotonic time, no encoder.

**Compiles:** Sources/SillHost/EncoderMode.swift with main.swift, Foundation only.

Step 3: the rate estimator as a second input (overuse held 2 s enters; leaving needs 60 s without a
loss event and the estimator normal; the 30 s spacing and forced settings hold).
