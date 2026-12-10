import Foundation
var checks = 0, failures = 0
func check(_ ok: Bool, _ what: String) {
    checks += 1
    if !ok { failures += 1; print("FAIL: \(what)") }
}
check(QUICGeneration.current == 2, "highest generation (generation-1 routes unchanged)")
check(QUICChannel.allCases.map(\.rawValue) == [1, 2, 3, 4, 5], "channel byte assignments")
// An independent, explicit snapshot of every assigned kind. New kinds require a reviewed row.
let kinds: [UInt8] = Array(0...28) + [32, 34, 43, 44, 45, 47, 49, 50, 255]
let assigned = Set(kinds)
for raw in UInt8.min...UInt8.max {
    check((StreamMessageKind(rawValue: raw) != nil) == assigned.contains(raw), "kind snapshot \(raw)")
    let host: QUICChannel = [0, 1].contains(raw) ? .video : [3, 4, 5].contains(raw) ? .bulk : .control
    let device: QUICChannel = [8, 28, 47].contains(raw) ? .input : .control
    check(QUICChannel.route(kind: raw, direction: .hostToDevice) == host, "host kind \(raw)")
    check(QUICChannel.route(kind: raw, direction: .deviceToHost) == device, "device kind \(raw)")
    if StreamMessageKind(rawValue: raw) == nil {
        check(QUICChannel.route(kind: raw, direction: .hostToDevice, audioPacketType: 2) == .control, "unknown host \(raw)")
        check(QUICChannel.route(kind: raw, direction: .deviceToHost, audioPacketType: 2) == .control, "unknown device \(raw)")
    }
}
for type in UInt8.min...UInt8.max {
    check(QUICChannel.route(kind: 43, direction: .hostToDevice, audioPacketType: type) == (type == 2 ? .audio : .control), "audio type \(type)")
    check(QUICChannel.route(kind: 43, direction: .deviceToHost, audioPacketType: type) == .control, "device audio \(type)")
}
let message = StreamMessage(kind: .frame, timestamp: 1, isKeyframe: true, payload: Data([6, 7])).serialized()
for channel in QUICChannel.allCases {
    let bytes = Data([channel.rawValue]) + message
    check(bytes.count == 17 && bytes.first == channel.rawValue, "one prefix, 14 header, 2 payload")
    check(Data(bytes.dropFirst()) == message, "unchanged message bytes")
    check(StreamMessage.parseHeader(Data(bytes.dropFirst().prefix(14)))?.kind == .frame, "unchanged header parses")
}
let cap = QUICSendPolicy.bulkByteLimit
for (bytes, pending, messages, expected) in [
    (0, 0, 0, true), (cap, 0, 0, true), (1, cap - 1, QUICSendPolicy.bulkMessageLimit - 1, true),
    (1, cap, 0, false), (cap + 1, 0, 0, false), (1, 0, QUICSendPolicy.bulkMessageLimit, false), (1, 0, 600, true),
    (-1, 0, 0, false), (1, -1, 0, false), (1, 0, -1, false),
    (Int.max, Int.max, 0, false), (1, Int.max, 0, false)
] {
    check(QUICSendPolicy.acceptsBulk(bytes: bytes, pendingBytes: pending, pendingMessages: messages) == expected,
          "independent bulk bound \(bytes)/\(pending)/\(messages)")
}
for admitted: String? in [nil, "home:123", "remote:456"] {
    for current: String? in [nil, "home:123", "remote:456"] {
        check(QUICPathPolicy.keepsEndpoint(admitted: admitted, current: current)
              == (admitted != nil && current != nil && admitted == current), "path endpoint proof \(String(describing: admitted))/\(String(describing: current))")
    }
}
print("\(checks) checks, \(failures) failed")
exit(failures == 0 ? 0 : 1)
