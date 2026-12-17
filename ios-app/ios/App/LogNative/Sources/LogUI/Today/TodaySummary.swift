import SwiftUI
import LogCore

struct TodaySummary: View {
    let m: TodayModel
    let readiness: Readiness.Day?
    let onTapReadiness: () -> Void
    let onTapSleep: () -> Void
    let onTapDrug: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let metrics = TodayHeroMetrics.make(m, readiness: readiness)
        let stacked = typeSize >= .xxLarge
        let layout = stacked ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        layout {
            item(metrics.readiness, action: onTapReadiness)
            Divider()
            item(metrics.sleep, action: onTapSleep)
            Divider()
            item(metrics.drug, action: onTapDrug)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 6)
        .background(LogColor.surface, in: RoundedRectangle(cornerRadius: LogMetric.cardRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: LogMetric.cardRadius, style: .continuous)
            .strokeBorder(LogColor.cardBorder.opacity(0.7), lineWidth: 0.75))
    }

    private func item(_ metric: TodayHeroMetrics.Item, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(metric.label)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(LogColor.ink2)
                    Text(metric.hint ?? metric.primary)
                        .font(metric.hint == nil ? .headline.monospacedDigit() : .footnote)
                        .foregroundStyle(LogColor.ink)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(LogColor.ink2)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(metric.label)
        .accessibilityValue(metric.accessibilityValue)
    }
}

struct TodayHeroMetrics {
    struct Item: Equatable {
        let label: String
        let primary: String
        let accessibilityValue: String
        var hint: String? = nil
    }

    let readiness: Item
    let sleep: Item
    let drug: Item

    static func make(_ m: TodayModel, readiness: Readiness.Day?) -> TodayHeroMetrics {
        let readItem: Item
        if let readiness {
            let score = Fmt.num(readiness.score, 1)
            readItem = Item(label: "Readiness", primary: "\(score) / 10", accessibilityValue: "\(score) out of 10")
        } else {
            readItem = Item(label: "Readiness", primary: "—", accessibilityValue: "No readiness score", hint: "No score")
        }

        let night = Analytics.nightKey(m.d, view: m.key, now: m.now)
        let sleepItem: Item
        if let sleep = SleepCalc.resolvedSleep(m.d, on: night) {
            let hours = Fmt.num(sleep.hours, 1)
            sleepItem = Item(label: "Sleep", primary: "\(hours) h",
                             accessibilityValue: "\(hours) hours of sleep on \(LogTime.shortDate(key: night))")
        } else {
            sleepItem = Item(label: "Sleep", primary: "—", accessibilityValue: "No sleep logged", hint: "Not logged")
        }

        let refTime = m.isToday ? m.now : LogTime.noon(m.key).addingTimeInterval(6 * 3600)
        let levels = Analytics.compoundLevels(m.d, at: refTime)
        let level = levels.first?.amount(at: refTime) ?? 0
        let drugItem: Item
        if levels.count > 1 {
            let names = levels.map { "\($0.name) \($0.amountText(at: refTime))" }.joined(separator: ", ")
            drugItem = Item(label: "Meds", primary: "\(levels.count) drugs", accessibilityValue: names)
        } else if level > 0.04 {
            let mg = Fmt.num(level, 1)
            drugItem = Item(label: "Meds", primary: "≈\(mg) mg",
                            accessibilityValue: "\(mg) milligrams estimated in system")
        } else {
            drugItem = Item(label: "Meds", primary: "—", accessibilityValue: "No active medication level", hint: "None active")
        }

        return TodayHeroMetrics(readiness: readItem, sleep: sleepItem, drug: drugItem)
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
