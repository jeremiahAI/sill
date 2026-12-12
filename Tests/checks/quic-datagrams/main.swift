import Foundation
var checks = 0, failures = 0
func check(_ ok: Bool, _ what: String) {
    checks += 1
    if !ok { failures += 1; if failures < 30 { print("FAIL: \(what)") } }
}
func hex(_ d: Data) -> String { d.map { String(format: "%02x", $0) }.joined() }
struct Random: RandomNumberGenerator {
    var state: UInt64 = 0x123456789abcdef
    mutating func next() -> UInt64 { state ^= state << 13; state ^= state >> 7; state ^= state << 17; return state }
    mutating func int(_ n: Int) -> Int { Int(next() % UInt64(n)) }
}
var rng = Random()
check(QUICGeneration.current == 3, "generation 3")
for (device, expected): (Int?, Int) in [(nil, 1), (0, 1), (-1, 1), (1, 1), (2, 2), (3, 3), (4, 3), (Int.max, 3)] {
    check(QUICGeneration.negotiated(device: device) == expected, "negotiation")
}
let vector = [Data(0...9), Data((0..<10).map { UInt8($0 * 7 + 3) }), Data([255, 0, 128, 1])]
let parity = QUICReedSolomon.encode(vector, parity: 2)!
check(hex(parity[0]) == "70f1f30c76109aec6026", "P0 exact contract vector")
check(hex(parity[1]) == "50454040a0ea86955ca4", "P1 exact contract vector")
check(QUICReedSolomon.coefficient(k: 3, parity: 0, data: 0) == 244, "c(0,0)")
check(QUICReedSolomon.coefficient(k: 3, parity: 1, data: 2) == 122, "c(1,2)")
check(QUICReedSolomon.multiply(0x53, 0xCA) == 143, "field multiply")
check(QUICReedSolomon.inverse(0x53) == 140, "field inverse")
for i in 1...255 { check(QUICReedSolomon.multiply(UInt8(i), QUICReedSolomon.inverse(UInt8(i))) == 1, "field identity") }
for i in 0...255 { check(QUICReedSolomon.multiply(UInt8(i), 0) == 0, "zero product") }
func combinations(_ n: Int, _ r: Int) -> [[Int]] {
    if r == 0 { return [[]] }
    if r > n { return [] }
    if n == 0 { return [] }
    return combinations(n - 1, r) + combinations(n - 1, r - 1).map { $0 + [n - 1] }
}
for loss in 0...2 {
    for lost in combinations(5, loss) {
        let packets = Dictionary(uniqueKeysWithValues: (vector + parity).enumerated().filter { !lost.contains($0.offset) }.map { ($0.offset, $0.element) })
        let decoded = QUICReedSolomon.decode(k: 3, parity: 2, packets: packets, length: 10)
        check(decoded == vector.map { $0 + Data(repeating: 0, count: 10 - $0.count) }, "vector erasures \(lost)")
    }
}
check(QUICReedSolomon.encode([], parity: 2) == nil, "empty RS")
check(QUICReedSolomon.encode(vector, parity: 253) == nil, "field bound")
check(QUICReedSolomon.encode(vector, parity: Int.max) == nil, "overflow-safe parity bound")
check(QUICReedSolomon.decode(k: 3, parity: Int.max, packets: [:], length: 10) == nil, "overflow-safe decode bound")
check(QUICReedSolomon.decode(k: 3, parity: 2, packets: [0: vector[0]], length: 10) == nil, "insufficient packets")
check(QUICReedSolomon.decode(k: 3, parity: 2, packets: [0: vector[0], 1: vector[1], 8: vector[0]], length: 10) == nil, "invalid RS index")
for (k, loss, expected) in [(1, 0.0, 1), (6, 0.0, 2), (7, 6.0, 3), (3, 5.0, 1), (3, 5.01, 1), (10, 5.0, 4), (10, 5.01, 4), (100, 0.0, 20), (100, 5.0, 20), (100, 5.01, 30), (100, 6.0, 30)] {
    check(QUICVideoPacketizer.parity(keyframe: true, firstBlockCount: k, loss: loss) == expected, "parity percentage")
}
check(QUICVideoPacketizer.parity(keyframe: false, firstBlockCount: 10, loss: nil) == 0, "nil delta loss")
check(QUICVideoPacketizer.parity(keyframe: true, firstBlockCount: 10, loss: nil) == 2, "nil key loss")

