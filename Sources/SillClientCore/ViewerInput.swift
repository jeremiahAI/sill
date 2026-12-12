import Foundation
#if canImport(StreamProtocol)
import StreamProtocol
#endif

/// Physical ANSI/ISO/JIS macOS virtual key codes, independent of the active text layout.
public enum MacHID {
    public static let table: [UInt16: UInt16] = [
        0:4,1:22,2:7,3:9,4:11,5:10,6:29,7:27,8:6,9:25,10:100,11:5,12:20,13:26,14:8,15:21,
        16:28,17:23,18:30,19:31,20:32,21:33,22:35,23:34,24:46,25:38,26:36,27:45,28:37,29:39,
        30:48,31:18,32:24,33:47,34:12,35:19,36:40,37:15,38:13,39:52,40:14,41:51,42:49,43:54,
        44:56,45:17,46:16,47:55,48:43,49:44,50:53,51:42,53:41,
        54:231,55:227,56:225,57:57,58:226,59:224,60:229,61:230,62:228,
        64:108,65:99,67:85,69:87,71:83,72:128,73:129,74:127,75:84,76:88,78:86,79:109,80:110,81:103,
        82:98,83:89,84:90,85:91,86:92,87:93,88:94,89:95,90:111,91:96,92:97,93:137,94:135,95:133,
        96:62,97:63,98:64,99:60,100:65,101:66,102:145,103:68,104:144,105:104,106:107,107:105,109:67,110:101,
        111:69,113:106,114:73,115:74,116:75,117:76,118:61,119:77,120:59,121:78,122:58,
        123:80,124:79,125:81,126:82,127:102
    ]
    public static func usage(_ keyCode: UInt16) -> UInt16? { table[keyCode] }
    public static func modifierBit(_ usage: UInt16) -> UInt64 {
        switch usage {
        case 0xE0,0xE4: return 1 << 18
        case 0xE1,0xE5: return 1 << 17
        case 0xE2,0xE6: return 1 << 19
        case 0xE3,0xE7: return 1 << 20
        case 57: return 1 << 16
        default: return 0
        }
    }
}

public enum ShortcutMap {
    public enum OS: String, CaseIterable { case macos, windows }
    public enum Mode: CaseIterable { case shortcuts, exact }
    public static func key(_ usage: UInt16, modifiers: UInt64, client: OS = .macos,
                           host: OS = .macos, mode: Mode) -> (usage: UInt16, modifiers: UInt64) {
        let modifiers = modifiers & 0x1F_0000
        guard client != host, mode == .shortcuts else { return (usage, modifiers) }
        var mapped = usage
        switch usage {
        case 0xE0: mapped = 0xE3
        case 0xE4: mapped = 0xE7
        case 0xE3: mapped = 0xE0
        case 0xE7: mapped = 0xE4
        default: break
        }
        let control: UInt64 = 1 << 18, gui: UInt64 = 1 << 20
        let flags = (modifiers & ~(control | gui)) | ((modifiers & control) << 2) | ((modifiers & gui) >> 2)
        return (mapped, flags)
    }
}

/// Tracks the usage actually sent, even if host settings change before key-up.
public struct ViewerKeys {
    private var held: [UInt16: UInt16] = [:]
    public init() {}
    public mutating func key(_ usage: UInt16, down: Bool, flags: UInt64,
                             host: ShortcutMap.OS, mode: ShortcutMap.Mode) -> [InputEvent] {
        let mapped = ShortcutMap.key(usage, modifiers: flags, host: host, mode: mode)
        if usage == 57 {
            return down ? [.key(hidUsage: 57, down: true, modifiers: mapped.modifiers),
                           .key(hidUsage: 57, down: false, modifiers: mapped.modifiers)] : []
        }
        if down {
            let sent = held[usage] ?? mapped.usage
            held[usage] = sent
            return [.key(hidUsage: sent, down: true, modifiers: mapped.modifiers)]
        }
        guard let sent = held.removeValue(forKey: usage) else { return [] }
        return [.key(hidUsage: sent, down: false, modifiers: mapped.modifiers)]
    }
    public mutating func flagsChanged(_ usage: UInt16, flags: UInt64,
                                      host: ShortcutMap.OS, mode: ShortcutMap.Mode) -> [InputEvent] {
        // NX_DEVICE* masks from IOKit/hidsystem/IOLLEvent.h, independent of AppKit.
        let masks: [UInt16: UInt64] = [0xE0: 0x1, 0xE1: 0x2, 0xE5: 0x4,
            0xE3: 0x8, 0xE7: 0x10, 0xE2: 0x20, 0xE6: 0x40, 0xE4: 0x2000]
        // Caps Lock changes represent toggles, not a key held on the remote host.
        if usage == 57 { return key(usage, down: true, flags: flags, host: host, mode: mode) }
        guard let mask = masks[usage] else { return [] }
        return key(usage, down: flags & mask != 0, flags: flags, host: host, mode: mode)
    }
    public mutating func release() -> [InputEvent] {
        let events = held.sorted { $0.key < $1.key }.map { InputEvent.key(hidUsage: $0.value, down: false, modifiers: 0) }
        held.removeAll()
        return events
    }
}

