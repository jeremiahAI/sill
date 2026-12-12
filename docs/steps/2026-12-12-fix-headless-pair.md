**SillViewer test streams after pairing with --code in release builds (2026-12-12, branch `fix-headless-pair` from the fork's main at cb9d189).**

- What was wrong: `SillViewer test --code` paired with a test host and then timed out at 0 frames, but
  only in release builds. After pairing, the client saves the host and dials the saved record. A
  release build drops loopback addresses when it saves a host (`StreamClient.keepsLoopback` is DEBUG
  only), and a test host listens on 127.0.0.1 alone, so the saved record had no address to dial.
  Debug builds and pairing over Tailscale never hit it.
- The fix: `StreamClient.testKeepsLoopback`, set through `SillClient.keepsLoopbackForTests` by the
  headless entry point alone. The apps keep dropping loopback in release, as before.
- Verified against a `--synthetic --remote` test host on loopback:
  - Before the fix, two release runs timed out at 0/30 frames.
  - After the fix, three release pairings in a row each got 30 frames, and a run without a code
    reconnected to the saved host.
  - `swift test` and the repo-rules and home-model checks pass.
- Noticed, not changed: the first run of a newly built SillViewer takes about 5.8 s to connect;
  later runs take 0.3 to 0.5 s.
