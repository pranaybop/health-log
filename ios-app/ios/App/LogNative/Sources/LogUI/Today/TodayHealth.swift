import SwiftUI
import LogCore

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
