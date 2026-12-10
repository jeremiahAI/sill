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

### Step 1: the Mac's reliable QUIC door (2026-12-09)

Built (no datagrams, no new kind numbers, `SillProtocol.current` still 1):

- StreamProtocol: optional `Hello.quic`, `WindowList.quic` and `MacInfo.quicPort`, each appended on its own
  line with a nil initializer default. `RemoteTLS.quicALPN` is `sill-quic/1`; `QUICChannels.swift` is the
  pure generation-1 routing contract. Each opener writes one channel byte, then unchanged 14-byte-header
  messages. The reverse direction of device-opened control has no second prefix. Frames and parameter
  sets share the ordered video stream; only sound packets, not its format, use audio. No input sequence
  prefix or datagram/video preamble in generation 1.
- `QUICServer.swift` uses macOS 14's NWListener/NWProtocolQUIC.Options/NWConnectionGroup, copying s1's group,
  incoming-stream and outgoing `extract` pattern. The device opens control and input, the host lazily opens
  audio/bulk/video. Stream sends keep `isComplete` false until the stream ends. No datagram flow is opened
  or negotiated, and unset `initialMaxData` is never read. Incoming limits are explicitly one bidirectional
  and one unidirectional stream. Transient group waiting and teardown EINVAL are not printed as errors.
- `QUICSession.swift` owns every stream and cancels/unregisters the session exactly once when control or
  group ends. Input can arrive early but is not read until control's hello passes DeviceGate. The input
  lane accepts kinds 8/28/47; those kinds still work on control, with no cross-stream ordering guarantee.
  Any path update with a missing or changed remote endpoint closes and must reconnect through the appropriate Door.
- `ClientTransport.swift` is the small per-client send/cancel adapter. TCP delegates the same data and
  completion directly to NWConnection. The control connection remains the coordinator's opaque session
  handle (menus, files, input ownership and status). RecoveryPolicy's audience/sent sets now use the stable
  transport object identity. Existing keyframes in flight, home/remote pacing, eviction,
  link judge, sound, ticks and step 0 recovery use that adapter. QUIC bulk is bounded separately
  from video pacing; only video completions reset its frame-drain clock. All new
  transport/session/listener state and callbacks belong to StreamServer.queue, explicitly documented.
- HostConfig.quic is off by default; Sill.app persists it like Direct Wireless and has the requested toggle
  and footnote beside it. CLI `--quic` uses the identity from `--pairing` or `--remote` and leaves TCP's
  configuration unchanged; alone it reports that no identity means no UDP listener. `--quic=PORT`
  sets only the home UDP port, `=0` or a bare flag chooses an ephemeral home port.
  Remote UDP always follows the actual remote TCP port. Home exists with the TLS home door;
  remote exists only with Remote Access on, never for a pairing window alone. Both flags enable both.
  Each listener prints its own home/remote line. No identity means no QUIC. Home follows Direct Wireless.
  Home publishes only Bonjour `q`; remote only signed MacInfo.quicPort. Window-list quic=1 applies
  only on a connection whose door kind has a ready listener;
  off withdraws them and cancels both UDP listeners and every QUIC session. Only nonzero quic.clients is
  printed, plus the enabled door's port line and each connection's existing-shaped line with “over QUIC”.
- Updated both pacing/audio harness dependency lists for StreamServer's new transport neighbours, the
  protocol mutant's moved ALPN loop target, compatibility/door-policy checks, and the layout/build/wire docs.
  New quic-channels is discovered automatically by list.sh/run-all.sh; CLAUDE.md and iOSClient are untouched.

Admission/security decisions:

- Two separate UDP listeners mirror TCP: home always uses Door(.home), remote always Door(.remote),
  including TCP's remote normalization of loopback/own-IP relays and away pacing/privacy. Unknown
  source classification fails closed to internet. Both use their own TCP door's exact trust policy.
  DoorPolicy treats the QUIC ALPN exactly like sill/1, never sill-pair/1.
- The actual home/remote TCP Door objects are reused, so places, deadlines and per-source/IPv6 backoff are
  shared across transports. The selected Door checks origin before group start, pin/switches at ready,
  and trust/origin again after the mandatory control hello. Existing live-session revocation applies to
  both transports. A home admission cannot migrate away and keep its home privileges.
