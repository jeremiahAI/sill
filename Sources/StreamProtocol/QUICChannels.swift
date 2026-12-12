// QUIC generation 1: every stream starts with ONE channel byte, followed by unchanged
// 14-byte-header StreamMessages. The device opens bidirectional control (hello first) and
// unidirectional input; the host opens unidirectional audio, bulk and video. Parameter sets
// and frames share the one ordered video stream. Audio type 1 (format) stays on control;
// only type 2 (packets) uses audio. No datagrams or extra input sequence prefix in generation 1.
// Input kinds may arrive on control or input; order across streams is not guaranteed.

public enum QUICChannel: UInt8, Sendable, CaseIterable {
    case control = 1
    case input = 2
    case audio = 3
    case bulk = 4
    case video = 5

    public enum Direction: Sendable { case hostToDevice, deviceToHost }

    /// Pure, total routing table. Raw kinds deliberately preserve unknown numbers: future kinds
    /// use control unless a later negotiated generation defines otherwise.
    public static func route(kind: UInt8, direction: Direction, audioPacketType: UInt8? = nil) -> QUICChannel {
        switch direction {
        case .hostToDevice:
            switch kind {
            case 0, 1: return .video
            case 43 where audioPacketType == 2: return .audio
            case 3, 4, 5: return .bulk
            default: return .control
            }
        case .deviceToHost:
            switch kind {
            case 8, 28, 47: return .input
            default: return .control
            }
        }
    }
}

public enum QUICGeneration {
    public static let current = 3

    public static func negotiated(device: Int?) -> Int {
        min(max(1, device ?? 1), current)
    }
}

/// Application bounds for reliable catalog traffic, independent of the video pacing budget.
/// A backstop against a peer that stops reading, never a cap on a real catalog: TCP has none,
/// and one catalog is an icon per installed app plus a thumbnail per window, all queued at
/// once (167 icons on the test Mac ended every session at a limit of 128, step 1 live).
public enum QUICSendPolicy {
    public static let bulkByteLimit = 64 * 1024 * 1024
    public static let bulkMessageLimit = 8192

    public static func acceptsBulk(bytes: Int, pendingBytes: Int, pendingMessages: Int) -> Bool {
        bytes >= 0 && pendingBytes >= 0 && pendingMessages >= 0
            && bytes <= bulkByteLimit && pendingBytes <= bulkByteLimit - bytes
            && pendingMessages < bulkMessageLimit
    }
}

/// A generation-1 session must reconnect if a path update cannot prove the admitted endpoint.
public enum QUICPathPolicy {
    public static func keepsEndpoint<Endpoint: Equatable>(admitted: Endpoint?, current: Endpoint?) -> Bool {
        guard let admitted, let current else { return false }
        return admitted == current
    }
}
