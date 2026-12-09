**TCP loss recovery with HEVC LTR on the Mac (2026-12-09, branch `quic-transport`).**
Step 0 of sill-android/notes/quic/design.md §§5.2–5.4 and §10; decisions supplied with the task.

- `EncoderMode` is the pure network-queue policy: auto enters after two remote pacing drops in ten seconds,
  leaves after sixty clean seconds, and allows at most one transition per thirty seconds. Forced modes stay
  fixed; unavailable LTR always means normal. Home pacing never contributes losses. History survives pipeline
  restarts; a failed stream-sized LTR session disables it for this run and falls back to normal.
- `LTRProbe` lazily creates a small HEVC session with low-latency rate control, checks EnableLTR, and destroys
  it, without a frame. The software path never probes. Only a synthetic software test host can opt into
  SILL_TEST_FAKE_LTR. CLI `--encoder auto|normal|low-latency` (also `--encoder=…`) sets HostConfig.encoder;
  auto is default, with no menu setting.
- HEVCEncoder uses the existing replacement/hand-over path for mode changes. The old output drains before
  the new forced keyframe and its parameter sets. Every replacement gets a new process-only UUID epoch and
  forgets acknowledgements. Real low-latency sessions set EnableLTR and omit unsupported speed prioritization;
  normal session settings, bitrate keys, four-second GOP and one-slot mailbox remain as before. The slow-state
  watch is suspended in low-latency mode and restored on return to normal.
- Output carries process-only mode, epoch, token and recovery metadata. StreamServer records the exact set
  handed each entire frame. Only when it covers every registered connection (including evicted-but-connected,
  not-ready, image-busy and waiting clients) can its token be acknowledged on a later encode. The encoder keeps
  just the newest pending globally delivered token, rejects old-epoch acknowledgements, and never puts any token
  or recovery flag on TCP's wire. Healthy home clients see a recovery as a delta; HomePacing is unchanged.
- Only remote pacing-drop waits can accept refreshes, within the same backlog budget as keyframes. Joins,
  restarts, clipboard interruptions and decoder keyframe requests still require a real keyframe. Refreshes
  are requested at most once per 0.1 s on a monotonic clock; real keyframe spacing is unchanged. Both requests use the existing
  still-window re-encode path; a pending entry suppresses duplicate requests to the retiring normal session.
  Dropped refresh outputs have bounded retries, like forced keyframes.
- SILL_TEST_FAKE_LTR uses software sessions, synthetic increasing tokens and ordinary deltas marked recovery.
  It is valid for pacing/ack testing only because the fake never drops an encoder reference; it proves no
  hardware decoder's ability to recover HEVC. The pacing harness also has fake tokens, mode swaps and still
  refreshes; ltr.sh/ltr-check.py compare forced low-latency against normal through two dips, with a long GOP
  to distinguish requested recovery from periodic keyframes. They require loopback listening sockets.
- Observability: enc.mode 1 only while low-latency; enc.switches, net.refresh, net.refreshAsked only on events.
  One line per auto switch, with the specified words. Normal-mode stats formatting and CLI startup remain
  unchanged. There are no protocol/client changes. No git writes, commit, push, capture, real host, hardware
  encode or hardware probe was run.

Validation:
- encoder-mode and recovery-policy pass (581 recovery-policy cases); away-quality and darken pass after
  including EncoderMode in their standalone compile inputs.
- The literal release build is refused by sandbox cache/dSYM access; with workspace-local module caches,
  `swift build -c release --disable-sandbox -debug-info-format none` passes (existing probe warnings only).
- The VT stand-in E8 passes 23 checks, including real HEVCEncoder token extraction (token zero), acknowledged
  options, a still-window refresh, both mode swaps, stale-epoch rejection, IDR fallback and fake software tokens.
  No VideoToolbox is linked. The existing full encoder stand-in run passes 108/111 checks; three existing
  throughput/re-check cases cannot allocate EncoderProbe's CoreVideo test frames here. E7 with recycling off
  passes 12 checks. No real encoder was invoked.
- Normal Stats stdout, compiled from HEAD and from the working tree and driven with identical counters, is
  byte-identical. No live CLI stdout comparison was run (no listening host is allowed here).
- Both base and working-tree encoder-free pacing harnesses build and pass their media-framework refusal check;
  the LTR counter evaluator passes a fixture. The live dip comparison remains unrun.
- The literal full run-all was interrupted at fence: asc cannot nest sandbox-exec, audio-codec's AAC-ELD format
  is unavailable, device-files times out waiting for listeners and fence's stand-in cannot listen. The transient
  away-quality compile failure was corrected by adding EncoderMode to its inputs; its rerun passes.
  The other checks completed in batches without message-reader/protocol (also listener tests). Remaining failures:
  file-store (free-space / ordinary-download quarantine metadata); file-hub (offers refused as noRoom);
  files (system media UTTypes); home-model and home-records (P-256 keys/identities unavailable);
  installed-apps (package-kind metadata); test-host (Calculator's certificate signature unreadable);
  release-ios (timeout/process-tree checks, with pgrep/process-list access denied). pointer-watch had one
  asynchronous re-read timing failure under compiler load; an idle rerun passes all 137 checks. These
  unrelated code paths were not changed. repo-rules passes all 13 rules; all new checks pass.
  Logs are .build/step0-checks.log, step0-checks-remaining.log and step0-checks-part{0,1,2}.log.
  A complete clean run-all still needs a normal environment with listening sockets and system services.
- Live fake-LTR host and TCP pacing/refresh runs intentionally not run: this sandbox cannot listen on ports.
  Real HEVC LTR decoder correctness and Intel/older macOS support remain external hardware validation.

### Step 0: review and what ran outside the sandbox (2026-12-09)

- Cross-review (a second executor, read-only) found the acknowledgement rule and the keyframe-or-recovery
  rule clean, and five integration faults, each fixed:
  - A mode switch the session could not follow (no encoder, one dying, one already being replaced) turned
    recovery frames off for the rest of the run. Now only a low-latency session that cannot be made does
    (tried twice: creating one can fail once with -12902 and work the next time), and any other refused
    switch puts the policy's mode back (`EncoderMode.notSwitched`), so no client waits for a replacement
    that is not coming; the 30 s spacing still holds.
  - The first frame of a replaced session marked every client as needing a keyframe before that very
    keyframe was paced, so a healthy home client with a frame or two in flight dropped it. A client now
    takes the opening keyframe by its usual pacing; only a delta from a session it never saw asks.
  - A remote client that drops a keyframe needs a keyframe (the encoder's references went with it),
    not a recovery frame.
  - A mode left from before a gap with no clients is brought up to date before an encoder is made.
  - `enc.mode` no longer stays in the stats after streaming stops; a refresh asked for after the stream
    went back to normal mode encodes nothing.
- Ran here: `swift build -c release`; `Tests/checks/run-all.sh`, every check passing (`device-files`
  failed once under a load of 40 on a timing case and passed alone, 135 of 135); `Scripts/encoder-check/run.sh`,
  all passed; `Scripts/pacing/build.sh` and `Scripts/pacing/ltr.sh` on loopback: with the same dips, normal
  mode asked for 3 keyframes and sent 4, low-latency mode asked for 2 refreshes and sent 2 with no keyframe
  after the first.
- Not yet run: the hardware low-latency encoder against a device under induced loss (it waits for a moment
  when no device streams from Sill.app on this Mac).
