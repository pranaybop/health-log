#if os(iOS)
import Foundation

/// Keeps today's WHOOP summary in a protected file (Application Support/log/whoop-summary.json)
/// instead of plaintext `UserDefaults`. The folder is excluded from iCloud/iTunes backups, and the
/// file is written with `.completeFileProtectionUntilFirstUserAuthentication`.
enum WhoopSummaryStore {
    /// The old `UserDefaults` key, read once to migrate and then removed.
    static let legacyDefaultsKey = "log.whoop.dailySummary"
    static let fileName = "whoop-summary.json"

    static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("log", isDirectory: true)
    }

    static func fileURL(in directory: URL = defaultDirectory) -> URL {
        directory.appendingPathComponent(fileName)
    }

    /// The saved summary, migrating (and removing) a legacy `UserDefaults` copy when there is no file.
    static func load(directory: URL = defaultDirectory, defaults: UserDefaults = .standard) -> WhoopDailySummary? {
        let url = fileURL(in: directory)
        if let data = try? Data(contentsOf: url),
           let saved = try? JSONDecoder().decode(WhoopDailySummary.self, from: data) {
            defaults.removeObject(forKey: legacyDefaultsKey)
            return saved
        }
        guard let data = defaults.data(forKey: legacyDefaultsKey) else { return nil }
        defaults.removeObject(forKey: legacyDefaultsKey)
        guard let saved = try? JSONDecoder().decode(WhoopDailySummary.self, from: data) else { return nil }
        save(saved, directory: directory)
        return saved
    }

    @discardableResult
    static func save(_ summary: WhoopDailySummary, directory: URL = defaultDirectory) -> Bool {
        guard let data = try? JSONEncoder().encode(summary) else { return false }
        do {
            try prepare(directory)
            try data.write(to: fileURL(in: directory), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return true
        } catch {
            return false
        }
    }

    static func clear(directory: URL = defaultDirectory, defaults: UserDefaults = .standard) {
        try? FileManager.default.removeItem(at: fileURL(in: directory))
        defaults.removeObject(forKey: legacyDefaultsKey)
    }

    private static func prepare(_ directory: URL) throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: directory.path) {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true,
                                   attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        }
        var dir = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)
    }
}

/// Coalesces frequent summary writes (BLE packets arrive ~1 Hz) into at most one write per interval.
@MainActor
final class WhoopSummaryWriteThrottle {
    let interval: TimeInterval
    private(set) var lastWriteAt: Date?
    private var pending: Task<Void, Never>?
    private let write: () -> Void

    init(interval: TimeInterval = 30, write: @escaping () -> Void) {
        self.interval = interval
        self.write = write
    }

    /// Write now when `force` or the interval has passed; otherwise schedule one trailing write.
    func request(force: Bool = false, now: Date = Date()) {
        if force || lastWriteAt.map({ now.timeIntervalSince($0) >= interval }) ?? true {
            flush(now: now)
            return
        }
        guard pending == nil else { return }
        let delay = max(0, interval - now.timeIntervalSince(lastWriteAt ?? now))
        pending = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.flush(now: Date())
        }
    }

    func flush(now: Date = Date()) {
        pending?.cancel()
        pending = nil
        lastWriteAt = now
        write()
    }

    func cancel() {
        pending?.cancel()
        pending = nil
    }
}
#endif
