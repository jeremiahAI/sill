import Foundation
import Network
import StreamProtocol

/// Reliable streams and the datagram flow. Mirrors spike s1's accepted
/// group/newConnectionHandler/extract pattern, using only macOS 14 APIs. Everything, including
/// callbacks and stream ownership, runs on StreamServer.queue; never the main actor.
final class QUICSession {
    let group: NWConnectionGroup
    private let queue: DispatchQueue
    private(set) var control: NWConnection?
    private(set) var input: NWConnection?
    private var streams: [NWConnection] = []
    private var outgoing: [QUICChannel: NWConnection] = [:]
    private var incomingCount = 0
    private var datagram: NWConnection?
    private(set) var datagramReady = false
    var onDatagram: ((Data) -> Void)?
    private(set) var ended = false
    private let acceptedEndpoint: NWEndpoint?
    private var admitted = false
    private var closing = false
    private var closingCompletions: [NWConnection.SendCompletion] = []
    private(set) var endError: NWError?
    var onReady: (() -> Void)?
    var onControl: ((NWConnection) -> Void)?
    var onInput: ((NWConnection) -> Void)?
    var onEnd: (() -> Void)?
    var onPathChanged: (() -> Void)?
    private let contexts = Dictionary(uniqueKeysWithValues: QUICChannel.allCases.map {
        ($0, NWConnection.ContentContext(identifier: "sill.quic.\($0.rawValue)", isFinal: true))
    })

    init(_ group: NWConnectionGroup, queue: DispatchQueue) {
        acceptedEndpoint = group.descriptor.members.first
        self.group = group
        self.queue = queue
    }