public enum ViewerGeometry {
    public static func rect(in bounds: CGRect, video: CGSize) -> CGRect {
        guard video.width > 0, video.height > 0, bounds.width > 0, bounds.height > 0 else { return .zero }
        let scale = min(bounds.width / video.width, bounds.height / video.height)
        let size = CGSize(width: video.width * scale, height: video.height * scale)
        return CGRect(x: bounds.midX-size.width/2, y: bounds.midY-size.height/2, width: size.width, height: size.height)
    }
    /// Coordinates use a top-left origin. Letterbox clicks are rejected; drags can clamp at an edge.
    public static func fraction(_ point: CGPoint, rect: CGRect, clamp: Bool = false) -> CGPoint? {
        guard rect.width > 0, rect.height > 0, clamp || rect.contains(point) else { return nil }
        return CGPoint(x: min(1,max(0,(point.x-rect.minX)/rect.width)), y: min(1,max(0,(point.y-rect.minY)/rect.height)))
    }
}

/// The Mac viewer's own zoom of the picture: a trackpad pinch in a stream window zooms that window's view
/// of the remote screen, from fit up to `maxScale`, about the point under the fingers, and two fingers pan
/// it while zoomed in. Nothing of it goes to the host; the viewport the host is told stays the window's.
/// Like the iOS app's Zoom Picture (StreamZoom), the default there. Every point is in the view's
/// coordinates (top-left origin); `fit` is `ViewerGeometry.rect`, the picture at 1×.
public struct ViewerZoom: Equatable, Sendable {
    public static let maxScale: CGFloat = 5
    public private(set) var scale: CGFloat = 1
    /// The picture's point (0…1 of its size) at the middle of the view.
    public private(set) var focus = CGPoint(x: 0.5, y: 0.5)
    public init() {}
    public var zoomed: Bool { scale > 1 }

    /// Where the picture is drawn: `fit` scaled up, never leaving a gap on an axis it covers, and
    /// centred on an axis it does not yet fill.
    public func rect(fit: CGRect, bounds: CGRect) -> CGRect {
        guard fit.width > 0, fit.height > 0 else { return fit }
        let size = CGSize(width: fit.width * scale, height: fit.height * scale)
        return CGRect(x: Self.origin(size.width, focus.x, bounds.minX, bounds.width),
                      y: Self.origin(size.height, focus.y, bounds.minY, bounds.height), width: size.width, height: size.height)
    }
    /// A pinch of `magnification` (NSEvent's: 0.1 is 10% larger) with the fingers at `point`: the
    /// picture's point under them stays under them, unless an edge stops it.
    public mutating func magnify(by magnification: CGFloat, at point: CGPoint, fit: CGRect, bounds: CGRect) {
        zoom(to: scale * (1 + magnification), at: point, fit: fit, bounds: bounds)
    }
    public mutating func zoom(to target: CGFloat, at point: CGPoint, fit: CGRect, bounds: CGRect) {
        let old = rect(fit: fit, bounds: bounds)
        guard old.width > 0, old.height > 0, target.isFinite else { return }
        let under = CGPoint(x: (point.x - old.minX) / old.width, y: (point.y - old.minY) / old.height)
        scale = min(Self.maxScale, max(1, target))
        let size = CGSize(width: fit.width * scale, height: fit.height * scale)
        focus = CGPoint(x: (bounds.midX - (point.x - under.x * size.width)) / size.width,
                        y: (bounds.midY - (point.y - under.y * size.height)) / size.height)
        settle(fit: fit, bounds: bounds)
    }
    /// Two fingers moving by `dx`, `dy` points (NSEvent's scrolling deltas): the picture follows them.
    public mutating func pan(dx: CGFloat, dy: CGFloat, fit: CGRect, bounds: CGRect) {
        let old = rect(fit: fit, bounds: bounds)
        guard old.width > 0, old.height > 0 else { return }
        focus = CGPoint(x: (bounds.midX - (old.minX + dx)) / old.width, y: (bounds.midY - (old.minY + dy)) / old.height)
        settle(fit: fit, bounds: bounds)
    }
    /// A two-finger double tap: back to fit when zoomed in, else 2× about `point`.
    public mutating func toggle(at point: CGPoint, fit: CGRect, bounds: CGRect) {
        if zoomed { reset() } else { zoom(to: 2, at: point, fit: fit, bounds: bounds) }
    }
    public mutating func reset() { scale = 1; focus = CGPoint(x: 0.5, y: 0.5) }

    // MARK: Following the pointer while zoomed in (Jeremiah, 2026-12-12: "the screen should follow the
    // cursor if zoomed in. Just the way remote desktop does"). Two ways, both smooth: this Mac's mouse
    // near an edge of the view pushes the view that way, faster the deeper it goes into the edge
    // band; and the host's own pointer (its mouse, or an app moving it) leaving the view's inner area
    // eases the view after it until it is back inside. Two-finger scrolling pans as before.

