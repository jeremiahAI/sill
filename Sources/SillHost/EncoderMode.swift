import Foundation

/// Pure link-loss policy. The network queue owns it; time is monotonic seconds.
package struct EncoderMode {
    package enum Setting: String, Sendable { case auto, normal, lowLatency = "low-latency" }
    package enum Mode: String, Sendable { case normal, lowLatency = "low-latency" }
    package let setting: Setting
    package let available: Bool
    package private(set) var mode: Mode
    private var losses: [TimeInterval] = []
    private var lastLoss: TimeInterval?
    private var lastSwitch: TimeInterval?
    private var overuseSince: TimeInterval?
    /// Why the last transition to low latency happened (for the host's line).
    package private(set) var enteredByOveruse = false

    package init(setting: Setting = .auto, available: Bool) {
        self.setting = setting
        self.available = available
        mode = available && setting == .lowLatency ? .lowLatency : .normal
    }

    /// Returns a new mode only on a transition. Forced settings never transition. `overuse`, the
    /// rate estimator's state (step3-contract.md §5), is nil when this call has no news of it.
    package mutating func update(now: TimeInterval, loss: Bool = false, overuse: Bool? = nil) -> Mode? {
        if let overuse { overuseSince = overuse ? (overuseSince ?? now) : nil }
        guard available, setting == .auto else { return nil }
        if loss {
            lastLoss = now
            losses = losses.filter { now - $0 <= 10 }
            losses.append(now)
            // Only two events matter; a busy broken link must not grow this array.
            if losses.count > 2 { losses.removeFirst(losses.count - 2) }
        }
        guard lastSwitch.map({ now - $0 >= 30 }) ?? true else { return nil }
        let next: Mode
        switch mode {
        case .normal:
            let byLoss = loss && losses.count == 2 && now - losses[0] <= 10
            let byOveruse = overuseSince.map { now - $0 >= 2 } ?? false
            guard byLoss || byOveruse else { return nil }
            enteredByOveruse = !byLoss
            next = .lowLatency
        case .lowLatency:
            // Leaving needs 60 s with no loss event since the later of the last loss and the entry,
            // and the estimator out of overuse.
            let quietSince = max(lastLoss ?? -.infinity, lastSwitch ?? -.infinity)
            guard quietSince > -.infinity, now - quietSince >= 60, overuseSince == nil else { return nil }
            next = .normal
            losses = []
        }
        mode = next
        lastSwitch = now
        return next
    }

    /// The session could not follow a transition `update` returned (no encoder, one being
    /// replaced). The mode goes back; the spacing since the attempt still holds.
    package mutating func notSwitched(from attempted: Mode) {
        guard setting == .auto, mode == attempted else { return }
        mode = attempted == .lowLatency ? .normal : .lowLatency
    }
}