- RemoteTLS.configure contains the unchanged TLS security setup for both TCP and QUIC: same identity,
  TLS 1.3, required peer certificate, no tickets/resumption, and the same leaf/SPKI verify block without
  trust evaluation. QUIC Options supplies its ALPN once. Each listener's fixed Door supplies its verify
  block; no union of policies. The remote group is cancelled before start if Remote Access is off.
  At group ready, the verdict is evaluated even without a control stream.
  s1 found pre-ready failures/clean peer closes collapse to EINVAL: unexplained pre-ready group failures
  conservatively pay the refusal cost; explicit local handshake deadlines retain the timedOut cost.
- No public early-data switch exists on this options API: tickets/resumption stay off as in s1, and any
  accepted-early-data metadata refuses the peer. Network.framework exposes no real per-stream priority
  or congestion state; generation 1 uses the separate reliable lanes and existing application pacing.
- SignedMacInfo itself is unchanged: the signature authenticates the exact base64-decoded info bytes,
  now including quicPort. Old verifiers authenticate those same bytes before decoding their old MacInfo,
  whose JSON reader skips the unknown field. The compatibility check proves this and rejects port tampering.
  Nil-field byte comparisons use the check's existing sorted encoder: Wire's JSON key ordering was never
  fixed, and this change does not introduce sorting or change that serializer.

Validation:

- Release build passes with workspace-local CLANG_MODULE_CACHE_PATH/SWIFTPM_MODULECACHE_OVERRIDE,
  `swift build -c release --disable-sandbox --cache-path .build/swiftpm-cache -debug-info-format none`.
  The literal command was blocked by the external module cache; local caches alone reached a sandbox-
  blocked dSYM operation. No listener or host was run.
- quic-channels: 1,733 checks; compatibility: 307; door-policy: 1,586; recovery-policy: 581; encoder-mode:
  all pass. repo-rules: all 13 rules pass. Protocol's full source compiles, but its live loopback run is
  deliberately not executed. Compatibility's initial unsorted-JSON equality assertion was corrected to
  the existing sorted-encoder convention and its rerun passes.
- HEAD and working-tree source-only fixtures run the actual CLI flag-parsing prefix (with default args),
  assert the same standard config, and drive Stats through idle/active/counting/idle ticks. `cmp` confirms
  identical 147-byte stdout. They create no listener, host, capture or encoder. Their sources, binaries,
  build logs and output are in .build/step1-stdout/{base,new}. Live startup stdout is not claimed tested.
- The broad check run excludes asc/device-files/fence/message-reader/protocol because they open listeners
  or nest a sandbox. Final results are below; .build/step1-pure-all.log is the log.

Not run here: a live host/device or quinn session; positive/negative mutual TLS over UDP; first-byte/hello
and input-stream arrival races; parameter-set/frame and audio/bulk interop; live pacing/LTR recovery;
UDP =0/default-port binding, loopback isolation and Bonjour TXT withdrawal; switches/revocation and origin
migration against real paths; UI interaction; actual macOS 14/15 or Intel runtime behavior. Those require
an environment with listening sockets and/or devices. No git write, commit, push or hardware encode.

Final gate results:

- Final release build after the teardown fixes passes (39.60 s), with the same local-cache/no-dSYM flags
  above. Protocol's complete check source also compiles successfully; its binary was not run.
- The 97 selected checks finish: 87 initially pass, compatibility's sorted-encoder fix reruns successfully
  (307/307), giving 88 passing checks and nine environment failures. All requested new/changed pure gates
  pass; quic-channels 1,733, door-policy 1,586, recovery-policy 581, encoder-mode, and repo-rules 13/13.
  Home pacing also passes all 192 cases. quic.clients' separate source-only fixture confirms the gauge is
  present at two and absent at zero (.build/step1-quic-stats).
