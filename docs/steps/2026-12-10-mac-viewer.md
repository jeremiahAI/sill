# Mac viewer design pass (2026-12-10, branch mac-viewer)

Continues the unified host/viewer at 6af8cb74. The input and decoder fixes from
6fd67f11 and 6b30268b are unchanged.

- The viewer window is Connect, with a 640×460 default and 520×380 minimum.
  Both viewer hosting views disable ideal-size window resizing; restored frames
  are clamped to their minimum. Connect uses the new SillConnectWindow frame key.
- Adaptive AppKit colors follow the iOS palette. Connect has a header action,
  whole-button device tiles with platform bands, hover/focus outlines, and an
  empty state. Settings' Devices tab and the existing ⌘K menu wiring are unchanged.
- The address sheet is 420 pt including its padding. Its pure addressAction
  decision permits an empty code, validates supplied codes, and preserves links.
  Codeless connections call SillClient.connect(address:); pairing requests keep
  or reopen the sheet with the code focused and the first-time pairing explanation.
  An in-flight connection disables submission and has a cancellable timeout.
- FoundMac, SillClient.Host and SavedMac expose no platform metadata. The viewer
  continues using the existing platform cache for saved and nearby identities;
  tolerant platform matching handles case, OS versions and device-family names.
  No wire or client-core changes were needed.
- Stream windows force dark appearance. Connecting and ended states follow the
  requested type hierarchy; Cancel closes through the existing disconnect delegate.
  The existing floating toolbar is centered beneath the title bar, with 28 pt
  icon hit areas and its existing auto-hide, hover and Reduce Motion behavior.

- GUI pass (dev bundle me.saffer.sill.viewer.dev, synthetic host on 127.0.0.1) found and fixed:
  the add sheet's client and the session handed to the stream window were different objects, so
  an address connection streamed into a window that sat on "Connecting…"; the sheet now uses
  `sheet(item:)` with the one session. Reconnect on an address connection redials the address
  instead of reopening the sheet; the window title falls back to the typed address; the ended
  line reads "Disconnected from <name>." instead of the idle search line; the Keys picker hides
  its label (it wrapped as "Ke ys"); Disconnect has its accessibility label; the code footnote
  names what the other computer actually shows.

## Verification

- Release build passed using writable caches and the documented SwiftPM flags
  `--disable-sandbox --build-system native`. The default build system was blocked
  by filesystem sandbox restrictions during debug-symbol generation. No new viewer
  compiler warnings; SwiftPM reports inaccessible user caches and the native build
  system's deprecation.
- `swift test` with the same flags passed: 18 XCTest tests and 8 Swift Testing tests,
  including address routing, platform symbols, input handling and decoder recovery.
- All 12 permitted pure-check suites passed (316,069 checks, 314 seconds): menus,
  menu-state, settings-window, settings-pane, darken, keychain, pairing-address,
  pairing-sharing, permission-rows, privacy, update-policy and update-install.
  This covers the four requested suites and every additional README mentioning
  SillMenuBar or SillViewerKit except test-host below. `git diff --check` passed.
- `test-host` was not run: its reader fixtures sign and launch binaries using the
  bundle identifier explicitly prohibited for this task. No app, host, simulator,
  GUI test, commit or push was run. Visual/light-mode/focus/window restoration and
  live pairing verification remain the user's manual GUI pass.
- After the GUI fixes: `swift test` 19 XCTest + 8 Swift Testing pass; the 12 suites above pass
  again (163 s). GUI checked by computer-use against the synthetic host: window size, sheet fit,
  optional code (codeless connect), 1–11 digit error, stream with toolbar and rtt chip, disconnect,
  ended state.
