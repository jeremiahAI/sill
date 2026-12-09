import XCTest
@testable import SillViewerKit

final class ViewerPresentationTests: XCTestCase {
    func testOwnHostFilteringAndOverride() {
        let own = ViewerDevice(id: "own", name: "This Mac", nearbyID: "bonjour")
        let other = ViewerDevice(id: "other", name: "This Mac")
        XCTAssertEqual(ViewerDevices.merge(nearby: [own, other], saved: [own], ownID: "own", allowSelf: false), [other])
        XCTAssertEqual(ViewerDevices.merge(nearby: [own], saved: [own], ownID: "own", allowSelf: true), [own])
        XCTAssertEqual(ViewerDevices.merge(nearby: [own], saved: [], ownID: nil, allowSelf: false), [own])
    }
    func testMergesByIdentityRatherThanName() {
        let date = Date(timeIntervalSince1970: 123)
        let saved = ViewerDevice(id: "a", name: "Old name", lastConnected: date, platform: "windows")
        let nearby = ViewerDevice(id: "a", name: "Office", nearbyID: "service")
        let namesake = ViewerDevice(id: "b", name: "Office", nearbyID: "another")
        let merged = ViewerDevices.merge(nearby: [nearby, namesake], saved: [saved], ownID: nil, allowSelf: false)
        XCTAssertEqual(merged.count, 2)
        let device = merged.first { $0.id == "a" }
        XCTAssertEqual(device?.name, "Office")
        XCTAssertEqual(device?.nearbyID, "service")
        XCTAssertEqual(device?.lastConnected, date)
        XCTAssertEqual(device?.platform, "windows")
    }
    func testRTTThresholds() {
        XCTAssertEqual(ConnectionQuality(rtt: nil), .unknown)
        XCTAssertEqual(ConnectionQuality(rtt: -1), .unknown)
        for value in [0, 24, 39] { XCTAssertEqual(ConnectionQuality(rtt: value), .green) }
        for value in [40, 119] { XCTAssertEqual(ConnectionQuality(rtt: value), .amber) }
        for value in [120, 500] { XCTAssertEqual(ConnectionQuality(rtt: value), .red) }
    }
    func testPairingCodeFormatting() {
        for (input, output) in [("", ""), ("12", "12"), ("1234", "123 4"), ("123456789012", "123 456 789 012"), ("123 456-789 012999", "123 456 789 012"), ("abc１２３123", "123")] {
            XCTAssertEqual(ViewerDevices.pairingCode(input), output)
            XCTAssertEqual(ViewerDevices.pairingCode(output), output)
        }
    }
    func testPlatformSymbols() {
        for (platform, symbol) in [("windows", "pc"), ("iphone", "iphone"), ("ipados", "ipad"), ("laptop", "laptopcomputer"), ("macos", "desktopcomputer")] {
            XCTAssertEqual(ViewerDevices.symbol(platform: platform), symbol)
        }
    }
}
