import SwiftUI
import LogCore

struct TodayTargets: Equatable {
    var calories: Double?
    var protein: Double?
    var isEmpty: Bool { calories == nil && protein == nil }

    static func current(_ d: Dashboard) -> TodayTargets {
        let goals = Analytics.targets(d)
        return TodayTargets(calories: goals.calories, protein: goals.protein)
    }
}

struct TodayFoodCard: View {
    let m: TodayModel
    @Binding var editing: Bool
    @Binding var message: MLMessage?
    let save: (_ calories: Int?, _ protein: Int?) async -> Bool

    var showMeals: () -> Void = {}
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let t = m.targets
        let cal = m.totals?.calories
        let pro = m.totals?.proteinG
        let fiber = FiberIntake(items: m.meals.map(\.fiberG), totals: m.totals)
        if !m.isToday && m.totals == nil {
            LogCard("Nutrition") { EmptyNote("No food logged this day.") }
        } else {
            LogCard("Nutrition") {
                if m.isToday {
                    TodayLink(editing ? "Close" : (t.isEmpty ? "Set targets" : "Edit targets")) {
                        withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) {
                            editing.toggle()
                            message = nil
                        }
                    }
                }
            } content: {
                VStack(alignment: .leading, spacing: 10) {
                    Button(action: showMeals) {
                        FoodStat(label: "Calories", color: LogColor.s1, value: cal, target: t.calories, unit: "kcal",
                                 status: Self.status(kind: "calories", value: cal, target: t.calories, unit: "kcal", past: !m.isToday))
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Jump to meals")
                    FoodStat(label: "Protein", color: LogColor.s2, value: pro, target: t.protein, unit: "g",
                             status: Self.status(kind: "protein", value: pro, target: t.protein, unit: "g", past: !m.isToday))
                    FoodStat(label: "Fiber", color: LogColor.macroFiber, value: fiber.grams,
                             target: GoalCoach.Habits.fiberGoal, unit: "g",
                             status: fiberStatus(fiber), partial: fiber.isPartial)
                        .accessibilityIdentifier("today.food.fiber")
                    if let totals = m.totals, totals.carbsG != nil || totals.fatG != nil {
                        Text("Carbs \(Fmt.num(totals.carbsG)) g   ·   Fat \(Fmt.num(totals.fatG)) g")
                            .font(.subheadline.monospacedDigit()).foregroundStyle(LogColor.ink2)
                    }
                }
                if editing && m.isToday {
                    TargetsEditor(targets: t, save: save, cancel: { editing = false })
                }
                if let message {
                    Text(message.text).font(.subheadline.weight(.medium))
                        .foregroundStyle(message.ok ? LogColor.goodInk : LogColor.critInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                TodayMeals(meals: m.meals, past: !m.isToday, fromHealth: m.totals?.fromHealth == true,
                           flagMissingFiber: fiber.isPartial)
                    .id("meals")
                if let b = CalorieBreakdown.make(meals: m.meals, totals: m.totals) {
                    Rectangle().fill(LogColor.hairline).frame(height: 1)
                    DisclosureGroup("Calorie breakdown") {
                        CalorieBreakdownView(b: b, targetDensity: CalorieBreakdown.targetDensity(protein: t.protein, calories: t.calories))
                            .padding(.top, 8)
                    }
                    .tint(LogColor.link)
                }
                if m.isToday, let target = t.protein {
                    let streak = Analytics.proteinStreak(m.d, target: target, now: m.now).streak
                    if streak > 0 {
                        Text("\(MLFmt.count(streak, "day")) in a row at your protein target.")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(LogColor.goodInk)
                    }
                }
                if t.isEmpty && !editing && m.isToday {
                    TodayCaption("Set calorie and protein targets to track progress.")
                }
                if m.isToday && !editing {
                    TodayTargetCoach(m: m, targets: t) { c, p in
                        message = nil
                        return await save(c, p)
                    }
                }
            }
        }
    }

    private func fiberStatus(_ fiber: FiberIntake) -> String {
        guard let grams = fiber.grams else { return "Not logged" }
        if fiber.isPartial { return "Partial total" }
        let left = GoalCoach.Habits.fiberGoal - grams
        if left <= 0 { return "Goal met" }
        return "\(Fmt.mg(left)) g \(m.isToday ? "to go" : "short")"
    }

    static func status(kind: String, value: Double?, target: Double?, unit: String, past: Bool) -> String {
        guard let value, let target, target > 0 else { return "" }
        let diff = target - value
        if kind == "protein" {
            return diff > 0 ? "\(Fmt.num(diff, 0)) \(unit) \(past ? "short" : "to go")" : "Goal met"
        }
        return diff >= 0 ? "\(Fmt.num(diff, 0)) \(past ? "under" : "left")" : "\(Fmt.num(-diff, 0)) over"
    }
}

/// One scale per daily goal. A missing entry never paints a progress bar.
private struct FoodStat: View {
    let label: String
    let color: Color
    let value: Double?
    let target: Double?
    let unit: String
    let status: String
    var partial = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    name
                    note
                    Spacer(minLength: 0)
                    amount
                }
                VStack(alignment: .leading, spacing: 3) {
                    name
                    amount
                    note
                }
            }
            if let value, let target, target > 0 {
                ShareBar(share: value / target, color: color, height: 6)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(spokenValue)
    }

    private var spokenValue: String {
        guard let value else { return "Not logged" }
        let goal = target.map { " of \(Fmt.mg($0))" } ?? ""
        let qualifier = partial ? "At least " : ""
        return "\(qualifier)\(Fmt.mg(value))\(goal) \(unit)" + (status.isEmpty ? "" : ", \(status)")
    }

    private var name: some View {
        HStack(spacing: 6) {
            Text(label).font(.subheadline.weight(.semibold)).foregroundStyle(LogColor.ink)
        }
    }

    private var amount: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(value.map { Fmt.mg($0) + (partial ? "+" : "") } ?? "—")
                .font(.subheadline.weight(.bold).monospacedDigit()).foregroundStyle(LogColor.ink)
            Text(target.map { " / \(Fmt.mg($0)) \(unit)" } ?? " \(unit)")
                .font(.subheadline.monospacedDigit()).foregroundStyle(LogColor.ink2)
        }
    }

    @ViewBuilder private var note: some View {
        if !status.isEmpty {
            Text(status).font(.footnote).foregroundStyle(LogColor.ink2)
        }
    }
}

