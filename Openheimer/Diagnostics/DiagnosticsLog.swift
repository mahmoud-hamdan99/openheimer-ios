import Foundation
import os

/// In-memory diagnostic log shown in Settings › Diagnostics.
///
/// Privacy rules: never log keys, session keys, nonces, ciphertext, raw payloads, the full VIN or
/// anything typed by the user. Entries live only in memory and vanish when the app quits.
final class DiagnosticsLog: @unchecked Sendable {
    static let shared = DiagnosticsLog()

    enum Level: String, Sendable { case info, warning, error }

    struct Entry: Identifiable, Sendable {
        let id = UUID()
        let date: Date
        let level: Level
        let message: String
    }

    private let lock = NSLock()
    private var entries: [Entry] = []
    private let capacity = 200
    private let logger = Logger(subsystem: "app.openheimer", category: "vehicle")

    func record(_ level: Level, _ message: String) {
        lock.lock()
        entries.append(Entry(date: Date(), level: level, message: message))
        if entries.count > capacity { entries.removeFirst(entries.count - capacity) }
        lock.unlock()
        // Messages are already free of secrets, but still mark them private in the unified log.
        switch level {
        case .info: logger.info("\(message, privacy: .private)")
        case .warning: logger.warning("\(message, privacy: .private)")
        case .error: logger.error("\(message, privacy: .private)")
        }
    }

    func snapshot() -> [Entry] {
        lock.lock(); defer { lock.unlock() }
        return entries
    }

    func clear() {
        lock.lock(); entries.removeAll(); lock.unlock()
    }
}
