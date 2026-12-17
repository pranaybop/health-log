import Foundation
import Security
import SwiftUI
import WidgetKit
import LogCore

// Home Screen and Lock Screen widgets: weight trend and progress, today's readiness, and
// calories and protein today. The app writes a small snapshot to the shared App Group (and
// to a shared Keychain access group when sideloaded with a wildcard signing profile that has
// no App Group) after every refresh (HomeWidgets.publish); the LogWidgets extension only
// reads it. Tapping a widget opens the app on the matching screen (pranaybop-log://…,
// handled by DeepLink in LogUI).

public struct WidgetSnapshot: Codable, Equatable, Sendable {
    public var asOf: Date
    public var trend: Double?
    public var lost: Double?
    public var goal: Double?
    public var fraction: Double?
    public var weekly: Double?
    public var goalETA: Date?
    /// Trend, one point a day for the last 30 days.
    public var spark: [Double]
    public var readiness: Double?
    public var readinessBand: String?
    public var calories: Double?
    public var calorieTarget: Double?
    public var protein: Double?
    public var proteinTarget: Double?
    /// IANA time zone identifier used when this snapshot was written (optional for backward compatibility).
    public let timeZoneId: String?

    public static let appGroup = "group.com.pranaybop.log"
    static let key = "log.widgetSnapshot"
    static let keychainService = "com.pranaybop.log.widgetSnapshot"
    static let keychainAccount = "latest"

    private static let provisioning: ProvisioningEntitlements? = ProvisioningEntitlements.load()

