import Foundation

/// In-process information only; TCP's frame message stays byte-for-byte the same.
enum RecoveryPolicy {
    struct Frame {
        let epoch: UUID
        let mode: EncoderMode.Mode
        let token: Int64?
        let recovery: Bool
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
