import Foundation

var checks = 0
var failures = 0
func check(_ ok: Bool, _ message: String) {
    checks += 1
    if !ok { failures += 1; print("FAIL: \(message)") }
}
func near(_ a: Double, _ b: Double, _ tolerance: Double = 0.001) -> Bool { abs(a - b) <= tolerance }
func wire(_ us: Int64) -> UInt32 { UInt32(truncatingIfNeeded: us) }
func feedback(_ seq: UInt16, frame: UInt32, first: UInt32, last: UInt32, packets: UInt16 = 10,
              epoch: UInt16 = 1, loss: UInt16 = 0) -> QUICFeedback {
    QUICFeedback(seq: seq, epoch: epoch, highest: frame, completed: frame, bitmap: 1, nack: .max,
                 lossPermille: loss, entries: [.init(frame: frame, first: first, last: last, received: packets, expected: packets)])
}
func feed(_ rate: inout QUICRate, i: Int, now: Double, sent: Int64, arrival: Int64,
          packets: UInt16 = 10, loss: UInt16 = 0, epoch: UInt16 = 1) {
    rate.remember(epoch: epoch, frame: UInt32(i), first: wire(sent - 1000), last: wire(sent), packets: Int(packets), now: now)
    rate.report(feedback(UInt16(truncatingIfNeeded: i), frame: UInt32(i), first: wire(arrival - 1000), last: wire(arrival),
                         packets: packets, epoch: epoch, loss: loss), now: now, rtt: 0.04)
}
let hex = "02010001000300000029000000280000000fffffffff000c0100000029000f4240000f53d400070008"
let bytes = stride(from: 0, to: hex.count, by: 2).map { i -> UInt8 in
    let start = hex.index(hex.startIndex, offsetBy: i)
    return UInt8(hex[start..<hex.index(start, offsetBy: 2)], radix: 16)!
}
let vector = Data(bytes)
check(vector.count == 41, "41-byte exact vector")
let parsed = QUICFeedback.parse(vector)!
check(parsed == QUICFeedback(seq: 1, epoch: 3, highest: 41, completed: 40, bitmap: 15, nack: .max,
    lossPermille: 12, entries: [.init(frame: 41, first: 1_000_000, last: 1_004_500, received: 7, expected: 8)]), "every field of exact vector")
check(QUICFeedback.parse((Data([99]) + vector).dropFirst()) == parsed, "sliced data")
for n in 0..<vector.count { check(QUICFeedback.parse(vector.prefix(n)) == nil, "reject truncation \(n)") }
check(QUICFeedback.parse(vector + Data([0])) == nil, "reject trailing bytes")
for (offset, value) in [(0, 5), (1, 2), (24, 68), (22, 255)] {
    var bad = vector; bad[offset] = UInt8(value)
    check(QUICFeedback.parse(bad) == nil, "reject malformed field \(offset)")
}
var maxReport = vector.prefix(25); maxReport[24] = 67
maxReport.append(Data(repeating: 0, count: 67 * 16))
check(QUICFeedback.parse(maxReport)?.entries.count == 67, "67 entries fits 1097 bytes")

// Silence earns no headroom. Then full-rate stable groups grow 8% per second to the ceiling.
var stable = QUICRate(ceiling: 2_000_000)
stable.remember(epoch: 1, frame: 1, first: 0, last: 1000, packets: 10, now: 0)
stable.tick(now: 0.999)
check(stable.target == 2_000_000, "no early silence decrease")
stable.tick(now: 1)
check(stable.target == 1_000_000, "one second silence halves")
for i in 2...202 {
    let now = 1 + Double(i - 2) * 0.05
    feed(&stable, i: i, now: now, sent: Int64(now * 1_000_000), arrival: Int64(now * 1_000_000) + 5_000_000)
    if i == 22 { check(near(stable.target, 1_080_000, 1), "stable delay increases 8% in one second") }
    check(stable.signal == .normal && near(stable.trend, 0), "stable independent clocks")
}
check(stable.target == 2_000_000, "increase stops at ceiling")
check(stable.sent.count <= 41, "history prunes to two seconds")
let remembered = stable.sent.values.first!
check(remembered.bytes == 11000 && remembered.first != remembered.last, "first/last wire stamps and packet bytes retained")
var calm = QUICRate(ceiling: 8_000_000)
calm.remember(epoch: 1, frame: 1, first: 0, last: 1, packets: 1, now: 0)
calm.tick(now: 1)
for i in 2...102 {
    let t = 1 + Double(i - 2) * 0.05
    feed(&calm, i: i, now: t, sent: Int64(t * 1_000_000), arrival: Int64(t * 1_000_000), packets: 1)
}
check(calm.target == 4_000_000, "received below half target cannot earn headroom")