    /// How wide the edge band is in a view of `bounds`: 48 points, or a sixth of a small view's side.
    public static func margin(in bounds: CGRect) -> CGSize {
        CGSize(width: min(48, bounds.width / 6), height: min(48, bounds.height / 6))
    }
    /// Points a second the view pans with the mouse at the very edge.
    public static let edgeSpeed: CGFloat = 900
    /// The pan a second this Mac's mouse at `point` asks for: nothing outside the edge band or at fit,
    /// up to `edgeSpeed` at the edge itself, toward the edge (the picture moves away from it).
    public func edgeVelocity(at point: CGPoint, fit: CGRect, bounds: CGRect) -> CGVector {
        guard zoomed, bounds.contains(point) else { return .zero }
        let m = Self.margin(in: bounds)
        func axis(_ p: CGFloat, _ lo: CGFloat, _ hi: CGFloat, _ band: CGFloat) -> CGFloat {
            guard band > 0 else { return 0 }
            if p < lo + band { return Self.edgeSpeed * (1 - (p - lo) / band) }
            if p > hi - band { return -Self.edgeSpeed * (1 - (hi - p) / band) }
            return 0
        }
        let v = CGVector(dx: axis(point.x, bounds.minX, bounds.maxX, m.width), dy: axis(point.y, bounds.minY, bounds.maxY, m.height))
        // Nothing left to show past that edge: no pan, so the caller can stop its timer.
        let r = rect(fit: fit, bounds: bounds)
        return CGVector(dx: (v.dx > 0 && r.minX >= bounds.minX) || (v.dx < 0 && r.maxX <= bounds.maxX) ? 0 : v.dx,
                        dy: (v.dy > 0 && r.minY >= bounds.minY) || (v.dy < 0 && r.maxY <= bounds.maxY) ? 0 : v.dy)
    }
    /// The pan that brings the picture's point `fraction` (the host's pointer) back inside the view
    /// less its edge band, the least that does; zero when it is inside already, at fit, or when the
    /// picture has no more to show that way.
    public func followOffset(for fraction: CGPoint, fit: CGRect, bounds: CGRect) -> CGVector {
        guard zoomed else { return .zero }
        let r = rect(fit: fit, bounds: bounds)
        let q = CGPoint(x: r.minX + fraction.x * r.width, y: r.minY + fraction.y * r.height)
        let m = Self.margin(in: bounds), inner = bounds.insetBy(dx: m.width, dy: m.height)
        func axis(_ q: CGFloat, _ lo: CGFloat, _ hi: CGFloat) -> CGFloat { q < lo ? lo - q : q > hi ? hi - q : 0 }
        var wanted = CGVector(dx: axis(q.x, inner.minX, inner.maxX), dy: axis(q.y, inner.minY, inner.maxY))
        // As far as the picture's edges allow.
        wanted.dx = min(bounds.minX - r.minX, max(bounds.maxX - r.maxX, wanted.dx))
        wanted.dy = min(bounds.minY - r.minY, max(bounds.maxY - r.maxY, wanted.dy))
        return CGVector(dx: abs(wanted.dx) < 0.5 ? 0 : wanted.dx, dy: abs(wanted.dy) < 0.5 ? 0 : wanted.dy)
    }
    /// How much of a follow offset to take in a frame of `dt` seconds: an ease-out of about 0.1 s,
    /// so the view glides after the pointer rather than jumping.
    public static func easedStep(_ offset: CGVector, dt: CGFloat) -> CGVector {
        let k = 1 - exp(-max(0, dt) / 0.1)
        return CGVector(dx: offset.dx * k, dy: offset.dy * k)
    }

    /// Keeps `focus` where the clamped rect puts it, so a pan past an edge is not stored to undo later.
    private mutating func settle(fit: CGRect, bounds: CGRect) {
        let r = rect(fit: fit, bounds: bounds)
        focus = CGPoint(x: (bounds.midX - r.minX) / r.width, y: (bounds.midY - r.minY) / r.height)
    }
    private static func origin(_ size: CGFloat, _ focus: CGFloat, _ min: CGFloat, _ extent: CGFloat) -> CGFloat {
        guard size > extent else { return min + (extent - size) / 2 }
        return Swift.min(min, Swift.max(min + extent - size, min + extent / 2 - focus * size))
    }
}

public enum ViewerScroll {
    public static func delta(dx: Double, dy: Double, precise: Bool, size: CGSize) -> CGPoint? {
        guard size.width > 0, size.height > 0, dx != 0 || dy != 0 else { return nil }
        let step = precise ? 1.0 : 20.0
        let factor = ScrollDirection.factor(precise ? .trackpad : .wheel, reversed: false)
        return CGPoint(x: dx * step / size.width * factor, y: dy * step / size.height * factor)
    }

    // NSEvent.Phase raw values, kept pure so the phase policy can be tested without AppKit.
    public static func boundaries(phase: UInt, momentum: UInt) -> [ScrollPhase] {
        var result: [ScrollPhase] = []
        if phase & 1 != 0 { result.append(.began) }
        if phase & (8 | 16) != 0 { result.append(.ended) }
        if momentum & 1 != 0 { result.append(.momentumBegan) }
        if momentum & (8 | 16) != 0 { result.append(.momentumEnded) }
        return result
    }
}
