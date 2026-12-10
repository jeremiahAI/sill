import Foundation

/// Step 2 §6.1. No transport or clock: offsets are relative even for a sliced Data.
struct QUICFeedback: Equatable {
    struct Entry: Equatable {
        let frame: UInt32
        let first: UInt32
        let last: UInt32
        let received: UInt16
        let expected: UInt16
    }
    let seq: UInt16
    let epoch: UInt16
    let highest: UInt32
    let completed: UInt32
    let bitmap: UInt32
    let nack: UInt32
    let lossPermille: UInt16
    let entries: [Entry]

    static func parse(_ data: Data) -> Self? {
        guard (25...1100).contains(data.count) else { return nil }
        let b = [UInt8](data)
        func u16(_ i: Int) -> UInt16 { UInt16(b[i]) << 8 | UInt16(b[i + 1]) }
        func u32(_ i: Int) -> UInt32 { UInt32(u16(i)) << 16 | UInt32(u16(i + 2)) }
        let n = Int(b[24])
        guard b[0] == 2, b[1] == 1, n <= 67, b.count == 25 + n * 16,
              u16(22) <= 1000 else { return nil }
        let entries = (0..<n).map { index in
            let i = 25 + index * 16
            return Entry(frame: u32(i), first: u32(i + 4), last: u32(i + 8),
                         received: u16(i + 12), expected: u16(i + 14))
        }
        return Self(seq: u16(2), epoch: u16(4), highest: u32(6), completed: u32(10),
                    bitmap: u32(14), nack: u32(18), lossPermille: u16(22), entries: entries)
    }
}

/// Queue-confined, per-connection estimator and controller (§§6.2–6.3).
/// Host times are monotonic seconds; wire times are wrapping microseconds on independent clocks.
struct QUICRate {
    enum Signal { case normal, underuse, overuse }
    struct FrameKey: Hashable { let epoch: UInt16; let frame: UInt32 }
    struct Sent {
        let first: UInt32
        let last: UInt32
        let packets: Int
        let at: Double
        var bytes: Int { packets * 1100 }
    }
    private(set) var sent: [FrameKey: Sent] = [:]
    private(set) var target: Double
    private(set) var ceiling: Double
    private(set) var received = 0.0 // bits/s
    private(set) var trend = 0.0 // ms, scaled slope
    private(set) var reportTrendMaximum = 0.0
    private(set) var threshold = 12.5
    private(set) var signal = Signal.normal
    private(set) var lastOveruse: Double?
    private var sequence: UInt16?
    private var lastReport: Double?
    private var lastVideo: Double?
    private var silenceAnchor: Double?
    private var decreasedAt: Double?
    private var lossAt: Double?
    private var staleAt: Double?
    private var previous: (key: FrameKey, sent: UInt32, arrival: UInt32)?
    private var arrivalTime = 0.0
    private var accumulated = 0.0
    private var smoothed = 0.0
    private var points: [(x: Double, y: Double)] = []
    private var overSince: Double?
    private var overGroups = 0
    private struct RateSample { let at: Double; let first: UInt32; let last: UInt32; let bytes: Double }
    private var samples: [RateSample] = []

    /// A new running bitrate (a pipeline restart) keeps what the link taught: only the ceiling moves.
    mutating func setCeiling(_ value: Double) {
        ceiling = max(300_000, value)
        target = min(target, ceiling)
    }

    init(ceiling: Double) {
        self.ceiling = max(300_000, ceiling)
        target = self.ceiling
    }

    mutating func remember(epoch: UInt16, frame: UInt32, first: UInt32, last: UInt32, packets: Int, now: Double) {
        tick(now: now)
        sent[FrameKey(epoch: epoch, frame: frame)] = Sent(first: first, last: last, packets: packets, at: now)
        if lastVideo == nil || now - lastVideo! > 1 { silenceAnchor = now }
        lastVideo = now
    }

    private static func milliseconds(_ a: UInt32, _ b: UInt32) -> Double {
        Double(Int32(bitPattern: a &- b)) / 1000
    }

