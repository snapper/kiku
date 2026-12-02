import AppKit
import Foundation
import os

/// kiku's own log file: ~/Library/Logs/kiku/kiku.log (also mirrored to the system log).
///
/// Records what kiku is doing and how long each step takes: transcription stages, every
/// on-device model call, chat steps, analytics. It never records transcript text, only sizes,
/// counts and timings. Rotates at 5 MB (the previous file is kept as kiku.old.log).
enum AppLog {
    static let directory: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/kiku", isDirectory: true)
    static let url = directory.appendingPathComponent("kiku.log")

    private static let queue = DispatchQueue(label: "com.tincrane.kiku.log")
    private static let system = Logger(subsystem: "com.tincrane.kiku", category: "app")
    private static let maxBytes = 5 * 1024 * 1024
    private static let stamp: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    static func info(_ category: String, _ message: String) { write("INFO", category, message) }
    static func warn(_ category: String, _ message: String) { write("WARN", category, message) }
    static func error(_ category: String, _ message: String) { write("ERROR", category, message) }

    /// Runs `body`, logging how long it took (or how long until it failed, and why).
    @discardableResult
    static func timed<T>(_ category: String, _ label: String, _ body: () async throws -> T) async rethrows -> T {
        let start = Date()
        do {
            let result = try await body()
            info(category, "\(label): \(seconds(since: start))")
            return result
        } catch {
            self.error(category, "\(label) failed after \(seconds(since: start)): \(describe(error))")
            throw error
        }
    }

    static func seconds(since start: Date) -> String {
        String(format: "%.2fs", Date().timeIntervalSince(start))
    }

    static func describe(_ error: Error) -> String {
        let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        return "\(message) [\(type(of: error))]"
    }

    static func revealInFinder() {
        queue.sync {}  // flush pending lines
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSWorkspace.shared.open(directory)
        }
    }

    private static func write(_ level: String, _ category: String, _ message: String) {
        let line = "\(stamp.string(from: Date())) [\(level)] [\(category)] \(message)\n"
        system.log("[\(category, privacy: .public)] \(message, privacy: .public)")
        queue.async {
            let fm = FileManager.default
            try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
            if let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int, size > maxBytes {
                let old = directory.appendingPathComponent("kiku.old.log")
                try? fm.removeItem(at: old)
                try? fm.moveItem(at: url, to: old)
            }
            guard let data = line.data(using: .utf8) else { return }
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
            } else {
                try? data.write(to: url)
            }
        }
    }
}
