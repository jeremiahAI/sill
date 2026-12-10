import Foundation

struct ViewerDevice: Identifiable, Equatable {
    let id: String
    var name: String
    var nearbyID: String?
    var lastConnected: Date?
    var platform: String?
}

enum ViewerDevices {
    enum AddressAction: Equatable {
        case link(String)
        case pair(code: String, address: String)
        case connect(address: String)
        case invalid(String)
    }

    static func addressAction(address: String, code: String) -> AddressAction {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty else { return .invalid("Enter an address.") }
        if address.lowercased().hasPrefix("sill:") { return .link(address) }
        let code = code.trimmingCharacters(in: .whitespacesAndNewlines)
        if code.isEmpty { return .connect(address: address) }
        let digits = code.filter { $0.isASCII && $0.isNumber }
        guard digits.count == 12, code.allSatisfy({ ($0.isASCII && $0.isNumber) || $0.isWhitespace || $0 == "-" }) else {
            return .invalid("A pairing code has 12 digits. Leave it empty if this device is already paired.")
        }
        return .pair(code: digits, address: address)
    }

    /// The ended screen's line: the client's own reason, or plain words when all it has is the
    /// idle search line it falls back to after a disconnect.
    static func endedLine(status: String, name: String) -> String {
        let idle = status.isEmpty || status.localizedCaseInsensitiveContains("looking for")
        return idle ? "Disconnected from \(name)." : status
    }
    /// Whether the client's status ends a connection attempt. A failure line the client still showed
    /// when the attempt began (`atStart`) belongs to the last attempt, so it ends nothing.
    static func attemptEnded(status: String, atStart: String?) -> Bool {
        guard status != atStart else { return false }
        let status = status.lowercased()
        return status.contains("failed") || status.contains("disconnected") || status.contains("refused")
    }
    static func merge(nearby: [ViewerDevice], saved: [ViewerDevice], ownID: String?, allowSelf: Bool) -> [ViewerDevice] {
        var devices: [String: ViewerDevice] = [:]
        for device in saved + nearby where allowSelf || ownID == nil || device.id != ownID {
            var merged = device
            if let old = devices[device.id] {
                merged.lastConnected = merged.lastConnected ?? old.lastConnected
                merged.platform = merged.platform ?? old.platform
                merged.nearbyID = merged.nearbyID ?? old.nearbyID
            }
            devices[device.id] = merged
        }
        return devices.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    static func symbol(platform: String?) -> String {
        let platform = platform?.lowercased() ?? ""
        if platform.contains("ipad") { return "ipad" }
        if platform.contains("ios") || platform.contains("iphone") { return "iphone" }
        if platform.contains("macbook") || platform.contains("laptop") { return "laptopcomputer" }
        if platform.contains("mac") { return "desktopcomputer" }
        if platform.contains("win") { return "pc" }
        return "desktopcomputer"
    }
    static func pairingCode(_ raw: String) -> String {
        let digits = Array(raw.filter { $0.isASCII && $0.isNumber }.prefix(12))
        return stride(from: 0, to: digits.count, by: 3).map { String(digits[$0..<min($0 + 3, digits.count)]) }.joined(separator: " ")
    }
}

enum ConnectionQuality: Equatable {
    case unknown, green, amber, red
    init(rtt: Int?) {
        guard let rtt, rtt >= 0 else { self = .unknown; return }
        self = rtt < 40 ? .green : rtt < 120 ? .amber : .red
    }
}
