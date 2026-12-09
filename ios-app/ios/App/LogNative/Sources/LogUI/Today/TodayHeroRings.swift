import SwiftUI
import LogCore

/// Greeting + 4-ring hero row at the top of each day canvas: Calories, Readiness, Sleep, and Drug level.
struct TodayHeroRings: View {
    let m: TodayModel
    let readiness: Readiness.Day?
    let onTapCalories: () -> Void
    let onTapReadiness: () -> Void
    let onTapSleep: () -> Void
    let onTapDrug: () -> Void

    var body: some View {
        let metrics = TodayHeroMetrics.make(m, readiness: readiness)
        VStack(alignment: .leading, spacing: 14) {
            Text(metrics.greeting)
                .font(.system(size: 26, weight: .bold, design: .rounded))
                .foregroundStyle(LogColor.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, 2)

            HStack(spacing: 8) {
                HeroRingButton(item: metrics.calories, color: LogColor.ringCalories, action: onTapCalories)
                HeroRingButton(item: metrics.readiness, color: LogColor.ringReadiness, action: onTapReadiness)
                HeroRingButton(item: metrics.sleep, color: LogColor.ringSleep, action: onTapSleep)
                HeroRingButton(item: metrics.drug, color: LogColor.ringDrug, action: onTapDrug)
            }
        }
        .padding(.top, 2)
    }
}

struct TodayHeroMetrics {
    struct RingItem: Equatable {
        let label: String
        let primary: String
        let unit: String?
        let fill: Double
        let accessibilityValue: String
    }

    let greeting: String
    let calories: RingItem
    let readiness: RingItem
    let sleep: RingItem
    let drug: RingItem

    static func make(_ m: TodayModel, readiness: Readiness.Day?) -> TodayHeroMetrics {
        let greeting = makeGreeting(m)

        // 1. Calories ring (% of daily calorie target, or kcal when no target is set)
        let calValue = m.totals?.calories
        let calTarget = m.targets.calories ?? m.caloriePlan?.suggested
        let calItem: RingItem
        if let calValue, let calTarget, calTarget > 0 {
            let pct = Int((calValue / calTarget * 100).rounded())
            calItem = RingItem(
                label: "Calories",
                primary: "\(pct)",
                unit: "%",
                fill: max(0, min(1, calValue / calTarget)),
                accessibilityValue: "\(pct) percent, \(Fmt.num(calValue, 0)) of \(Fmt.num(calTarget, 0)) calories"
            )
        } else if let calValue {
            calItem = RingItem(
                label: "Calories",
                primary: Fmt.num(calValue, 0),
                unit: nil,
                fill: max(0, min(1, calValue / 2000)),
                accessibilityValue: "\(Fmt.num(calValue, 0)) calories"
            )
        } else {
            calItem = RingItem(label: "Calories", primary: "0", unit: "%", fill: 0, accessibilityValue: "0 calories logged")
        }

        // 2. Readiness ring (0-100% from Readiness.Day score out of 10)
        let readItem: RingItem
        if let readiness {
            let pct = Int((readiness.score * 10).rounded())
            readItem = RingItem(
                label: "Readiness",
                primary: "\(pct)",
                unit: "%",
                fill: max(0, min(1, readiness.score / 10)),
                accessibilityValue: "\(pct) percent readiness"
            )
        } else {
            readItem = RingItem(label: "Readiness", primary: "—", unit: nil, fill: 0, accessibilityValue: "No readiness score")
        }

        // 3. Sleep ring (hours asleep against 8-hour baseline)
        let night = Analytics.nightKey(m.d, view: m.key, now: m.now)
        let sleepHours = Analytics.sleepHours(m.d, on: night)
        let sleepItem: RingItem
        if let sleepHours {
            let pct = Int((min(1, sleepHours / 8.0) * 100).rounded())
            sleepItem = RingItem(
                label: "Sleep",
                primary: Fmt.num(sleepHours, 1),
                unit: "h",
                fill: max(0, min(1, sleepHours / 8.0)),
                accessibilityValue: "\(Fmt.num(sleepHours, 1)) hours of sleep, \(pct) percent of 8 hour goal"
            )
        } else {
            sleepItem = RingItem(label: "Sleep", primary: "—", unit: nil, fill: 0, accessibilityValue: "No sleep logged")
        }

        // 4. Drug level ring (estimated mg remaining on this day relative to recent peak)
        let refTime = m.isToday ? m.now : LogTime.noon(m.key).addingTimeInterval(6 * 3600)
        let levels = Analytics.compoundLevels(m.d, at: refTime)
        let level = levels.first?.amount(at: refTime) ?? 0
        let drugItem: RingItem
        if levels.count > 1 {
            let names = levels.map { "\($0.name) \($0.amountText(at: refTime))" }.joined(separator: ", ")
            drugItem = RingItem(label: "Est. medication", primary: String(levels.count), unit: "drugs",
                                fill: 0, accessibilityValue: names)
        } else if level > 0.04 {
            let peak = drugPeakReference(d: m.d, current: level, refTime: refTime)
            let fill = peak > 0 ? max(0.05, min(1, level / peak)) : 0
            drugItem = RingItem(
                label: "Drug",
                primary: Fmt.num(level, 1),
                unit: "mg",
                fill: fill,
                accessibilityValue: "\(Fmt.num(level, 1)) milligrams estimated in system"
            )
        } else {
            drugItem = RingItem(label: "Drug", primary: "—", unit: nil, fill: 0, accessibilityValue: "No active medication level")
        }

        return TodayHeroMetrics(
            greeting: greeting,
            calories: calItem,
            readiness: readItem,
            sleep: sleepItem,
            drug: drugItem
        )
    }

