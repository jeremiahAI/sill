import Foundation
import Network
import StreamProtocol

/// One UDP listener for one TCP-equivalent Door. Everything except set's entry belongs to
/// StreamServer.queue. A replacement never binds until the old listener reports cancelled.
final class QUICServer {
    private unowned let server: StreamServer
    private let door: Door
    private var listener: NWListener?
    private var stopping = false
    private var sessions: [ObjectIdentifier: QUICSession] = [:]
    private var wanted = false
    private var peerToPeer = false
    private var port = 0
    private var retry: DispatchWorkItem?
    private var cancelWatch: DispatchWorkItem?
    private var offeredPort: Int?
    var onPort: ((Int?) -> Void)?

    init(server: StreamServer, door: Door) {
        self.server = server
        self.door = door
    }

    func set(wanted: Bool, port: Int, peerToPeer: Bool = false, endSessions: Bool = true) {
        server.queue.async { [self] in
            let changed = self.port != port || self.peerToPeer != peerToPeer
            self.wanted = wanted
            self.port = port
            self.peerToPeer = peerToPeer
            if !wanted {
                if endSessions { for session in Array(sessions.values) { session.cancel() } }
                retry?.cancel(); retry = nil
                stop()
            } else if changed, listener != nil {
                stop()
            } else if listener == nil, retry == nil {
                start()
            }
        }
    }

    private func offer(_ port: Int?) {
        guard offeredPort != port else { return }
        offeredPort = port
        if door.kind == .home {
            server.quicPort = port
            server.updateService()
        } else {
            server.remoteQUICPort = port
        }
        onPort?(port)
    }

    private func stop() {
        offer(nil)
        guard let listener else { if wanted, retry == nil { start() }; return }
        guard !stopping else { return }
        stopping = true
        listener.cancel()
        watchCancellation(listener)
    }

    /// A timeout retries cancellation, never guesses that the socket has been released.
    private func watchCancellation(_ old: NWListener) {
        cancelWatch?.cancel()
        let item = DispatchWorkItem { [weak self, weak old] in
            guard let self, let old, self.listener === old, self.stopping else { return }
            old.cancel()
            self.watchCancellation(old)
        }
        cancelWatch = item
        server.queue.asyncAfter(deadline: .now() + RemoteServer.retryInterval, execute: item)
    }

    private func start() {
        guard wanted, listener == nil else { return }
        retry?.cancel(); retry = nil
        let parameters = NWParameters(quic: door.quicOptions())
        parameters.includePeerToPeer = peerToPeer
        parameters.serviceClass = .interactiveVideo
        let p = port == 0 ? nil : UInt16(exactly: port).flatMap { NWEndpoint.Port(rawValue: $0) }
        if server.loopbackOnly { StreamServer.bindToLoopback(parameters, port: p) }
        do {
            let l = try (server.loopbackOnly || p == nil) ? NWListener(using: parameters) : NWListener(using: parameters, on: p!)
            listener = l
            stopping = false
            let acceptedPeerToPeer = peerToPeer
            l.newConnectionGroupHandler = { [weak self, weak l] group in
                guard let self, let l, self.listener === l, !self.stopping, self.wanted,
                      let endpoint = group.descriptor.members.first else { group.cancel(); return }
                let session = QUICSession(group, queue: self.server.queue)
                let id = ObjectIdentifier(session)
                self.sessions[id] = session
                session.onEnd = { [weak self] in self?.sessions[id] = nil }
                self.door.acceptQUIC(session, endpoint: endpoint, peerToPeer: acceptedPeerToPeer)
            }
            l.stateUpdateHandler = { [weak self, weak l] state in
                guard let self, let l, self.listener === l else { return }
                switch state {
                case .cancelled:
                    self.cancelWatch?.cancel(); self.cancelWatch = nil
                    self.listener = nil
                    self.stopping = false
                    if self.wanted, self.retry == nil { self.start() }
                case .ready where !self.stopping && self.wanted:
                    let bound = Int(l.port?.rawValue ?? 0)
                    print("QUIC \(self.door.kind == .home ? "home" : "remote") door: UDP \(bound), TLS, streams and datagrams (generation \(QUICGeneration.current)).")
                    self.offer(bound)
                case .failed(let error): self.failed(error)
                case .waiting(let error):
                    if case .posix(.EADDRINUSE) = error { self.failed(error) }
                default: break
                }
            }
            l.start(queue: server.queue)
        } catch {
            failed(error)
        }
    }

    private func failed(_ error: Error) {
        guard retry == nil else { return }
        print("QUIC \(door.kind == .home ? "home" : "remote") door couldn’t start (\(error)); trying again every 30 s.")
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.retry = nil
            if self.listener == nil { self.start() }
        }
        retry = item
        stop()
        server.queue.asyncAfter(deadline: .now() + RemoteServer.retryInterval, execute: item)
    }
}
