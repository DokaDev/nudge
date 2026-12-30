import Foundation
import os

/// Writes to both standard error (which the LaunchAgent sends to the log file) and the unified log.
enum Log {
    private static let logger = Logger(subsystem: "uk.dokalab.nudge", category: "app")

    static func info(_ message: String) {
        logger.info("\(message, privacy: .public)")
        write("INFO", message)
    }

    static func error(_ message: String) {
        logger.error("\(message, privacy: .public)")
        write("ERROR", message)
    }

    private static func write(_ level: String, _ message: String) {
        let stamp = Date().formatted(.iso8601)
        let line = "\(stamp) [\(level)] \(message)\n"
        FileHandle.standardError.write(Data(line.utf8))
    }
}