    private mutating func prune(now: Double) {
        sent = sent.filter { now - $0.value.at <= 2 }
        samples.removeAll { now - $0.at > 0.5 }
        measureReceived()
    }

    /// Returns false for duplicates/reordered reports, including across the u16 wrap.
    @discardableResult
    mutating func report(_ report: QUICFeedback, now: Double, rtt: Double) -> Bool {
        if let sequence, Int16(bitPattern: report.seq &- sequence) <= 0 { return false }
        tick(now: now)
        let elapsed = min(0.1, max(0, now - (lastReport ?? now)))
        reportTrendMaximum = 0
        sequence = report.seq
        lastReport = now
        silenceAnchor = now
        var groups = 0
        for entry in report.entries {
            let key = FrameKey(epoch: report.epoch, frame: entry.frame)
            guard let frame = sent[key], entry.received > 0 else { continue }
            if Self.milliseconds(entry.last, entry.first) >= 0 {
                samples.append(RateSample(at: now, first: entry.first, last: entry.last, bytes: Double(entry.received) * 1100))
            }
            if let p = previous, p.key.epoch == key.epoch {
                guard key.frame >= p.key.frame else { continue }
                let dt = Self.milliseconds(entry.last, p.arrival)
                guard dt > 0 else { continue }
                accumulated += dt - Self.milliseconds(frame.last, p.sent)
                smoothed = 0.9 * smoothed + 0.1 * accumulated
                arrivalTime += dt
                points.append((arrivalTime, smoothed))
                if points.count > 20 { points.removeFirst() }
                let count = Double(points.count)
                let x = points.reduce(0) { $0 + $1.x } / count
                let y = points.reduce(0) { $0 + $1.y } / count
                let denominator = points.reduce(0) { $0 + ($1.x - x) * ($1.x - x) }
                trend = denominator > 0 ? points.reduce(0) { $0 + ($1.x - x) * ($1.y - y) } / denominator * 20 * 4 : 0
                reportTrendMaximum = max(reportTrendMaximum, abs(trend))
                if trend > threshold {
                    if overSince == nil { overSince = arrivalTime }
                    overGroups += 1
                    signal = overGroups >= 2 && arrivalTime - overSince! >= 10 ? .overuse : .normal
                } else {
                    overSince = nil; overGroups = 0
                    signal = trend < -threshold ? .underuse : .normal
                }
                let magnitude = abs(trend)
                if magnitude <= threshold + 15 {
                    threshold += min(dt, 100) * (magnitude < threshold ? 0.039 : 0.0087) * (magnitude - threshold)
                    threshold = min(600, max(6, threshold))
                }
                groups += 1
            } else {
                // A new epoch or expired baseline starts a fresh trend, never a clock jump.
                accumulated = 0; smoothed = 0; arrivalTime = 0; trend = 0; threshold = 12.5
                points = [(0, 0)]; overSince = nil; overGroups = 0; signal = .normal
                groups += 1
            }
            previous = (key, frame.last, entry.last)
        }
        measureReceived()
        // A report with no usable group holds the last signal back from acting (overuse needs a
        // group), but a normal increase still counts its elapsed time.
        if groups == 0 { signal = .normal }
        // Every frame the report names is older than what the host still remembers (2 s): the
        // queue is longer than the memory, so no delay sample can come. Act as on silence.
        if groups == 0, !report.entries.isEmpty,
           let oldest = sent.keys.filter({ $0.epoch == report.epoch }).map(\.frame).min(),
           report.entries.allSatisfy({ $0.frame < oldest }),
           staleAt.map({ now - $0 >= 1 }) ?? true {
            target = max(300_000, target * 0.5)
            lastOveruse = target
            decreasedAt = now
            staleAt = now
        }
        do {
            let holding = decreasedAt.map { now - $0 < 0.3 } ?? false
            switch signal {
            case .overuse:
                if !holding, received > 0 {
                    target = min(ceiling, max(300_000, min(target, 0.85 * received)))
                    lastOveruse = target
                    decreasedAt = now
                }
            case .normal:
                if !holding, received >= 0.5 * target {
                    if lastOveruse == nil || target < 0.9 * lastOveruse! {
                        target *= pow(1.08, elapsed)
                    } else {
                        target += 1100 * 8 * elapsed / max(0.001, rtt)
                    }
                }
            case .underuse: break
            }
        }
        if report.lossPermille > 100, lossAt.map({ now - $0 >= 1 }) ?? true {
            target *= 1 - 0.5 * Double(report.lossPermille) / 1000
            lossAt = now
        }
        target = min(ceiling, max(300_000, target))
        return true
    }

