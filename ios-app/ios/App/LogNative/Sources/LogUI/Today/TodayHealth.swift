import SwiftUI
import LogCore
import LogHealth

// MARK: Sleep

struct TodaySleepCard: View {
    let m: TodayModel

    var body: some View {
        let d = m.d
        let night = Analytics.nightKey(d, view: m.key, now: m.now)
        let hours = Analytics.sleepHours(d, on: night)
        let stages = Analytics.sleepStages(d, on: night)
        let nights = LogTime.lastDays(7, now: m.now).compactMap { Analytics.sleepHours(d, on: $0) }
        if hours == nil && stages == nil && nights.count < 3 {
            if m.isToday {
                LogCard("Sleep") { EmptyNote("No sleep stages or hours yet. They appear after an Apple Health sync from the iPhone app.") }
            }
        } else {
            let avg = Analytics.mean(nights)
            LogCard("Sleep") {
                TileGrid(tiles: [
                    TileData(label: night == m.today ? "Last night" : LogTime.shortDate(key: night), value: hours.map { "\(Fmt.num($0, 1)) h" } ?? "—",
                             detail: stageText(stages) ?? (hours != nil ? "asleep" : "no hours for this night")),
                    TileData(label: "7-night average", value: avg.map { "\(Fmt.num($0, 1)) h" } ?? "—",
                             detail: nights.isEmpty ? "needs more nights" : "\(MLFmt.count(nights.count, "night")) with data"),
                ])
                if let stages, stages.total > 0 {
                    StageBar(stages: stages)
                    HStack(spacing: 14) {
                        legend("Core", LogColor.s1)
                        legend("Deep", LogColor.s3)
                        legend("REM", LogColor.s4)
                        legend("Awake", LogColor.axis)
                    }
                    .font(.footnote)
                    .foregroundStyle(LogColor.ink2)
                }
                if stages == nil && hours != nil {
                    TodayCaption("Stage breakdown will show once sleep stages sync from Apple Health.")
                }
            }
        }
    }

    private func stageText(_ s: SleepStages?) -> String? {
        guard let s else { return nil }
        var bits: [String] = []
        if let v = s.core { bits.append("Core \(Fmt.num(v, 0)) min") }
        if let v = s.deep { bits.append("Deep \(Fmt.num(v, 0)) min") }
        if let v = s.rem { bits.append("REM \(Fmt.num(v, 0)) min") }
        if let v = s.awake { bits.append("Awake \(Fmt.num(v, 0)) min") }
        return bits.isEmpty ? nil : bits.joined(separator: " · ")
    }

    private func legend(_ label: String, _ color: Color) -> some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 10, height: 10)
            Text(label)
        }
    }
}

/// Core, deep, REM and awake as shares of one bar.
private struct StageBar: View {
    let stages: SleepStages

    var body: some View {
        let parts: [(Double, Color)] = [(stages.core ?? 0, LogColor.s1), (stages.deep ?? 0, LogColor.s3), (stages.rem ?? 0, LogColor.s4), (stages.awake ?? 0, LogColor.axis)]
        let total = max(1, stages.total)
        GeometryReader { geo in
            HStack(spacing: 0) {
                ForEach(Array(parts.enumerated()), id: \.offset) { _, p in
                    if p.0 > 0 { p.1.frame(width: geo.size.width * p.0 / total) }
                }
            }
        }
        .frame(height: 14)
        .background(LogColor.surface2)
        .clipShape(Capsule())
        .accessibilityElement()
        .accessibilityLabel("Sleep stages")
        .padding(.top, 2)
    }
}

// MARK: Body (Apple Health)

struct TodayBodyCard: View {
    let m: TodayModel

