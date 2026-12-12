import Foundation
import Network
import StreamProtocol

/// One stable identity for pacing/recovery, independent of how many streams carry a session.
/// All methods and callbacks belong to StreamServer.queue. The control connection remains the
/// coordinator's opaque session handle (input ownership, files, menus); it never sends directly.
final class ClientTransport {
    let connection: NWConnection
    let quic: QUICSession?
    var generation = 1
    private(set) var generation2 = false
    /// Generation 3 (step3-contract.md): generation 2 plus acks, nacks and recovery frames.
    var generation3: Bool { generation2 && generation >= 3 }
    var windowListOffer: (() -> Bool)?
    var identity: ObjectIdentifier { ObjectIdentifier(self) }

    init(_ connection: NWConnection, quic: QUICSession? = nil) {
        self.connection = connection
        self.quic = quic
    }

    func send(content: Data?, completion: NWConnection.SendCompletion) {
        // Lists are shared by the coordinator, but the QUIC offer belongs to this door kind.
        // With no offer the original TCP bytes pass through untouched.
        if let content, content.first == StreamMessageKind.windowList.rawValue,
           windowListOffer?() == true,
           let header = StreamMessage.parseHeader(Data(content.prefix(StreamMessage.headerLength))),
           var list = Wire.decode(WindowList.self, from: Data(content.dropFirst(StreamMessage.headerLength))) {
            list.quic = quic == nil ? QUICGeneration.current : generation
            if quic != nil, generation >= 2 { generation2 = true }
            sendRaw(content: StreamMessage(kind: header.kind, timestamp: header.timestamp,
                                           isKeyframe: header.isKeyframe, payload: Wire.encode(list)).serialized(), completion: completion)
            return
        }
        sendRaw(content: content, completion: completion)
    }

    private func sendRaw(content: Data?, completion: NWConnection.SendCompletion) {
        guard let quic, let data = content else {
            connection.send(content: content, completion: completion)
            return
        }
        // Every caller supplies an already serialized message; the wire header stays untouched.
        let kind = data.first ?? StreamMessageKind.unknown.rawValue
        let type = kind == 43 && data.count > StreamMessage.headerLength ? data[StreamMessage.headerLength] : nil
        quic.send(data, channel: QUICChannel.route(kind: kind, direction: .hostToDevice, audioPacketType: type),
                  completion: completion)
    }

    func cancel() {
        if let quic { quic.cancel() } else { connection.cancel() }
    }
}