    private mutating func measureReceived() {
        guard let anchor = samples.last?.last else { received = 0; return }
        var minFirst = Double.infinity
        var maxLast = -Double.infinity
        var totalBytes = 0.0
        for s in samples {
            let first = Self.milliseconds(s.first, anchor)
            let last = first + Self.milliseconds(s.last, s.first)
            if first < minFirst { minFirst = first }
            if last > maxLast { maxLast = last }
            totalBytes += s.bytes
        }
        received = maxLast > minFirst ? totalBytes * 8000 / (maxLast - minFirst) : 0
    }

    /// Also called without reports, so a congested feedback path cannot leave the rate unbounded.
    mutating func tick(now: Double) {
        prune(now: now)
        if let previous, !sent.keys.contains(previous.key) { self.previous = nil }
        guard let lastVideo, now - lastVideo <= 1,
              let anchor = silenceAnchor, now - anchor >= 1 else { return }
        target = max(300_000, target * 0.5)
        silenceAnchor = now
    }
}

/// The no-restart actuator policy (§6.4), independent of VideoToolbox and its queue.
struct QUICRateOutput {
    let configuredBitrate: Int
    let configuredFPS: Int
    let floor: Double
    private(set) var bitrate: Int
    private(set) var fps: Int
    private var bitrateAt: Double?
    private var belowSince: Double?
    private var headroomSince: Double?

    init(bitrate: Int, fps: Int, width: Int, height: Int) {
        configuredBitrate = bitrate; configuredFPS = fps
        self.bitrate = bitrate; self.fps = fps
        floor = min(Double(bitrate), 0.02 * Double(width) * Double(height) * Double(fps))
    }

    mutating func update(target: Double?, followsBitrate: Bool, now: Double) {
        guard let requested = target else {
            bitrate = configuredBitrate; fps = configuredFPS
            bitrateAt = nil; belowSince = nil; headroomSince = nil
            return
        }
        let target = min(Double(configuredBitrate), max(0, requested))
        if followsBitrate {
            let wanted = Int(max(floor, target))
            if abs(Double(wanted - bitrate)) >= Double(bitrate) * 0.05,
               bitrateAt.map({ now - $0 >= 0.2 }) ?? true {
                bitrate = wanted; bitrateAt = now
            }
        } else { bitrate = configuredBitrate }
        if target < floor {
            if belowSince == nil { belowSince = now }
        } else { belowSince = nil }
        let steps = ([configuredFPS] + [120, 60, 30, 20, 15, 10].filter { $0 < configuredFPS })
        let runningFPS = Double(configuredFPS), runningBitrate = Double(bitrate)
        let allowed = runningFPS * target / runningBitrate
        let need: (Int) -> Double = { step in 0.9 * (Double(step) / runningFPS) * runningBitrate }
        if (!followsBitrate || belowSince.map({ now - $0 >= 2 }) ?? false), target < need(fps) {
            let wanted = steps.first { Double($0) <= allowed } ?? steps.last!
            if wanted < fps { fps = wanted; headroomSince = nil }
        }
        guard let i = steps.firstIndex(of: fps), i > 0 else { headroomSince = nil; return }
        // Require sustained spare capacity before climbing one rung.
        if target >= need(steps[i - 1]) {
            if headroomSince == nil { headroomSince = now }
            if now - headroomSince! >= 2 { fps = steps[i - 1]; headroomSince = nil }
        } else { headroomSince = nil }
    }
}