    var body: some View {
        if let h = row {
            let checks = Dictionary(uniqueKeysWithValues: Analytics.offNormal(m.d, on: h.day).map { ($0.spec.id, $0) })
            LogCard("Vitals & Activity") {
                Grid(horizontalSpacing: 10, verticalSpacing: 10) {
                    GridRow {
                        VitalTile(
                            icon: "figure.walk",
                            color: LogColor.ringCalories,
                            label: "Steps",
                            value: h.steps.map { Fmt.num($0, 0) } ?? "—",
                            unit: nil,
                            badge: h.distanceMi.map { "\(Fmt.num($0, 1)) mi" },
                            badgeOff: false,
                            showDot: false
                        )
                        VitalTile(
                            icon: "flame.fill",
                            color: LogColor.s2,
                            label: "Active energy",
                            value: h.activeKcal.map { Fmt.num($0, 0) } ?? "—",
                            unit: "kcal",
                            badge: nil,
                            badgeOff: false,
                            showDot: false
                        )
                    }
                    GridRow {
                        VitalTile(
                            icon: "heart.fill",
                            color: LogColor.macroFat,
                            label: "Resting HR",
                            value: h.restingHr.map { Fmt.num($0, 0) } ?? "—",
                            unit: "bpm",
                            badge: checks["resting_hr"].map { $0.off ? "Off normal" : "Normal" },
                            badgeOff: checks["resting_hr"]?.off ?? false
                        )
                        VitalTile(
                            icon: "waveform.path.ecg",
                            color: LogColor.ringReadiness,
                            label: "HRV",
                            value: h.hrvMs.map { Fmt.num($0, 0) } ?? "—",
                            unit: "ms",
                            badge: checks["hrv_ms"].map { $0.off ? "Off normal" : "Normal" },
                            badgeOff: checks["hrv_ms"]?.off ?? false
                        )
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                if let note = caption(h) {
                    TodayCaption(note)
                }
            }
        }
    }

    /// The day being viewed; for today, the latest day with steps, sleep or resting heart rate.
    private var row: DailyHealth? {
        if !m.isToday { return m.d.dailyHealth.first { $0.day == m.key } }
        return m.d.dailyHealth.last(where: { $0.steps != nil || $0.sleepHours != nil || $0.restingHr != nil })
    }

    private func caption(_ h: DailyHealth) -> String? {
        if !m.isToday { return "From Apple Health." }
        if h.day == m.today { return nil }
        return "Latest Apple Health day: \(LogTime.shortDate(key: h.day)). Pull down to refresh."
    }
}

private struct VitalTile: View {
    let icon: String
    let color: Color
    let label: String
    let value: String
    let unit: String?
    let badge: String?
    let badgeOff: Bool
    var showDot: Bool = true

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(color)
                Text(label)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(LogColor.ink2)
                    .lineLimit(1)
            }
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(.logNumber(22, weight: .bold))
                    .foregroundStyle(LogColor.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                if let unit {
                    Text(unit)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(LogColor.ink2)
                }
            }
            if let badge {
                HStack(spacing: 4) {
                    if showDot {
                        Circle()
                            .fill(badgeOff ? LogColor.warn : LogColor.ringReadiness)
                            .frame(width: 6, height: 6)
                    }
                    Text(badge)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(showDot ? (badgeOff ? LogColor.warnInk : LogColor.goodInk) : LogColor.ink2)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(12)
        .background(LogColor.surface2, in: RoundedRectangle(cornerRadius: LogMetric.innerRadius, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

// MARK: Macros and meals

/// "Log a meal". Sits in the Food today card, right under today's calories. For the original log
/// it opens Log in OpenBot (unless Account says otherwise); everyone else describes the meal in
/// the app. openURL calls UIApplication.open and says whether it was accepted, so this doesn't use
/// canOpenURL and doesn't need LSApplicationQueriesSchemes.
struct LogMealButton: View {
    @Environment(\.openURL) private var openURL
    @Environment(LogStore.self) private var store
    @State private var unavailable = false
    @State private var showSheet = false
    var compact = false

    var body: some View {
        let mode = store.mealLoggingMode
        VStack(alignment: .leading, spacing: 8) {
            Group {
                if compact {
                    Button(action: logMeal) { LogActionLabel(title: "Log meal", icon: "fork.knife") }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("quick.meal")
                } else {
                    Button(action: logMeal) {
                        Label(mode == "mfp" ? "Log in MyFitnessPal" : "Log a meal", systemImage: "fork.knife")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .tint(LogColor.accent)
                }
            }
            .accessibilityHint(mode == "app" ? "Describe a meal to log it" : mode == "mfp" ? "Opens MyFitnessPal" : "Opens Log in OpenBot")
            .sheet(isPresented: $showSheet) { MealSheet().environment(store) }
            if unavailable {
                Text(LogBot.unavailableMessage)
                    .font(.footnote)
                    .foregroundStyle(LogColor.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Log it here instead") { showSheet = true }.font(.footnote.weight(.semibold))
            }
        }
    }

    private func logMeal() {
        switch store.mealLoggingMode {
        case "app": showSheet = true
        case "mfp": openMyFitnessPal()
        default: openLogBot()
        }
    }

    private func openLogBot() {
        unavailable = false
        guard let url = LogBot.url else {
            unavailable = true
            return
        }
        openURL(url) { accepted in
            guard !accepted else { return }
            Task { @MainActor in unavailable = true }
        }
    }

    /// MyFitnessPal doesn't document its app link, so try the two it's known by, then its App
    /// Store page, which shows Open when the app is installed.
    private func openMyFitnessPal() {
        let tries = MyFitnessPal.links
        func attempt(_ i: Int) {
            guard i < tries.count else { return }
            openURL(tries[i]) { accepted in
                if !accepted { Task { @MainActor in attempt(i + 1) } }
            }
        }
        attempt(0)
    }
}

enum MyFitnessPal {
    static let appStoreId = "341232718"
    static let links: [URL] = [
        URL(string: "mfp://")!,
        URL(string: "myfitnesspal://")!,
        URL(string: "itms-apps://apps.apple.com/app/id\(appStoreId)")!,
        URL(string: "https://apps.apple.com/app/id\(appStoreId)")!,
    ]
}

struct TodayMeals: View {
    let meals: [Meal]
    let past: Bool
    @Environment(LogStore.self) private var store
    @State private var editing: EditingMeal?

    private struct EditingMeal: Identifiable {
        let id: String
        let meal: Meal
    }
    /// The day's totals came from Apple Health (MyFitnessPal), which has no meal-by-meal list here.
    var fromHealth = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Rectangle().fill(LogColor.hairline).frame(height: 1)
            if meals.isEmpty {
                EmptyNote(fromHealth
                          ? "Food for this day came from Apple Health. Meal-by-meal details stay in MyFitnessPal."
                          : past ? "No meals logged this day." : "No meals yet today.")
                    .padding(.top, 12)
            } else {
                ForEach(Array(meals.enumerated()), id: \.offset) { i, meal in
                    if i > 0 { Rectangle().fill(LogColor.hairline).frame(height: 1) }
                    if let id = meal.id {
                        Button { editing = EditingMeal(id: id, meal: meal) } label: {
                            HStack(spacing: 6) {
                                row(meal)
                                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(LogColor.ink2)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Opens this meal to edit or delete")
                    } else {
                        row(meal)
                    }
                }
            }
        }
        .sheet(item: $editing) { MealEditSheet(meal: $0.meal).environment(store) }
    }

    private func row(_ meal: Meal) -> some View {
        let sub = [MLFmt.cap(meal.mealType ?? ""), meal.eatenDate.map(LogTime.timeWithZone) ?? "", meal.quantity ?? ""]
            .filter { !$0.isEmpty }.joined(separator: ", ")
        return HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 1) {
                Text(meal.item ?? "—").font(.body.weight(.medium)).foregroundStyle(LogColor.ink)
                Text(sub).font(.footnote).foregroundStyle(LogColor.ink2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    Text(Fmt.num(meal.calories, 0)).font(.logNumber(17, weight: .semibold)).foregroundStyle(LogColor.ink)
                    Text(" kcal").font(.caption.weight(.medium)).foregroundStyle(LogColor.ink2)
                }
                Text("\(Fmt.num(meal.proteinG, 0)) g protein").font(.footnote).foregroundStyle(LogColor.ink2)
            }
            .fixedSize()
        }
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }
}
