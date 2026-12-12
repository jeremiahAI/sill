import Foundation

/// Generation 2 wire, step2-contract.md §§1–2. All offsets are big endian.
public struct QUICVideoHeader: Equatable {
    public static let size = 20
    public static let payloadSize = 1080
    public static let maxPackets = 25_600 // both the u16 count and the u8 block must fit
    public var flags: UInt8
    public var epoch: UInt16
    public var frame: UInt32
    public var index: UInt16
    public var k: UInt16
    public var r: UInt8
    public var block: UInt8
    public var tail: UInt16
    public var sent: UInt32
    public var isParity: Bool { flags & 4 != 0 }
    /// Generation 3 (step3-contract.md §2): a ForceLTRRefresh frame that came out as a delta.
    public var isRecovery: Bool { flags & 2 != 0 }

    public func encoded() -> Data {
        var d = Data([1, flags])
        d.appendBigEndian(epoch); d.appendBigEndian(frame)
        d.appendBigEndian(index); d.appendBigEndian(k)
        d.append(r); d.append(block); d.appendBigEndian(tail); d.appendBigEndian(sent)
        return d
    }
    /// Validates the whole datagram, including payload size and all locally checkable bounds.
    public static func parse(_ d: Data) -> QUICVideoHeader? {
        guard d.count > size, d.count <= 1100, d.first == 1 else { return nil }
        let b = [UInt8](d.prefix(size))
        let h = QUICVideoHeader(flags: b[1], epoch: d.readBigEndian(UInt16.self, at: 2),
            frame: d.readBigEndian(UInt32.self, at: 4), index: d.readBigEndian(UInt16.self, at: 8),
            k: d.readBigEndian(UInt16.self, at: 10), r: b[12], block: b[13],
            tail: d.readBigEndian(UInt16.self, at: 14), sent: d.readBigEndian(UInt32.self, at: 16))
        guard h.flags & ~UInt8(7) == 0, h.flags & 3 != 3, h.epoch > 0, h.frame > 0,
              (1...1080).contains(Int(h.tail)), h.k > 0 else { return nil }
        if h.isParity {
            guard h.k <= 100, Int(h.k) + Int(h.r) <= 255, h.r > 0, h.index < UInt16(h.r),
                  d.count - size == (h.k == 1 ? Int(h.tail) : payloadSize) else { return nil }
        } else {
            guard h.k <= maxPackets, h.index < h.k, Int(h.block) == Int(h.index) / 100,
                  min(100, Int(h.k)) + Int(h.r) <= 255,
                  d.count - size == (h.index == h.k - 1 ? Int(h.tail) : payloadSize) else { return nil }
        }
        return h
    }
}

public enum QUICVideoPacketizer {
    public static func parity(keyframe: Bool, firstBlockCount k: Int, loss: Double?) -> Int {
        let loss = loss ?? 0
        if !keyframe { return loss >= 1 ? 1 : 0 }
        return max(1, (k * (loss > 5 ? 30 : 20) + 99) / 100)
    }
    public static func unit(token: UInt32, ref: UInt32 = .max, messages: [Data]) -> Data {
        var d = Data(); d.appendBigEndian(token); d.appendBigEndian(ref)
        for message in messages { d.append(message) }
        return d
    }
    public static func packetize(unit: Data, epoch: UInt16, frame: UInt32, keyframe: Bool,
                                 loss: Double?, sent: UInt32, recovery: Bool = false) -> [Data]? {
        let p = QUICVideoHeader.payloadSize
        guard !unit.isEmpty, unit.count <= QUICVideoHeader.maxPackets * p else { return nil }
        let n = (unit.count + p - 1) / p
        let r = parity(keyframe: keyframe, firstBlockCount: min(100, n), loss: loss)
        let tail = (unit.count - 1) % p + 1
        let data = (0..<n).map { Data(unit.dropFirst($0 * p).prefix(p)) }
        var packets: [Data] = []
        func packet(_ payload: Data, _ index: Int, _ k: Int, _ block: Int, _ parity: Bool) -> Data {
            QUICVideoHeader(flags: (keyframe ? 1 : 0) | (recovery && !keyframe ? 2 : 0) | (parity ? 4 : 0), epoch: epoch,
                frame: frame, index: UInt16(index), k: UInt16(k), r: UInt8(r), block: UInt8(block),
                tail: UInt16(tail), sent: sent).encoded() + payload
        }
        for i in 0..<n { packets.append(packet(data[i], i, n, i / 100, false)) }
        if r > 0 {
            for start in stride(from: 0, to: n, by: 100) {
                let block = Array(data[start..<min(n, start + 100)])
                guard let parity = QUICReedSolomon.encode(block, parity: r) else { return nil }
                for (j, payload) in parity.enumerated() { packets.append(packet(payload, j, block.count, start / 100, true)) }
            }
        }
        return packets
    }
}

/// Per-connection numbering. Repeated parameter sets on an ordinary keyframe are NOT a restart.
/// The caller calls restart only on an actual encoder/source restart, then numbers every output
/// before deciding whether to send it. Exhaustion reconnects instead of reusing old identifiers.
public struct QUICVideoClock {
    public private(set) var epoch: UInt16 = 0
    public private(set) var frame: UInt32 = 0
    public init() {}
    public mutating func restart() -> Bool {
        guard epoch < .max else { return false }
        epoch += 1; frame = 0
        return true
    }
    public mutating func encodedFrame() -> Bool {
        if epoch == 0 { epoch = 1 }
        guard frame < .max else { return false }
        frame += 1
        return true
    }
}
