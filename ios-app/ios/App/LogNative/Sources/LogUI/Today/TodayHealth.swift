import SwiftUI
import LogCore

// MARK: Macros and meals

/// The daily and quick-entry buttons use the same route as the Mac menu and toolbar.
struct LogMealButton: View {
    @Environment(\.openURL) private var openURL
    @Environment(LogStore.self) private var store
    @State private var unavailable = false
    @State private var showSheet = false
    var body: some View {
        let mode = store.mealLoggingMode
        Button(action: logMeal) { LogActionLabel(title: "Log meal", primary: true) }
            .buttonStyle(.plain)
            .accessibilityIdentifier("quick.meal")
            .accessibilityHint(mode == "app" ? "Enter a meal" : mode == "mfp" ? "Opens MyFitnessPal" : "Opens Log in OpenBot")
            .sheet(isPresented: $showSheet) { MealSheet().environment(store) }
            .mealLoggingFallback(mode: mode, using: openURL, isPresented: $unavailable) { showSheet = true }
    }

    private func logMeal() {
        MealLogAction.open(store.mealLoggingMode, using: openURL) { action in
            guard !store.isLocked, !store.needsOnboarding else { return }
            switch action {
            case .manual: showSheet = true
            case .unavailable: unavailable = true
            }
        }
    }
}

/// Only ask the host for UI when the user chose this app or an external app couldn't open.
/// Let people decide whether to log manually or visit the App Store after a failed handoff.
public enum MealLogAction {
    case manual, unavailable

    @MainActor
    public static func open(_ mode: String, using openURL: OpenURLAction,
                            present: @escaping @MainActor (MealLogAction) -> Void) {
        let links: [URL]
        switch mode {
        case "bot": links = [LogBot.url].compactMap { $0 }
        case "mfp": links = ["mfp://", "myfitnesspal://"].compactMap { URL(string: $0) }
        default: present(.manual); return
        }
        @MainActor func attempt(_ index: Int) {
            guard index < links.count else { present(.unavailable); return }
            openURL(links[index]) { accepted in
                if !accepted { Task { @MainActor in attempt(index + 1) } }
            }
        }
        attempt(0)
    }
}

public extension View {
    func mealLoggingFallback(mode: String, using openURL: OpenURLAction, isPresented: Binding<Bool>,
                             manual: @escaping () -> Void) -> some View {
        alert(mode == "mfp" ? "Couldn’t open MyFitnessPal" : "Couldn’t open OpenBot",
              isPresented: isPresented) {
            Button("Log it here instead", action: manual)
            if mode == "mfp", let url = URL(string: "https://apps.apple.com/app/id341232718") {
                Button("View MyFitnessPal in the App Store") { openURL(url) }
            }
            Button("Cancel", role: .cancel) {}
        }
    }
}