    /// Resolves the active App Group container granted to the signed binary (handles
    /// sideloaders that rename `group.com.pranaybop.log` with a team suffix), returning
    /// `nil` when signed with a wildcard profile that has no App Group capability.
    public static var activeAppGroup: String? {
        let altGroups = (Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? [String]) ?? []
        let candidates = provisioning?.candidateAppGroups(
            defaultGroup: appGroup,
            infoPlistGroups: altGroups
        ) ?? (altGroups + [appGroup])
        for id in candidates where FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id) != nil {
            return id
        }
        return nil
    }

    private static var sharedKeychainGroups: [String] {
        provisioning?.candidateKeychainAccessGroups() ?? []
    }

    public static var defaults: UserDefaults? {
        UserDefaults(suiteName: activeAppGroup ?? appGroup)
    }

    private static func decode(_ data: Data) -> WidgetSnapshot? {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .secondsSince1970
        return try? dec.decode(WidgetSnapshot.self, from: data)
    }

    private static func loadFromKeychain() -> WidgetSnapshot? {
        for group in sharedKeychainGroups {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: keychainService,
                kSecAttrAccount as String: keychainAccount,
                kSecAttrAccessGroup as String: group,
                kSecMatchLimit as String: kSecMatchLimitOne,
                kSecReturnData as String: true,
            ]
            var item: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &item)
            if status == errSecSuccess, let data = item as? Data, let snap = decode(data) {
                return snap
            }
        }
        return nil
    }

    @discardableResult
    private static func saveToKeychain(_ data: Data) -> Bool {
        for group in sharedKeychainGroups {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: keychainService,
                kSecAttrAccount as String: keychainAccount,
                kSecAttrAccessGroup as String: group,
            ]
            let attrs: [String: Any] = [
                kSecValueData as String: data,
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            ]
            let updateStatus = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
            if updateStatus == errSecSuccess {
                return true
            }
            if updateStatus == errSecItemNotFound {
                var addQuery = query
                addQuery.merge(attrs) { _, new in new }
                if SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess {
                    return true
                }
            }
        }
        return false
    }

    private static func clearKeychain() {
        for group in sharedKeychainGroups {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: keychainService,
                kSecAttrAccount as String: keychainAccount,
                kSecAttrAccessGroup as String: group,
            ]
            SecItemDelete(query as CFDictionary)
        }
    }

    public static func load() -> WidgetSnapshot? {
        let verifiedGroup = activeAppGroup
        let groupSnap = verifiedGroup
            .flatMap { UserDefaults(suiteName: $0)?.data(forKey: key) }
            .flatMap(decode)
        let keychainSnap = loadFromKeychain()

        if let groupSnap, let keychainSnap {
            return groupSnap.asOf >= keychainSnap.asOf ? groupSnap : keychainSnap
        }
        if let found = groupSnap ?? keychainSnap {
            return found
        }
        // Fallback for simulator/unsigned unit test environments without a mobileprovision.
        if verifiedGroup == nil,
           let data = UserDefaults(suiteName: appGroup)?.data(forKey: key) {
            return decode(data)
        }
        return nil
    }

    func save() {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .secondsSince1970
        guard let data = try? enc.encode(self) else { return }

        var wroteShared = false
        if let verifiedGroup = Self.activeAppGroup,
           let suite = UserDefaults(suiteName: verifiedGroup) {
            suite.set(data, forKey: Self.key)
            wroteShared = true
        }
        if Self.saveToKeychain(data) {
            wroteShared = true
        }
        if !wroteShared {
            UserDefaults(suiteName: Self.appGroup)?.set(data, forKey: Self.key)
        }
    }

    public static func clear() {
        if let verifiedGroup = activeAppGroup {
            UserDefaults(suiteName: verifiedGroup)?.removeObject(forKey: key)
        }
        UserDefaults(suiteName: appGroup)?.removeObject(forKey: key)
        clearKeychain()
    }

    public static func make(_ d: Dashboard, now: Date = Date()) -> WidgetSnapshot {
        let sm = Analytics.smoothWeights(d)
        let since = Analytics.Trends.firstGlp1At(d)
        let p = WeightProgress.make(sm, startLb: d.profile?.startWeightLb, goalLb: d.profile?.goalWeightLb, since: since, now: now)
        let today = LogTime.today(now)
        var spark: [Double] = []
        for i in (0..<30).reversed() {
            let t = LogTime.noon(LogTime.shift(today, -i)).addingTimeInterval(6 * 3600)
            if let v = Analytics.trend(at: t, in: sm) { spark.append(v) }
        }
        let r = Readiness.day(today, d: d, trend: sm)
        let food = d.dailyTotals.first { $0.date == today }
        let t = Analytics.Trends.targets(d)
        return WidgetSnapshot(asOf: now, trend: sm.last?.trend, lost: p?.done, goal: p?.goal,
                              fraction: p?.fraction, weekly: p?.weekly, goalETA: p?.goalETA, spark: spark,
                              readiness: r?.score, readinessBand: r?.band, calories: food?.calories ?? 0, calorieTarget: t.calories,
                              protein: food?.proteinG ?? 0, proteinTarget: t.protein,
                              timeZoneId: LogTime.zone.identifier)
    }

    public var timeZone: TimeZone {
        timeZoneId.flatMap(TimeZone.init(identifier:)) ?? LogTime.zone
    }

    /// Calories and protein belong to the day they were counted on.
    public func isToday(_ now: Date = Date()) -> Bool {
        let tz = timeZone
        return LogTime.dayKey(asOf, in: tz) == LogTime.dayKey(now, in: tz)
    }
}

public enum HomeWidgets {
    /// Called by the app whenever the data changes. Only reloads the widgets when what they
    /// show changed, unless `forceReload` is set (such as returning to the foreground).
    @MainActor
    public static func publish(_ d: Dashboard, now: Date = Date(), forceReload: Bool = false) {
        var snap = WidgetSnapshot.make(d, now: now)
        if !forceReload, let old = WidgetSnapshot.load(), old.isToday(now) {
            var same = old
            same.asOf = snap.asOf
            if same == snap { return }
        }
        snap.asOf = now
        snap.save()
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// Called when signing out or locking so health data disappears from Home and Lock Screen widgets.
    @MainActor
    public static func clear() {
        WidgetSnapshot.clear()
        WidgetCenter.shared.reloadAllTimelines()
    }
}

// MARK: - Timeline

public struct SnapshotEntry: TimelineEntry {
    public let date: Date
    public let snap: WidgetSnapshot?
}

public struct SnapshotProvider: TimelineProvider {
    public init() {}