var growing = QUICRate(ceiling: 8_000_000)
var decrease: (time: Double, target: Double)?
for i in 1...80 {
    let t = Double(i) * 0.025
    feed(&growing, i: i, now: t, sent: Int64(i) * 16_000, arrival: 8_000_000 + Int64(i) * 24_000, packets: 5)
    if decrease == nil, growing.signal == .overuse {
        check(near(growing.target, 0.85 * growing.received), "overuse sets 0.85 times received")
        decrease = (t, growing.target)
    } else if let decrease, t - decrease.time < 0.299 {
        check(growing.target == decrease.target, "300 ms hold after overuse")
    }
}
check(decrease != nil, "growing delay detects overuse")
check((6...600).contains(growing.threshold), "adaptive threshold bounds")
check(growing.lastOveruse != nil, "overuse remembered")

// Dropped report samples are simply absent; wrap both device and host microsecond clocks.
var gaps = QUICRate(ceiling: 2_000_000)
for i in 1...80 where i % 4 != 0 {
    let t = Double(i) * 0.05
    feed(&gaps, i: i, now: t, sent: Int64(UInt32.max) - 500_000 + Int64(i) * 50_000,
         arrival: Int64(UInt32.max) - 100_000 + Int64(i) * 50_000)
}
check(gaps.signal == .normal && near(gaps.trend, 0), "lost-report gaps and clock wraps do not fake overuse")
let oldTarget = gaps.target
check(!gaps.report(feedback(79, frame: 79, first: 1, last: 2), now: 4, rtt: 0.1), "duplicate report ignored")
check(!gaps.report(feedback(78, frame: 78, first: 1, last: 2), now: 4, rtt: 0.1), "reordered report ignored")
check(gaps.target == oldTarget, "old reports cannot change target")
var wrap = QUICRate(ceiling: 2_000_000)
check(wrap.report(feedback(.max, frame: 1, first: 0, last: 1), now: 0, rtt: 0.1), "first sequence accepted")
check(wrap.report(feedback(0, frame: 2, first: 0, last: 1), now: 0.05, rtt: 0.1), "sequence wrap accepted")
check(!wrap.report(feedback(.max, frame: 1, first: 0, last: 1), now: 0.1, rtt: 0.1), "old sequence across wrap rejected")

var silence = QUICRate(ceiling: 8_000_000)
for i in 0...100 {
    let now = Double(i) / 10
    silence.remember(epoch: 1, frame: UInt32(i + 1), first: 0, last: 1, packets: 1, now: now)
    // The send path itself checks silence; a coarse housekeeping timer is not required.
    let expected = max(300_000, 8_000_000 / pow(2, floor(now)))
    check(near(silence.target, expected), "silence halves at most once per second, clamps to floor")
}
silence.tick(now: 20)
check(silence.sent.isEmpty, "expired frames removed even without reports")
var idle = QUICRate(ceiling: 8_000_000)
idle.tick(now: 100)
check(idle.target == 8_000_000, "no silence penalty without video")
feed(&idle, i: 1, now: 100, sent: 1, arrival: 1000, loss: 200)
check(idle.target == 7_200_000, "loss above 100 permille decreases proportionally")
feed(&idle, i: 2, now: 100.05, sent: 50_001, arrival: 51_000, loss: 200)
check(idle.target == 7_200_000, "loss reduction at most once per second")

var falling = QUICRate(ceiling: 8_000_000)
var heldUnderuse = false
for i in 1...80 {
    let before = falling.target
    feed(&falling, i: i, now: Double(i) * 0.025, sent: Int64(i) * 24_000,
         arrival: 10_000_000 + Int64(i) * 16_000, packets: 5)
    if falling.signal == .underuse {
        heldUnderuse = true
        check(falling.target == before, "underuse holds")
    }
}
check(heldUnderuse, "falling delay detects underuse")
var absent = QUICRate(ceiling: 2_000_000)
absent.report(feedback(1, frame: 999, first: 1, last: 1000), now: 0, rtt: 0.1)
check(absent.received == 0 && absent.trend == 0, "unknown frame samples ignored")
feed(&absent, i: 2, now: 0.05, sent: 50_000, arrival: 100_000)
absent.tick(now: 0.551)
check(absent.received == 0, "received window expires without another report")
feed(&absent, i: 3, now: 3, sent: 3_000_000, arrival: 9_000_000, epoch: 2)
check(absent.trend == 0 && absent.signal == .normal, "new epoch/expired baseline cannot make a delay jump")

