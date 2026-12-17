import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import LogCore

/// "Log a meal" in the app: describe it, let your AI estimate it (optional), check every number,
/// then save. Items can also be typed in by hand.
struct MealSheet: View {
    @Environment(LogStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var items: [MealDraft] = []
    @State private var started = false
    @State private var confirmReplacement = false
    @State private var confirmDiscard = false
    @FocusState private var focusedFood: UUID?
    @State private var mealType: String?
    @State private var eatenAt = Date()
    @State private var usedAI = false
    @State private var busy = false
    @State private var estimating = false
    @State private var message: String?
    @State private var config: MealAIConfig?
    @FocusState private var describing: Bool

    private static let types = ["breakfast", "lunch", "dinner", "snack"]

    var body: some View {
        NavigationStack {
            Form {
                if let config {
                    Section {
                        TextField("What did you eat?", text: $text, axis: .vertical)
                            .lineLimit(2...6)
                            .focused($describing)
                        Button {
                            if items.contains(where: { !$0.isBlank }) { confirmReplacement = true }
                            else { estimate() }
                        } label: {
                            Label(estimating ? "Estimating…" : "Estimate with \(config.provider.name)", systemImage: "sparkles")
                        }
                        .disabled(busy || text.trimmingCharacters(in: .whitespaces).isEmpty)
                        .confirmationDialog("Replace the current items and your edits?", isPresented: $confirmReplacement,
                                            titleVisibility: .visible) {
                            Button("Replace with estimate", action: estimate)
                            Button("Keep editing", role: .cancel) {}
                        }
                    } footer: {
                        Text("Your description goes to \(config.provider.name). Review the estimates before saving.")
                    }
                }

                if !items.isEmpty {
                    Section("Items") {
                        ForEach($items) { $it in
                            let id = it.id
                            ItemRow(item: $it, focus: $focusedFood, removable: config != nil || items.count > 1) {
                                items.removeAll { $0.id == id }
                            }
                        }
                    }
                    if canSave {
                        Section { totals }
                    }
                }

                Section {
                    if items.count < 30 {
                        Button(action: addItem) {
                            Label(items.isEmpty ? "Add an item by hand" : "Add another food", systemImage: "plus")
                        }
                        .disabled(!items.isEmpty && !canSave)
                    } else {
                        Text("A meal can include up to 30 foods.").font(.footnote)
                    }
                    Picker("Meal", selection: $mealType) {
                        Text("Automatic (\(Self.guessType(eatenAt)))").tag(String?.none)
                        ForEach(Self.types, id: \.self) { Text($0.capitalized).tag(String?.some($0)) }
                    }
                    DatePicker("Eaten", selection: $eatenAt, in: Date().addingTimeInterval(-6 * 86400)...Date())
                        .environment(\.timeZone, LogTime.zone)
                }

                if let message {
                    Section { Text(message).foregroundStyle(LogColor.critInk) }
                }
            }
            .disabled(busy)
            #if os(macOS)
            .formStyle(.grouped)
            .frame(minWidth: 480, minHeight: 500)
            #endif
            .scrollDismissesKeyboard(.interactively)
            .interactiveDismissDisabled(busy || hasChanges)
            .navigationTitle("Log a meal")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if hasChanges { confirmDiscard = true } else { dismiss() }
                    }
                    .disabled(busy)
                    .confirmationDialog("Discard this meal?", isPresented: $confirmDiscard, titleVisibility: .visible) {
                        Button("Discard meal", role: .destructive) { dismiss() }
                        Button("Keep editing", role: .cancel) {}
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(busy && !estimating ? "Saving…" : "Save", action: save).disabled(busy || !canSave)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { MLKeyboard.dismiss() }
                }
            }
            .onAppear {
                guard !started else { return }
                started = true
                config = store.isDemo ? nil : MealAIConfig.load()
                if config == nil { addItem() } else { describing = true }
            }
        }
    }

    private func addItem() {
        let draft = MealDraft(MealItem(item: ""))
        items.append(draft)
        focusedFood = draft.id
    }

    private var hasChanges: Bool {
        !text.isEmpty || items.contains(where: { !$0.isBlank })
    }

    private var canSave: Bool {
        !items.isEmpty && items.allSatisfy { $0.error == nil }
    }

    @ViewBuilder private var totals: some View {
        let rows = items.map(\.reviewed)
        let fiber = FiberIntake(items: rows.map(\.fiberG))
        let calories = rows.compactMap(\.calories)
        let protein = rows.compactMap(\.proteinG)
        if !calories.isEmpty || !protein.isEmpty || fiber.grams != nil {
            VStack(alignment: .leading, spacing: 4) {
                Text("Total").font(.headline)
                if !calories.isEmpty || !protein.isEmpty {
                    let kcal = calories.isEmpty ? "—" : Fmt.num(calories.reduce(0, +))
                    let grams = protein.isEmpty ? "—" : Fmt.num(protein.reduce(0, +))
                    Text("\(kcal) kcal · \(grams) g protein")
                }
                if let grams = fiber.grams {
                    Text("\(Fmt.mg(grams)) g fiber\(fiber.isPartial ? " · partial" : "")")
                }
            }
            .font(.subheadline.monospacedDigit())
        }
    }

    private func estimate() {
        guard !busy, let config else { return }
        busy = true
        estimating = true
        message = nil
        describing = false
        Task {
            defer { busy = false; estimating = false }
            do {
                let e = try await MealAI.estimate(text, config: config)
                guard !e.items.isEmpty else {
                    message = "No foods found. Add an item by hand or try another description."
                    return
                }
                items = e.items.map(MealDraft.init)
                if mealType == nil { mealType = e.mealType ?? Self.guessType(eatenAt) }
                usedAI = true
            } catch {
                message = (error as? LogError)?.message ?? "Couldn’t estimate that."
            }
        }
    }

    private func save() {
        guard !busy, canSave else { return }
        #if canImport(UIKit)
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        #elseif canImport(AppKit)
        NSApp.keyWindow?.makeFirstResponder(nil)
        #endif
        busy = true
        message = nil
        Task {
            defer { busy = false }
            await Task.yield()
            let clean = items.map(\.reviewed)
            do {
                let r = try await store.write("meal_log", MealAI.payload(clean, mealType: mealType ?? Self.guessType(eatenAt), eatenAt: eatenAt, usedAI: usedAI))
                if (r["ok"] as? Bool) == false {
                    message = SaveText.failure(code: (r["error"] as? String) ?? "write_failed", field: r["field"] as? String, action: "meal_log")
                } else {
                    dismiss()
                }
            } catch {
                message = SaveText.failure(error, action: "meal_log")
            }
        }
    }

    static func guessType(_ d: Date) -> String {
        switch LogTime.hour(d) {
        case 4..<11: return "breakfast"
        case 11..<15: return "lunch"
        case 17..<22: return "dinner"
        default: return "snack"
        }
    }
}