// Parity sized to the frame and the loss: P(more than R of K+R lost) within the residual target.
func residual(k: Int, r: Int, loss: Double) -> Double {
    let p = loss / 100, m = k + r
    return (r + 1 > m ? [] : Array((r + 1)...m)).reduce(0.0) { sum, i in
        sum + exp(lgamma(Double(m + 1)) - lgamma(Double(i + 1)) - lgamma(Double(m - i + 1)) + Double(i) * log(p) + Double(m - i) * log(1 - p))
    }
}
for (k, loss, expected) in [(1, 2.0, 1), (15, 2.0, 2), (15, 5.0, 4), (60, 5.0, 8), (1, 1.0, 1), (5, 5.0, 2), (30, 2.0, 3)] {
    check(QUICVideoPacketizer.parity(keyframe: false, firstBlockCount: k, loss: loss) == expected, "delta r for n=\(k) p=\(loss)")
}
for loss in [nil, 0.0, 0.49] as [Double?] {
    for k in [1, 15, 100] {
        check(QUICVideoPacketizer.parity(keyframe: false, firstBlockCount: k, loss: loss) == 0, "no parity on deltas without loss")
        check(QUICVideoPacketizer.parity(keyframe: false, recovery: true, firstBlockCount: k, loss: loss) == 0, "no parity on recovery without loss")
    }
}
check(QUICVideoPacketizer.parity(keyframe: false, firstBlockCount: 15, loss: .nan) == 0, "non-finite loss is no loss")
check(QUICVideoPacketizer.parity(keyframe: false, firstBlockCount: 15, loss: 0.5) == 1, "delta parity from 0.5 % loss")
for k in [1, 2, 3, 5, 15, 30, 60, 100] {
    for loss in [0.0, 0.5, 1, 2, 5, 6, 10, 30] {
        let today = max(1, (k * (loss > 5 ? 30 : 20) + 99) / 100)
        let key = QUICVideoPacketizer.parity(keyframe: true, firstBlockCount: k, loss: loss)
        let delta = QUICVideoPacketizer.parity(keyframe: false, firstBlockCount: k, loss: loss)
        let recovery = QUICVideoPacketizer.parity(keyframe: false, recovery: true, firstBlockCount: k, loss: loss)
        let cap = max(1, k / 2)
        check(key >= today, "keyframe keeps its floor")
        check(recovery >= delta && key >= delta, "recovery and keyframes no looser than deltas")
        check(delta <= cap && recovery <= cap && key <= max(cap, today) && k + key <= 255, "caps")
        guard loss >= 0.5 else { continue }
        for (r, target) in [(delta, 0.01), (recovery, 0.001)] where r < cap {
            check(residual(k: k, r: r, loss: loss) <= target * 1.000001, "residual within target n=\(k) p=\(loss)")
        }
        for (r, target) in [(delta, 0.01), (recovery, 0.001)] where r > 0 {
            check(residual(k: k, r: r - 1, loss: loss) > target, "smallest r n=\(k) p=\(loss)")
        }
    }
}
check(QUICVideoPacketizer.parity(keyframe: false, recovery: true, firstBlockCount: 15, loss: 2) == 3, "recovery tighter at n=15 p=2")
check(QUICVideoPacketizer.parity(keyframe: false, firstBlockCount: 100, loss: 99) == 50, "cap at half the block")
check(QUICVideoPacketizer.parity(keyframe: false, firstBlockCount: 1, loss: 99) == 1, "cap at least one")
check(QUICVideoPacketizer.parity(keyframe: false, firstBlockCount: 0, loss: 5) == 0, "empty block")

