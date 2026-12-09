# Sill Viewer for macOS

Build on macOS 14 or later with Xcode selected:

```sh
swift build -c release
swift test
Scripts/make-viewer-app.sh
open '.build/Sill Viewer.app'
```

The bundle has its own identity, `me.saffer.sill.viewer.dev`, and is signed with
`SILL_SIGN_IDENTITY`, the first Apple Development identity, or an ad-hoc signature.
The bundler never installs or launches the app. In restricted build environments,
set `CLANG_MODULE_CACHE_PATH` and `SWIFTPM_MODULECACHE_OVERRIDE` to a writable
folder and use `--disable-sandbox --build-system native` with SwiftPM. Xcode's
build backend may otherwise fail creating dSYMs in a sandbox.

Nearby hosts use `_sill._tcp`; saved hosts retain the core's pinned connection and
pairing behavior. Select a host or choose **Connect to address…**. Paste a `sill:`
link or enter the host's address and 12-digit pairing code. Addresses with an
explicit non-7455 port use the home/plain door (including synthetic hosts); port
7455 uses TLS. Hosts discovered through Bonjour use their advertised door policy.
The app reads an existing local host identity and recognition key without creating
one or prompting, to hide its own host. `--allow-self` or `defaults write
me.saffer.sill.viewer.dev AllowSelf -bool YES` permits self-connections. A host key
in an inaccessible keychain cannot be recognized locally until access is available.

Use the Source menu for Desktop, an open window, or Next display. Input is mapped
to the drawn frame, excluding letterboxes. Mac hosts receive the physical keys;
Windows hosts default to Mac shortcuts (Command becomes Control, Control becomes
GUI). **Exact keys** preserves physical modifiers. Both modes advertise
`platform: "macos", keys: "exact"`; the host never applies an additional alias.
The viewer never advertises or sets `textFocus`.

**Capture keyboard** requests Accessibility access. While its stream window is key,
a session event tap captures system shortcuts. Press Control and Option together
to release capture. Without permission, a banner explains that only local events
are captured. Input methods and emoji use the macOS text input client. Audio uses
the core's SillAudio/AVAudioEngine playout.

## Headless testing

No windows are created by the test entry point. Start a host separately, then run:

```sh
.build/release/SillViewer test --host 127.0.0.1:PORT --source desktop \
  --frames 60 --seconds 20 --png /tmp/sill-last.png --allow-self
.build/release/SillViewer test --host host.example:7455 --code '0000 0000 0000' \
  --source window:123 --frames 120 --script /tmp/input.json --seconds 30
```

An input script is a JSON array. Each `delay` is seconds after the preceding event
(or after connection for the first); each `event` is an exact InputEvent wire JSON
value. Script keys are already mapped: the test mode sends them as written.

```json
[
  {"delay": 0.5, "event": {"pointer": {"_0": "move", "x": 0.5, "y": 0.5}}},
  {"delay": 0.1, "event": {"key": {"hidUsage": 6, "down": true, "modifiers": 1048576}}},
  {"delay": 0.1, "event": {"key": {"hidUsage": 6, "down": false, "modifiers": 0}}}
]
```

The test selects its source after connection, uses VTDecompressionSession, and
succeeds only after at least the requested frame count and a receipt ping following
the complete script.
`--seconds` is an overall deadline including pairing. It writes the last decoded
image when `--png` is supplied. Standard output contains one summary line:
`connected_ms`, `first_frame_ms`, `frames`, `fps`, `decode_ms_p50`,
`decode_ms_p95`, `rtt_ms` (a receipt ping after the script), and application wire `bytes`.
Diagnostics go to standard error. Failure exits 1, success exits 0.

## Transport contract

TCP is the only current transport. Logical lanes route by message kind:
control (all others), input (8, 26–28), video (0, 1, 44), audio (43), bulk (2–5).
Ordering is guaranteed only within a lane. Future QUIC generation 2 datagrams may
lose whole video/audio messages. The decoder waits for a keyframe after decode
trouble and requests kind 44 with the core's retry/backoff policy; source selection
is never used as recovery. Audio uses the existing loss-aware playout model.
