import Foundation
import Combine
import StreamProtocol

@_spi(iOSApp) public final class ClientStatsReporter: ObservableObject {
    public init() {}
    private weak var client: StreamClient?
    private var subscription: AnyCancellable?

    /// Idempotent: `onAppear` can fire more than once.
    public func attach(to client: StreamClient) {
        guard self.client !== client else { return }
        self.client = client
        subscription = client.$linkStats
            .compactMap { $0 }   // nil is "not measured yet" or a teardown, never a report
            .sink { [weak self] stats in self?.report(stats) }
    }

    /// The wire keeps its first four fields for older hosts: medians there, -1 for a second without
    /// a sample; the maxima ride in the optional fields that only newer hosts read.
    private func report(_ s: StreamClient.LinkStats) {
        guard let client, client.connected else { return }
        let stats = ClientStats(fps: s.fps,
                                frameAgeMs: s.frameAge?.median ?? -1,
                                rttMs: s.rtt?.median ?? -1,
                                device: Self.deviceName,
                                frameAgeMaxMs: s.frameAge?.max ?? -1,
                                rttMaxMs: s.rtt?.max ?? -1,
                                audioBehindMs: s.soundBehindMs,
                                audioLate: s.soundLate,
                                // True from the light until the movie is closed, left out otherwise (#284): the Mac's
                                // menu and log say this device records (RecordingNotice). Display only.
                                recording: RecordingPolicy.recordingField(RecordingPolicy.reports(client.recording.phase)))
        client.send(.clientStats, payload: Wire.encode(stats))
    }

    /// "iPad (iPad14,1)": the user-visible name is generic on iOS 16+ without an entitlement, so the
    /// hardware identifier is what tells an iPad Mini from a simulator in the Mac's log.
    public static var deviceName: String { Platform.statsDeviceName }
    public static var hardwareIdentifier: String { Platform.hardwareIdentifier }
}

