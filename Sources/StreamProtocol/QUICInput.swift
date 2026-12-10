import Foundation

public enum QUICInputDatagram {
    case copy([(seq: UInt32, message: StreamMessage)])
    case move(moveSeq: UInt32, after: UInt32, message: StreamMessage)

    private static func message(_ d: Data) -> StreamMessage? {
        guard let h = StreamMessage.parseHeader(d), d.count == 14 + h.payloadLength,
              QUICChannel.route(kind: h.kind.rawValue, direction: .deviceToHost) == .input else { return nil }
        return StreamMessage(kind: h.kind, timestamp: h.timestamp, isKeyframe: h.isKeyframe, payload: Data(d.dropFirst(14)))
    }
    public static func parse(_ d: Data) -> QUICInputDatagram? {
        guard d.count <= 1100, d.count >= 6 else { return nil }
        let seq = d.readBigEndian(UInt32.self, at: 1)
        guard seq > 0 else { return nil }
        switch d.first {
        case 5:
            let count = Int(d[d.startIndex + 5])
            guard (1...3).contains(count), seq >= count else { return nil }
            var offset = 6
            var entries: [(seq: UInt32, message: StreamMessage)] = []
            for i in 0..<count {
                guard d.count >= offset + 2 else { return nil }
                let length = Int(d.readBigEndian(UInt16.self, at: offset)); offset += 2
                guard d.count >= offset + length,
                      let m = message(Data(d.dropFirst(offset).prefix(length))) else { return nil }
                entries.append((seq - UInt32(count - 1) + UInt32(i), m)); offset += length
            }
            guard offset == d.count else { return nil }
            return .copy(entries)
        case 6:
            guard d.count >= 23, let m = message(Data(d.dropFirst(9))), m.kind == .input,
                  let event = try? JSONDecoder().decode(InputEvent.self, from: m.payload),
                  case .pointer(.move, _, _) = event else { return nil }
            return .move(moveSeq: seq, after: d.readBigEndian(UInt32.self, at: 5), message: m)
        default: return nil
        }
    }
}

/// Queue-confined pure ordering state. The consumer applies returned records in array order.
public struct QUICInputSequencer {
    public enum Source { case stream, copy }
    public enum ProtocolError: Error { case invalidSequence, holdOverflow }
    public struct Record {
        public let seq: UInt32
        public let message: StreamMessage
        /// Which carrier delivered it first and when (the `now` passed to `receive`), for timing.
        public var firstSource: Source? = nil
        public var firstArrival: Double? = nil
    }
    public struct Counters {
        public var dupDropped = 0, copyFirst = 0, held = 0, moveDropped = 0, misorder = 0
        public var maxGapMilliseconds = 0.0
    }
    public private(set) var next: UInt64 = 1 // no wrap into another event at UInt32.max
    public private(set) var lastMove: UInt32 = 0
    public private(set) var counters = Counters()
    /// About 30 s of scripted input at 133 events a second: a lost stream record can take seconds
    /// to be resent under loss, and every later event waits for it.
    public static let holdLimit = 4096
    private var held: [UInt32: StreamMessage] = [:]
    private struct Arrival { var stream: Double?; var copy: Double? }
    private var arrivals: [UInt32: Arrival] = [:]
    // Gap diagnostics retain at most 1,024 recent records plus the bounded held records.
    // Evicting a diagnostic never changes ordering or duplicate suppression.
    public init() {}
    public mutating func takeCounters() -> Counters {
        let result = counters; counters = Counters(); return result
    }
    public mutating func receive(seq: UInt32, message: StreamMessage, source: Source, now: Double) throws -> [Record] {
        guard seq > 0 else { throw ProtocolError.invalidSequence }
        if UInt64(seq) < next, arrivals[seq] == nil {
            counters.dupDropped += 1; return []
        }
        var arrival = arrivals[seq] ?? Arrival()
        let bothBefore = arrival.stream != nil && arrival.copy != nil
        if source == .stream, arrival.stream == nil { arrival.stream = now }
        if source == .copy, arrival.copy == nil { arrival.copy = now }
        if !bothBefore, let stream = arrival.stream, let copy = arrival.copy {
            counters.maxGapMilliseconds = max(counters.maxGapMilliseconds, abs(stream - copy) * 1000)
        }
        if arrivals.count >= 1024 {
            let floor = next > 1024 ? next - 1024 : 0
            arrivals = arrivals.filter { UInt64($0.key) >= floor }
        }
        arrivals[seq] = arrival
        if UInt64(seq) < next, arrival.stream != nil, arrival.copy != nil { arrivals[seq] = nil }
        if UInt64(seq) < next || held[seq] != nil {
            counters.dupDropped += 1; return []
        }
        if UInt64(seq) > next {
            guard held.count < Self.holdLimit else { throw ProtocolError.holdOverflow }
            held[seq] = message; counters.held += 1; return []
        }
        var result: [Record] = []
        var current: (UInt32, StreamMessage)? = (seq, message)
        while let (number, m) = current {
            if UInt64(number) != next { counters.misorder += 1 }
            let seen = arrivals[number]
            if seen?.stream == nil { counters.copyFirst += 1 }
            var record = Record(seq: number, message: m)
            switch (seen?.stream, seen?.copy) {
            case let (s?, c?): record.firstSource = s <= c ? .stream : .copy; record.firstArrival = min(s, c)
            case let (s?, nil): record.firstSource = .stream; record.firstArrival = s
            case let (nil, c?): record.firstSource = .copy; record.firstArrival = c
            default: break
            }
            result.append(record)
            next += 1
            if let arrival = arrivals[number], arrival.stream != nil, arrival.copy != nil { arrivals[number] = nil }
            current = next <= UInt32.max ? held.removeValue(forKey: UInt32(next)).map { (UInt32(next), $0) } : nil
        }
        return result
    }
    public mutating func move(moveSeq: UInt32, after: UInt32) -> Bool {
        guard moveSeq > lastMove, UInt64(after) < next else { counters.moveDropped += 1; return false }
        lastMove = moveSeq
        return true
    }
}
