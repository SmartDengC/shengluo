import Foundation
import OSLog

enum Diagnostics {
    #if os(macOS)
    private static let logger = Logger(subsystem: "com.shengluo.mac", category: "runtime")
    #else
    private static let logger = Logger(subsystem: "com.shengluo.ios", category: "runtime")
    #endif

    static func setLogDirectory(_ url: URL?) {
        Sink.shared.setDirectory(url)
    }

    struct InputTrace {
        let id = String(UUID().uuidString.prefix(8)).lowercased()
        let action: String
        let application: String
    }

    static func record(_ event: String) {
        record(event, trace: nil)
    }

    static func record(_ event: String, trace: InputTrace?) {
        let line = trace.map { "\(event) session=\($0.id) action=\($0.action) \($0.application)" } ?? event
        logger.info("\(line, privacy: .public)")
        // Callers provide diagnostic metadata only, including app identifiers and AX role names.
        Sink.shared.write(line)
    }

    private final class Sink: @unchecked Sendable {
        static let shared = Sink()
        private let lock = NSLock()
        private var overrideDirectory: URL?

        func setDirectory(_ url: URL?) {
            lock.lock()
            overrideDirectory = url
            lock.unlock()
        }

        func write(_ event: String) {
            lock.lock()
            defer { lock.unlock() }
            let directory: URL
            if let overrideDirectory {
                directory = overrideDirectory
            } else {
                #if os(macOS)
                directory = FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent("Library/Logs/com.shengluo.mac", isDirectory: true)
                #else
                let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                    ?? FileManager.default.temporaryDirectory
                directory = base.appendingPathComponent("com.shengluo.ios", isDirectory: true)
                #endif
            }
            let file = directory.appendingPathComponent("runtime.log")
            let manager = FileManager.default
            do {
                try manager.createDirectory(at: directory, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
                let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                if size > 512_000 {
                    try manager.removeItem(at: file)
                }
                if !manager.fileExists(atPath: file.path) {
                    guard manager.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                        return
                    }
                }
                let handle = try FileHandle(forWritingTo: file)
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: Data("\(Date.now.ISO8601Format()) \(event)\n".utf8))
            } catch {
                logger.error("Unable to write local diagnostic log")
            }
        }
    }
}
