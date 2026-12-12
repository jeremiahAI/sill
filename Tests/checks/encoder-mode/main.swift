import Foundation

var failures = 0
func check(_ ok: Bool, _ name: String) {
    print("\(ok ? "ok" : "FAIL") \(name)")
    if !ok { failures += 1 }
}
var mode = EncoderMode(available: true)
check(mode.mode == .normal, "auto starts normal")
check(mode.update(now: 1, loss: true) == nil, "one loss stays normal")
check(mode.update(now: 11, loss: true) == .lowLatency, "second loss at ten-second boundary enters")
check(mode.update(now: 40) == nil, "no switch inside thirty seconds")
check(mode.update(now: 70.99) == nil, "does not leave before sixty clean seconds")
check(mode.update(now: 71) == .normal, "sixty clean seconds leave")
check(mode.update(now: 72, loss: true) == nil, "first loss after leave")
check(mode.update(now: 73, loss: true) == nil, "entry held by thirty-second limit")
check(mode.update(now: 100.99, loss: true) == nil, "entry still held immediately before thirty seconds")
check(mode.update(now: 101, loss: true) == .lowLatency, "entry allowed at thirty-second boundary")
check(mode.update(now: 120, loss: true) == nil, "loss while low-latency resets clean clock")
check(mode.update(now: 179.99) == nil && mode.update(now: 180) == .normal, "leave uses most recent loss")
var old = EncoderMode(available: true)
_ = old.update(now: 1, loss: true)
check(old.update(now: 11.001, loss: true) == nil, "events over ten seconds apart do not enter")
check(old.update(now: 80) == nil, "single event never enters on sweep")
for setting in [EncoderMode.Setting.normal, .lowLatency] {
    var forced = EncoderMode(setting: setting, available: true)
    let initial = forced.mode
    for t in 0...1000 { _ = forced.update(now: Double(t), loss: t < 20) }
    check(forced.mode == initial && initial == (setting == .normal ? .normal : .lowLatency), "forced \(setting.rawValue) never switches")
}
for setting in [EncoderMode.Setting.auto, .normal, .lowLatency] {
    var unavailable = EncoderMode(setting: setting, available: false)
    for t in 0...100 { _ = unavailable.update(now: Double(t), loss: true) }
    check(unavailable.mode == .normal, "unavailable probe overrides \(setting.rawValue)")
}
var refused = EncoderMode(available: true)
_ = refused.update(now: 0, loss: true)
check(refused.update(now: 1, loss: true) == .lowLatency, "enters before a refused switch")
refused.notSwitched(from: .lowLatency)
check(refused.mode == .normal, "a switch the session did not follow goes back")
check(refused.update(now: 2, loss: true) == nil && refused.update(now: 30.9, loss: true) == nil, "a refused switch keeps the spacing")
check(refused.update(now: 31, loss: true) == .lowLatency, "and may try again after it")
refused.notSwitched(from: .normal)
check(refused.mode == .lowLatency, "going back names the attempted mode only")
var forcedBack = EncoderMode(setting: .lowLatency, available: true)
forcedBack.notSwitched(from: .lowLatency)
check(forcedBack.mode == .lowLatency, "a forced setting never goes back")
// The estimator as a second input (step3-contract.md §5).
var est = EncoderMode(available: true)
check(est.update(now: 0, overuse: true) == nil, "overuse alone does not enter at once")
check(est.update(now: 1.99, overuse: true) == nil, "overuse held under 2 s stays normal")
check(est.update(now: 2) == .lowLatency && est.enteredByOveruse, "overuse held 2 s enters")
check(est.update(now: 62, overuse: false) == .normal, "60 s after entry, no loss, estimator normal: leave")
var blip = EncoderMode(available: true)
_ = blip.update(now: 0, overuse: true); _ = blip.update(now: 1.5, overuse: false)
check(blip.update(now: 1.6, overuse: true) == nil && blip.update(now: 3, overuse: nil) == nil, "a broken overuse spell restarts its 2 s")
check(blip.update(now: 3.6) == .lowLatency, "and enters 2 s after it restarted")
var held = EncoderMode(available: true)
_ = held.update(now: 0, overuse: true)
check(held.update(now: 2) == .lowLatency, "enters by overuse")
check(held.update(now: 100) == nil, "does not leave while the estimator is still in overuse")
check(held.update(now: 101, overuse: false) == .normal, "leaves once the estimator is normal")
var lossThenOveruse = EncoderMode(available: true)
_ = lossThenOveruse.update(now: 0, loss: true)
check(lossThenOveruse.update(now: 5, loss: true) == .lowLatency && !lossThenOveruse.enteredByOveruse, "loss entry names loss")
check(lossThenOveruse.update(now: 50, loss: true) == nil, "loss in low latency")
check(lossThenOveruse.update(now: 109.9, overuse: false) == nil && lossThenOveruse.update(now: 110) == .normal, "leave needs 60 s from the last loss")
var spaced = EncoderMode(available: true)
_ = spaced.update(now: 0, overuse: true)
_ = spaced.update(now: 2)
_ = spaced.update(now: 3, overuse: false)
check(spaced.update(now: 62) == .normal, "leave")
_ = spaced.update(now: 63, overuse: true)
check(spaced.update(now: 91.9) == nil && spaced.update(now: 92) == .lowLatency, "re-entry by overuse waits for the 30 s spacing")
for setting in [EncoderMode.Setting.normal, .lowLatency] {
    var forced = EncoderMode(setting: setting, available: true)
    for t in 0...100 { _ = forced.update(now: Double(t), overuse: t < 50) }
    check(forced.mode == (setting == .normal ? .normal : .lowLatency), "forced \(setting.rawValue) ignores the estimator")
}
exit(failures == 0 ? 0 : 1)