// Receiver in the check is independent of packetizer order and trims using N/tail, never an
// expected byte count. Every block is recovered from an arbitrary selection of its K+R packets.
func reassemble(_ wire: [Data], n: Int, tail: Int, r: Int) -> Data? {
    var blocks: [Int: [Int: Data]] = [:]
    for d in wire {
        guard let h = QUICVideoHeader.parse(d) else { return nil }
        let b = Int(h.block), k = min(100, n - b * 100)
        let index = h.isParity ? k + Int(h.index) : Int(h.index) - b * 100
        blocks[b, default: [:]][index] = Data(d.dropFirst(20))
    }
    var unit = Data()
    for b in 0..<((n + 99) / 100) {
        let k = min(100, n - b * 100)
        let length = k == 1 && b * 100 + 1 == n ? tail : 1080
        guard let decoded = QUICReedSolomon.decode(k: k, parity: r, packets: blocks[b] ?? [:], length: length) else { return nil }
        for (i, d) in decoded.enumerated() { unit.append(d.prefix(b * 100 + i == n - 1 ? tail : 1080)) }
    }
    return unit
}
var erasurePatterns = 0
for size in [1, 1000, 1058, 1059, 2138, 4301, 9700, 108_000, 108_001, 256_123] {
    for key in [false, true] {
        for loss in [0.0, 6.0] {
            let payload = Data((0..<size).map { UInt8(truncatingIfNeeded: $0 * 31 + $0 / 127) })
            let frame = StreamMessage(kind: .frame, timestamp: 123.5, isKeyframe: key, payload: payload).serialized()
            let ps = StreamMessage(kind: .parameterSets, timestamp: 123, isKeyframe: false, payload: Data([1, 2, 3])).serialized()
            let unit = QUICVideoPacketizer.unit(token: 0x12345678, messages: key ? [ps, frame] : [frame])
            check(hex(Data(unit.prefix(8))) == "12345678ffffffff", "unit preamble")
            check(Data(unit.dropFirst(8)) == (key ? ps + frame : frame), "whole unchanged messages")
            guard let packets = QUICVideoPacketizer.packetize(unit: unit, epoch: 0x1234, frame: 0x12345678, keyframe: key, loss: loss, sent: 0xffeeddcc) else { check(false, "packetize"); continue }
            let n = (unit.count + 1079) / 1080, tail = (unit.count - 1) % 1080 + 1
            let r = QUICVideoPacketizer.parity(keyframe: key, firstBlockCount: min(100, n), loss: loss)
            check(packets.count == n + ((n + 99) / 100) * r, "packet count")
            for (i, d) in packets.enumerated() {
                guard let h = QUICVideoHeader.parse(d) else { check(false, "valid header"); continue }
                check(h.encoded() == Data(d.prefix(20)), "header roundtrip")
                check(h.epoch == 0x1234 && h.frame == 0x12345678 && h.sent == 0xffeeddcc && Int(h.tail) == tail && Int(h.r) == r, "fields")
                check(h.flags == (key ? 1 : 0) | (i >= n ? 4 : 0), "flags / send order")
                if i < n { check(Int(h.index) == i && Int(h.k) == n && Int(h.block) == i / 100, "data order") }
                else {
                    let b = (i - n) / r
                    check(Int(h.index) == (i - n) % r && Int(h.block) == b && Int(h.k) == min(100, n - b * 100), "parity block order")
                }
            }
            if n <= 10 {
                for lostCount in 0...r {
                    for lost in combinations(packets.count, lostCount) {
                        erasurePatterns += 1
                        check(reassemble(packets.enumerated().filter { !lost.contains($0.offset) }.map(\.element), n: n, tail: tail, r: r) == unit, "exhaustive erasures \(size)/\(lost)")
                    }
                }
            } else {
                for trial in 0..<12 {
                    var survivors: [Data] = []
                    for b in 0..<((n + 99) / 100) {
                        var block = packets.filter { Int($0[13]) == b }
                        block.shuffle(using: &rng)
                        block.removeLast(trial == 0 ? r : rng.int(r + 1))
                        survivors += block
                    }
                    survivors.shuffle(using: &rng)
                    erasurePatterns += 1
                    check(reassemble(survivors, n: n, tail: tail, r: r) == unit, "random multi-block erasures")
                }
            }
        }
    }
}
// A 15-packet delta at 2 % loss: any R packets lost decodes; R+1 lost data packets fails cleanly.
do {
    let unit = QUICVideoPacketizer.unit(token: 5, messages: [Data((0..<16_000).map { UInt8(truncatingIfNeeded: $0 &* 7) })])
    let n = (unit.count + 1079) / 1080, tail = (unit.count - 1) % 1080 + 1
    let packets = QUICVideoPacketizer.packetize(unit: unit, epoch: 3, frame: 4, keyframe: false, loss: 2, sent: 1)!
    let r = packets.count - n
    check(n == 15 && r == 2 && packets.allSatisfy { QUICVideoHeader.parse($0).map { Int($0.r) == r } == true }, "sized delta packets")
    for _ in 0..<50 {
        var kept = packets; kept.shuffle(using: &rng); kept.removeLast(r)
        check(reassemble(kept, n: n, tail: tail, r: r) == unit, "delta survives R random losses")
    }
    for _ in 0..<20 {
        let lost = Set((0..<n).shuffled(using: &rng).prefix(r + 1))
        check(reassemble(packets.enumerated().filter { !lost.contains($0.offset) }.map(\.element), n: n, tail: tail, r: r) == nil, "R+1 lost data packets fail cleanly")
    }
}
check(QUICVideoPacketizer.packetize(unit: Data(), epoch: 1, frame: 1, keyframe: true, loss: nil, sent: 0) == nil, "empty unit")
check(QUICVideoPacketizer.packetize(unit: Data(repeating: 0, count: 25_600 * 1080 + 1), epoch: 1, frame: 1, keyframe: true, loss: nil, sent: 0) == nil, "block byte overflow")
let valid = QUICVideoPacketizer.packetize(unit: Data(repeating: 2, count: 2200), epoch: 1, frame: 1, keyframe: true, loss: nil, sent: 0)![0]
for length in 0...20 { check(QUICVideoHeader.parse(Data(valid.prefix(length))) == nil, "short header") }
for (offset, byte): (Int, UInt8) in [(0, 2), (1, 3), (1, 8), (8, 255), (10, 255), (12, 255), (13, 2), (14, 255)] {
    var d = valid; d[offset] = byte
    check(QUICVideoHeader.parse(d) == nil, "garbled header \(offset)")
}
check(QUICVideoHeader.parse(valid + Data([0])) == nil, "oversize")
check(QUICVideoHeader.parse(Data(valid.dropLast())) == nil, "short payload")

