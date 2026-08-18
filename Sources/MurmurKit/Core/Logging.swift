import Foundation
import OSLog

/// Central logging for Murmur.
///
/// Two sinks, on purpose:
///  * `os.Logger` — what you read live in Console.app or `log stream`. Zero-cost when nobody
///    is listening, and the system handles privacy redaction.
///  * `LogFile` — a rolling plain-text file under Application Support, because a user filing a
///    GitHub issue can attach a file but cannot easily export a unified-log slice (FR-8).
public enum Log {
    /// Locked by the PRD. Also the bundle identifier — keep them identical so `log stream
    /// --predicate 'subsystem == "com.aariznanji.murmur"'` catches everything.
    public static let subsystem = "com.aariznanji.murmur"

    public static let app = Logger(subsystem: subsystem, category: "app")
    public static let engine = Logger(subsystem: subsystem, category: "engine")
    public static let hotkey = Logger(subsystem: subsystem, category: "hotkey")
    public static let audio = Logger(subsystem: subsystem, category: "audio")
    public static let asr = Logger(subsystem: subsystem, category: "asr")
    public static let inject = Logger(subsystem: subsystem, category: "inject")
    public static let permissions = Logger(subsystem: subsystem, category: "permissions")
    public static let ui = Logger(subsystem: subsystem, category: "ui")
    public static let model = Logger(subsystem: subsystem, category: "model")

    /// Signposts for the latency budget in PRD §7.2. Use with `OSSignposter`.
    public static let signpostLog = OSLog(subsystem: subsystem, category: "signpost")
    public static let signposter = OSSignposter(logHandle: signpostLog)
}

/// A tiny, dependency-free rolling log file.
///
/// One file per day, `murmur-YYYY-MM-DD.log`, kept for 7 days. Writes are serialised on a
/// private queue so callers never block, and never happen on the audio render thread.
public final class LogFile: @unchecked Sendable {
    public static let shared = LogFile()

    private let queue = DispatchQueue(label: "\(Log.subsystem).logfile", qos: .utility)
    private let fileManager = FileManager.default
    private let retentionDays = 7
    private var handle: FileHandle?
    private var currentDayStamp: String = ""

    /// Verbose logging writes `.debug` lines to the file too. Off by default (FR-7 Advanced).
    public var verbose: Bool = false

    /// Mirror every line to stderr, synchronously. Debug aid only; see `murmurLog`.
    public static let stderrEnabled = ProcessInfo.processInfo.environment["MURMUR_STDERR_LOG"] != nil

    private lazy var formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    private lazy var dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    /// `~/Library/Application Support/Murmur/Logs`
    public var directory: URL {
        AppPaths.applicationSupport.appendingPathComponent("Logs", isDirectory: true)
    }

    private init() {
        queue.async { [weak self] in
            self?.pruneOldFiles()
        }
    }

    public enum Level: String, Sendable {
        case debug = "DEBUG"
        case info = "INFO"
        case error = "ERROR"
    }

    public func write(_ level: Level, _ category: String, _ message: String) {
        if level == .debug && !verbose { return }
        let line = "\(formatter.string(from: Date())) [\(level.rawValue)] [\(category)] \(message)\n"
        queue.async { [weak self] in
            self?.append(line)
        }
    }

    /// The file the "Open Log" menu item should reveal.
    public func currentFileURL() -> URL {
        directory.appendingPathComponent("murmur-\(dayFormatter.string(from: Date())).log")
    }

    // MARK: - Private

    private func append(_ line: String) {
        let today = dayFormatter.string(from: Date())
        if today != currentDayStamp || handle == nil {
            rollOver(to: today)
        }
        guard let handle, let data = line.data(using: .utf8) else { return }
        try? handle.write(contentsOf: data)
    }

    private func rollOver(to day: String) {
        try? handle?.close()
        handle = nil
        currentDayStamp = day

        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("murmur-\(day).log")
        if !fileManager.fileExists(atPath: url.path) {
            fileManager.createFile(atPath: url.path, contents: nil)
        }
        handle = try? FileHandle(forWritingTo: url)
        _ = try? handle?.seekToEnd()
        pruneOldFiles()
    }

    private func pruneOldFiles() {
        guard let files = try? fileManager.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey]
        ) else { return }
        let cutoff = Date().addingTimeInterval(-Double(retentionDays) * 86_400)
        for file in files where file.pathExtension == "log" {
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? Date()
            if modified < cutoff {
                try? fileManager.removeItem(at: file)
            }
        }
    }
}

/// Convenience that hits both sinks at once.
///
/// Never call this from the audio render thread — it allocates and takes a queue.
public func murmurLog(
    _ level: LogFile.Level,
    _ logger: Logger,
    _ category: String,
    _ message: String
) {
    switch level {
    case .debug: logger.debug("\(message, privacy: .public)")
    case .info: logger.info("\(message, privacy: .public)")
    case .error: logger.error("\(message, privacy: .public)")
    }
    LogFile.shared.write(level, category, message)

    // Synchronous, unbuffered escape hatch. The other two sinks are asynchronous, so if the
    // process dies mid-startup they can both lose the very lines that explain why. Enabled
    // with MURMUR_STDERR_LOG=1 when running the binary straight from a terminal.
    if LogFile.stderrEnabled {
        FileHandle.standardError.write(Data("[\(level.rawValue)] [\(category)] \(message)\n".utf8))
    }
}

/// Well-known on-disk locations. Kept in one place so nothing hard-codes a path twice.
public enum AppPaths {
    /// macOS: `~/Library/Application Support/Murmur`. iOS: the app container's equivalent.
    ///
    /// The Mac app is unsandboxed (required for event taps, PRD §6), so there it resolves to
    /// the real user Library folder rather than a container. On iOS it is always a container —
    /// which is why this asks `FileManager` instead of building the path from `NSHomeDirectory`.
    /// The fallback below only fires if the search-path lookup fails outright.
    public static var applicationSupport: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Murmur", isDirectory: true)
    }

    /// Where downloaded ASR models live.
    public static var models: URL {
        applicationSupport.appendingPathComponent("Models", isDirectory: true)
    }

    public static func ensureDirectories() {
        for url in [applicationSupport, models, LogFile.shared.directory] {
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
    }
}