private struct TargetsEditor: View {
    let targets: TodayTargets
    let save: (_ calories: Int?, _ protein: Int?) async -> Bool
    let cancel: () -> Void

    @State private var calories = ""
    @State private var protein = ""
    @State private var error: String?
    @State private var busy = false
    @FocusState private var focus: Int?

    init(targets: TodayTargets, save: @escaping (_ calories: Int?, _ protein: Int?) async -> Bool, cancel: @escaping () -> Void) {
        self.targets = targets
        self.save = save
        self.cancel = cancel
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Rectangle().fill(LogColor.hairline).frame(height: 1).padding(.bottom, 4)
            HStack(alignment: .top, spacing: 12) {
                field("Calories (kcal)", text: $calories, prompt: "e.g. 2200", tag: 0)
                field("Protein (g)", text: $protein, prompt: "e.g. 150", tag: 1)
            }
            TodayCaption("Leave a box empty to keep its target. Fiber uses a fixed \(Fmt.mg(GoalCoach.Habits.fiberGoal)) g goal.")
            if let error {
                Text(error).font(.subheadline.weight(.medium)).foregroundStyle(LogColor.critInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                Button { submit() } label: {
                    Text(busy ? "Saving…" : "Save targets")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .tint(LogColor.accent)
                .disabled(busy)
                Button {
                    withAnimation(.snappy(duration: 0.25)) { cancel() }
                } label: {
                    Text("Cancel")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .tint(LogColor.ink2)
            }
        }
        .padding(.top, 4)
        .onAppear {
            calories = targets.calories.map { Fmt.mg($0).replacingOccurrences(of: ",", with: "") } ?? ""
            protein = targets.protein.map { Fmt.mg($0).replacingOccurrences(of: ",", with: "") } ?? ""
        }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { focus = nil }
            }
        }
    }

    private func field(_ label: String, text: Binding<String>, prompt: String, tag: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.subheadline.weight(.medium)).foregroundStyle(LogColor.ink2)
            TextField(prompt, text: text)
                .keyboardType(.numberPad)
                .font(.logNumber(20, weight: .semibold))
                .focused($focus, equals: tag)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(LogColor.surface2, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .frame(maxWidth: .infinity)
    }

    private func submit() {
        guard !busy else { return }
        let c = calories.trimmingCharacters(in: .whitespaces)
        let p = protein.trimmingCharacters(in: .whitespaces)
        if c.isEmpty && p.isEmpty { error = "Enter a calorie or protein target."; return }
        var cal: Int?
        var pro: Int?
        if !c.isEmpty {
            guard let v = Int(c), v >= 800, v <= 6000 else { error = "Calories should be a whole number from 800 to 6,000."; return }
            cal = v
        }
        if !p.isEmpty {
            guard let v = Int(p), v >= 20, v <= 400 else { error = "Protein should be a whole number from 20 to 400 g."; return }
            pro = v
        }
        error = nil
        focus = nil
        busy = true
        Task {
            _ = await save(cal, pro)
            busy = false
        }
    }
}