// Last legal block and impossible counts, including parity-only malformed headers.
let edgeHeader = QUICVideoHeader(flags: 0, epoch: 65535, frame: .max, index: 25599,
                                k: 25600, r: 0, block: 255, tail: 1080, sent: .max)
let edgePacket = edgeHeader.encoded() + Data(repeating: 7, count: 1080)
check(QUICVideoHeader.parse(edgePacket) == edgeHeader, "largest legal data index/block")
let slicedPacket = (Data([0, 0, 0]) + edgePacket).dropFirst(3)
check(QUICVideoHeader.parse(slicedPacket) == edgeHeader, "nonzero Data startIndex")
var illegalHeader = edgeHeader; illegalHeader.k = 25601
check(QUICVideoHeader.parse(illegalHeader.encoded() + Data(repeating: 7, count: 1080)) == nil, "257th block rejected")
let parityHeader = QUICVideoHeader(flags: 5, epoch: 1, frame: 1, index: 0, k: 1, r: 20, block: 1, tail: 7, sent: 1)
check(QUICVideoHeader.parse(parityHeader.encoded() + Data(repeating: 0, count: 7)) == parityHeader, "short final block keeps R")
for bad in 0..<6 {
    var h = parityHeader
    if bad == 0 { h.r = 0 }
    if bad == 1 { h.index = 20 }
    if bad == 2 { h.k = 101 }
    if bad == 3 { h.tail = 0 }
    if bad == 4 { h.epoch = 0 }
    if bad == 5 { h.frame = 0 }
    check(QUICVideoHeader.parse(h.encoded() + Data(repeating: 0, count: 7)) == nil, "bad parity bounds")
}

// Generation 3: flags bit1 marks a recovery delta; never together with the keyframe bit.
let recoveryPackets = QUICVideoPacketizer.packetize(unit: QUICVideoPacketizer.unit(token: 9, ref: 7, messages: [Data(repeating: 1, count: 2000)]),
    epoch: 2, frame: 9, keyframe: false, loss: 2, sent: 5, recovery: true)!
check(recoveryPackets.allSatisfy { QUICVideoHeader.parse($0)?.isRecovery == true }, "recovery flag on every packet, parity included")
check(recoveryPackets.map { $0[1] } == [2, 2, 6], "recovery flags exact")
check(recoveryPackets[0].subdata(in: 20..<28) == Data([0, 0, 0, 9, 0, 0, 0, 7]), "unit token and ref")
let recoveryKey = QUICVideoPacketizer.packetize(unit: Data(repeating: 1, count: 100), epoch: 2, frame: 9, keyframe: true,
    loss: 0, sent: 5, recovery: true)!