    static let sample = WidgetSnapshot(asOf: Date(), trend: 258.4, lost: 13.4, goal: 235, fraction: 0.36,
                                       weekly: -1.4, goalETA: Date().addingTimeInterval(110 * 86400),
                                       spark: (0..<30).map { 266 - Double($0) * 0.26 + sin(Double($0)) * 0.3 },
                                       readiness: 6.4, readinessBand: "Normal", calories: 1240, calorieTarget: 2200,
                                       protein: 96, proteinTarget: 150, timeZoneId: LogTime.zone.identifier)

    public func placeholder(in context: Context) -> SnapshotEntry { SnapshotEntry(date: Date(), snap: Self.sample) }

    public func getSnapshot(in context: Context, completion: @escaping (SnapshotEntry) -> Void) {
        completion(SnapshotEntry(date: Date(), snap: context.isPreview ? (WidgetSnapshot.load() ?? Self.sample) : WidgetSnapshot.load()))
    }

    public func getTimeline(in context: Context, completion: @escaping (Timeline<SnapshotEntry>) -> Void) {
        let now = Date()
        let snap = WidgetSnapshot.load()
        let entry = SnapshotEntry(date: now, snap: snap)
        // The app reloads the widgets when data changes; also redraw just after midnight so
        // calories and protein reset to the new day.
        let tz = snap?.timeZone ?? LogTime.zone
        let tomorrow = LogTime.shift(LogTime.dayKey(now, in: tz), 1)
        let midnight = LogTime.startOfDay(tomorrow, in: tz).addingTimeInterval(60)
        completion(Timeline(entries: [entry], policy: .after(midnight)))
    }
}

// MARK: - Look

enum WColor {
    static let teal = Color(red: 0.07, green: 0.60, blue: 0.50)
    static let orange = Color(red: 0.84, green: 0.42, blue: 0.12)
    static let amber = Color(red: 0.96, green: 0.70, blue: 0.08)
    static let green = Color(red: 0.04, green: 0.67, blue: 0.14)

    static func readiness(_ s: Double) -> Color { s >= 7 ? green : s >= 4 ? teal : amber }
}

func wnum(_ v: Double?, _ digits: Int = 0) -> String {
    guard let v, v.isFinite else { return "—" }
    return String(format: "%.\(digits)f", v)
}

func wsigned(_ v: Double?, _ digits: Int = 1) -> String {
    guard let v, v.isFinite else { return "—" }
    let s = String(format: "%.\(digits)f", abs(v))
    return v > 0 ? "+" + s : v < 0 ? "−" + s : s
}

struct EmptyWidget: View {
    @Environment(\.widgetFamily) var family

