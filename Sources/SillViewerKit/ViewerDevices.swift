import Foundation

struct ViewerDevice: Identifiable, Equatable {
    let id: String
    var name: String
    var nearbyID: String?
    var lastConnected: Date?
    var platform: String?
}

enum ViewerDevices {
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
        switch platform?.lowercased() {
        case "windows": return "pc"
        case "ios", "iphone": return "iphone"
        case "ipados", "ipad": return "ipad"
        case "macbook", "laptop": return "laptopcomputer"
        default: return "desktopcomputer"
        }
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