check(recoveryKey.allSatisfy { QUICVideoHeader.parse($0)?.isRecovery == false }, "a refresh that came out as a keyframe is no recovery frame")
let plainDelta = QUICVideoPacketizer.packetize(unit: Data(repeating: 1, count: 100), epoch: 2, frame: 9, keyframe: false, loss: 0, sent: 5)!
check(plainDelta[0][1] == 0, "ordinary delta flags 0")
for flags: UInt8 in [3, 7, 8, 16, 128] {
    var h = QUICVideoHeader.parse(plainDelta[0])!; h.flags = flags
    check(QUICVideoHeader.parse(h.encoded() + plainDelta[0].dropFirst(20)) == nil, "reject flags \(flags)")
}

func event(_ seq: UInt32) -> StreamMessage {
    var payload = Data(); payload.appendBigEndian(seq)
    return StreamMessage(kind: .nextDisplay, timestamp: Double(seq), isKeyframe: false, payload: payload)
}
func copy(_ seq: UInt32, count: Int) -> Data {
    var d = Data([5]); d.appendBigEndian(seq); d.append(UInt8(count))
    for n in (seq - UInt32(count - 1))...seq {
        let m = event(n).serialized(); d.appendBigEndian(UInt16(m.count)); d.append(m)
    }
    return d
}
func move(_ seq: UInt32, after: UInt32, action: PointerAction = .move) -> Data {
    var d = Data([6]); d.appendBigEndian(seq); d.appendBigEndian(after)
    d.append(StreamMessage(kind: .input, timestamp: 1, isKeyframe: false,
                          payload: try! JSONEncoder().encode(InputEvent.pointer(action, x: 0.5, y: 0.25))).serialized())
    return d
}
for count in 1...3 {
    guard case .copy(let records) = QUICInputDatagram.parse(copy(3, count: count)) else { fatalError("copy parser") }
    check(records.map(\.seq) == Array(UInt32(4 - count)...3), "copy oldest first")
}
for d in [Data(), Data([5, 0, 0, 0, 1, 0]), Data([5, 0, 0, 0, 1, 4]), Data([5, 0, 0, 0, 1, 3]),
          Data(copy(1, count: 1).dropLast()), copy(1, count: 1) + Data([0]), move(0, after: 0), move(1, after: 0, action: .leftDown),
          Data(repeating: 5, count: 1101), Data(move(1, after: 0).prefix(22))] {
    check(QUICInputDatagram.parse(d) == nil, "invalid input datagram")
}
if case .move(let seq, let after, let m) = QUICInputDatagram.parse(move(7, after: 3)) {
    check(seq == 7 && after == 3 && m.kind == .input, "move fields")
} else { check(false, "move parse") }
// Unmatched timing records used to accumulate forever when copies were lost.
var arrivalBound = QUICInputSequencer()
for seq in UInt32(1)...10_000 {
    _ = try arrivalBound.receive(seq: seq, message: event(seq), source: .stream, now: Double(seq))
}
let timingRecords = Mirror(reflecting: arrivalBound).children.first { $0.label == "arrivals" }!
check(Mirror(reflecting: timingRecords.value).children.count <= 1025, "unmatched arrival history arrivalBound")
_ = arrivalBound.takeCounters()
let late = try arrivalBound.receive(seq: 1, message: event(1), source: .copy, now: 10_001)
check(late.isEmpty && arrivalBound.next == 10_001, "evicted timing record remains a duplicate")
check(arrivalBound.takeCounters().maxGapMilliseconds == 0, "evicted timing not recreated")
_ = try arrivalBound.receive(seq: 10_000, message: event(10_000), source: .copy, now: 10_001)
check(arrivalBound.takeCounters().maxGapMilliseconds == 1000, "recent unmatched timing still measured")

