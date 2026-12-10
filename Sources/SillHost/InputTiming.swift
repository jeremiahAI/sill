import Foundation
import StreamProtocol

/// Test only: `SILL_TEST_INPUT_TIMING=<file>` appends one line per input event the host applies,
/// `<host wall clock − the device's header timestamp> ms`, for key-to-inject measurement. The two
/// clocks differ by an unknown offset, so readers use the spread above the run's minimum. Unset
/// (always, outside tests), it does nothing and stdout is unchanged.
enum InputTiming {
    private static let handle: FileHandle? = {
        guard let path = ProcessInfo.processInfo.environment["SILL_TEST_INPUT_TIMING"] else { return nil }
        FileManager.default.createFile(atPath: path, contents: nil)
        return FileHandle(forWritingAtPath: path)
    }()
    private static let lock = NSLock()

    /// Generation 2 only: carrier and time held in the sequencer for the record about to be applied.
    private static var pending: (carrier: String, heldMs: Double)?

    static func note(_ record: QUICInputSequencer.Record, appliedAt: Double) {
        guard handle != nil else { return }
        let carrier = record.firstSource.map { $0 == .stream ? "s" : "c" } ?? "?"
        let held = record.firstArrival.map { (appliedAt - $0) * 1000 } ?? 0
        lock.lock(); pending = (carrier, held); lock.unlock()
    }

    /// One line per applied input: `<host wall − device header ms> [<carrier s|c> <held ms>]`.
    static func applied(_ message: StreamMessage) {
        guard let handle, message.kind == .input else { return }
        let ms = (Date().timeIntervalSince1970 - message.timestamp) * 1000
        lock.lock(); defer { lock.unlock() }
        let extra = pending.map { String(format: " %@ %.3f", $0.carrier, $0.heldMs) } ?? ""
        pending = nil
        handle.write(Data((String(format: "%.3f", ms) + extra + "\n").utf8))
    }
}
