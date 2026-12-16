import SwiftUI
import LogCore

struct TodayHero: View {
    #if DEBUG && targetEnvironment(simulator) && LOG_HOT_RELOAD
    @ObservedObject private var hotReload = HotReload.shared
    #endif
    let m: TodayModel

    var body: some View {
        if m.points.isEmpty {
            LogCard("Weight") { EmptyNote("Log a weigh-in to see your weight history.") }
        } else if m.isToday {
            todayHero
        } else {
            LogCard("Weight that day") { pastHero }
        }
    }

    #if os(macOS)
    @Environment(\.colorScheme) private var colorScheme
    #endif
    @State private var showsDetails = false

    // MARK: Today

    @ViewBuilder private var todayHero: some View {
        if let cur = m.points.last, let j = m.journey {
            let lost = j.startLb - cur.lb
            VStack(alignment: .leading, spacing: 14) {
                #if os(macOS)
                HStack(alignment: .firstTextBaseline) {
                    Text("Weight").font(.logCardTitle).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Text(LogTime.weekdayDate(cur.at)).font(.subheadline).foregroundStyle(LogColor.ink2)
                }
                HStack(alignment: .top, spacing: 16) {
                    desktopValue("Last weigh-in", lb: cur.lb)
                    Spacer()
                    desktopValue("Smoothed trend", lb: cur.trend)
                }
                HStack {
                    Text("\(Fmt.signed(-lost)) lb since your first weigh-in")
                    Spacer()
                    if let goal = j.goalLb { Text("Goal \(Fmt.mg(goal)) lb") }
                }
                .font(.subheadline).foregroundStyle(LogColor.ink2)
                Divider()
                WeightRangeCard(points: m.points, goal: j.goalLb, losing: losing(j), now: m.now)
                if let pace = m.pace {
                    HStack {
                        Text("Four-week pace")
                        Spacer()
                        Text("\(Fmt.signed(pace.weekly)) lb per week").bold().monospacedDigit()
                    }
                    .font(.subheadline)
                }
                Divider()
                #else
                currentHeader(cur: cur, j: j, lost: lost)
                #endif
                DisclosureGroup("Weight details", isExpanded: $showsDetails) {
                    VStack(alignment: .leading, spacing: 14) {
                        if let goal = j.goalLb, losing(j), j.startLb - goal > 0 {
                            let total = j.startLb - goal
                            let share = max(0, min(1, lost / total))
                            CourseBar(share: share, label: "\(Fmt.num(max(0, lost), 1)) of \(Fmt.num(total, 1)) pounds to goal",
                                      start: Fmt.num(j.startLb, 1),
                                      middle: "\(Fmt.num(max(0, lost), 1)) of \(Fmt.num(total, 1)) lb, \(Int((share * 100).rounded()))%",
                                      goal: Fmt.num(goal, 0))
                        }
                        tiles(cur: cur, j: j, lost: lost)
                        if let pace = paceText(cur: cur, goal: j.goalLb) {
                            Text(pace).font(.subheadline).foregroundStyle(LogColor.ink2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        #if !os(macOS)
                        WeightRangeCard(points: m.points, goal: j.goalLb, losing: losing(j), now: m.now)
                        #endif
                    }
                }
                .font(.subheadline.weight(.semibold))
                .tint(LogColor.link)
                .accessibilityIdentifier("today.weight.details")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(LogMetric.cardPad)
            .background(LogColor.surface, in: RoundedRectangle(cornerRadius: LogMetric.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: LogMetric.cardRadius, style: .continuous)
                    .strokeBorder(LogColor.cardBorder.opacity(0.75), lineWidth: 1)
            )
            #if os(macOS)
            .shadow(
                color: Color.black.opacity(colorScheme == .dark ? 0.22 : 0.045),
                radius: colorScheme == .dark ? 8 : 6,
                x: 0,
                y: 2
            )
            #endif
            .id("progress")
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Weight journey")
        }
    }

    #if os(macOS)
    private func desktopValue(_ label: String, lb: Double) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.subheadline).foregroundStyle(LogColor.ink2)
            Text("\(Fmt.num(lb, 1)) lb").font(.title2.bold().monospacedDigit())
        }
        .accessibilityElement(children: .combine)
    }
    #endif

    /// Losing is the good direction unless the goal sits above the start.
    private func losing(_ j: WeightJourney) -> Bool { (j.goalLb ?? (j.startLb - 1)) < j.startLb }