/// Keep raw input until review so invalid numbers never silently turn into blank values.
struct MealDraft: Identifiable {
    let id: UUID
    var name, quantity, calories, protein, carbs, fat, fiber: String

    init(_ item: MealItem) {
        id = item.id
        name = item.item
        quantity = item.quantity ?? ""
        calories = MLNum.plain(item.calories)
        protein = MLNum.plain(item.proteinG)
        carbs = MLNum.plain(item.carbsG)
        fat = MLNum.plain(item.fatG)
        fiber = MLNum.plain(item.fiberG)
    }

    var isBlank: Bool {
        [name, quantity, calories, protein, carbs, fat, fiber].allSatisfy { $0.isEmpty }
    }

    private var food: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var error: String? {
        if food.isEmpty { return "Enter a food name." }
        if food.utf16.count > 200 { return "Keep the food name to 200 characters." }
        if quantity.count > 100 { return "Keep the amount to 100 characters." }
        if !MLNum.validFiber(fiber, max: 200) { return "Enter 0 to 200 g of fiber or leave it blank." }
        for (label, raw, max) in [("Calories", calories, 5000), ("Protein", protein, 500),
                                  ("Carbs", carbs, 1000), ("Fat", fat, 500)] {
            if raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
            guard let value = MLNum.double(raw), (0...Double(max)).contains(value) else {
                return "\(label) must be between 0 and \(max) or left blank."
            }
        }
        return nil
    }

    var reviewed: MealItem {
        func amount(_ raw: String) -> Double? {
            MLNum.double(raw).map { ($0 * 10).rounded() / 10 }
        }
        return MealItem(item: food, quantity: quantity.isEmpty ? nil : quantity,
                        calories: amount(calories), proteinG: amount(protein), carbsG: amount(carbs),
                        fatG: amount(fat), fiberG: amount(fiber))
    }
}

private struct ItemRow: View {
    @Binding var item: MealDraft
    var focus: FocusState<UUID?>.Binding
    let removable: Bool
    let remove: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField("Food", text: $item.name)
                    .font(.headline)
                    .focused(focus, equals: item.id)
                    .accessibilityIdentifier("meal.item.name")
                if removable {
                    Button(action: remove) {
                        Image(systemName: "minus.circle")
                            .foregroundStyle(LogColor.critInk)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(item.name.isEmpty ? "Remove food" : "Remove \(item.name)")
                }
            }
            TextField("Amount (optional)", text: $item.quantity)
                .font(.subheadline).foregroundStyle(LogColor.ink2)
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                : AnyLayout(HStackLayout(alignment: .top, spacing: 10))
            layout {
                num("Calories", $item.calories)
                num("Protein (g)", $item.protein)
            }
            layout {
                num("Carbs (g)", $item.carbs)
                num("Fat (g)", $item.fat)
                num("Fiber (g)", $item.fiber)
                    .accessibilityIdentifier("meal.item.fiber")
            }
            if !item.isBlank, let error = item.error {
                Text(error).font(.footnote).foregroundStyle(LogColor.critInk)
            }
        }
        .padding(.vertical, 4)
    }

    private func num(_ label: String, _ text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(LogColor.ink2)
            TextField("—", text: text)
                .labelsHidden()
                .keyboardType(.decimalPad)
                .font(.subheadline.monospacedDigit())
                .accessibilityLabel(label)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
