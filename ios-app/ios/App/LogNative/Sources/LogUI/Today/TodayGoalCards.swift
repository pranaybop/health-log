import SwiftUI
import UIKit
import LogCore

// Goal-side cards on Today (GoalCoach): calorie and protein targets with a weekly check-in,
// holding at goal, this week's habits, the reminders offer, and the look back after a switch.

// MARK: Targets and the weekly check-in

/// Inside the Food card. With no calorie target: the target that reaches the goal. With one: a
/// weekly check-in, once per week until used or dismissed, that moves it at most 150 kcal.
/// Protein: 1.4 g per kg of goal weight, offered when there's no protein target or it's 15 g off.
struct TodayTargetCoach: View {
    let m: TodayModel
    let targets: TodayTargets
    let use: (_ calories: Int?, _ protein: Int?) async -> Bool
    @AppStorage("log.weeklyCheckin.done") private var doneWeek = ""
    @State private var busy = false

    var body: some View {
        if let plan = m.caloriePlan {
            let protein = GoalCoach.proteinTarget(goalLb: plan.goalLb)
            let proteinOff = targets.protein.map { abs($0 - protein) > 15 } ?? true
            if targets.calories == nil {
                box(firstText(plan, protein: proteinOff ? protein : nil),
                    calories: Int(plan.suggested), protein: proteinOff ? Int(protein) : nil, done: nil)
            } else if let c = GoalCoach.weeklyCheckin(m.d, points: m.points, currentTarget: targets.calories, now: m.now),
                      doneWeek != c.week {
                let moves = abs(c.target - (c.currentTarget ?? c.target)) >= 25
                box(weeklyText(c, protein: proteinOff ? protein : nil),
                    calories: moves ? Int(c.target) : nil, protein: proteinOff ? Int(protein) : nil,
                    done: c.week)
            } else if targets.protein == nil {
                box("Protein: about \(Fmt.num(protein, 0)) g a day, 1.4 g per kg of your \(Fmt.num(plan.goalLb, 0)) lb goal, helps keep muscle while you lose.",
                    calories: nil, protein: Int(protein), done: nil)
            }
        }
    }