struct TodayMeals: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let meals: [Meal]
    let past: Bool
    @Environment(LogStore.self) private var store
    @State private var editing: EditingMeal?
    @State private var byProtein = false
    @State private var collapsed: Set<String> = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct EditingMeal: Identifiable {
        let id: String
        let meal: Meal
    }
    /// The day's totals came from Apple Health (MyFitnessPal), which has no meal-by-meal list here.
    var fromHealth = false
    var flagMissingFiber = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Rectangle().fill(LogColor.hairline).frame(height: 1)
            if meals.isEmpty {
                EmptyNote(fromHealth
                          ? "Food for this day came from Apple Health. Meal-by-meal details stay in MyFitnessPal."
                          : past ? "No meals logged this day." : "No meals yet today.")
                    .padding(.top, 12)
            } else {
                mealOrder.padding(.top, 10)
                if meals.contains(where: { $0.proteinPer100 != nil }) {
                    Text("Greener bars mean more protein per 100 kcal.")
                        .font(.caption).foregroundStyle(LogColor.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, 6)
                }
                if byProtein {
                    rows(CalorieBreakdown.mostProtein(meals))
                } else {
                    ForEach(CalorieBreakdown.mealGroups(meals)) { group in
                        groupHeader(group)
                        if !collapsed.contains(group.id) { rows(group.foods) }
                    }
                }
            }
        }
        .sheet(item: $editing) { MealEditSheet(meal: $0.meal).environment(store) }
    }

    private var mealOrder: some View {
        let picker = Picker("Meal order", selection: $byProtein) {
            Text("By meal").tag(false)
            Text("Most protein").tag(true)
        }
        .labelsHidden()
        .accessibilityIdentifier("meals.order")
        return HStack {
            Text("Meals").font(.headline).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 6)
            if typeSize >= .xxLarge {
                picker.pickerStyle(.menu)
            } else {
                picker.pickerStyle(.segmented).frame(maxWidth: 232)
            }
        }
    }

    private func groupHeader(_ group: CalorieBreakdown.MealGroup) -> some View {
        let closed = collapsed.contains(group.id)
        let kcal = group.subtotal(\.calories)
        let protein = group.subtotal(\.proteinG)
        let energy = Fmt.num(kcal.value) + (kcal.partial ? "+ kcal" : " kcal")
        let grams = Fmt.mg(protein.value) + (protein.partial ? "+ g protein" : " g protein")
        let layout = typeSize >= .xxLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
        return Button {
            withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) {
                if closed { collapsed.remove(group.id) } else { collapsed.insert(group.id) }
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "chevron.right").font(.caption.weight(.bold))
                    .foregroundStyle(LogColor.link)
                    .rotationEffect(.degrees(closed ? 0 : 90))
                    .frame(width: 12)
                layout {
                    Text(group.label).font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text("\(energy) · \(grams)").font(.caption.weight(.medium).monospacedDigit())
                        .foregroundStyle(LogColor.ink2)
                }
            }
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(LogColor.surface2, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("meals.group.\(group.id)")
        .accessibilityLabel("\(group.label), \(MLFmt.count(group.foods.count, "item")), \(energy), \(grams)")
        .accessibilityValue(closed ? "Collapsed" : "Expanded")
        .accessibilityHint(closed ? "Show foods" : "Hide foods")
        .padding(.top, 4)
    }

    private func rows(_ meals: [Meal]) -> some View {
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

    private func row(_ meal: Meal) -> some View {
        let fiber = meal.fiberG.map { "\(Fmt.mg($0)) g fiber" } ?? (flagMissingFiber ? "Fiber missing" : "")
        let category = byProtein ? MLFmt.cap(CalorieBreakdown.slot(meal)) : ""
        let time = [category, meal.eatenDate.map(LogTime.timeWithZone) ?? ""]
            .filter { !$0.isEmpty }.joined(separator: " · ")
        let detail = [meal.quantity ?? "", "\(Fmt.num(meal.calories)) kcal", fiber]
            .filter { !$0.isEmpty }.joined(separator: " · ")
        let layout = typeSize >= .xxLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 10))
        return layout {
            VStack(alignment: .leading, spacing: 3) {
                Text(meal.item ?? "—").font(.body.weight(.medium))
                Text(detail).font(.footnote).foregroundStyle(LogColor.ink2)
                if !time.isEmpty {
                    Text(time).font(.caption).foregroundStyle(LogColor.ink2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: typeSize >= .xxLarge ? .leading : .trailing, spacing: 4) {
                Text(meal.proteinG.map { "\(Fmt.mg($0)) g protein" } ?? "Protein —")
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                if let density = meal.proteinPer100 {
                    proteinBar(density)
                    Text("\(Fmt.num(density, 1)) g/100 kcal")
                        .font(.caption.monospacedDigit()).foregroundStyle(LogColor.ink2)
                        .accessibilityLabel("\(Fmt.num(density, 1)) grams of protein per 100 calories")
                }
            }
            .fixedSize(horizontal: typeSize < .xxLarge, vertical: true)
        }
        .foregroundStyle(LogColor.ink)
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 10)
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
    }

    /// 4 kcal per gram makes 25 g per 100 kcal a full bar. Clamp rounding overshoots.
    private func proteinBar(_ density: Double) -> some View {
        let fraction = min(density / 25, 1)
        let tint = Color(hue: 0.60 - 0.25 * sqrt(fraction), saturation: 0.78, brightness: 0.80)
        return Capsule().fill(LogColor.hairline)
            .overlay(alignment: .leading) {
                Capsule().fill(LinearGradient(colors: [tint.opacity(0.65), tint],
                                              startPoint: .leading, endPoint: .trailing))
                    .frame(width: 90 * fraction)
            }
            .frame(width: 90, height: 6)
            .accessibilityHidden(true)
    }
}
