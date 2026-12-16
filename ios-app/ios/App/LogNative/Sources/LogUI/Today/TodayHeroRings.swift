import SwiftUI
import LogCore

struct TodayHeroRings: View {
    let m: TodayModel
    let readiness: Readiness.Day?
    let onTapCalories: () -> Void
    let onTapReadiness: () -> Void
    let onTapSleep: () -> Void
    let onTapDrug: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let metrics = TodayHeroMetrics.make(m, readiness: readiness)
        VStack(alignment: .leading, spacing: 14) {
            #if !os(macOS)
            Text(metrics.greeting)
                .font(.title.bold())
                .foregroundStyle(LogColor.ink)
                .accessibilityAddTraits(.isHeader)
            #endif

            #if os(macOS)
            MacAdaptiveFourUpLayout(fourUpBreakpoint: 760, spacing: 12) {
                HeroRingButton(item: metrics.calories, icon: "fork.knife", color: LogColor.ringCalories, action: onTapCalories)
                HeroRingButton(item: metrics.readiness, icon: "heart.fill", color: LogColor.ringReadiness, action: onTapReadiness)
                HeroRingButton(item: metrics.sleep, icon: "moon.fill", color: LogColor.ringSleep, action: onTapSleep)
                HeroRingButton(item: metrics.drug, icon: "pills.fill", color: LogColor.ringDrug, action: onTapDrug)
            }
            #else
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10),
                                     count: typeSize.isAccessibilitySize ? 1 : 2), spacing: 10) {
                HeroRingButton(item: metrics.calories, icon: "fork.knife", color: LogColor.ringCalories, action: onTapCalories)
                HeroRingButton(item: metrics.readiness, icon: "heart.fill", color: LogColor.ringReadiness, action: onTapReadiness)
                HeroRingButton(item: metrics.sleep, icon: "moon.fill", color: LogColor.ringSleep, action: onTapSleep)
                HeroRingButton(item: metrics.drug, icon: "pills.fill", color: LogColor.ringDrug, action: onTapDrug)
            }
            #endif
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
        /// Shown in place of a bare "—" so an empty tile says what it needs.
        var hint: String? = nil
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
            calItem = RingItem(
                label: "Calories",
                primary: Fmt.num(calValue, 0),
                unit: "kcal",
                fill: max(0, min(1, calValue / calTarget)),
                accessibilityValue: "\(Fmt.num(calValue, 0)) of \(Fmt.num(calTarget, 0)) calories"
            )
        } else if let calValue {
            calItem = RingItem(
                label: "Calories",
                primary: Fmt.num(calValue, 0),
                unit: "kcal",
                fill: 0,
                accessibilityValue: "\(Fmt.num(calValue, 0)) calories"
            )
        } else {
            calItem = RingItem(label: "Calories", primary: "—", unit: nil, fill: 0, accessibilityValue: "No calories logged", hint: "Not logged")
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
            readItem = RingItem(label: "Readiness", primary: "—", unit: nil, fill: 0, accessibilityValue: "No readiness score", hint: "Needs Apple Health data")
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
            sleepItem = RingItem(label: "Sleep", primary: "—", unit: nil, fill: 0, accessibilityValue: "No sleep logged", hint: "Not logged")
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
                label: "Est. medication",
                primary: Fmt.num(level, 1),
                unit: "mg",
                fill: fill,
                accessibilityValue: "\(Fmt.num(level, 1)) milligrams estimated in system"
            )
        } else {
            drugItem = RingItem(label: "Est. medication", primary: "—", unit: nil, fill: 0, accessibilityValue: "No active medication level", hint: "None active")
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
    let icon: String
    let color: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            #if os(macOS)
            HStack(alignment: .center, spacing: 12) {
                ZStack {
                    Circle().stroke(LogColor.surface2, lineWidth: 4)
                    Circle().trim(from: 0, to: item.fill)
                        .stroke(color, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Image(systemName: icon)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(color)
                }
                .frame(width: 40, height: 40)

                VStack(alignment: .leading, spacing: 2) {
                    Text(item.label)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(LogColor.ink2)
                        .lineLimit(1)
                    if let hint = item.hint {
                        Text(hint)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(LogColor.ink2)
                            .lineLimit(1)
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: 3) {
                            Text(item.primary)
                                .font(.logNumber(21, weight: .bold))
                                .foregroundStyle(LogColor.ink)
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                            if let unit = item.unit {
                                Text(unit)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(LogColor.ink2)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(LogColor.ink2.opacity(0.6))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .macHoverCard(accent: color)
            .contentShape(RoundedRectangle(cornerRadius: LogMetric.cardRadius, style: .continuous))
            #else
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    ZStack {
                        Circle().stroke(LogColor.surface2, lineWidth: 3)
                        Circle().trim(from: 0, to: item.fill)
                            .stroke(color, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        Image(systemName: icon).font(.caption.weight(.semibold))
                    }
                    .frame(width: 32, height: 32)
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption2.bold()).foregroundStyle(LogColor.ink2)
                }
                Text(item.label).font(.subheadline.weight(.medium)).foregroundStyle(LogColor.ink2)
                if let hint = item.hint {
                    Text(hint)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(LogColor.ink2)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    (Text(item.primary).font(.title2.bold().monospacedDigit())
                        + Text(item.unit.map { " " + $0 } ?? "").font(.subheadline))
                }
            }
            .foregroundStyle(LogColor.ink)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(LogColor.surface, in: RoundedRectangle(cornerRadius: LogMetric.cardRadius))
            .contentShape(Rectangle())
            #endif
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.label)
        .accessibilityValue(item.accessibilityValue)
    }
}
