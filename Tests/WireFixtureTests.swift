import Foundation
import XCTest
@testable import StreamProtocol

final class WireFixtureTests: XCTestCase {
    private let folder = Bundle.module.resourceURL!.appendingPathComponent("wire")
    private let encoder: JSONEncoder = {
        let e = JSONEncoder(); e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]; return e
    }()

    private func check<T: Codable>(_ name: String, kind: StreamMessageKind, type: T.Type,
                                   inspect: (T) throws -> Void = { _ in }) throws {
        let hex = try String(contentsOf: folder.appendingPathComponent(name + ".hex"), encoding: .utf8)
            .filter { !$0.isWhitespace }
        XCTAssertEqual(hex.count % 2, 0)
        var frame = Data()
        var i = hex.startIndex
        while i < hex.endIndex {
            let end = hex.index(i, offsetBy: 2)
            frame.append(try XCTUnwrap(UInt8(hex[i..<end], radix: 16)))
            i = end
        }
        let header = try XCTUnwrap(StreamMessage.parseHeader(frame))
        XCTAssertEqual(header.kind, kind)
        XCTAssertEqual(header.timestamp, 0)
        XCTAssertFalse(header.isKeyframe)
        XCTAssertEqual(frame.count, 14 + header.payloadLength)
        let payload = Data(frame.dropFirst(14))
        let expected = try Data(contentsOf: folder.appendingPathComponent(name + ".json"))
        XCTAssertEqual(try JSONSerialization.jsonObject(with: payload) as? NSDictionary,
                       try JSONSerialization.jsonObject(with: expected) as? NSDictionary)
        let value = try JSONDecoder().decode(type, from: payload)
        try inspect(value)
        // Stable JSON for interchange; production Wire.encode need not order object keys.
        let encoded = try encoder.encode(value)
        XCTAssertEqual(try JSONSerialization.jsonObject(with: encoded) as? NSDictionary,
                       try JSONSerialization.jsonObject(with: expected) as? NSDictionary)
        XCTAssertEqual(StreamMessage(kind: kind, timestamp: 0, isKeyframe: false, payload: encoded).serialized(), frame)
        let wireEncoded = Wire.encode(value)
        XCTAssertNotNil(Wire.decode(type, from: wireEncoded))
    }

    func testGoldenFixtures() throws {
        try check("hello_minimal", kind: .hello, type: Hello.self) {
            XCTAssertEqual($0, Hello()); XCTAssertNil($0.platform); XCTAssertNil($0.keys)
        }
        try check("hello_desktop", kind: .hello, type: Hello.self) {
            XCTAssertEqual($0.platform, "macos"); XCTAssertEqual($0.keys, "exact")
        }
        try check("macinfo_os", kind: .macInfo, type: SignedMacInfo.self) {
            XCTAssertEqual(try XCTUnwrap($0.verified()).info.os, "macos")
        }
        try check("hostsettings_os", kind: .hostSettings, type: HostSettingsState.self) {
            XCTAssertEqual($0.os, "macos")
        }
        try check("key_cmd_c", kind: .input, type: InputEvent.self) {
            XCTAssertEqual($0, .key(hidUsage: 0x06, down: true, modifiers: 1 << 20))
        }
        try check("pointer_leftdown", kind: .input, type: InputEvent.self) {
            XCTAssertEqual($0, .pointer(.leftDown, x: 0.25, y: 0.75))
        }
        try check("scroll_basic", kind: .input, type: InputEvent.self) {
            XCTAssertEqual($0, .scroll(x: 0.5, y: 0.5, dx: 0.01, dy: -0.02))
        }
        try check("textfocus_editable", kind: .textFocus, type: TextFocus.self) {
            XCTAssertTrue($0.editable); XCTAssertEqual($0.secure, false)
        }
    }

    func testOptionalFieldsAndOlderReaders() throws {
        XCTAssertEqual(try JSONDecoder().decode(Hello.self, from: Data("{}".utf8)), Hello())
        let info = MacInfo(macID: "fixture", name: "Old Mac", issuedAt: 0, remoteAccess: false,
                           remotePort: 7455, internet: false, addresses: [])
        XCTAssertEqual(try JSONDecoder().decode(MacInfo.self, from: Wire.encode(info)).effectiveOS, "macos")
        XCTAssertNil((try JSONSerialization.jsonObject(with: Wire.encode(info)) as? [String: Any])?["os"])
        let stateData = try Data(contentsOf: folder.appendingPathComponent("hostsettings_os.json"))
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: stateData) as? [String: Any])
        old.removeValue(forKey: "os")
        let state = try JSONDecoder().decode(HostSettingsState.self, from: JSONSerialization.data(withJSONObject: old))
        XCTAssertNil(state.os); XCTAssertEqual(state.effectiveOS, "macos")
        struct OldHello: Decodable { var appVersion: String? }
        XCTAssertEqual(try JSONDecoder().decode(OldHello.self, from: Wire.encode(Hello(appVersion: "1", platform: "windows", keys: "exact"))).appVersion, "1")
        XCTAssertEqual(try JSONDecoder().decode(TextFocus.self, from: Data("{\"editable\":true}".utf8)), TextFocus(editable: true))
    }
}
