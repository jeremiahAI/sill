import Foundation
var checks = 0, failures = 0
func check(_ ok: Bool, _ what: String) { checks += 1; if !ok { failures += 1; print("FAIL: \(what)") } }
func report(_ seq: UInt16 = 1, epoch: UInt16 = 1, nack: UInt32 = .max, decoded: UInt32, bitmap: UInt32 = .max, version: UInt8 = 2) -> QUICFeedback {
    QUICFeedback(seq: seq, epoch: epoch, highest: decoded, completed: decoded, bitmap: .max, nack: nack, lossPermille: 0,
                 entries: [], version: version, decoded: decoded, decodedBitmap: bitmap)
}
let rtt = 0.1, iv = 1.0 / 60
// Decoded set and the encoded ↔ frame map.
var a = QUICRecovery()
for f in 1...10 { _ = a.sent(epoch: 1, frame: UInt32(f), encoded: 100 + f, at: Double(f) * iv, recovery: f == 1) }
check(a.frame(forEncoded: 105) == 5 && a.frame(forEncoded: 99) == nil, "frame for encoded")
check(a.report(report(decoded: 8, bitmap: 0b1011), now: 0.2, rtt: rtt, interval: iv) == nil, "a report without nack")
check([8, 7, 6, 5, 9].map(a.confirms) == [true, true, false, true, false], "decoded set from the bitmap")
check(a.report(report(decoded: 8, version: 1), now: 0.21, rtt: rtt, interval: iv) == nil, "version 1 carries nothing")
// The ack across an audience.
var b = QUICRecovery()
for f in 1...10 { _ = b.sent(epoch: 4, frame: UInt32(f + 20), encoded: 100 + f, at: Double(f) * iv, recovery: false) }
_ = b.report(report(epoch: 4, decoded: 26), now: 0.2, rtt: rtt, interval: iv)
let candidates = Array((101...110).reversed())
check(QUICRecovery.acknowledged(candidates: candidates, audience: [.decoded(a)]) == 108, "one gen-3 client: its newest decoded")
check(QUICRecovery.acknowledged(candidates: candidates, audience: [.decoded(a), .decoded(b)]) == 105, "two gen-3 clients: the newest both decoded")
check(QUICRecovery.acknowledged(candidates: candidates, audience: [.decoded(a), .handedOver([101, 102, 103, 104, 105, 106])]) == 105, "a TCP client by frames handed over")
check(QUICRecovery.acknowledged(candidates: candidates, audience: [.decoded(a), .never]) == nil, "a gen-2 client blocks every ack")
check(QUICRecovery.acknowledged(candidates: candidates, audience: []) == nil, "no audience, no ack")
// Who votes how: a gen-1 QUIC client (video on its reliable stream) never, as a gen-2 one.
func votes(_ v: QUICRecovery.Voter) -> String { switch v { case .decoded: return "decoded"; case .handedOver: return "handedOver"; case .never: return "never" } }
check(votes(QUICRecovery.voter(a, generation3: true, overQUIC: true) { [] }) == "decoded", "gen 3 votes by its decoded set")
check(votes(QUICRecovery.voter(a, generation3: false, overQUIC: true) { [] }) == "never", "gen 1 or 2 over QUIC never")
check(votes(QUICRecovery.voter(a, generation3: false, overQUIC: false) { [] }) == "handedOver", "TCP by frames handed over")
check(QUICRecovery.acknowledged(candidates: candidates, audience: [.decoded(a), QUICRecovery.voter(b, generation3: false, overQUIC: true) { Set(candidates) }]) == nil,
      "a gen-1 QUIC client beside a gen-3 one blocks every ack")