    func start() {
        group.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                if let meta = self.group.metadata(definition: NWProtocolQUIC.definition) as? NWProtocolQUIC.Metadata {
                    meta.keepAlive = .on
                }
                self.extractDatagrams()
                self.onReady?()
            case .failed(let error): self.endError = error; self.cancel()
            case .cancelled: self.cancel()
            default: break // s1: transient waiting/network-down and teardown EINVAL are normal.
            }
        }
        group.newConnectionHandler = { [weak self] c in self?.accept(c) }
        group.start(queue: queue)
    }

    private func accept(_ c: NWConnection) {
        guard !ended else { c.cancel(); return }
        streams.append(c)
        var readingTag = false // network queue; a path becoming ready again must not read a second tag
        c.stateUpdateHandler = { [weak self, weak c] state in
            guard let self, let c else { return }
            switch state {
            case .ready:
                guard !readingTag else { return }
                readingTag = true
                guard let meta = c.metadata(definition: NWProtocolQUIC.definition) as? NWProtocolQUIC.Metadata else { self.cancel(); return }
                // s1: inbound datagrams may have their own flow even after extract. No stream
                // tag, no stream quota, and keep receiving from BOTH flows in that race.
                if meta.usableDatagramFrameSize > 0 {
                    if meta.usableDatagramFrameSize >= 1100, !self.datagramReady {
                        self.datagram = c; self.datagramReady = true
                    }
                    self.receiveDatagram(c)
                    return
                }
                guard self.incomingCount < 2 else { self.cancel(); return }
                self.incomingCount += 1
                meta.keepAlive = .on
                let uni = (meta.streamIdentifier & 2) != 0
                c.receive(minimumIncompleteLength: 1, maximumLength: 1) { [weak self] data, _, complete, error in
                    guard let self, !self.ended else { return }
                    guard error == nil, !complete, let tag = data?.first else { self.cancel(); return }
                    switch tag {
                    case QUICChannel.control.rawValue where !uni && self.control == nil:
                        self.control = c
                        self.onControl?(c)
                    case QUICChannel.input.rawValue where uni && self.input == nil:
                        self.input = c
                        if self.admitted { self.onInput?(c) }
                    default: self.cancel()
                    }
                }
            case .failed, .cancelled:
                // Losing reliable input can strand records held behind a missing sequence.
                if self.control === c || self.input === c { self.cancel() }
                else { self.datagramUnavailable(c) }
            default: break
            }
        }
        c.pathUpdateHandler = { [weak self] path in self?.checkPath(path) }
        c.start(queue: queue)
    }

    private func extractDatagrams() {
        guard datagram == nil, !ended else { return }
        let options = NWProtocolQUIC.Options()
        options.isDatagram = true
        guard let c = group.extract(using: options) else { return }
        datagram = c
        streams.append(c)
        var receiving = false
        c.stateUpdateHandler = { [weak self, weak c] state in
            guard let self, let c, !self.ended else { return }
            if case .ready = state, !receiving {
                receiving = true
                if let meta = c.metadata(definition: NWProtocolQUIC.definition) as? NWProtocolQUIC.Metadata,
                   meta.usableDatagramFrameSize >= 1100, !self.datagramReady {
                    self.datagram = c
                    self.datagramReady = true
                }
                self.receiveDatagram(c)
            }
            if case .failed = state { self.datagramUnavailable(c) }
            if case .cancelled = state { self.datagramUnavailable(c) }
        }
        c.start(queue: queue)
    }

    private func receiveDatagram(_ c: NWConnection) {
        c.receiveMessage { [weak self, weak c] data, _, isComplete, error in
            guard let self, let c, !self.ended else { return }
            if let data, data.count <= 1100, self.admitted { self.onDatagram?(data) }
            if error == nil, !(data == nil && isComplete) { self.receiveDatagram(c) }
            else { self.datagramUnavailable(c) }
        }
    }

    /// Datagram failure must not tear down a generation-1 peer that never offered RFC 9221.
    /// If the two s1 flows raced, retain the other ready one. Generation 2 drops/asks for a
    /// keyframe while unavailable; it never falls back to sending video on the reliable lane.
    private func datagramUnavailable(_ c: NWConnection) {
        streams.removeAll { $0 === c }
        guard datagram === c else { return }
        datagram = streams.first { other in
            other !== c && other.state == .ready &&
                ((other.metadata(definition: NWProtocolQUIC.definition) as? NWProtocolQUIC.Metadata)?.usableDatagramFrameSize ?? 0) >= 1100
        }
        datagramReady = datagram != nil
    }

    /// Video expires after 500 ms inside Network.framework: QUIC's congestion window covers
    /// datagrams too, and without a bound they queue ahead of every stream (pings, input).
    static let videoContext = NWConnection.ContentContext(identifier: "sill-video", expiration: 500, priority: 0.1)

    func sendDatagram(_ data: Data, completion: NWConnection.SendCompletion) {
        guard !ended, !closing, datagramReady, let datagram, data.count <= 1100 else { fail(completion); return }
        datagram.send(content: data, contentContext: Self.videoContext, isComplete: true, completion: completion)
    }

    /// Preserve the video lane's channel tag in generation 2; it then remains idle.
    func openVideo() {
        guard outgoing[.video] == nil else { return }
        send(Data(), channel: .video, completion: .contentProcessed { _ in })
    }

    func checkPath(_ path: NWPath) {
        guard !ended else { return }
        // No API proof of peer migration tracking: a missing or changed endpoint closes.
        guard QUICPathPolicy.keepsEndpoint(admitted: acceptedEndpoint, current: path.remoteEndpoint) else { cancel(); return }
        onPathChanged?()
    }

    /// Called only after the control hello and DoorPolicy's final check. Input bytes have not
    /// been read yet, even when the device opened its input stream before its hello was judged.
    func admit(inputHandler: @escaping (NWConnection) -> Void) {
        admitted = true
        onInput = inputHandler
        if let input { inputHandler(input) }
    }

    func send(_ data: Data, channel: QUICChannel, completion: NWConnection.SendCompletion) {
        guard !ended, let control else { cancel(); fail(completion); return }
        // Once FIN is queued no later catalog/frame may race it or reset the group.
        guard !closing else {
            // Complete only after teardown: pumps must never re-enter a live closing session.
            closingCompletions.append(completion)
            return
        }
        let c: NWConnection
        if channel == .control {
            c = control // The opener sent the one channel byte; replies have no second preamble.
        } else if let existing = outgoing[channel] {
            c = existing
        } else {
            let options = NWProtocolQUIC.Options()
            options.direction = .unidirectional
            guard let stream = group.extract(using: options) else { cancel(); fail(completion); return }
            outgoing[channel] = stream
            streams.append(stream)
            c = stream
            stream.stateUpdateHandler = { [weak self, weak stream] state in
                if case .failed = state { self?.cancel() }
                if case .ready = state,
                   let meta = stream?.metadata(definition: NWProtocolQUIC.definition) as? NWProtocolQUIC.Metadata {
                    meta.keepAlive = .on
                }
            }
            stream.start(queue: queue)
            stream.send(content: Data([channel.rawValue]), contentContext: contexts[channel]!, isComplete: false,
                        completion: .contentProcessed { [weak self] error in if error != nil { self?.cancel() } })
        }
        // openVideo needs only the channel byte queued above, with no empty stream write.
        if data.isEmpty {
            if case .contentProcessed(let done) = completion { done(nil) }
            return
        }
        // isComplete belongs only on the last chunk of a stream, never on a Sill message (s1).
        c.send(content: data, contentContext: contexts[channel]!, isComplete: false, completion: completion)
    }

    func goodbye(_ data: Data, within: TimeInterval) {
        guard !ended, let control else { cancel(); return }
        guard !closing else { return }
        closing = true
        control.send(content: data, contentContext: .finalMessage, isComplete: true,
                     completion: .contentProcessed { _ in })
        queue.asyncAfter(deadline: .now() + within) { [weak self] in self?.cancel() }
    }

    private func fail(_ completion: NWConnection.SendCompletion) {
        if case .contentProcessed(let done) = completion { done(.posix(.ECANCELED)) }
    }

    func cancel() {
        guard !ended else { return }
        ended = true
        for stream in streams { stream.cancel() }
        group.cancel()
        onEnd?() // unregister synchronously, even when the control state callback never arrives
        let completions = closingCompletions
        closingCompletions.removeAll()
        for completion in completions { fail(completion) }
        for stream in streams {
            stream.stateUpdateHandler = nil
            stream.pathUpdateHandler = nil
        }
        group.stateUpdateHandler = nil
        group.newConnectionHandler = nil
        streams.removeAll(); outgoing.removeAll(); datagram = nil; datagramReady = false; onDatagram = nil
        onReady = nil; onControl = nil; onInput = nil; onEnd = nil; onPathChanged = nil
    }
}
