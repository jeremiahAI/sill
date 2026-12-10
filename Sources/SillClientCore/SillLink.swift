import Foundation
import Network
#if canImport(StreamProtocol)
import StreamProtocol
#endif

/// Ordering is guaranteed only within a lane. TCP is currently the only implementation.
/// Future QUIC generation 2 datagram transports may lose whole video/audio messages.
/// Decoders must recover through keyframeRequest rather than assuming every frame arrives.
public enum SillLane: Sendable, CaseIterable {
    case control, input, video, audio, bulk
    public static func routing(_ kind: StreamMessageKind) -> SillLane {
        switch kind.rawValue {
        case 0, 1, 44: return .video
        case 43: return .audio
        case 3, 4, 5, 34: return .bulk
        case 8, 26, 28, 45: return .input
        default: return .control
        }
    }
}

public enum SillLinkEnd {
    case closed(Error?)
    case tooBig(StreamHeader)
}

/// A connected, authenticated message transport. Callbacks run on its serial network queue.
/// Connection establishment and session hand-over policy live above this boundary.
public protocol SillLink: AnyObject {
    var peerFingerprint: Data? { get }
    var alpn: String? { get }
    func send(_ message: StreamMessage, lane: SillLane, completion: @escaping (Error?) -> Void)
    func sendFramed(_ data: Data, lane: SillLane, completion: @escaping (Error?) -> Void)
    func messages(stillReads: @escaping () -> Bool, onBytes: @escaping (Int) -> Void,
                  onMessage: @escaping (StreamHeader, Data) -> Void, onEnd: @escaping (SillLinkEnd) -> Void)
    func close(reason: String)
}

public extension SillLink {
    /// A receiving adapter for transports whose readers deliver independent logical lanes.
    func messagesByLane(stillReads: @escaping () -> Bool, onBytes: @escaping (Int) -> Void,
                        onMessage: @escaping (SillLane, StreamHeader, Data) -> Void,
                        onEnd: @escaping (SillLinkEnd) -> Void) {
        messages(stillReads: stillReads, onBytes: onBytes,
                 onMessage: { header, data in onMessage(SillLane.routing(header.kind), header, data) }, onEnd: onEnd)
    }

    /// Preserves already-stamped messages queued during a connection hand-over.
    func sendFramed(_ data: Data, lane: SillLane, completion: @escaping (Error?) -> Void) {
        guard let header = StreamMessage.parseHeader(data), data.count == StreamMessage.headerLength + header.payloadLength else {
            completion(CocoaError(.fileReadCorruptFile)); return
        }
        send(StreamMessage(kind: header.kind, timestamp: header.timestamp, isKeyframe: header.isKeyframe,
                           payload: Data(data.dropFirst(StreamMessage.headerLength))), lane: lane, completion: completion)
    }

    func send(_ kind: StreamMessageKind, payload: Data, lane: SillLane) {
        send(StreamMessage(kind: kind, timestamp: Date().timeIntervalSince1970, isKeyframe: false, payload: payload),
             lane: lane, completion: { _ in })
    }
}

/// The existing Network.framework TCP/TLS path. It neither opens a second reader nor changes framing.
@_spi(iOSApp) public final class NWConnectionLink: SillLink {
    private let connection: NWConnection
    public init(_ connection: NWConnection) { self.connection = connection }
    public var peerFingerprint: Data? { RemoteTLS.peerFingerprint(connection) }
    public var alpn: String? { RemoteTLS.negotiatedALPN(connection) }
    public func send(_ message: StreamMessage, lane: SillLane, completion: @escaping (Error?) -> Void) {
        connection.send(content: message.serialized(), completion: .contentProcessed { completion($0) })
    }
    public func sendFramed(_ data: Data, lane: SillLane, completion: @escaping (Error?) -> Void) {
        connection.send(content: data, completion: .contentProcessed { completion($0) })
    }
    public func messages(stillReads: @escaping () -> Bool, onBytes: @escaping (Int) -> Void,
                          onMessage: @escaping (StreamHeader, Data) -> Void, onEnd: @escaping (SillLinkEnd) -> Void) {
        MessageReader(connection: connection, stillReads: stillReads, onBytes: onBytes, onMessage: onMessage,
                      onEnd: { end in
            switch end {
            case .closed(let error): onEnd(.closed(error))
            case .tooBig(let header): onEnd(.tooBig(header))
            }
        }).start()
    }
    public func close(reason: String) { connection.cancel() }
}