check(QUICRecovery.acknowledged(candidates: [], audience: [.decoded(a)]) == nil, "no candidates")
// Nacks: a loss event once per frame, newer ones again, retries after rtt + 2 intervals.
var n = QUICRecovery()
for f in 1...20 { _ = n.sent(epoch: 1, frame: UInt32(f), encoded: f, at: 1 + Double(f) * iv, recovery: f == 1) }
check(n.report(report(nack: 12, decoded: 11), now: 1.4, rtt: rtt, interval: iv) == .nack, "a nack is a loss event")
check(n.owedSince == 1.4, "the event starts the nack-to-send clock")
check(n.report(report(2, nack: 12, decoded: 11), now: 1.45, rtt: rtt, interval: iv) == nil, "the same nack repeated is no new event")
check(n.report(report(3, nack: 12, decoded: 11), now: 1.4 + rtt + 2 * iv - 0.001, rtt: rtt, interval: iv) == nil, "no retry before rtt + 2 intervals")
check(n.report(report(4, nack: 12, decoded: 11), now: 1.4 + rtt + 2 * iv + 0.001, rtt: rtt, interval: iv) == .retry, "retry after rtt + 2 intervals")
check(n.report(report(5, nack: 12, decoded: 11), now: 1.6, rtt: rtt, interval: iv) == nil, "a retry restarts the wait")
let waited = n.sent(epoch: 1, frame: 21, encoded: 21, at: 1.65, recovery: true)
check(waited.map { abs($0 - 0.25) < 1e-9 } == true && n.owedSince == nil, "the recovery frame stops the clock (0.25 s)")
check(n.report(report(6, nack: 12, decoded: 11), now: 1.65 + rtt + 2 * iv - 0.001, rtt: rtt, interval: iv) == nil, "the wait runs from the recovery frame sent")
check(n.report(report(7, nack: 12, decoded: 11), now: 1.65 + rtt + 2 * iv + 0.001, rtt: rtt, interval: iv) == .retry, "and retries after it")
check(n.report(report(8, nack: 11, decoded: 10), now: 1.9, rtt: rtt, interval: iv) == nil && n.handled == 12, "an older nack is no event")
check(n.report(report(9, nack: 15, decoded: 14), now: 1.95, rtt: rtt, interval: iv) == .nack, "a newer nack is a new event")
check(n.report(report(10, epoch: 2, nack: 30, decoded: 29), now: 2, rtt: rtt, interval: iv) == nil, "another epoch's report is ignored")
check(n.report(report(11, decoded: 21), now: 2.01, rtt: rtt, interval: iv) == nil && n.outstanding == nil, "no nack clears it")
// Ack timeout: frames sent, the decoded frame stuck for 2 intervals + 1.5 rtt.
var t = QUICRecovery()
for f in 1...5 { _ = t.sent(epoch: 1, frame: UInt32(f), encoded: f, at: Double(f) * 0.01, recovery: f == 1) }
check(t.report(report(decoded: 3), now: 0.06, rtt: rtt, interval: iv) == nil, "decoded moves")
let limit = 0.04 + 2 * iv + 1.5 * rtt
check(t.report(report(2, decoded: 3), now: 0.06 + 2 * iv + 1.5 * rtt + QUICRecovery.reportCadence - 0.001, rtt: rtt, interval: iv) == nil, "no timeout before the limit")
check(t.report(report(3, decoded: 3), now: max(limit, 0.06 + 2 * iv + 1.5 * rtt + QUICRecovery.reportCadence) + 0.001, rtt: rtt, interval: iv) == .ackTimeout && t.handled == 4,
      "timeout: a nack of the oldest unacknowledged frame")
check(t.report(report(4, nack: 4, decoded: 3), now: 0.35, rtt: rtt, interval: iv) == nil, "the device's nack of the same frame is no second event")
check(t.report(report(5, decoded: 3), now: 0.36, rtt: rtt, interval: iv) == nil, "one timeout per frame")
check(t.report(report(6, decoded: 3), now: 0.6, rtt: rtt, interval: iv) == .retry, "the timed-out frame still not decoded: a retry")
check(t.report(report(7, decoded: 3), now: 0.61, rtt: rtt, interval: iv) == nil, "the retry restarts the wait")
_ = t.sent(epoch: 1, frame: 6, encoded: 6, at: 0.62, recovery: true)
check(t.report(report(8, decoded: 6), now: 1.2, rtt: rtt, interval: iv) == nil, "decoded past it: nothing owed")
// The ref's frame number outlives the 2 s window (a still window between).
var old = QUICRecovery()
_ = old.sent(epoch: 1, frame: 10, encoded: 50, at: 0, recovery: true)
_ = old.sent(epoch: 1, frame: 11, encoded: 51, at: 5, recovery: false)
check(old.frame(forEncoded: 50) == 10, "a frame sent 5 s ago keeps its number")
for f in 12...(12 + QUICRecovery.remembered) { _ = old.sent(epoch: 1, frame: UInt32(f), encoded: 40 + f, at: 6, recovery: false) }
check(old.frame(forEncoded: 50) == nil, "only the last frames are remembered")
var still = QUICRecovery()
_ = still.sent(epoch: 1, frame: 1, encoded: 1, at: 0, recovery: true)
check(still.report(report(decoded: 1), now: 10, rtt: rtt, interval: iv) == nil, "a still window: nothing unacknowledged, no timeout")
// Skipped frames: a loss at once, one per spell.
var s = QUICRecovery()
_ = s.sent(epoch: 1, frame: 1, encoded: 1, at: 0, recovery: true)
check(s.skipped(epoch: 1, frame: 2, now: 0.02) == .skip, "a skipped frame is a loss event")
check(s.skipped(epoch: 1, frame: 3, now: 0.04) == nil, "the next skipped one in the same spell is not")
check(s.report(report(nack: 2, decoded: 1), now: 0.1, rtt: rtt, interval: iv) == nil, "the device's nack of the skipped frame is no second event")
_ = s.sent(epoch: 1, frame: 4, encoded: 4, at: 0.12, recovery: true)
check(s.skipped(epoch: 1, frame: 5, now: 0.14) == .skip, "after a recovery frame a skip is a new spell")
// A new epoch forgets.
_ = s.sent(epoch: 2, frame: 1, encoded: 9, at: 0.2, recovery: true)
check(s.handled == nil && s.decoded == 0 && s.frame(forEncoded: 4) == nil, "a new epoch forgets every frame")
print("quic-recovery: \(checks) checks, \(failures) failures")
exit(failures == 0 ? 0 : 1)
