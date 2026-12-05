import Foundation
import Observation

/// How Log combines Apple Watch (Apple Health) and WHOOP metrics when both exist for a day.
public enum SensorPriority: String, CaseIterable, Sendable, Identifiable {
    case autoBlend = "auto"
    case whoopFirst = "whoop"
    case watchFirst = "watch"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .autoBlend: return "Auto-blend"
        case .whoopFirst: return "WHOOP first"
        case .watchFirst: return "Watch first"
        }
    }

    public var caption: String {
        switch self {
        case .autoBlend: return "Blends Watch + WHOOP HRV 50/50 and fills any missing Watch overnight metrics from WHOOP."
        case .whoopFirst: return "Prefers WHOOP for HRV, resting HR, sleep, temp, breathing, and SpO₂; falls back to Watch."
        case .watchFirst: return "Prefers Apple Watch everywhere; uses WHOOP only when Watch is missing."
        }
    }
}

/// User-facing layout and sensor customization persisted in `UserDefaults`.
@Observable
public final class LogPreferences: @unchecked Sendable {
    public static let shared = LogPreferences()

    private enum Keys {
        static let sensorPriority = "log.prefs.sensorPriority"
        static let showTodayWhoop = "log.prefs.showTodayWhoop"
        static let showTodayOffice = "log.prefs.showTodayOffice"
        static let showTodayHabits = "log.prefs.showTodayHabits"
        static let showTodayNudges = "log.prefs.showTodayNudges"
        static let focusedTrends = "log.prefs.focusedTrends"
    }

    public var sensorPriority: SensorPriority {
        didSet { UserDefaults.standard.set(sensorPriority.rawValue, forKey: Keys.sensorPriority) }
    }

    public var showTodayWhoop: Bool {
        didSet { UserDefaults.standard.set(showTodayWhoop, forKey: Keys.showTodayWhoop) }
    }

    public var showTodayOffice: Bool {
        didSet { UserDefaults.standard.set(showTodayOffice, forKey: Keys.showTodayOffice) }
    }

    public var showTodayHabits: Bool {
        didSet { UserDefaults.standard.set(showTodayHabits, forKey: Keys.showTodayHabits) }
    }

    public var showTodayNudges: Bool {
        didSet { UserDefaults.standard.set(showTodayNudges, forKey: Keys.showTodayNudges) }
    }

    /// When true, Trends shows the 5 core tabs in the pill bar and tucks secondary tabs
    /// (`Training`, `Ask`, `More`) into a compact menu.
    public var focusedTrends: Bool {
        didSet { UserDefaults.standard.set(focusedTrends, forKey: Keys.focusedTrends) }
    }

    private init() {
        let d = UserDefaults.standard
        if let raw = d.string(forKey: Keys.sensorPriority), let p = SensorPriority(rawValue: raw) {
            self.sensorPriority = p
        } else {
            self.sensorPriority = .autoBlend
        }
        self.showTodayWhoop = d.object(forKey: Keys.showTodayWhoop) as? Bool ?? false
        self.showTodayOffice = d.object(forKey: Keys.showTodayOffice) as? Bool ?? false
        self.showTodayHabits = d.object(forKey: Keys.showTodayHabits) as? Bool ?? false
        self.showTodayNudges = d.object(forKey: Keys.showTodayNudges) as? Bool ?? true
        self.focusedTrends = d.object(forKey: Keys.focusedTrends) as? Bool ?? true
    }

    /// Resolve a paired Apple Watch + WHOOP reading according to `sensorPriority`.
    public static func combine(watch: Double?, whoop: Double?, blend: Bool = false, priority: SensorPriority = LogPreferences.shared.sensorPriority) -> (value: Double, source: String)? {
        switch priority {
        case .autoBlend:
            switch (watch, whoop) {
            case let (a?, b?): return blend ? ((a + b) / 2.0, "Blended") : (a, "Watch")
            case let (a?, nil): return (a, "Watch")
            case let (nil, b?): return (b, "WHOOP")
            case (nil, nil): return nil
            }
        case .whoopFirst:
            if let b = whoop { return (b, "WHOOP") }
            if let a = watch { return (a, "Watch") }
            return nil
        case .watchFirst:
            if let a = watch { return (a, "Watch") }
            if let b = whoop { return (b, "WHOOP") }
            return nil
        }
    }
}