    private func box(_ text: String, calories: Int?, protein: Int?, done week: String?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(text).font(.subheadline).foregroundStyle(LogColor.ink)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                if calories != nil || protein != nil {
                    Button(busy ? "Saving…" : useTitle(calories, protein)) {
                        busy = true
                        Task {
                            let ok = await use(calories, protein)
                            if ok, let week { doneWeek = week }
                            busy = false
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(LogColor.accent)
                    .disabled(busy)
                }
                if let week {
                    Button(calories == nil && protein == nil ? "Got it" : "Keep mine") { doneWeek = week }
                        .buttonStyle(.bordered)
                        .tint(LogColor.ink2)
                }
            }
            .font(.subheadline.weight(.semibold))
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LogColor.accentSoft, in: RoundedRectangle(cornerRadius: LogMetric.innerRadius, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("today.targetCoach")
    }

    private func useTitle(_ calories: Int?, _ protein: Int?) -> String {
        switch (calories, protein) {
        case let (c?, p?): return "Use \(Fmt.num(Double(c), 0)) kcal and \(p) g"
        case let (c?, nil): return "Use \(Fmt.num(Double(c), 0)) kcal"
        case let (nil, p?): return "Use \(p) g protein"
        default: return "Use"
        }
    }

    private func firstText(_ plan: CaloriePlan, protein: Double?) -> String {
        let goal = Fmt.num(plan.goalLb, 0)
        let kcal = Fmt.num(plan.suggested, 0)
        var s: String
        if plan.atGoal {
            s = "You’re at your \(goal) lb goal. About \(kcal) kcal a day holds it (your estimated maintenance)."
        } else {
            let when = plan.suggestedETA.map { ", reaching \(goal) lb around \(TrendsCalc.dateYear($0, now: m.now))" } ?? ""
            s = "To reach \(goal) lb: about \(kcal) kcal a day, \(Fmt.num(plan.maintenance - plan.suggested, 0)) under your \(Fmt.num(plan.maintenance, 0)) kcal maintenance. That’s about \(Fmt.num(-plan.suggestedWeekly, 1)) lb a week\(when)."
        }
        if let protein { s += " Protein: about \(Fmt.num(protein, 0)) g a day (1.4 g per kg of goal weight) to keep muscle." }
        return s
    }

    private func weeklyText(_ c: GoalCoach.WeeklyCheckin, protein: Double?) -> String {
        var bits: [String] = ["Weekly check-in, week of \(LogTime.shortDate(key: c.week)):"]
        if let i = c.intake {
            bits.append("you averaged \(Fmt.num(i, 0)) kcal on \(MLFmt.count(c.loggedDays, "logged day"))")
        } else {
            bits.append("only \(MLFmt.count(c.loggedDays, "day")) of food logged")
        }
        if let s = c.scaleWeekly { bits[bits.count - 1] += " and the scale trend moved \(Fmt.signed(s)) lb." } else { bits[bits.count - 1] += "." }
        let cur = c.currentTarget ?? c.target
        if abs(c.target - cur) >= 25 {
            bits.append("Maintenance is about \(Fmt.num(c.maintenance, 0)) kcal, so the new target is \(Fmt.num(c.target, 0)) (was \(Fmt.num(cur, 0)); it moves at most \(Int(GoalCoach.maxStep)) a week).")
        } else {
            bits.append("Maintenance is about \(Fmt.num(c.maintenance, 0)) kcal, and your \(Fmt.num(cur, 0)) kcal target still fits.")
        }
        if c.disagree, let s = c.scaleWeekly, let f = c.foodWeekly {
            bits.append(s < f
                ? "The scale dropped \(Fmt.num(f - s, 1)) lb more than your logged food explains, so some meals may be missing from the log."
                : "The scale dropped \(Fmt.num(s - f, 1)) lb less than your logged food explains, so portions may be bigger than logged.")
        }
        if let protein { bits.append("Protein: about \(Fmt.num(protein, 0)) g a day.") }
        return bits.joined(separator: " ")
    }
}

// MARK: Holding at goal

struct TodayMaintenanceCard: View {
    let hold: GoalCoach.Maintenance

    var body: some View {
        let band = Fmt.num(hold.band, 0)
        let goal = Fmt.num(hold.goalLb, 0)
        LogCard("Holding at goal") {
            Text(hold.inBand ? "In range" : hold.offset > 0 ? "Above range" : "Below range")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(hold.inBand ? LogColor.goodInk : LogColor.warnInk)
                .padding(.horizontal, 10).padding(.vertical, 3)
                .background(hold.inBand ? LogColor.goodSoft : LogColor.warnSoft, in: Capsule())
        } content: {
            Text(text(band: band, goal: goal)).font(.subheadline).foregroundStyle(LogColor.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityIdentifier("today.maintenance")
    }

    private func text(band: String, goal: String) -> String {
        let trend = Fmt.num(hold.trendLb, 1)
        if hold.inBand {
            return "Your trend is \(trend) lb, inside \(goal) ± \(band) lb. Eat around maintenance, and plan any dose changes in Meds › Dose plan."
        }
        let off = Fmt.num(abs(hold.offset) - hold.band, 1)
        return hold.offset > 0
            ? "Your trend is \(trend) lb, \(off) lb above \(goal) ± \(band) lb. Ease back toward the calorie target to settle into range."
            : "Your trend is \(trend) lb, \(off) lb below \(goal) ± \(band) lb. Eat a bit more, or set a lower goal."
    }
}

// MARK: This week's habits

struct TodayHabitsCard: View {
    let m: TodayModel

    var body: some View {
        let h = GoalCoach.habits(m.d, now: m.now)
        LogCard("This week") {
            HStack(alignment: .top, spacing: 10) {
                StatTile(label: "Strength", value: "\(h.strength) of \(GoalCoach.Habits.strengthGoal)", detail: "sessions",
                         detailColor: h.strength >= GoalCoach.Habits.strengthGoal ? LogColor.goodInk : LogColor.ink2)
                StatTile(label: "Water today", value: h.waterOz.map { "\(Fmt.num($0, 0)) oz" } ?? "—",
                         detail: h.waterOz == nil ? "not synced" : "from Health")
                StatTile(label: "Fiber today", value: h.fiberG.map { "\(Fmt.num($0, 0)) g" } ?? "—",
                         detail: "of \(Fmt.num(GoalCoach.Habits.fiberGoal, 0)) g",
                         detailColor: (h.fiberG ?? 0) >= GoalCoach.Habits.fiberGoal ? LogColor.goodInk : LogColor.ink2)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("This week's habits")
    }
}

// MARK: Reminders offer

/// Once, until turned on or dismissed: the check-in and weigh-in reminders are off by default.
struct TodayRemindersPrompt: View {
    @State private var model = ReminderModel.shared
    @AppStorage("log.remindersPrompt.dismissed") private var dismissed = false
    @State private var busy = false

    static var hidden: Bool { TodayDebug.flag("-uiTest") }

    var body: some View {
        if !dismissed && !Self.hidden && !model.settings.checkin && !model.settings.weighIn {
            LogCard("Reminders") {
                Text("A nudge for the evening check-in (\(ReminderSettings.clock(model.settings.checkinHour, model.settings.checkinMinute))) and the morning weigh-in (\(ReminderSettings.clock(model.settings.weighHour, model.settings.weighMinute))). Change the times in Log › Reminders.")
                    .font(.subheadline).foregroundStyle(LogColor.ink).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Button(busy ? "Turning on…" : "Turn on") {
                        busy = true
                        Task {
                            await model.setCheckin(true)
                            await model.setWeigh(true)
                            busy = false
                            if model.settings.checkin && model.settings.weighIn { dismissed = true }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(LogColor.accent)
                    .disabled(busy)
                    Button("Not now") { dismissed = true }
                        .buttonStyle(.bordered)
                        .tint(LogColor.ink2)
                }
                .font(.subheadline.weight(.semibold))
                if model.allowed == false {
                    Text("Notifications are off for Log. Turn them on in iOS Settings to use these.")
                        .font(.footnote).foregroundStyle(LogColor.ink2).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("today.remindersDenied")
                    Button("Open Settings") { openSettings() }
                        .buttonStyle(.bordered)
                        .tint(LogColor.ink2)
                        .font(.subheadline.weight(.semibold))
                }
            }
            .accessibilityIdentifier("today.remindersPrompt")
            .task { await model.refreshAuthorization() }
        }
    }

    private func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}

// MARK: After a switch

struct TodaySwitchReview: View {
    let r: GoalCoach.SwitchReview

    var body: some View {
        LogCard("\(r.name), \(r.daysSince) days in") {
            Text("Since the switch on \(LogTime.weekdayDate(r.switchedOn)), against the same span before.")
                .font(.footnote).foregroundStyle(LogColor.ink2).fixedSize(horizontal: false, vertical: true)
            TodayProps(rows: [
                ("Food noise (check-ins)", pair(r.noiseBefore, r.noiseAfter, digits: 1, unit: "")),
                ("Side effects a week", pair(r.effectsBefore, r.effectsAfter, digits: 1, unit: "")),
                ("Weight trend a week", pair(r.paceBefore, r.paceAfter, digits: 1, unit: " lb", signed: true)),
            ])
        }
        .accessibilityIdentifier("today.switchReview")
    }

    private func pair(_ a: Double?, _ b: Double?, digits: Int, unit: String, signed: Bool = false) -> String {
        func f(_ v: Double?) -> String { v.map { (signed ? Fmt.signed($0, digits) : Fmt.num($0, digits)) + unit } ?? "—" }
        return "\(f(a)) → \(f(b))"
    }
}