    private func currentHeader(cur: WeightPoint, j: WeightJourney, lost: Double) -> some View {
        let good = losing(j) ? lost > 0 : lost < 0
        let tone = abs(lost) < 0.05 ? LogColor.ink2 : good ? LogColor.goodInk : LogColor.critInk
        return VStack(spacing: 4) {
            Text("Last weigh-in").font(.footnote.weight(.medium)).foregroundStyle(LogColor.ink2)
            HeroNumber(value: Fmt.num(cur.lb, 1), muted: false)
            HStack(spacing: 4) {
                if abs(lost) >= 0.05 {
                    Image(systemName: lost > 0 ? "arrow.down" : "arrow.up").font(.footnote.weight(.bold))
                }
                Text("\(Fmt.num(abs(lost), 1)) lb").fontWeight(.semibold)
                Text("from \(Fmt.num(j.startLb, 1)) lb").foregroundStyle(LogColor.ink2)
            }
            .font(.subheadline)
            .foregroundStyle(tone)
            Text("Weighed \(LogTime.weekdayDate(cur.at)), \(LogTime.timeWithZone(cur.at))")
                .font(.caption).foregroundStyle(LogColor.ink2).padding(.top, 2)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }

    private func tiles(cur: WeightPoint, j: WeightJourney, lost: Double) -> some View {
        let fast = Analytics.lossRate(m.points)?.fast ?? false
        let pace = m.pace.map { rp in
            StatTile(label: "Pace", value: "\(Fmt.signed(rp.weekly)) lb", detail: "\(Fmt.num(abs(rp.weekly / cur.lb) * 100, 1))% a week",
                     detailColor: fast ? LogColor.warnInk : LogColor.ink2)
        } ?? StatTile(label: "Pace", value: "—", detail: "needs weigh-ins")
        let toGo: StatTile
        if let goal = j.goalLb {
            toGo = StatTile(label: "To goal", value: "\(Fmt.num(max(0, losing(j) ? cur.lb - goal : goal - cur.lb), 1)) lb",
                            detail: "goal \(Fmt.num(goal, 0)) lb")
        } else {
            toGo = StatTile(label: "To goal", value: "—", detail: "no goal set")
        }
        let third: StatTile
        if let h = m.d.profile?.heightIn, h > 0 {
            let bmi = 703 * cur.lb / (h * h)
            third = StatTile(label: "BMI", value: Fmt.num(bmi, 1), detail: bmi < 18.5 ? "under" : bmi < 25 ? "normal" : bmi < 30 ? "overweight" : "obese range")
        } else {
            third = StatTile(label: "Since start", value: "\(Fmt.signed(-lost)) lb", detail: "from \(Fmt.num(j.startLb, 0))")
        }
        return HStack(alignment: .top, spacing: 10) { pace; toGo; third }.fixedSize(horizontal: false, vertical: true)
    }

    private func paceText(cur: WeightPoint, goal: Double?) -> String? {
        guard let goal else { return nil }
        if cur.lb <= goal { return "You’re at or below your goal weight." }
        let weighIns: String
        if let rp = m.pace, rp.weekly < -0.1 {
            let weeks = (rp.fittedNow - goal) / -rp.weekly
            let eta = m.now.addingTimeInterval(weeks * 7 * 86400)
            weighIns = "At your pace over the last 4 weeks of weigh-ins, \(Fmt.num(goal, 0)) lb lands around \(TrendsCalc.dateYear(eta, now: m.now))."
        } else if m.pace != nil {
            weighIns = "Your last 4 weeks of weigh-ins are flat, so there’s no arrival date yet."
        } else {
            weighIns = "A few more weigh-ins over the next week will show your pace."
        }
        return [weighIns, caloriesText(goal)].compactMap { $0 }.joined(separator: "\n\n")
    }

    /// The same goal from the food side: the last week's average intake against maintenance.
    private func caloriesText(_ goal: Double) -> String? {
        guard let p = m.caloriePlan else { return nil }
        let maint = Fmt.num(p.maintenance, 0)
        guard let intake = p.intake else {
            return "Log food on \(CaloriePlan.minDays) of the last \(CaloriePlan.recentDays) days to see where your eating lands you."
        }
        let avg = "Your food over the last week averaged \(Fmt.num(intake, 0)) kcal a day"
        if let eta = p.intakeETA {
            return "\(avg), \(Fmt.num(p.maintenance - intake, 0)) under your \(maint) kcal maintenance. At that rate it lands around \(TrendsCalc.dateYear(eta, now: m.now))."
        }
        return "\(avg), about at or above your \(maint) kcal maintenance, so food alone won’t get you to \(Fmt.num(goal, 0)) lb."
    }

    // MARK: A past day

    @ViewBuilder private var pastHero: some View {
        let key = m.key
        let endOfDay = LogTime.noon(key).addingTimeInterval(12 * 3600)
        let onDay = m.points.filter { $0.day == key }
        let before = m.points.filter { $0.day < key }
        let trend = Analytics.trend(at: endOfDay, in: m.points)
        if onDay.isEmpty && trend == nil {
            EmptyNote("No weigh-ins yet by this day.")
        } else {
            let cur = onDay.last
            let shown = cur?.lb ?? trend ?? 0
            let prev = before.last
            let inJourney = LogTime.noon(key) >= LogTime.tirzStart && m.journey != nil
            let lost: Double? = inJourney ? (m.journey!.startLb - shown) : nil
            let total: Double? = inJourney ? m.journey!.goalLb.map { m.journey!.startLb - $0 } : nil
            let pct: Double? = (total != nil && total! > 0 && lost != nil) ? max(0, min(1, lost! / total!)) : nil
            VStack(alignment: .leading, spacing: 0) {
                HeroNumber(value: Fmt.num(shown, 1), muted: cur == nil)
                Text(metaLine(cur: cur, count: onDay.count))
                    .font(.subheadline).foregroundStyle(LogColor.ink2).padding(.top, 6)
                    .fixedSize(horizontal: false, vertical: true)
                Wrap {
                    if let cur, let prev {
                        TodayChip(text: "\(Fmt.signed(cur.lb - prev.lb)) lb vs \(LogTime.shortDate(prev.at))",
                                  tone: cur.lb < prev.lb ? .good : cur.lb > prev.lb ? .watch : .plain)
                    }
                    if cur != nil, let trend {
                        TodayChip(text: "Trend \(Fmt.num(trend, 1))")
                    }
                    if let lost {
                        TodayChip(text: "\(Fmt.signed(-lost)) lb since start", tone: lost > 0 ? .good : .plain)
                    }
                }
                .padding(.top, 12)
                if let pct, let lost, let total, let j = m.journey, let goal = j.goalLb {
                    CourseBar(share: pct, label: "\(Fmt.num(lost, 1)) of \(Fmt.num(total, 1)) pounds to goal by this day",
                              start: Fmt.num(j.startLb, 1), middle: "\(Int((pct * 100).rounded()))% by this day", goal: Fmt.num(goal, 0))
                        .padding(.top, 20)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Weight that day")
        }
    }

    private func metaLine(cur: WeightPoint?, count: Int) -> String {
        guard let cur else { return "No weigh-in this day. Showing the smoothed trend." }
        return "Weighed \(LogTime.timeWithZone(cur.at))\(count > 1 ? ", \(count) weigh-ins that day" : "")"
    }
}

/// "238.6 lb" in the hero's big rounded figures.
private struct HeroNumber: View {
    let value: String
    let muted: Bool
    #if os(macOS)
    private let size: CGFloat = 46
    #else
    @ScaledMetric(relativeTo: .largeTitle) private var size: CGFloat = 64
    #endif

    init(value: String, muted: Bool) {
        self.value = value
        self.muted = muted
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(value).font(.logNumber(min(size, 88), weight: .semibold)).tracking(-1.5)
                .foregroundStyle(muted ? LogColor.ink2 : LogColor.ink)
            Text("lb").font(.logNumber(min(size, 88) * 0.34, weight: .semibold)).foregroundStyle(LogColor.ink2)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.5)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}

private struct CourseBar: View {
    let share: Double
    let label: String
    let start: String
    let middle: String
    let goal: String

    var body: some View {
        VStack(spacing: 10) {
            GeometryReader { geo in
                let x = max(0, min(1, share)) * geo.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(LogColor.surface2).frame(height: 12)
                    Capsule().fill(LogColor.accent).frame(width: x, height: 12)
                    Circle()
                        .fill(LogColor.surface)
                        .overlay(Circle().strokeBorder(LogColor.accent, lineWidth: 5))
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(LogColor.surface).padding(-3))
                        .offset(x: min(max(0, x - 11), geo.size.width - 22))
                }
                .frame(height: 22)
            }
            .frame(height: 22)
            .accessibilityElement()
            .accessibilityLabel(label)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                end(start, "start")
                Text(middle).frame(maxWidth: .infinity).multilineTextAlignment(.center)
                end(goal, "goal")
            }
            .font(.footnote)
            .foregroundStyle(LogColor.ink2)
        }
    }

    private func end(_ value: String, _ word: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text(value).font(.logNumber(15, weight: .semibold)).foregroundStyle(LogColor.ink)
            Text(word)
        }
        .fixedSize()
    }
}

/// The one tile style on Today: label, value, detail, centered. `inset` inside a card.
struct StatTile: View {
    let label: String
    let value: String
    let detail: String
    var detailColor: Color = LogColor.ink2
    var inset = true

    var body: some View {
        VStack(spacing: 3) {
            Text(label).font(.caption.weight(.medium)).foregroundStyle(LogColor.ink2)
            Text(value).font(.logNumber(20, weight: .semibold)).foregroundStyle(LogColor.ink)
                .lineLimit(1).minimumScaleFactor(0.6)
                .fixedSize(horizontal: false, vertical: true)
            Text(detail).font(.caption2).foregroundStyle(detailColor)
                .multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.8)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.vertical, 14)
        .padding(.horizontal, 8)
        .background(inset ? LogColor.surface2 : LogColor.surface, in: RoundedRectangle(cornerRadius: LogMetric.innerRadius + 4, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}
