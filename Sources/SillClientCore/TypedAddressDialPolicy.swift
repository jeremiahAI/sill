import Network
import Security

/// A typed custom port may fall back to a plain door once, only when TLS fails before ready.
enum TypedAddressDialPolicy {
    /// A typed address with any port starts as trust-on-first-use TLS.
    static func initialTrust() -> DiscoveryPolicy.HomeTrust { .open(seen: nil) }

    static func permitsPlainRetry(port: Int?, trust: DiscoveryPolicy.HomeTrust,
                                  wasReady: Bool, error: NWError) -> Bool {
        guard let port, port != 7455, trust == .open(seen: nil), !wasReady else { return false }
        switch error {
        case .tls(let status):
            // These indicate a peer that cannot complete TLS, not certificate validation failures.
            return [errSSLProtocol, errSSLNegotiation, errSSLPeerHandshakeFail, errSSLHandshakeFail, errSSLPeerProtocolVersion,
                    errSSLClosedGraceful, errSSLClosedAbort, errSSLClosedNoNotify, errSSLRecordOverflow,
                    errSSLUnexpectedRecord].contains(status)
        case .posix(let code):
            return code == .ECONNRESET || code == .ECONNABORTED || code == .EPROTO
        default:
            return false
        }
    }
}
