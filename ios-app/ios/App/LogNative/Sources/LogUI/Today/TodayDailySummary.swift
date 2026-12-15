import SwiftUI
import LogCore

/// Bevel-style daily coaching summary card directly beneath the hero rings, with a
/// concise data-driven takeaway, muted timestamp, and circular arrow button opening Ask.
struct TodayDailySummary: View {
    let m: TodayModel
    let readiness: Readiness.Day?
    let updatedAt: Date?
    let openAsk: () -> Void

    var body: some View {
        let summary = TodaySummaryModel.make(m, readiness: readiness, updatedAt: updatedAt)
        Button(action: openAsk) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text(summary.headline)
                        .font(.headline.weight(.bold))
                        .foregroundStyle(LogColor.ink)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 4)
                }
                Text(summary.detail)
                    .font(.subheadline)
                    .foregroundStyle(LogColor.ink2)
                    .lineSpacing(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(alignment: .center) {
                    Text(summary.footnote)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(LogColor.ink2.opacity(0.8))
                    Spacer()
                    ZStack {
                        Circle()
                            .fill(LogColor.surface2)
                            .overlay(Circle().strokeBorder(LogColor.cardBorder.opacity(0.6), lineWidth: 0.75))
                        Image(systemName: "arrow.right")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(LogColor.ink)
                    }
                    .frame(width: 30, height: 30)
                }
                .padding(.top, 2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(LogMetric.cardPad)
            .background(LogColor.surface, in: RoundedRectangle(cornerRadius: LogMetric.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: LogMetric.cardRadius, style: .continuous)
                    .strokeBorder(LogColor.cardBorder.opacity(0.65), lineWidth: 0.75)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens Ask Log")
    }
}

struct TodaySummaryModel: Equatable {
    let headline: String
    let detail: String
    let footnote: String

    /// Names the compound, because the drug still in your system can differ from the next one
    /// on the plan (for example after a switch): "Next dose: Retatrutide 2 mg in 2 days."
    static func nextDoseLine(compound: String?, doseMg: Double?, days: Int) -> String {
        let name = MLFmt.compound(compound ?? "")
        let dose = doseMg.map { " \(DosePlanRow.amount($0)) mg" } ?? ""
        let what = name.isEmpty ? "Next dose" : "Next dose: \(name)\(dose)"
        if days < 0 { return "\(what) is overdue." }
        if days == 0 { return "\(what) is due today." }
        return "\(what) \(TodayText.daysWord(days))."
    }

    static func make(_ m: TodayModel, readiness: Readiness.Day?, updatedAt: Date?) -> TodaySummaryModel {
        let refTime = m.isToday ? m.now : LogTime.noon(m.key).addingTimeInterval(6 * 3600)
        let levels = Analytics.compoundLevels(m.d, at: refTime)
        let night = Analytics.nightKey(m.d, view: m.key, now: m.now)
        let sleepH = Analytics.sleepHours(m.d, on: night)

        let headline: String
        var lines: [String] = []

        if let r = readiness {
            let pct = Int((r.score * 10).rounded())
            switch r.score {
            case 7...:
                headline = "Ready to push today"
            case 5.5..<7:
                headline = "Steady day — stay consistent"
            case 4..<5.5:
                headline = "Go steady, recovery is softer"
            default:
                headline = "Take it lighter today"
            }
            var sentence = "Readiness is at \(pct)%"
            if let sleepH {
                sentence += " after \(Fmt.num(sleepH, 1)) h of sleep"
            }
            sentence += "."
            lines.append(sentence)
            let moved = Readiness.whatMoved(r)
            if !moved.isEmpty { lines.append(moved) }
        } else if let cur = m.points.last, let j = m.journey {
            let lost = j.startLb - cur.lb
            headline = lost > 0 ? "Down \(Fmt.num(lost, 1)) lb so far" : "Tracking your baseline"
            if let rp = m.pace {
                lines.append("Over the last 4 weeks you’re moving \(Fmt.signed(rp.weekly)) lb a week. Last weigh-in: \(Fmt.num(cur.lb, 1)) lb.")
            } else {
                lines.append("Last weigh-in was \(Fmt.num(cur.lb, 1)) lb.")
            }
        } else {
            headline = m.isToday ? "Ready to log today" : "Summary for \(LogTime.shortDate(key: m.key))"
            lines.append("Log food, weigh-ins, or sync Apple Health to build your daily brief.")
        }

        if !levels.isEmpty {
            let amounts = levels.map { "\($0.name) \($0.amountText(at: refTime))" }.joined(separator: ", ")
            lines.append("Estimated remaining: \(amounts).")
            if let plan = Analytics.nextPlanned(m.d, now: m.now), m.isToday {
                let days = LogTime.daysUntil(LogTime.noon(plan.plannedOn), now: m.now)
                lines.append(nextDoseLine(compound: plan.compound, doseMg: plan.doseMg, days: days))
            }
        } else if let cal = m.totals?.calories, let target = m.targets.calories, target > 0 {
            let left = target - cal
            if left > 0 {
                lines.append("\(Fmt.num(left, 0)) kcal left to your \(Fmt.num(target, 0)) kcal target.")
            }
        }

        let footnote: String
        if m.isToday, let updatedAt {
            footnote = "Updated \(LogTime.time(updatedAt))"
        } else {
            footnote = LogTime.longDate(LogTime.noon(m.key), now: m.now)
        }

        return TodaySummaryModel(
            headline: headline,
            detail: lines.joined(separator: " "),
            footnote: footnote
        )
    }
}

/// Modal sheet wrapping AskSectionView so Today's daily summary card opens Ask right in place.
struct TodayAskSheet: View {
    let dashboard: Dashboard
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                AskSectionView(dashboard: dashboard)
                    .padding(LogMetric.gutter)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(LogColor.bg.ignoresSafeArea())
            .navigationTitle("Ask Log")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.large])
    }
}