var output = QUICRateOutput(bitrate: 8_000_000, fps: 120, width: 1920, height: 1080)
output.update(target: 2_000_000, followsBitrate: false, now: 0)
check(output.bitrate == 8_000_000 && output.fps == 30, "normal hardware immediately uses admission")
output.update(target: 3_000_000, followsBitrate: false, now: 0.1)
output.update(target: 3_000_000, followsBitrate: false, now: 2.1)
check(output.fps == 30, "headroom must also carry the next rung without immediate fallback")
output.update(target: 8_000_000, followsBitrate: false, now: 3)
output.update(target: 8_000_000, followsBitrate: false, now: 4.99)
check(output.fps == 30, "headroom waits two seconds")
output.update(target: 8_000_000, followsBitrate: false, now: 5)
check(output.fps == 60, "headroom restores one step")
output.update(target: nil, followsBitrate: false, now: 5.01)
check(output.fps == 120 && output.bitrate == 8_000_000, "last client departure restores configuration")
var live = QUICRateOutput(bitrate: 8_000_000, fps: 60, width: 1920, height: 1080)
live.update(target: 4_000_000, followsBitrate: true, now: 0)
check(live.bitrate == 4_000_000 && live.fps == 60, "live rate first")
live.update(target: 3_000_000, followsBitrate: true, now: 0.199)
check(live.bitrate == 4_000_000, "200 ms property spacing")
live.update(target: 3_900_000, followsBitrate: true, now: 0.2)
check(live.bitrate == 4_000_000, "ignore changes below five percent")
live.update(target: 300_000, followsBitrate: true, now: 0.21)
check(live.bitrate == Int(live.floor) && live.fps == 60, "bitrate floor before fps")
live.update(target: 300_000, followsBitrate: true, now: 2.20)
check(live.fps == 60, "under floor waits two seconds")
live.update(target: 300_000, followsBitrate: true, now: 2.22)
check(live.fps == 10, "admission floor at ten fps")
live.update(target: nil, followsBitrate: true, now: 2.23)
check(live.bitrate == 8_000_000 && live.fps == 60, "software configuration restored")

// 1. Continuous streaming past 2^31 us (~36 min) re-anchors samples so received never collapses.
var longRun = QUICRate(ceiling: 2_000_000)
var minReceivedAfterWrap = Double.infinity
for i in 1...9000 {
    let t = Double(i) * 0.25
    let us = Int64(i) * 250_000
    feed(&longRun, i: i, now: t, sent: us, arrival: us + 10_000, packets: 10)
    if us > Int64(Int32.max) { minReceivedAfterWrap = min(minReceivedAfterWrap, longRun.received) }
}
check(minReceivedAfterWrap > 300_000 && minReceivedAfterWrap.isFinite, "continuous streaming past 2^31 us keeps received intact (\(Int(minReceivedAfterWrap)))")

// 2. Increase elapsed is capped at 100 ms per report after a pause.
var paused = QUICRate(ceiling: 8_000_000)
for s in 0...3 { paused.remember(epoch: 1, frame: UInt32(s + 1), first: 0, last: 1000, packets: 1, now: Double(s)) }
check(near(paused.target, 1_000_000), "silence halves target to 1 Mbps before pause")
paused.remember(epoch: 1, frame: 5, first: 0, last: 1000, packets: 1, now: 3)
paused.report(feedback(1, frame: 5, first: 0, last: 1000, packets: 1), now: 3, rtt: 0.04)
let beforePause = paused.target
paused.remember(epoch: 1, frame: 6, first: 62_950_000, last: 62_951_000, packets: 20, now: 62.95)
paused.remember(epoch: 1, frame: 7, first: 63_000_000, last: 63_001_000, packets: 20, now: 63.0)
let burst = QUICFeedback(seq: 2, epoch: 1, highest: 7, completed: 7, bitmap: 3, nack: .max, lossPermille: 0, entries: [
    .init(frame: 6, first: 62_950_000, last: 62_951_000, received: 20, expected: 20),
    .init(frame: 7, first: 63_000_000, last: 63_001_000, received: 20, expected: 20),
])
paused.report(burst, now: 63.0, rtt: 0.04)
check(near(paused.target, beforePause * pow(1.08, 0.1), 1), "elapsed after 60 s pause capped at 100 ms")

