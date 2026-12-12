**Pinch zooms the Mac viewer's stream window (2026-12-12, branch `mac-viewer-pinch-zoom` from the fork's main at de245f0).**

Jeremiah asked: "pinching and zooming in the trackpad should pinch and zoom the window right?" Before
this, a trackpad pinch in a stream window did nothing: `StreamView` had no `magnify(with:)`, so AppKit
dropped it. It was neither zoomed locally nor sent to the host.

What it does now, like Screen Sharing and the iOS app's Zoom Picture (`PinchRouting`, the default there):
- A pinch zooms that window's own view of the remote screen, from fit up to 5× (`ViewerZoom.maxScale`,
  the iOS app's limit), about the point under the fingers. Nothing goes to the host, and the viewport
  the host is told stays the window's size, so the host never re-renders for a zoom.
- While zoomed in, two-finger scrolling (and a wheel) pans the picture instead of scrolling the host.
  A stroke is decided as it begins: one begun at fit scrolls the host to its end, momentum included,
  and a pan's momentum keeps panning. A pinch that starts during a host scroll ends that scroll first
  (`.scrollGesture(.ended)`) and drops the rest of its stroke, so the host never gets a scroll and a
  zoom at once.
- A two-finger double tap (smart zoom) goes back to fit, or from fit to 2× about the fingers. View >
  Zoom In, Zoom Out and Zoom to Fit do the same from the menu. They have no key equivalents: ⌘+, ⌘-
  and ⌘0 belong to the remote screen.
- Clicks, drags and the remote pointer map through the zoomed rect (`pictureRect`), so they land on
  the remote pixel drawn under them at every zoom. Letterbox clicks are still refused while the
  picture doesn't fill an axis. The cursor rect is the visible part of the picture.

- While zoomed in, the view follows the pointer, the way Chrome Remote Desktop does (Jeremiah, the same
  day: "the screen should follow the cursor if zoomed in. Just the way remote desktop does"). This
  Mac's mouse in the 48-point band at an edge pushes the view that way, faster the deeper in, up to
  900 points a second, and moves the host's pointer with the picture under it, so a drag can reach
  past the view. The host's own pointer (`onPointer`, only when the host or an app moved it, never
  this Mac's echo) leaving the view's inner area makes the view glide after it, an ease-out of about
  0.1 s, until it is back inside. Both stop at the picture's edges. A 60 Hz timer runs only while one
  of them is moving the view.

Code: `ViewerZoom` (pure, `Sources/SillClientCore/ViewerInput.swift`, next to `ViewerGeometry`),
`StreamView` (magnify, smartMagnify, scroll routing, layout), `ViewerWindows` and the Sill.app
View menu. Tests: five in `Tests/ViewerInputTests.swift` (the pixel under the fingers stays put,
click mapping at 2×, scale and pan clamps, toggle, an unfilled axis stays centred, the edge push and its stop, the glide after the host's pointer).

Verified: `swift build -c release`; `swift test` (25 tests); `Tests/checks/run-all.sh`.

Not in this change: the Windows viewer (jeremiahAI/sill-windows). Its precision-touchpad pinch
arrives as `WM_MOUSEWHEEL` with `MK_CONTROL`, and `crates/sill-viewer/src/gui/mod.rs` forwards every
wheel as a host scroll, so a pinch there scrolls the remote screen. It needs the same local zoom,
built only if Jeremiah says so.