    var body: some View {
        switch family {
        case .accessoryCircular:
            VStack(spacing: 2) {
                Image(systemName: "flame.fill").font(.caption)
                Text("Log").font(.caption2.weight(.semibold))
            }
        case .accessoryInline:
            Text("Open Log")
        default:
            VStack(spacing: 4) {
                Text("Log").font(.headline)
                Text("Open Log to sync.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
    }
}

struct Sparkline: View {
    var values: [Double]
    var color: Color

    var body: some View {
        GeometryReader { g in
            if values.count >= 2, let lo = values.min(), let hi = values.max() {
                let span = max(0.5, hi - lo)
                Path { p in
                    for (i, v) in values.enumerated() {
                        let x = g.size.width * CGFloat(i) / CGFloat(values.count - 1)
                        let y = g.size.height * CGFloat(1 - (v - lo) / span)
                        if i == 0 { p.move(to: CGPoint(x: x, y: y)) } else { p.addLine(to: CGPoint(x: x, y: y)) }
                    }
                }
                .stroke(color, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
        }
    }
}

// MARK: - Weight

struct WeightWidgetView: View {
    @Environment(\.widgetFamily) var family
    var entry: SnapshotEntry

    var body: some View {
        Group {
            if let s = entry.snap, s.trend != nil { content(s) } else { EmptyWidget() }
        }
        .widgetURL(URL(string: "pranaybop-log://trends/weight"))
    }

    @ViewBuilder
    func content(_ s: WidgetSnapshot) -> some View {
        switch family {
        #if os(iOS)
        case .accessoryCircular:
            Gauge(value: s.fraction ?? 0) {
                Text("lb")
            } currentValueLabel: {
                Text(wnum(s.trend)).font(.system(.body, design: .rounded).weight(.bold))
            }
            .gaugeStyle(.accessoryCircularCapacity)
            .privacySensitive()
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 1) {
                Text("\(wnum(s.trend, 1)) lb").font(.headline)
                Text("\(wsigned(s.lost.map { -$0 })) lb since start").font(.caption)
                if let f = s.fraction, let g = s.goal { Text("\(Int((f * 100).rounded()))% to \(wnum(g))").font(.caption) }
            }
            .privacySensitive()
        case .accessoryInline:
            Text("\(wnum(s.trend, 1)) lb · \(wsigned(s.weekly, 1))/wk")
                .privacySensitive()
        #endif
        case .systemMedium:
            HStack(spacing: 14) {
                summary(s)
                VStack(alignment: .leading, spacing: 6) {
                    Sparkline(values: s.spark, color: WColor.teal).frame(height: 50)
                    Text(s.weekly.map { "\(wsigned($0, 2)) lb a week" } ?? "Pace building")
                        .font(.caption.weight(.semibold))
                    if let eta = s.goalETA {
                        Text("Goal around \(eta.formatted(.dateTime.month(.abbreviated).day()))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        default:
            summary(s)
        }
    }

    func summary(_ s: WidgetSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Weight trend").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(wnum(s.trend, 1)).font(.system(size: 30, weight: .bold, design: .rounded)).minimumScaleFactor(0.6)
                Text("lb").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
            Text("\(wsigned(s.lost.map { -$0 })) lb since start").font(.caption.weight(.semibold)).foregroundStyle(WColor.teal)
            Spacer(minLength: 0)
            if let f = s.fraction, let g = s.goal {
                ProgressView(value: f).tint(WColor.teal)
                Text("\(Int((f * 100).rounded()))% to \(wnum(g))").font(.caption2).foregroundStyle(.secondary)
            }
        }
    }
}

public struct WeightWidget: Widget {
    public init() {}
    public var body: some WidgetConfiguration {
        StaticConfiguration(kind: "LogWeight", provider: SnapshotProvider()) { entry in
            WeightWidgetView(entry: entry).containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Weight trend")
        .description("Your smoothed weight, how far you've come and how far to go.")
        #if os(iOS)
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular, .accessoryInline])
        #else
        .supportedFamilies([.systemSmall, .systemMedium])
        #endif
    }
}

// MARK: - Readiness

struct ReadinessWidgetView: View {
    @Environment(\.widgetFamily) var family
    var entry: SnapshotEntry

    var body: some View {
        Group {
            if let s = entry.snap, let score = s.readiness { content(s, score) } else { EmptyWidget() }
        }
        .widgetURL(URL(string: "pranaybop-log://trends/body"))
    }

    @ViewBuilder
    func content(_ s: WidgetSnapshot, _ score: Double) -> some View {
        switch family {
        #if os(iOS)
        case .accessoryCircular:
            Gauge(value: score, in: 0...10) {
                Text("Ready")
            } currentValueLabel: {
                Text(wnum(score, 1))
            }
            .gaugeStyle(.accessoryCircular)
            .privacySensitive()
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 1) {
                Text("Readiness \(wnum(score, 1))").font(.headline)
                Text(s.readinessBand ?? "").font(.caption)
            }
            .privacySensitive()
        case .accessoryInline:
            Text("Readiness \(wnum(score, 1)) · \(s.readinessBand ?? "")")
                .privacySensitive()
        #endif
        default:
            VStack(spacing: 6) {
                Text("Readiness").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Gauge(value: score, in: 0...10) {
                    EmptyView()
                } currentValueLabel: {
                    Text(wnum(score, 1)).font(.system(.title, design: .rounded).weight(.bold))
                }
                .gaugeStyle(.accessoryCircular)
                .tint(WColor.readiness(score))
                .scaleEffect(1.35)
                .frame(height: 64)
                Text(s.readinessBand ?? "").font(.caption.weight(.semibold)).foregroundStyle(WColor.readiness(score))
            }
        }
    }
}

public struct ReadinessWidget: Widget {
    public init() {}
    public var body: some WidgetConfiguration {
        StaticConfiguration(kind: "LogReadiness", provider: SnapshotProvider()) { entry in
            ReadinessWidgetView(entry: entry).containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Readiness")
        .description("Today's 0–10 score from HRV, sleep, wrist temperature, blood oxygen and training.")
        #if os(iOS)
        .supportedFamilies([.systemSmall, .accessoryCircular, .accessoryRectangular, .accessoryInline])
        #else
        .supportedFamilies([.systemSmall])
        #endif
    }
}

// MARK: - Food

struct FoodWidgetView: View {
    @Environment(\.widgetFamily) var family
    var entry: SnapshotEntry

    var body: some View {
        Group {
            if let s = entry.snap { content(s) } else { EmptyWidget() }
        }
        .widgetURL(URL(string: "pranaybop-log://today"))
    }

    func left(_ s: WidgetSnapshot) -> Double? {
        guard let t = s.calorieTarget else { return nil }
        return t - (s.isToday(entry.date) ? (s.calories ?? 0) : 0)
    }

    func share(_ value: Double, _ target: Double?) -> Double {
        guard let target, target > 0 else { return 0 }
        return min(1, max(0, value / target))
    }

    @ViewBuilder
    func content(_ s: WidgetSnapshot) -> some View {
        let protein = s.isToday(entry.date) ? (s.protein ?? 0) : 0
        let remain = left(s)
        switch family {
        #if os(iOS)
        case .accessoryCircular:
            Gauge(value: share(remain ?? 0, s.calorieTarget)) {
                Text("kcal")
            } currentValueLabel: {
                Text(wnum(remain))
            }
            .gaugeStyle(.accessoryCircularCapacity)
            .privacySensitive()
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 1) {
                Text("\(wnum(remain)) kcal left").font(.headline)
                Text("\(wnum(protein)) / \(wnum(s.proteinTarget)) g protein").font(.caption)
            }
            .privacySensitive()
        case .accessoryInline:
            Text("\(wnum(remain)) kcal left · \(wnum(protein)) g protein")
                .privacySensitive()
        #endif
        default:
            VStack(alignment: .leading, spacing: 6) {
                Text("Food today").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(wnum(remain)).font(.system(size: 30, weight: .bold, design: .rounded)).minimumScaleFactor(0.6)
                    Text("kcal left").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
                ProgressView(value: share(remain ?? 0, s.calorieTarget)).tint(WColor.teal)
                Spacer(minLength: 0)
                Text("Protein \(wnum(protein)) / \(wnum(s.proteinTarget)) g").font(.caption.weight(.semibold))
                ProgressView(value: share(protein, s.proteinTarget)).tint(WColor.orange)
            }
        }
    }
}

public struct FoodWidget: Widget {
    public init() {}
    public var body: some WidgetConfiguration {
        StaticConfiguration(kind: "LogFood", provider: SnapshotProvider()) { entry in
            FoodWidgetView(entry: entry).containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Food today")
        .description("Calories left and protein against your targets.")
        #if os(iOS)
        .supportedFamilies([.systemSmall, .accessoryCircular, .accessoryRectangular, .accessoryInline])
        #else
        .supportedFamilies([.systemSmall])
        #endif
    }
}