// 3. Reports with no usable groups (empty or unmatched) hold without re-applying overuse or increasing.
var noGroupOver = QUICRate(ceiling: 8_000_000)
var overAt = 0.0
var overSeq: UInt16 = 0
for i in 1...80 {
    let t = Double(i) * 0.025
    feed(&noGroupOver, i: i, now: t, sent: Int64(i) * 16_000, arrival: 8_000_000 + Int64(i) * 24_000, packets: 5)
    overAt = t; overSeq = UInt16(i)
    if noGroupOver.signal == .overuse { break }
}
check(noGroupOver.signal == .overuse, "setup reaches overuse")
let targetAtOveruse = noGroupOver.target
let emptyAfterOveruse = QUICFeedback(seq: overSeq &+ 1, epoch: 1, highest: 80, completed: 80, bitmap: 1, nack: .max, lossPermille: 0, entries: [])
noGroupOver.report(emptyAfterOveruse, now: overAt + 0.35, rtt: 0.04)
check(noGroupOver.signal == .normal && noGroupOver.target >= targetAtOveruse, "empty report after overuse never cuts again and clears overuse signal")
noGroupOver.report(feedback(overSeq &+ 2, frame: 999_999, first: 1, last: 1000, packets: 5), now: overAt + 0.40, rtt: 0.04)
check(noGroupOver.signal == .normal && noGroupOver.target >= targetAtOveruse, "unmatched report after overuse never cuts again and clears overuse signal")

var noGroupNormal = QUICRate(ceiling: 2_000_000)
noGroupNormal.remember(epoch: 1, frame: 1, first: 0, last: 1000, packets: 10, now: 0)
noGroupNormal.tick(now: 1)
for i in 2...10 {
    let t = 1 + Double(i - 2) * 0.05
    feed(&noGroupNormal, i: i, now: t, sent: Int64(t * 1_000_000), arrival: Int64(t * 1_000_000) + 100_000, packets: 10)
}
let beforeEmptyNormal = noGroupNormal.target
check(noGroupNormal.received >= 0.5 * beforeEmptyNormal && beforeEmptyNormal < 2_000_000, "setup eligible to increase")
let emptyNormal = QUICFeedback(seq: 11, epoch: 1, highest: 10, completed: 10, bitmap: 1, nack: .max, lossPermille: 0, entries: [])
noGroupNormal.report(emptyNormal, now: 1.45, rtt: 0.04)
let afterEmptyNormal = noGroupNormal.target
check(noGroupNormal.signal == .normal && afterEmptyNormal > beforeEmptyNormal, "empty report in normal state still earns its elapsed increase")
noGroupNormal.report(feedback(12, frame: 999_999, first: 1, last: 1000, packets: 10), now: 1.50, rtt: 0.04)
check(noGroupNormal.signal == .normal && noGroupNormal.target > afterEmptyNormal, "unmatched report in normal state still earns its elapsed increase")

// 5. QUICRateOutput climbs 30->60 at target = 0.92 * bitrate (and does not immediately fall back).
var climb = QUICRateOutput(bitrate: 8_000_000, fps: 60, width: 1920, height: 1080)
climb.update(target: 4_000_000, followsBitrate: false, now: 0)
check(climb.fps == 30, "60 fps stream drops to 30 at half bitrate")
climb.update(target: 0.89 * 8_000_000, followsBitrate: false, now: 1)
climb.update(target: 0.89 * 8_000_000, followsBitrate: false, now: 4)
check(climb.fps == 30, "below 0.9 * bitrate does not climb 30->60")
climb.update(target: 0.92 * 8_000_000, followsBitrate: false, now: 5)
climb.update(target: 0.92 * 8_000_000, followsBitrate: false, now: 6.99)
check(climb.fps == 30, "30->60 climb waits two seconds")
climb.update(target: 0.92 * 8_000_000, followsBitrate: false, now: 7)
check(climb.fps == 60, "30->60 recovers at target = 0.92 * bitrate")
climb.update(target: 0.92 * 8_000_000, followsBitrate: false, now: 7.05)
check(climb.fps == 60, "recovered 60 fps holds at target = 0.92 * bitrate")

