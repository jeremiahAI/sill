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

    static func applied(_ message: StreamMessage) {
        guard let handle, message.kind == .input else { return }
        let ms = (Date().timeIntervalSince1970 - message.timestamp) * 1000
        lock.lock(); defer { lock.unlock() }
        handle.write(Data(String(format: "%.3f\n", ms).utf8))
    }
}