    static func makeGreeting(_ m: TodayModel) -> String {
        if !m.isToday {
            return LogTime.weekdayDate(LogTime.noon(m.key))
        }
        let hour = LogTime.hour(m.now)
        let part: String
        switch hour {
        case 5..<12: part = "Good morning"
        case 12..<17: part = "Good afternoon"
        default: part = "Good evening"
        }
        let firstName = (m.d.profile?.displayName ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0.isWhitespace })
            .first
            .map(String.init)
        if let firstName, !firstName.isEmpty {
            return "\(part), \(firstName)!"
        }
        return "\(part)!"
    }

    /// Reference peak (mg) so the Drug level ring shows fullness relative to recent peak concentration.
    static func drugPeakReference(d: Dashboard, current: Double, refTime: Date) -> Double {
        let recentCut = refTime.addingTimeInterval(-35 * 86400)
        let recentDoses = d.doses.filter { dose in
            dose.skipped != true && (dose.takenDate.map { $0 >= recentCut && $0 <= refTime } ?? false)
        }
        var peak = current
        for dose in recentDoses {
            if let at = dose.takenDate {
                peak = max(peak, Analytics.remaining(at: at, doses: d.doses, protocols: d.protocols))
            }
            if let mg = dose.doseMg { peak = max(peak, mg) }
        }
        if let active = d.protocols.first(where: { $0.status == "active" })?.typicalDoseMg {
            peak = max(peak, active)
        }
        return peak
    }
}

private struct HeroRingButton: View {
    let item: TodayHeroMetrics.RingItem
    let color: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                ZStack {
                    Circle()
                        .fill(LogColor.surface)
                        .overlay(Circle().strokeBorder(LogColor.cardBorder.opacity(0.6), lineWidth: 0.75))
                    Circle()
                        .stroke(LogColor.surface2, lineWidth: 6.5)
                        .padding(7)
                    if item.fill > 0 {
                        Circle()
                            .trim(from: 0, to: max(0.02, min(1, item.fill)))
                            .stroke(color, style: StrokeStyle(lineWidth: 6.5, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .padding(7)
                            .animation(.snappy(duration: 0.35), value: item.fill)
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 1) {
                        Text(item.primary)
                            .font(.logNumber(18, weight: .bold))
                            .foregroundStyle(LogColor.ink)
                        if let unit = item.unit {
                            Text(unit)
                                .font(.logNumber(11, weight: .semibold))
                                .foregroundStyle(LogColor.ink2)
                        }
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                    .padding(.horizontal, 14)
                }
                .aspectRatio(1, contentMode: .fit)

                Text(item.label)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(LogColor.ink2)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.label)
        .accessibilityValue(item.accessibilityValue)
    }
}