// 6. Threshold update uses k=0.039 when |m| < gamma, k=0.0087 otherwise, and caps dt at 100 ms.
var threshDown = QUICRate(ceiling: 2_000_000)
feed(&threshDown, i: 1, now: 0, sent: 0, arrival: 0)
feed(&threshDown, i: 2, now: 0.01, sent: 10_000, arrival: 10_000)
check(near(threshDown.threshold, 12.5 + 10 * 0.039 * (0 - 12.5), 0.001), "k_down = 0.039 when |m| < gamma")

var threshUp = QUICRate(ceiling: 2_000_000)
feed(&threshUp, i: 1, now: 0, sent: 0, arrival: 0)
feed(&threshUp, i: 2, now: 0.05, sent: 50_000, arrival: 50_000)
check(near(threshUp.threshold, 6.0, 0.001), "threshold clamps to 6 ms floor")
feed(&threshUp, i: 3, now: 0.25, sent: 60_000, arrival: 250_000)
let expectedUp = 6.0 + 100 * 0.0087 * (abs(threshUp.trend) - 6.0)
check(abs(threshUp.trend) > 6.0 && abs(threshUp.trend) <= 21.0 && near(threshUp.threshold, expectedUp, 0.001),
      "k_up = 0.0087 with dt capped at 100 ms")

// 7. Overuse never raises target, and lastOveruse stores the clamped target.
var noRaise = QUICRate(ceiling: 8_000_000)
for s in 0...4 { noRaise.remember(epoch: 1, frame: UInt32(s + 1), first: 0, last: 1000, packets: 1, now: Double(s)) }
check(near(noRaise.target, 500_000), "silence lowers target to 500 kbps")
var sawNoRaiseOveruse = false
for i in 1...80 {
    let t = 4 + Double(i) * 0.025
    let before = noRaise.target
    feed(&noRaise, i: 10 + i, now: t, sent: Int64(i) * 16_000, arrival: 8_000_000 + Int64(i) * 24_000, packets: 20)
    if noRaise.signal == .overuse {
        sawNoRaiseOveruse = true
        check(0.85 * noRaise.received > before, "received rate exceeds current target")
        check(noRaise.target <= before, "overuse never raises target")
        check(noRaise.lastOveruse == noRaise.target, "lastOveruse records clamped target")
        break
    }
}
check(sawNoRaiseOveruse, "high-rate overuse scenario triggered")

var lowFloor = QUICRate(ceiling: 8_000_000)
var sawFloorOveruse = false
for i in 1...80 {
    let t = Double(i) * 0.04
    feed(&lowFloor, i: i, now: t, sent: Int64(i) * 30_000, arrival: 5_000_000 + Int64(i) * 40_000, packets: 1)
    if lowFloor.signal == .overuse {
        sawFloorOveruse = true
        check(0.85 * lowFloor.received < 300_000, "0.85 * received is below 300 kbps floor")
        check(lowFloor.target == 300_000 && lowFloor.lastOveruse == 300_000, "overuse clamps both target and lastOveruse to 300 kbps floor")
        break
    }
}
check(sawFloorOveruse, "floor-clamped overuse scenario triggered")
// A report naming only frames older than the host's 2 s memory halves the target, once a second.
var stale = QUICRate(ceiling: 4_000_000)
for f in UInt32(100)..<UInt32(110) {
    stale.remember(epoch: 1, frame: f, first: f * 33_000, last: f * 33_000 + 5_000, packets: 5, now: 10 + Double(f - 100) * 0.033)
}
stale.report(feedback(1, frame: 3, first: 1, last: 1000), now: 10.4, rtt: 0.04)
check(stale.target == 2_000_000, "stale report halves the target")
stale.report(feedback(2, frame: 4, first: 2000, last: 3000), now: 10.6, rtt: 0.04)
check(stale.target == 2_000_000, "a second stale report within 1 s does not halve again")
stale.report(feedback(3, frame: 5, first: 4000, last: 5000), now: 11.5, rtt: 0.04)
check(stale.target == 1_000_000, "stale again after 1 s halves again")
// A pipeline restart's new bitrate keeps the learned target and only moves the ceiling.
stale.setCeiling(3_000_000)
check(stale.target == 1_000_000 && stale.ceiling == 3_000_000, "setCeiling keeps the learned target")
stale.setCeiling(500_000)
check(stale.target == 500_000, "setCeiling clamps the target to a lower ceiling")
print("quic-rate: \(checks) checks, \(failures) failures")
exit(failures == 0 ? 0 : 1)