- The remaining failures match the sandbox/system-service failures recorded for step 0 above:
  audio-codec (AAC-ELD format unavailable); file-store (free-space and ordinary-download quarantine
  metadata); file-hub (offers refused as noRoom); files (system media UTTypes); home-model/home-records
  (P-256 key/identity creation unavailable); installed-apps (package-kind metadata); test-host
  (Calculator's signing certificate unreadable); release-ios (process enumeration/timeout checks).
  None of those implementation paths was changed. Full suite green is not claimed in this environment.
  The selected run's log is .build/step1-pure-all.log; the corrected compatibility/routing rerun is
  .build/step1-changed-checks.log. The five excluded runtime checks are asc, device-files, fence,
  message-reader and protocol; the first nests a sandbox and the others open loopback listeners.
- Audited the changed-source mutation targets without running their live tests; updated compatibility's
  pencil-default needle for the appended init parameter and protocol's ALPN-loop needle for the shared
  TLS builder. Literal targets in compatibility/protocol/door-policy/device-gate still apply. No complete
  mutant suite was run. git diff --check is clean; repo-rules reruns after the notes are complete.
- Final review also covers a control stream refused by register's update hold: group cancellation is
  independent of the Client object's lifetime, and group end unregisters synchronously. Ready transitions
  never read a second channel tag. TCP's default CLI identity/home-mode choices are unchanged; QUIC alone
  reports no identity instead of silently converting the plain TCP door to TLS. Require pairing changes
  revoke home QUIC sessions. Home QUIC now exists only beside a TLS home door.

### Step 1 review corrections (2026-12-09)

All nine review findings were confirmed in the staged implementation and fixed:
1. Split home/remote UDP listeners and offers as above; route lookup failure classifies as internet.
2. Remote UDP requires Remote Access; pre-start checks refuse when off; ready judgment needs no stream.
3. Chose endpoint pinning with silent close on nil/changed path endpoint. No proof of peer migration
   endpoint updates on macOS 14 is claimed; the device must reconnect and be judged afresh.
4. Input lane kind rejection precedes any payload read.
5. Weak session/client/connection captures; one path checker invocation per update, home link update only.
6. QUIC kind 22 uses finalMessage/FIN; contentProcessed never cancels the group. Peer close or deadline
   ends it; later sends cannot race the final message. Quit uses this close path too.
7. Places/deadlines are released before the gate (including the control wait); floor-zero missing/invalid
   hello closes silently. Direct Wireless pending cancellation includes QUIC, including during the gate;
   after-gate removal logs the previously paired name.
8. Rebind waits for cancelled. A cancellation timeout retries cancellation without guessing the socket
   is released; failed and waiting/EADDRINUSE retry after 30 seconds.
9. Bulk has independent bounds (64 MiB/8,192 messages since the live run below; 16 MiB/128 before) and consumes no video inflight/backlog budget.
   Only video completions reset QUIC's frame clock; cancellation precedes synchronous send failure;
   group and stream ready enable QUIC keep-alive.

Review validation and remaining runtime limitations are recorded below after the final checks.

Review validation (final source):
- Release build passes with local module/cache paths and
  `swift build -c release --disable-sandbox --cache-path .build/swiftpm-cache -debug-info-format none`.
  Log: `.build/review-build-final.log`; only the environment's user-cache access warnings remain.
- All 11 selected socket-free suites pass: door-policy 20,004 checks (including the exhaustive
  18,432-row QUIC/TCP table); quic-channels/bulk/path 1,753; compatibility 307; recovery-policy 581;
  encoder-mode 25; home-pacing 192; device-gate 58; origin 96; clientlink 89; policy 504;
  repo-rules 13/13. Log: `.build/review-final-checks.log`.
- Rebuilt source-only HEAD/current CLI parsing + Stats fixtures, without starting a host. `cmp`
  confirms identical 147-byte default stdout in `.build/step1-stdout/{base,new}/stdout`.
  TCP sends with no QUIC offer still delegate the original data/completion directly; TCP gate,
  path, close and pacing branches retain their existing behavior. Live startup/wire bytes were
  not measured. The three nil optional-field byte comparisons pass in compatibility.
- `git diff --check` passes. No commit, index write, listening port, running host or device test.
- Unverified: macOS 14 runtime and peer-migration callback/endpoint behavior; UDP/mTLS refusal timing;
  live listener cancellation/rebind/retry and port selection; Bonjour/MacInfo withdrawal; goodbyes
  reaching a device before timeout; quiet-session keep-alive, Direct Wireless races, bulk/video
  pacing and live revocation. The selected checks exercise pure policy, not Network.framework I/O.

### Step 1 live (2026-12-09): two faults only a real device showed

Android (quinn behind JNI, an emulator and then a Galaxy Tab) against `SillHost --synthetic
--remote=47456 --quic` on the software encoder, through a Docker relay carrying TCP and UDP.
- **A peer that grants no bidirectional stream never becomes ready here.** The Android client set
  `max_concurrent_bidi_streams(0)` (the host opens none). Network.framework's accepted
  `NWConnectionGroup` then stays `waiting(ENETDOWN)` for good: `group.extract` returns nil, the group's
  QUIC metadata is nil, so no host stream opens and the peer's certificate cannot be read; the session
  closed at the Door's deadline about 4 s in. Proven in the spike server by toggling that one setting
  (0: never ready; 1: ready). The client grants one; the host needed no change. A device must grant at
  least one bidirectional stream: part of the generation 1 contract.
- **The bulk bound ended every session with a real catalog.** 128 queued messages was under one catalog
  (167 app icons on the test Mac, all queued at once), so the host cancelled its own session during the
  first catalog. The bound is a backstop against a peer that stops reading, as TCP has none: 64 MiB and
  8,192 messages (`QUICSendPolicy`, `Tests/checks/quic-channels`).
- Then, on the emulator: QUIC ready in 20-60 ms, first frame 0.8-1.5 s (TCP the same), "over QUIC" in
  the host's line, `quic.clients 1`, input counted over the input stream, Automatic picking QUIC, and
  with UDP blackholed at the relay Automatic on TCP after 270 ms the first time and at once after.

### Step 2: generation-2 datagrams on the Mac (2026-12-10)

Wire authority: `~/Code/sill-quic-spikes/step2/step2-contract.md`, §§1–3 (over the design).
No third-party dependencies; all changes remain in this worktree, uncommitted.

- Added pure video header/packetizer/clock, GF(256) Cauchy Reed–Solomon encode and erasure decode,
  type-5/type-6 parsers and input sequencer. Generation 2 is negotiated as the lower supported
  generation. `ClientStats.videoLoss` is optional, additive, and selects the contract's parity.
- QUICSession negotiates datagrams for both generations, extracts the flow at group-ready, and
  also retains/reads datagram flows received through newConnectionHandler (identified solely by
  usableDatagramFrameSize). Datagram-flow failure does not tear down a generation-1 peer that
  never offered RFC 9221; a second ready datagram flow remains usable. Datagram flows consume
  no input/control stream quota. Unknown types
  and invalid datagrams are ignored; sequencing overflow/invalid stream sequence closes the session.
- Generation 2 opens the video channel but keeps it idle. Every keyframe unit contains current
  parameter sets before its frame; data packets precede block parity. Frame numbers advance before
  pacing/lock/image drops. Every datagram completion subtracts its bytes from pending bytes and,
  for a keyframe, its outstanding keyframe bytes (remote bookkeeping and HomePacing). Existing pacing chooses whether to send.
  Failed packetization/unavailable flow marks the client for a keyframe; oversize frames are counted.
- The encoder repeats parameter sets on every keyframe. Those repeats do not advance epoch:
  StreamCoordinator now passes the existing process-only encoder epoch with its PS callback;
  source/encoder restarts (including identical PS) or changed PS do advance it. A connection joining
  an active stream starts its own epoch at 1. Numeric exhaustion reconnects instead of wrapping IDs.
- Stream seq prefixes and copies pass through one pure sequencer; moves obey moveSeq/after. Applied
  records use the extracted original step-1 delivery function, including revocation, pointer/tick
  accounting and lock checks. Held records retain the first arrival's lock reading and apply the
  more restrictive reading at delivery. Arrival gaps match the first observation on each carrier;
  paired/applied timing entries are discarded, unmatched entries remain for exact late matching.
- Generation 2 waits for real keyframes after loss; completion never acknowledges a datagram as
  delivered for step 0's LTR policy. Kind 44 keeps its existing delivery path. TCP and generation-1
  stream framing/routing remain unchanged. Nonzero-only input/gap/video counters use the existing
  `[1s]` line. The QUIC listener's own line now names generation 2.
- New `Tests/checks/quic-datagrams` is automatically discovered by run-all.sh/list.sh and CI, as
  quic-channels was; its mutants enter the generated matrix when tracked. Updated the existing
  generation assertion and additive-field compatibility checks/mutation needles. Build/wire/layout
  docs describe the new files, counters and negotiation.

Contract interpretation:
- The independent 256-block limit is stricter than N<=65535: at most 25,600 data packets per frame.
- “New parameter sets” means an actual restart/changed format, not the repeated kind-0 message
  the current encoder emits on every ordinary keyframe. Encoder epoch plus resetForNewStream
  distinguishes a restart whose bytes are identical.
- The contract specifies wrapping for `sent` only. Epoch/frame exhaustion closes and reconnects;
  reliable input uses a wider internal `next` so UInt32 exhaustion cannot apply an old event twice.
- No discrepancy in the RS reference vector or its four field values was found.

Verification:
- Release build passes (final 62.36 s), with workspace-local `CLANG_MODULE_CACHE_PATH` and
  `SWIFTPM_MODULECACHE_OVERRIDE`, `--disable-sandbox --cache-path .build/swiftpm-cache
  -debug-info-format none`. The literal `swift build -c release` failed because its external
  module cache is sandbox-denied. Only known cache/probe warnings appeared, no new code warning.
  Logs: `.build/step2-build.log`, `.build/step2-build-final.log`.
- `quic-datagrams`: 20,424 assertions, 718 erasure patterns, 10,000 input events, zero failures;
  `in.misorder` zero, all events applied exactly once/in order. All 30 mutants compile and are
  caught. Added boundary cases for zero epoch/frame, the final legal block, sliced Data,
  overflow-safe RS bounds, and frame/epoch numbering. Logs: `.build/checks/quic-datagrams/run.log`
  and `.build/step2-mutants-final.log`.
- `Tests/checks/run-all.sh` completed all 103 checks: 89 pass, 14 fail on the same sandbox/system
  limitations recorded in steps 0/1. The full log is `.build/step2-all.log`; individual outputs
  are `.build/checks/<name>/run.log`. Specifically: asc (nested sandbox denied); audio-codec
  (AAC-ELD format unavailable); device-files/fence/message-reader (loopback listener denial,
  including device-files' timeout); file-hub/file-store (free-space/quarantine metadata);
  files (media UTTypes); home-model/home-records/protocol (P-256 key/identity creation, protocol
  trapping at its force-unwrapped key); installed-apps (package metadata); release-ios
  (process enumeration/timeout handling denied); test-host (Calculator signing identity unreadable).
  None of those implementation paths changed. Full-suite green is not claimed.
- Other relevant passes: quic-channels 1,754; compatibility 311; door-policy 20,004;
  recovery-policy 581; repo-rules 13/13; encoder-mode passes. HomePacing's later focused rerun
  passes 196/196 (the suite's earlier run had its original 192): four added assertions exercise
  partial keyframe completion and the follower hold cap. `.build/step2-home-pacing.log`.
- HEAD e425fd46 and working-tree non-QUIC Stats fixtures produce identical 147-byte stdout
  (`.build/step2-stdout/{base,new}/stdout`, compared with cmp). The separate QUIC Stats fixture
  confirms interval sums, maximum gap rather than sum, zero omission and reset
  (`.build/step2-quic-stats/stdout`). No live CLI stdout comparison is claimed.
- Loopback smoke could not start: even a probe bind to 127.0.0.1:0 returns EPERM in this sandbox
  (`.build/step2-smoke.log`). No SillHost was started, no hardware encoder was invoked, and no
  existing host/process was touched. No commit, push or staging was performed.

No generation-2 client exists yet. Android interoperability (including live extracted/incoming-flow
races), loss/reassembly timing, actual pacing, input latency and physical input remain end-to-end
validation. The pure check's reassembler proves byte/erasure recovery, not Android's frame deadline
or decode behavior; macOS 14/15/Intel runtime behavior also remains untested here.

### Rate control (step 2, section 6)

- `QUICRate.swift` implements the version-1 type-2 parser, wrapping-clock delay trend,
  adaptive overuse threshold, 500 ms received-rate window and bounded controller as pure
  values with supplied times. Duplicate/old report sequences are ignored; missing reports
  lose only their samples. Silence while sending halves the target once a second; active
  sends check that deadline so it does not depend on the housekeeping sweep's alignment.
- Each generation-2 connection retains two seconds of frame send metadata (first/last
  packet timestamps and packet count). The send loop stamps the header at handoff, after
  parity calculation. The stream uses the lowest connection target; TCP/generation 1 keep
  their existing pacing and LinkJudge. Additive increase uses ClientStats RTT, with a
  100 ms initial estimate until one is reported.
- Software and low-latency encoders update live AverageBitRate/DataRateLimits, subject to
  the 200 ms/5% rule and pixel-rate floor. Normal hardware goes straight to frame admission;
  live-rate encoders do so after two seconds below the floor. ExpectedFrameRate follows
  the admission steps, with two seconds of 1.5× current-fps headroom before each upward step
  (the next step must also fit the target).
  No rate-control action restarts the encoder. The last generation-2 departure restores
  the running pair's configured bitrate/fps. Stats exposes all six `rate.*` counters/gauges,
  omitted outside rate-controlled streaming; no new standalone CLI lines.
- Removed the diagnosis `dbg.*` counters and datagram backlog budget. Video expiration is
  500 ms; delta parity is R=1 at loss >=1%. All review findings 7a–7e were real and fixed:
  unavailable-flow/packetization keyframe requests use remoteKeyframeDue; clean datagram
  EOF ends that receive loop; send flows require >=1100 bytes and a ready flow wins the
  extraction race; unmatched input timing history is bounded (1,024 recent applied records
  plus the bounded held records, with at most one insertion of slack); reliable input EOF
  cancels the session so held records cannot persist forever.
- `Tests/checks/quic-rate/run.sh` is included by run-all.sh's existing directory discovery.
  It checks the exact 41-byte vector, malformed packets, delay/rate runs, wraps, report gaps,
  silence, bounds and actuator policy. The datagram check adds the exact 1% parity boundary
  and unmatched-input history checks. Encoder-check build inputs include the new pure policy.

Verification for section 6:
- Final release build passes with local module/cache paths, `--disable-sandbox --cache-path
  .build/swiftpm-cache -debug-info-format none` (36.53 s); only user-cache access warnings.
  The literal `swift build -c release` is denied access to the external module cache.
  Logs: `.build/rate-build-literal.log`, `.build/rate-build-final.log`.
- Pure rate check: 476 assertions pass. Datagram/input check: 20,429 assertions pass.
  Stand-in VideoToolbox rate wiring: 21 assertions pass, including live properties, actual
  frame admission/restoration and no rate-induced slow-state replacement. Logs:
  `.build/rate-focused-final.log`, `.build/rate-focused.log`, `.build/rate-actuator-check.log`.
- The broader encoder harness has three existing probe retention/count failures; the same
  three reproduce with HEAD's encoder and harness (108/111 pass in both). E7 without recycling
  and E8 LTR pass (12 and 23 checks). Logs: `.build/rate-encoder-check.log`,
  `.build/rate-encoder-baseline/run.log`. No hardware encoder or live host was opened.
- HEAD/current non-QUIC Stats fixtures have byte-identical 147-byte stdout (`cmp`), covering
  idle, active, counted and quiet ticks: `.build/rate-stdout/{base,new}/stdout`. Live CLI
  startup/device interoperability is not claimed. No commit, push or staging; the root contract
  remains untracked and unchanged.
- Full `Tests/checks/run-all.sh`: all 104 folders ran; 89 passed initially. The new README's
  missing catalog format was corrected and repo-rules now passes 13/13, giving 90 passing
  folders with 14 environment failures remaining: asc (nested sandbox); audio-codec (AAC-ELD
  format); device-files (200 s listener timeout); fence/message-reader (loopback listeners,
  plus fence's TLS identity); file-hub/file-store (free-space/download metadata); files
  (media UTTypes); home-model/home-records/protocol (key/identity creation); installed-apps
  (package metadata); release-ios (process enumeration/timeout checks); test-host (Calculator
  signing identity). These match the previously recorded environment limitations. Logs:
  `.build/rate-all.log`, `.build/rate-repo-rules.log`. All three QUIC suites pass in the full
  run (rate 476, datagrams 20,429, channels 1,754). `git diff --check` passes.
