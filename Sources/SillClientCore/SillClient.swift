import Combine
import Foundation
import StreamProtocol

/// The shared viewer session. Create and use on the main thread; video callbacks run on the network queue.
/// The iOS application uses the iOS integration SPI; other applications use this small surface.
public final class SillClient: ObservableObject {
    public struct Host: Identifiable, Equatable {
        public let id: String
        public let name: String
        public let savedID: String?
        public let route: String
    }
    public struct Stats: Equatable {
        public let fps: Int
        public let frameAgeMs: Int?
        public let rttMs: Int?
        public let frameAgeMaxMs: Int?
        public let rttMaxMs: Int?
        public let audioBehindMs: Int?
        public let audioLate: Int?
    }
    public enum Pairing: Equatable {
        case idle, working(String), failed(String), paired(String)
    }
    public struct State {
        public let status: String
        public let connected: Bool
        public let hosts: [Host]
        public let windows: [WindowInfo]
        public let apps: [AppInfo]
        public let activeSource: StreamSource
        public let videoSize: CGSize
        public let hostSettings: HostSettingsState?
        public let hostInfo: MacInfo?
        public let hostOS: String
        public let pairing: Pairing
        public let stats: Stats?
    }

    @Published public private(set) var state: State
    private let client: StreamClient
    private let reporter = ClientStatsReporter()
    private var subscription: AnyCancellable?

    public init() {
        let client = StreamClient()
        self.client = client
        state = Self.snapshot(client)
        // Finish the optional renderer's lazy installation before callers attach their frame callbacks.
        _ = client.display
        reporter.attach(to: client)
        subscription = client.objectWillChange.sink { [weak self] in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.state = Self.snapshot(self.client)
            }
        }
    }

    public var onParameterSets: ((ParameterSets) -> Void)? {
        get { client.onParameterSets }
        set { client.onParameterSets = newValue }
    }
    public var onFrame: ((Data, Bool) -> Void)? {
        get { client.onFrame }
        set { client.onFrame = newValue }
    }
    public var onBlank: (() -> Void)? {
        get { client.onBlank }
        set { client.onBlank = newValue }
    }

    public func startBrowsing() { client.startBrowsing() }
    public func connect(hostID: String) {
        guard let host = client.macs.first(where: { $0.id == hostID }) else { return }
        client.connect(to: host)
    }
    public func connectSaved(_ macID: String) {
        if let host = client.macs.first(where: { $0.savedID == macID && $0.route != .remote }) {
            client.connect(to: host)
        } else { client.connectRemotely(macID) }
    }
    public func pair(code: String, address: String) { client.pairTyped(code: code, address: address, overlay: false) }
    public func pair(link: PairLink) { client.pair(link: link, overlay: false) }
    public func cancelPairing() { client.cancelPairing() }
    public func disconnect() { client.disconnect() }
    public func selectSource(_ source: StreamSource) { client.select(source) }
    /// Modifier bits are exact wire flags; the native UI maps host-specific shortcuts before calling.
    public func sendInput(_ input: InputEvent) { client.sendInput(input) }
    public func sendViewport(_ viewport: Viewport) { client.sendViewport(viewport) }
    public func changeSettings(_ change: HostSettingsChange) { client.changeSettings(change) }
    public func setSoundMuted(_ muted: Bool) { client.setSoundMuted(muted) }

    private static func snapshot(_ c: StreamClient) -> State {
        let pairing: Pairing
        switch c.pairing {
        case .idle: pairing = .idle
        case .working(let name): pairing = .working(name)
        case .failed(let problem): pairing = .failed(problem.text)
        case .paired(let name): pairing = .paired(name)
        }
        let stats = c.linkStats.map { Stats(fps: $0.fps, frameAgeMs: $0.frameAge?.median, rttMs: $0.rtt?.median,
            frameAgeMaxMs: $0.frameAge?.max, rttMaxMs: $0.rtt?.max, audioBehindMs: $0.soundBehindMs, audioLate: $0.soundLate) }
        return State(status: c.status, connected: c.connected,
                     hosts: c.macs.map { Host(id: $0.id, name: $0.name, savedID: $0.savedID, route: $0.route.rawValue) },
                     windows: c.windows, apps: c.apps, activeSource: c.active, videoSize: c.videoSize,
                     hostSettings: c.settings.host, hostInfo: c.macInfo,
                     hostOS: c.macInfo?.os ?? c.settings.host?.os ?? "macos", pairing: pairing, stats: stats)
    }
}