var sequencer = QUICInputSequencer(), applied: [UInt32] = [], arrivalTime = 0.0
func receive(_ seq: UInt32, source: QUICInputSequencer.Source) {
    arrivalTime += 0.001
    do {
        let records = try sequencer.receive(seq: seq, message: event(seq), source: source, now: arrivalTime)
        for record in records {
            check(record.seq == applied.count + 1 && record.message.payload == event(record.seq).payload, "exact ordered input")
            applied.append(record.seq)
        }
    } catch { check(false, "unexpected sequencer error") }
}
// Random bounded arrival windows stay below the protocol's intentional hold bound.
// All three modes: stream only, copy only (including predecessors), both, random duplicates.
for base in stride(from: 1, through: 10_000, by: 80) {
    var arrivals: [(UInt32, Bool)] = []
    for n in base..<min(base + 80, 10_001) {
        let mode = rng.int(3), seq = UInt32(n)
        if mode != 1 { arrivals.append((seq, false)) }
        if mode != 0 { arrivals.append((seq, true)) }
        if rng.int(3) == 0 { arrivals.append((seq, mode != 0)) }
    }
    arrivals.shuffle(using: &rng)
    for (seq, isCopy) in arrivals {
        if isCopy {
            guard case .copy(let records) = QUICInputDatagram.parse(copy(seq, count: min(3, Int(seq)))) else { fatalError("copy") }
            for record in records { receive(record.seq, source: .copy) }
        } else { receive(seq, source: .stream) }
    }
}
check(applied == Array(1...10_000).map(UInt32.init), "10,000 exactly once")
check(sequencer.next == 10_001 && sequencer.counters.misorder == 0, "misorder zero")
check(sequencer.counters.copyFirst > 0 && sequencer.counters.held > 0 && sequencer.counters.dupDropped > 0 && sequencer.counters.maxGapMilliseconds > 0, "random exercise counters")
var q = QUICInputSequencer()
check(!q.move(moveSeq: 1, after: 1), "move before click dropped")
check(q.lastMove == 0, "rejected move does not advance")
check(q.move(moveSeq: 1, after: 0), "move without click")
check(!q.move(moveSeq: 1, after: 0), "stale move dropped")
_ = try! q.receive(seq: 2, message: event(2), source: .copy, now: 1)
_ = try! q.receive(seq: 2, message: event(2), source: .stream, now: 1.025)
check(!q.move(moveSeq: 2, after: 2), "held click is not applied")
let ordered = try! q.receive(seq: 1, message: event(1), source: .copy, now: 1.03)
check(ordered.map(\.seq) == [1, 2], "flush gap")
check(q.move(moveSeq: 2, after: 2), "move after click")
_ = try! q.receive(seq: 1, message: event(1), source: .stream, now: 1.08)
_ = try! q.receive(seq: 1, message: event(1), source: .stream, now: 2)
let counts = q.takeCounters()
check(counts.held == 1 && counts.copyFirst == 1 && counts.dupDropped == 3 && counts.moveDropped == 3 && counts.misorder == 0, "exact counters")
check(abs(counts.maxGapMilliseconds - 50) < 0.001, "first arrival on each carrier, interval maximum")
check(q.counters.held == 0 && q.counters.maxGapMilliseconds == 0, "counter drain")
var bounded = QUICInputSequencer()
for n in 2...(QUICInputSequencer.holdLimit + 1) { _ = try! bounded.receive(seq: UInt32(n), message: event(UInt32(n)), source: .copy, now: 0) }
do { _ = try bounded.receive(seq: UInt32(QUICInputSequencer.holdLimit + 2), message: event(258), source: .copy, now: 0); check(false, "hold overflow throws") }
catch { check(true, "hold overflow throws") }
check(try! bounded.receive(seq: 1, message: event(1), source: .stream, now: 0).count == QUICInputSequencer.holdLimit + 1, "full hold drains")
do { _ = try bounded.receive(seq: 0, message: event(0), source: .stream, now: 0); check(false, "zero sequence") }
catch { check(true, "zero sequence") }
var clock = QUICVideoClock()
check(clock.restart() && clock.epoch == 1 && clock.frame == 0, "initial epoch")
for _ in 0..<10 { check(clock.encodedFrame(), "every encoded output numbered, even dropped") }
check(clock.frame == 10, "drops consume frame numbers")
check(clock.restart() && clock.epoch == 2 && clock.frame == 0, "restart resets frame counter")
check(clock.encodedFrame() && clock.frame == 1, "first frame of new epoch")
for _ in 2..<65535 { _ = clock.restart() }
check(!clock.restart() && clock.epoch == 65535, "epoch exhaustion reconnects")
print("\(checks) checks, \(erasurePatterns) erasure patterns, 10,000 input events, \(failures) failed")
exit(failures == 0 ? 0 : 1)
