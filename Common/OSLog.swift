import Foundation
import LoopKit
import OSLog

class DanaLogger {
    private let logger: Logger

    init(category: String) {
        logger = Logger(subsystem: "com.randallknutson.DanaKit", category: category)
    }

    public func debug(
        _ msg: String,
        file: String = #file,
        _ function: String = #function,
        _ line: Int = #line,
        type: DeviceLogEntryType = .delegate
    ) {
        let message = "\(file.file) - \(function)#\(line): \(msg)"
        logger.debug("\(message, privacy: .public)")
        DanaHostLog.shared.write("[DEBUG] \(message)", type: type)
    }

    public func info(
        _ msg: String,
        file: String = #file,
        _ function: String = #function,
        _ line: Int = #line,
        type: DeviceLogEntryType = .delegate
    ) {
        let message = "\(file.file) - \(function)#\(line): \(msg)"
        logger.info("\(message, privacy: .public)")
        DanaHostLog.shared.write("[INFO] \(message)", type: type)
    }

    public func warning(
        _ msg: String,
        file: String = #file,
        _ function: String = #function,
        _ line: Int = #line,
        type: DeviceLogEntryType = .delegate
    ) {
        let message = "\(file.file) - \(function)#\(line): \(msg)"
        logger.warning("\(message, privacy: .public)")
        DanaHostLog.shared.write("[WARNING] \(message)", type: type)
    }

    public func error(
        _ msg: String,
        file: String = #file,
        _ function: String = #function,
        _ line: Int = #line,
        type: DeviceLogEntryType = .error
    ) {
        let message = "\(file.file) - \(function)#\(line): \(msg)"
        logger.error("\(message, privacy: .public)")
        DanaHostLog.shared.write("[ERROR] \(message)", type: type)
    }
}

/// Hands every log line to the device log of the host (e.g. Trio), so it ends up in the host's own log export.
/// The pump manager attaches itself when the host sets its delegate. Lines logged before that only go to OSLog
final class DanaHostLog {
    static let shared = DanaHostLog()

    typealias Sink = (_ message: String, _ type: DeviceLogEntryType) -> Void

    private let lock = NSLock()
    private weak var owner: AnyObject?
    private var sink: Sink?

    /// Sends the lines to `sink`, until `owner` is detached, replaced or gone.
    /// The sink must not read the state of the pump manager: a line can be logged while that state is being changed
    func attach(owner: AnyObject, sink: @escaping Sink) {
        lock.lock()
        defer { lock.unlock() }

        self.owner = owner
        self.sink = sink
    }

    /// Does nothing when another owner has been attached in the meantime
    func detach(owner: AnyObject) {
        lock.lock()
        defer { lock.unlock() }

        guard self.owner === owner else {
            return
        }

        self.owner = nil
        sink = nil
    }

    func write(_ message: String, type: DeviceLogEntryType) {
        lock.lock()
        let sink = owner == nil ? nil : self.sink
        lock.unlock()

        // Outside of the lock, since the host is allowed to log or to replace the pump manager
        sink?(message, type)
    }
}

enum OldLogFiles {
    static var directory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("danakit")
    }

    static func remove(from directory: URL = directory) {
        for name in ["dana_log.txt", "dana_log_prev.txt"] {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }

        rmdir(directory.path)
    }
}

private extension String {
    var file: String { components(separatedBy: "/").last ?? "" }
}
