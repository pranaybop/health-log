import SwiftUI
import LogCore

// MARK: Macros and meals

/// The daily and quick-entry buttons use the same route as the Mac menu and toolbar.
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
            .mealLoggingFallback(mode: mode, using: openURL, isPresented: $unavailable) { showSheet = true }
        }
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
        let fiber = meal.fiberG.map { "\(Fmt.mg($0)) g fiber" } ?? (flagMissingFiber ? "Fiber missing" : "")
        let sub = [MLFmt.cap(meal.mealType ?? ""), meal.eatenDate.map(LogTime.timeWithZone) ?? "", meal.quantity ?? "", fiber]
            .filter { !$0.isEmpty }.joined(separator: " · ")
        return HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 1) {
                Text(meal.item ?? "—").font(.body.weight(.medium)).foregroundStyle(LogColor.ink)
                Text(sub).font(.footnote).foregroundStyle(LogColor.ink2)
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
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
