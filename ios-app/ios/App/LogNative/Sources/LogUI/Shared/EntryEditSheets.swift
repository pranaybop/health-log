import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
import LogCore

// Edit and delete sheets for weigh-ins and meals, plus compact delete lists for food thoughts,
// side effects, and measurements.

struct WeightEditSheet: View {
    let entry: WeightEntry

    @Environment(LogStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var weight: String
    @State private var measuredAt: Date
    @State private var notes: String
    @State private var busy = false
    @State private var message: MLMessage?
    @State private var confirmingDelete = false

    init(entry: WeightEntry) {
        self.entry = entry
        _weight = State(initialValue: entry.weightLb.map { MLNum.plain($0) } ?? "")
        _measuredAt = State(initialValue: entry.measuredDate ?? Date())
        _notes = State(initialValue: entry.notes ?? "")
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: LogMetric.stack) {
                    LogCard("Weigh-in") {
                        VStack(alignment: .leading, spacing: 16) {
                            MLInput(label: "Weight (lb)", text: $weight, placeholder: MLWeighInCard.hint(lastWeight: entry.weightLb), keyboard: .decimalPad, big: true)
                            MLField("Weighed") {
                                DatePicker("Weighed", selection: $measuredAt, in: ...Date(),
                                           displayedComponents: [.date, .hourAndMinute])
                                    .labelsHidden()
                                    .environment(\.timeZone, LogTime.zone)
                            }
                            MLInput(label: "Notes", text: $notes, maxLength: 2000)
                        }
                    }
                    MLSaveButton(title: "Save changes", busy: busy, action: save)
                    MLMessageView(message: message)
                    Button(role: .destructive) { confirmingDelete = true } label: {
                        Label("Delete this weigh-in", systemImage: "trash")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.bordered)
                    .tint(LogColor.crit)
                    .disabled(busy)
                }
                .padding(.horizontal, LogMetric.gutter)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(LogColor.bg.ignoresSafeArea())
            .navigationTitle("Edit weigh-in")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Close") { dismiss() } }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { MLKeyboard.dismiss() }
                }
            }
            .confirmationDialog("Delete this weigh-in?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive, action: delete)
            } message: {
                Text("It is removed from your log. This cannot be undone.")
            }
        }
        .presentationDetents([.large])
    }

    private func save() {
        guard !busy, let id = entry.id else { return }
        let w = MLNum.text(weight)
        guard !w.isEmpty else {
            withAnimation { message = MLMessage(ok: false, text: "Enter a weight.") }
            return
        }
        let payload: [String: Any] = [
            "id": id,
            "weight_lb": w,
            "measured_at": MLTime.iso(min(measuredAt, Date())),
            "notes": notes.trimmingCharacters(in: .whitespacesAndNewlines),
        ]
        busy = true
        message = nil
        Task {
            let m = await MLWrite.send(store, "weight_update", payload, success: "Weigh-in updated.")
            busy = false
            if m.ok { dismiss() } else { withAnimation { message = m } }
        }
    }

    private func delete() {
        guard !busy, let id = entry.id else { return }
        busy = true
        message = nil
        Task {
            let m = await MLWrite.send(store, "weight_delete", ["id": id], success: "Weigh-in deleted.")
            busy = false
            if m.ok { dismiss() } else { withAnimation { message = m } }
        }
    }
}

struct MealEditSheet: View {
    let meal: Meal

