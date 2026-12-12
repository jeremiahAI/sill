import Foundation

/// Generation 3's per-connection recovery state (step3-contract.md §5): the device's decoded set,
/// nacks as loss events, retries, the ack timeout and frames the host skipped. Pure; the network
/// queue owns it. Frame numbers are this connection's own (`QUICVideoClock`); `encoded` is the
/// host's count of encoded frames, which every connection shares.
struct QUICRecovery {
    enum Event: Equatable { case nack, skip, retry, ackTimeout }
    /// The device reports every 50 ms (step 2 §6.1): a decoded frame can be that late to be told,
    /// so the ack timeout waits that much beyond the contract's 2 intervals + 1.5 rtt.
    static let reportCadence = 0.05
    private struct Sent { let frame: UInt32; let encoded: Int; let at: Double }
    private(set) var epoch: UInt16 = 0
    private var sent: [Sent] = []
    /// The last frames sent, whatever their age: a recovery frame's `ref` may name an acknowledged
    /// frame older than 2 s (a still window), and the device remembers its last 64 decoded frames.
    private var numbers: [(frame: UInt32, encoded: Int)] = []
    static let remembered = 64
    private var decodedEpoch: UInt16 = 0
    private(set) var decoded: UInt32 = 0
    private var decodedBitmap: UInt32 = 0
    private var decodedMovedAt: Double?
    /// The newest frame already handled as a loss (a nack, a skip or an ack timeout), this epoch.
    private(set) var handled: UInt32?
    /// The nack the device still reports (`nil` once it reports none).
    private(set) var outstanding: UInt32?
    private var askedAt: Double?
    private var recoverySentAt: Double?
    /// Set by a loss event until a recovery frame or keyframe reaches this connection; when the
    /// loss event happened (the host's `rec.nackToSendMs`).
    private(set) var owedSince: Double?

    /// A frame handed to this connection (`recovery`: a recovery frame or keyframe).
    mutating func sent(epoch: UInt16, frame: UInt32, encoded: Int, at now: Double, recovery: Bool) -> Double? {
        newEpoch(epoch)
        sent.append(Sent(frame: frame, encoded: encoded, at: now))
        sent.removeAll { now - $0.at > 2 }
        numbers.append((frame, encoded))
        if numbers.count > Self.remembered { numbers.removeFirst(numbers.count - Self.remembered) }
        guard recovery else { return nil }
        recoverySentAt = now
        defer { owedSince = nil }
        return owedSince.map { now - $0 }
    }

    private mutating func newEpoch(_ e: UInt16) {
        guard e != epoch else { return }
        epoch = e; sent = []; numbers = []; handled = nil; outstanding = nil; askedAt = nil; recoverySentAt = nil
        decoded = 0; decodedBitmap = 0; decodedMovedAt = nil
    }

    /// This connection's number for an encoded frame it was sent (its last `remembered` frames).
    func frame(forEncoded encoded: Int) -> UInt32? { numbers.last { $0.encoded == encoded }?.frame }

    /// The device handed this connection's `frame` (current epoch) to its decoder.
    func confirms(frame: UInt32) -> Bool {
        guard decodedEpoch == epoch, decoded > 0, frame > 0, frame <= decoded, decoded - frame < 32 else { return false }
        return decodedBitmap & (1 << (decoded - frame)) != 0
    }

    /// The retry waits rtt + 2 frame intervals; the ack timeout 2 intervals + 1.5 rtt + the report cadence.
    mutating func report(_ r: QUICFeedback, now: Double, rtt: Double, interval: Double) -> Event? {
        guard r.version >= 2, r.epoch == epoch else { return nil }
        if decodedEpoch != r.epoch || r.decoded > decoded { decodedMovedAt = now }
        decodedEpoch = r.epoch; decoded = max(decoded, r.decoded)
        if r.decoded == decoded { decodedBitmap = r.decodedBitmap }
        if r.nack != .max {
            outstanding = r.nack
            if handled.map({ r.nack > $0 }) ?? true { return loss(r.nack, now: now, as: .nack) }
            let anchor = max(askedAt ?? -.infinity, recoverySentAt ?? -.infinity)
            if now - anchor >= rtt + 2 * interval { askedAt = now; recoverySentAt = nil; return .retry }
            return nil
        }
        outstanding = nil
        // Frames went out, yet the newest decoded frame has not moved: the oldest of them is lost.
        let wait = 2 * interval + 1.5 * rtt + Self.reportCadence
        guard let oldest = sent.first(where: { $0.frame > decoded }),
              now - max(oldest.at, decodedMovedAt ?? oldest.at) >= wait else { return nil }
        if handled.map({ oldest.frame > $0 }) ?? true { return loss(oldest.frame, now: now, as: .ackTimeout) }
        // Already handled, and still not decoded: the recovery frame (or the request) was lost too,
        // and on a still window nothing else would ask again. Retry as a nack would.
        let anchor = max(askedAt ?? -.infinity, recoverySentAt ?? -.infinity)
        if now - anchor >= wait { askedAt = now; recoverySentAt = nil; return .retry }
        return nil
    }

    /// An encoded frame this connection did not get: a loss at once, one per spell until it is
    /// sent a recovery frame or keyframe.
    mutating func skipped(epoch: UInt16, frame: UInt32, now: Double) -> Event? {
        newEpoch(epoch)
        guard owedSince == nil, handled.map({ frame > $0 }) ?? true else { handled = max(handled ?? 0, frame); return nil }
        return loss(frame, now: now, as: .skip)
    }

    private mutating func loss(_ frame: UInt32, now: Double, as event: Event) -> Event {
        handled = max(handled ?? 0, frame)
        askedAt = now
        if owedSince == nil { owedSince = now }
        return event
    }

    /// Who confirms an encoded frame: a gen-3 connection by its decoded set, a TCP one by having
    /// been handed it whole, a gen-1 or gen-2 QUIC one never.
    enum Voter { case decoded(QUICRecovery), handedOver(Set<Int>), never }

    /// How a client of the audience votes (step3-contract.md §5): a gen-3 one by its decoded set, a
    /// TCP one by frames handed over whole, and any other QUIC one (generation 1 or 2) never.
    static func voter(_ recovery: QUICRecovery, generation3: Bool, overQUIC: Bool, handedOver: () -> Set<Int>) -> Voter {
        if generation3 { return .decoded(recovery) }
        return overQUIC ? .never : .handedOver(handedOver())
    }

    /// The newest candidate (newest first) every member of the audience confirms.
    static func acknowledged(candidates: [Int], audience: [Voter]) -> Int? {
        guard !audience.isEmpty else { return nil }
        return candidates.first { e in
            audience.allSatisfy {
                switch $0 {
                case .decoded(let r): return r.frame(forEncoded: e).map(r.confirms) ?? false
                case .handedOver(let set): return set.contains(e)
                case .never: return false
                }
            }
        }
    }
}
