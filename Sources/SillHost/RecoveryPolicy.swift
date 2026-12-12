import Foundation

/// In-process information only; TCP's frame message stays byte-for-byte the same.
enum RecoveryPolicy {
    struct Frame {
        let epoch: UUID
        let mode: EncoderMode.Mode
        let token: Int64?
        let recovery: Bool
        /// The LTR token this encode passed in `AcknowledgedLTRTokens` (gen 3: what a recovery
        /// frame's `ref` may name is what VideoToolbox had been told, not what the host has chosen since).
        var acknowledged: Int64? = nil
        /// What this encode asked for: a forced keyframe, or a refresh (which comes out as a
        /// keyframe when nothing is acknowledged). A keyframe that asked for neither is the
        /// encoder's own periodic one.
        var forced = false
        var refreshAsked = false
    }

    /// Why a keyframe after a stream's first went out (step3-contract.md §5's `rec.key*`).
    enum KeyReason: String { case nack = "rec.keyNack", periodic = "rec.keyPeriodic", asked = "rec.keyAsked" }

    static func keyReason(_ frame: Frame?, nackAsked: Bool, sinceAsked: TimeInterval) -> KeyReason {
        guard let frame else { return nackAsked ? .nack : sinceAsked > 1 ? .periodic : .asked }
        if frame.refreshAsked || (frame.forced && nackAsked) { return .nack }
        return frame.forced ? .asked : .periodic
    }

    /// Include even evicted-but-connected, not-ready and image-busy clients in `audience`.
    /// A partial broadcast must never teach VT a reference a connected decoder missed.
    static func acknowledgedToken(_ token: Int64?, audience: Set<ObjectIdentifier>, sent: Set<ObjectIdentifier>) -> Int64? {
        guard !audience.isEmpty, audience.isSubset(of: sent) else { return nil }
        return token
    }

    static func accepts(isKeyframe: Bool, recovery: Bool, lowLatency: Bool,
                        lostDelta: Bool, awaitingFirstKeyframe: Bool) -> Bool {
        isKeyframe || (recovery && lowLatency && lostDelta && !awaitingFirstKeyframe)
    }

    static func wantsRefresh(lowLatency: Bool, lostDelta: Bool, awaitingFirstKeyframe: Bool) -> Bool {
        lowLatency && lostDelta && !awaitingFirstKeyframe
    }
}
