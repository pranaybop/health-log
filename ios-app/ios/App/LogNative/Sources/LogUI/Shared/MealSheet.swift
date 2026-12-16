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
    @State private var items: [MealItem] = []
    @State private var fiberEdits: [UUID: String] = [:]
    @State private var mealType: String?
    @State private var eatenAt = Date()
    @State private var usedAI = false
    @State private var busy = false
    @State private var message: String?
    @State private var config: MealAIConfig?
    @FocusState private var describing: Bool

    private static let types = ["breakfast", "lunch", "dinner", "snack"]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("What did you eat?", text: $text, axis: .vertical)
                        .lineLimit(2...6)
                        .focused($describing)
                    if let config {
                        Button(action: estimate) {
                            Label(busy ? "Estimating…" : "Estimate with \(config.provider.name)", systemImage: "sparkles")
                        }
                        .disabled(busy || text.trimmingCharacters(in: .whitespaces).isEmpty)
                    } else {
                        Text("Add an AI key in Account to estimate meals from a description. You can still add items by hand.")
                            .font(.footnote).foregroundStyle(LogColor.ink2)
                    }
                } footer: {
                    if config != nil { Text("The description goes to \(config!.provider.name) with your key. Nothing is saved until you tap Save.") }
                }

                if !items.isEmpty {
                    Section("Items") {
                        ForEach($items) { $it in
                            let id = it.id
                            let initial = MLNum.plain(it.fiberG)
                            ItemRow(item: $it, fiber: Binding(
                                get: { fiberEdits[id] ?? initial },
                                set: { fiberEdits[id] = $0 }
                            ))
                        }
                        .onDelete { offsets in
                            for index in offsets { fiberEdits[items[index].id] = nil }
                            items.remove(atOffsets: offsets)
                        }
                    }
                    Section {
                        let fiber = FiberIntake(items: reviewedItems.map(\.fiberG))
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Total").font(.headline)
                            Text("\(Fmt.num(total(\.calories))) kcal · \(Fmt.num(total(\.proteinG))) g protein")
                            if let grams = fiber.grams {
                                Text("\(Fmt.mg(grams)) g fiber\(fiber.isPartial ? " · partial" : "")")
                            }
                        }
                        .font(.subheadline.monospacedDigit())
                    }
                }

                Section {
                    Button { items.append(MealItem(item: "")) } label: { Label("Add an item by hand", systemImage: "plus") }
                    Picker("Meal", selection: $mealType) {
                        Text("Not set").tag(String?.none)
                        ForEach(Self.types, id: \.self) { Text($0.capitalized).tag(String?.some($0)) }
                    }
                    DatePicker("Eaten", selection: $eatenAt, in: Date().addingTimeInterval(-6 * 86400)...Date())
                        .environment(\.timeZone, LogTime.zone)
                }

                if let message {
                    Section { Text(message).foregroundStyle(LogColor.critInk) }
                }
            }
            #if os(macOS)
            .formStyle(.grouped)
            .frame(minWidth: 480, minHeight: 500)
            #endif
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Log a meal")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save).disabled(busy || !canSave)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { MLKeyboard.dismiss() }
                }
            }
            .onAppear {
                config = MealAIConfig.load()
                describing = true
            }
        }
    }

    private func fiberText(_ item: MealItem) -> String {
        fiberEdits[item.id] ?? MLNum.plain(item.fiberG)
    }

    private var reviewedItems: [MealItem] {
        items.map { item in
            var edited = item
            let raw = fiberText(item)
            edited.fiberG = MLNum.validFiber(raw, max: 200) ? MLNum.double(raw).map { ($0 * 10).rounded() / 10 } : nil
            return edited
        }
    }

    private var canSave: Bool {
        !items.isEmpty && items.allSatisfy {
            !$0.item.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && MLNum.validFiber(fiberText($0), max: 200)
        }
    }

    private func total(_ key: KeyPath<MealItem, Double?>) -> Double {
        items.reduce(0) { $0 + ($1[keyPath: key] ?? 0) }
    }

    private func estimate() {
        guard !busy, let config else { return }
        busy = true
        message = nil
        describing = false
        Task {
            defer { busy = false }
            do {
                let e = try await MealAI.estimate(text, config: config)
                fiberEdits = [:]
                items = e.items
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
            let clean = reviewedItems.map { var i = $0; i.item = i.item.trimmingCharacters(in: .whitespaces); return i }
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

private struct ItemRow: View {
    @Binding var item: MealItem
    @Binding var fiber: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Food", text: $item.item).font(.headline)
            TextField("Amount", text: Binding(get: { item.quantity ?? "" }, set: { item.quantity = $0.isEmpty ? nil : $0 }))
                .font(.subheadline).foregroundStyle(LogColor.ink2)
            HStack(spacing: 10) {
                num("Calories", \.calories)
                num("Protein (g)", \.proteinG)
            }
            HStack(spacing: 10) {
                num("Carbs (g)", \.carbsG)
                num("Fat (g)", \.fatG)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Fiber (g)").font(.caption).foregroundStyle(LogColor.ink2)
                    TextField("—", text: $fiber)
                        .labelsHidden()
                        .keyboardType(.decimalPad)
                        .font(.subheadline.monospacedDigit())
                        .accessibilityLabel("Fiber in grams")
                        .accessibilityIdentifier("meal.item.fiber")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if !MLNum.validFiber(fiber, max: 200) {
                Text("Enter 0 to 200 g of fiber or leave it blank.")
                    .font(.footnote).foregroundStyle(LogColor.critInk)
            }
        }
        .padding(.vertical, 4)
    }

    private func num(_ label: String, _ key: WritableKeyPath<MealItem, Double?>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(LogColor.ink2)
            TextField("0", value: Binding(get: { item[keyPath: key] }, set: { item[keyPath: key] = $0 }),
                      format: .number.precision(.fractionLength(0...1)))
                .labelsHidden()
                .keyboardType(.decimalPad)
                .font(.subheadline.monospacedDigit())
                .accessibilityLabel(label)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
