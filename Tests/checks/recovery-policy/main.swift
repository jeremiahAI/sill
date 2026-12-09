import Foundation

var failures = 0, checks = 0
func check(_ ok: Bool, _ name: String) {
    checks += 1
    if !ok { failures += 1; print("FAIL \(name)") }
}
final class Client {}
let clients = (0..<4).map { _ in Client() }
let ids = clients.map(ObjectIdentifier.init)
func subset(_ mask: Int) -> Set<ObjectIdentifier> { Set(ids.enumerated().compactMap { mask & (1 << $0.offset) == 0 ? nil : $0.element }) }
for a in 0..<16 {
    for s in 0..<16 {
        let ack = RecoveryPolicy.acknowledgedToken(42, audience: subset(a), sent: subset(s))
        check((ack == 42) == (a != 0 && a & s == a), "audience \(a), sent \(s)")
        check(RecoveryPolicy.acknowledgedToken(nil, audience: subset(a), sent: subset(s)) == nil, "missing token")
    }
}
let all = Set(ids)
for withheld in ids {
    check(RecoveryPolicy.acknowledgedToken(0, audience: all, sent: all.subtracting([withheld])) == nil,
          "withheld/evicted connected client blocks token zero")
}
check(RecoveryPolicy.acknowledgedToken(0, audience: all, sent: all) == 0, "token zero is valid")
for key in [false, true] {
    for recovery in [false, true] {
        for low in [false, true] {
            for lost in [false, true] {
                for first in [false, true] {
                    let accepts = RecoveryPolicy.accepts(isKeyframe: key, recovery: recovery, lowLatency: low,
                                                          lostDelta: lost, awaitingFirstKeyframe: first)
                    check(accepts == (key || (recovery && low && lost && !first)), "recovery admission matrix")
                    check(RecoveryPolicy.wantsRefresh(lowLatency: low, lostDelta: lost, awaitingFirstKeyframe: first)
                          == (low && lost && !first), "refresh request matrix")
                }
            }
        }
    }
}
print("\(failures == 0 ? "ok" : "FAIL") recovery-policy: \(checks) checks, \(failures) failures")
exit(failures == 0 ? 0 : 1)