    @Environment(LogStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var item: String
    @State private var quantity: String
    @State private var mealType: String
    @State private var calories: String
    @State private var protein: String
    @State private var carbs: String
    @State private var fat: String
    @State private var fiber: String
    @State private var eatenAt: Date
    @State private var notes: String
    @State private var busy = false
    @State private var message: MLMessage?
    @State private var confirmingDelete = false

    private static let types = ["", "breakfast", "lunch", "dinner", "snack"]

    init(meal: Meal) {
        self.meal = meal
        _item = State(initialValue: meal.item ?? "")
        _quantity = State(initialValue: meal.quantity ?? "")
        _mealType = State(initialValue: meal.mealType ?? "")
        _calories = State(initialValue: meal.calories.map { MLNum.plain($0) } ?? "")
        _protein = State(initialValue: meal.proteinG.map { MLNum.plain($0) } ?? "")
        _carbs = State(initialValue: meal.carbsG.map { MLNum.plain($0) } ?? "")
        _fat = State(initialValue: meal.fatG.map { MLNum.plain($0) } ?? "")
        _fiber = State(initialValue: meal.fiberG.map { MLNum.plain($0) } ?? "")
        _eatenAt = State(initialValue: meal.eatenDate ?? Date())
        _notes = State(initialValue: meal.notes ?? "")
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: LogMetric.stack) {
                    LogCard("Meal") {
                        VStack(alignment: .leading, spacing: 16) {
                            MLInput(label: "Food", text: $item, maxLength: 200)
                            MLInput(label: "Amount (optional)", text: $quantity, maxLength: 100)
                            MLField("Meal type") {
                                Picker("Meal type", selection: $mealType) {
                                    Text("Not set").tag("")
                                    ForEach(Self.types.dropFirst(), id: \.self) { t in Text(t.capitalized).tag(t) }
                                }
                                .pickerStyle(.segmented)
                            }
                            HStack(alignment: .top, spacing: 12) {
                                MLInput(label: "Calories", text: $calories, keyboard: .decimalPad)
                                MLInput(label: "Protein (g)", text: $protein, keyboard: .decimalPad)
                            }
                            HStack(alignment: .top, spacing: 12) {
                                MLInput(label: "Carbs (g)", text: $carbs, keyboard: .decimalPad)
                                MLInput(label: "Fat (g)", text: $fat, keyboard: .decimalPad)
                                MLInput(label: "Fiber (g)", text: $fiber, keyboard: .decimalPad)
                            }
                            MLField("Eaten") {
                                DatePicker("Eaten", selection: $eatenAt, in: ...Date(),
                                           displayedComponents: [.date, .hourAndMinute])
                                    .labelsHidden()
                                    .environment(\.timeZone, LogTime.zone)
                            }
                            MLInput(label: "Notes", text: $notes, maxLength: 2000)
                        }
                    }
                    MLSaveButton(title: "Save changes", busy: busy, action: save)
                    MLMessageView(message: message)
                    Button(role: .destructive) { confirmingDelete = true } label: {
                        Label("Delete this meal", systemImage: "trash")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.bordered)
                    .tint(LogColor.crit)
                    .disabled(busy)
                }
                .padding(.horizontal, LogMetric.gutter)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(LogColor.bg.ignoresSafeArea())
            .navigationTitle("Edit meal")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Close") { dismiss() } }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { MLKeyboard.dismiss() }
                }
            }
            .confirmationDialog("Delete this meal?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive, action: delete)
            } message: {
                Text("It is removed from your log. This cannot be undone.")
            }
        }
        .presentationDetents([.large])
    }

    private func save() {
        guard !busy, let id = meal.id else { return }
        let name = item.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            withAnimation { message = MLMessage(ok: false, text: "Enter a food name.") }
            return
        }
        guard MLNum.validFiber(fiber, max: 150) else {
            message = MLMessage(ok: false, text: "Enter 0 to 150 g of fiber or leave it blank.")
            return
        }
        var payload: [String: Any] = [
            "id": id,
            "item": name,
            "eaten_at": MLTime.iso(min(eatenAt, Date())),
            "quantity": quantity.trimmingCharacters(in: .whitespacesAndNewlines),
            "meal_type": mealType,
            "notes": notes.trimmingCharacters(in: .whitespacesAndNewlines),
        ]
        for (k, raw) in [("calories", calories), ("protein_g", protein), ("carbs_g", carbs), ("fat_g", fat), ("fiber_g", fiber)] {
            payload[k] = MLNum.text(raw)
        }
        busy = true
        message = nil
        Task {
            let m = await MLWrite.send(store, "meal_update", payload, success: "Meal updated.")
            busy = false
            if m.ok { dismiss() } else { withAnimation { message = m } }
        }
    }

    private func delete() {
        guard !busy, let id = meal.id else { return }
        busy = true
        message = nil
        Task {
            let m = await MLWrite.send(store, "meal_delete", ["id": id], success: "Meal deleted.")
            busy = false
            if m.ok { dismiss() } else { withAnimation { message = m } }
        }
    }
}

/// Compact removable row used for recent food thoughts, side effects, and measurements.
struct RemovableEntryRow: View {
    let title: String
    let subtitle: String?
    let busy: Bool
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.subheadline).foregroundStyle(LogColor.ink)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle).font(.caption).foregroundStyle(LogColor.ink2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(role: .destructive, action: onDelete) {
                Image(systemName: "trash")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(LogColor.critInk)
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(busy)
            .accessibilityLabel("Delete \(title)")
        }
        .padding(.vertical, 6)
    }
}
