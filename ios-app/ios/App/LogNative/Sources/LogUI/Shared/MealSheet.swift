import SwiftUI
import UIKit
import LogCore

/// "Log a meal" in the app: describe it, let your AI estimate it (optional), check every number,
/// then save. Items can also be typed in by hand.
struct MealSheet: View {
    @Environment(LogStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var draft = MealDraft()
    @State private var proposal: MealEstimate?
    @State private var confirmReplacement = false
    @State private var opened = false
    private let initialScan: Bool
    private let initialManual: Bool
    private let initialLibrary: Bool
    @State private var showLibrary = false
    @State private var openedScope: String?
    @State private var eatenAt = Date()
    @State private var saving = false
    @State private var busy = false
    @State private var message: String?
    @State private var config: MealAIConfig?
    @State private var scanning = false
    @State private var pendingBarcode: FoodBarcode.Code?
    @State private var barcodeRequest: BarcodeRequest?
    @State private var estimating = false
    @FocusState private var describing: Bool

    private static let types = BookmarkedMeal.types

    init(initialScan: Bool = false, initialManual: Bool = false, initialLibrary: Bool = false) {
        self.initialScan = initialScan
        self.initialManual = initialManual
        self.initialLibrary = initialLibrary
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("What did you eat?", text: $text, axis: .vertical)
                        .lineLimit(2...6)
                        .focused($describing)
                    if let config {
                        Button(action: estimate) {
                            Label(estimating ? "Estimating…" : "Estimate with \(config.provider.name)", systemImage: "sparkles")
                        }
                        .disabled(busy || proposal != nil || text.trimmingCharacters(in: .whitespaces).isEmpty)
                    } else {
                        Text("Add an AI key in Account to estimate meals from a description. You can still add items by hand.")
                            .font(.footnote).foregroundStyle(LogColor.ink2)
                    }
                } footer: {
                    if let config { Text("The description goes to \(config.provider.name) with your key. Nothing is saved until you tap Save.") }
                }

                if openedScope != nil {
                    Button { describing = false; showLibrary = true } label: {
                        Label(canSave ? "Save or reuse a meal" : "Saved meals, recipes and recent foods", systemImage: "books.vertical")
                    }
                    .disabled(busy || proposal != nil)
                    .accessibilityIdentifier("meal.openLibrary")
                }
                if let proposal { estimatePreview(proposal) }
                if draft.canUndo {
                    Button("Undo estimate", systemImage: "arrow.uturn.backward") { draft.undo() }
                }
                if !draft.items.isEmpty {
                    Section("Items") {
                        ForEach($draft.items) { $it in ItemRow(item: $it) }
                            .onDelete { draft.items.remove(atOffsets: $0) }
                    }
                    Section {
                        LabeledContent("Total") {
                            Text("\(Fmt.num(MealItem.total(.calories, in: draft.items))) cal · \(Fmt.num(MealItem.total(.protein, in: draft.items))) g protein")
                                .font(.subheadline.weight(.semibold))
                        }
                        if draft.items.contains(where: \.incomplete) {
                            Text("Incomplete nutrition. A dash means at least one item is missing that value.")
                                .font(.footnote).foregroundStyle(LogColor.ink2)
                        }
                        if draft.items.count > 30 {
                            Text("Save up to 30 items at a time.").foregroundStyle(LogColor.critInk)
                        }
                    }
                }

                Section {
                    if BarcodeScanSheet.isAvailable {
                        Button { describing = false; scanning = true } label: {
                            Label("Scan a barcode", systemImage: "barcode.viewfinder")
                        }
                        .disabled(busy || proposal != nil || draft.items.count >= 30)
                    }
                    Button { lookUp(nil) } label: { Label("Enter a barcode", systemImage: "barcode") }
                        .disabled(busy || proposal != nil || draft.items.count >= 30)
                        .accessibilityIdentifier("meal.barcodeNumber")
                    Button { draft.items.append(MealItem(item: "")) } label: { Label("Add an item by hand", systemImage: "plus") }
                    Picker("Meal", selection: $draft.mealType) {
                        Text("Not set").tag(String?.none)
                        ForEach(Self.types, id: \.self) { Text($0.capitalized).tag(String?.some($0)) }
                    }
                    DatePicker("Eaten", selection: $eatenAt, in: Date().addingTimeInterval(-6 * 86400)...Date())
                        .environment(\.timeZone, LogTime.zone)
                    LabeledContent("Counts toward", value: LogTime.weekdayDate(LogTime.noon(LogTime.foodDayKey(eatenAt))))
                } footer: {
                    Text("Scans check Open Food Facts using the product number. Compare the result with your package before saving.")
                }

                if let message {
                    Section { Text(message).foregroundStyle(LogColor.critInk) }
                }
            }
            .disabled(saving)
            .interactiveDismissDisabled(saving)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Log a meal")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save).disabled(busy || !canSave)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { MLKeyboard.dismiss() }
                }
            }
            .onAppear {
                guard !opened else { return }
                opened = true
                openedScope = store.diaryScope
                config = store.isDemo ? nil : MealAIConfig.load()
                if initialLibrary, openedScope != nil {
                    showLibrary = true
                } else if initialScan && BarcodeScanSheet.isAvailable {
                    scanning = true
                } else if initialManual || initialScan {
                    draft.items = [MealItem(item: "")]
                    if initialScan { message = "Scanning is unavailable. Add the item by hand." }
                } else {
                    describing = true
                }
            }
            .onChange(of: store.diaryScope) { _, scope in
                if scope != openedScope { dismiss() }
            }
            .sheet(isPresented: $showLibrary) {
                if let openedScope, store.diaryScope == openedScope {
                    MealLibraryView(scope: openedScope, current: librarySnapshot,
                                    remaining: draft.hasEmptyStarter ? 30 : max(0, 30 - draft.items.count)) { rows, type in
                        guard store.diaryScope == openedScope, !busy, proposal == nil else { return false }
                        return draft.addFromLibrary(rows, mealType: type)
                    }
                }
            }
            .fullScreenCover(isPresented: $scanning, onDismiss: {
                if let code = pendingBarcode {
                    pendingBarcode = nil
                    lookUp(code)
                }
            }) {
                BarcodeScanSheet { code in pendingBarcode = code }
            }
            .sheet(item: $barcodeRequest) { request in
                BarcodeSourcesView(request: request) { item in
                    guard store.diaryScope == request.scope, !busy, proposal == nil else { return }
                    if !draft.addFromLibrary([item], mealType: Self.guessType(eatenAt)) {
                        message = "Couldn’t add that portion. Check the package values or enter it by hand."
                    }
                }
            }
        }
    }

    private var canSave: Bool {
        proposal == nil && (1...30).contains(draft.items.count) && draft.items.allSatisfy(BookmarkedMeal.valid)
    }

    private var librarySnapshot: BookmarkedMeal? {
        guard canSave else { return nil }
        let name = draft.items.count == 1 ? draft.items[0].item : ""
        return BookmarkedMeal(name: name, ingredients: draft.items, mealType: draft.mealType)
    }

    private func estimatePreview(_ estimate: MealEstimate) -> some View {
        Section("Review estimate") {
            ForEach(estimate.items) { row in
                VStack(alignment: .leading) {
                    Text(row.item).font(.headline)
                    Text([row.quantity, "\(Fmt.num(row.calories)) cal", "\(Fmt.num(row.proteinG)) g protein"]
                        .compactMap { $0 }.joined(separator: " · "))
                        .font(.subheadline).foregroundStyle(LogColor.ink2)
                    if row.incomplete {
                        Text("Needs review").font(.caption).foregroundStyle(LogColor.critInk)
                    }
                }
            }
            Button("Add to meal") {
                draft.use(estimate, replacing: false)
                proposal = nil
            }.disabled(draft.items.count + estimate.items.count > 30)
            if !draft.items.isEmpty {
                Button("Replace current items", role: .destructive) { confirmReplacement = true }
                    .confirmationDialog("Replace all current items with the estimate?", isPresented: $confirmReplacement, titleVisibility: .visible) {
                        Button("Replace items", role: .destructive) {
                            draft.use(estimate, replacing: true)
                            proposal = nil
                        }
                    }
            }
            Button("Discard estimate") { proposal = nil }
        }
    }

    private func estimate() {
        guard !busy, let config, proposal == nil else { return }
        let description = text
        estimating = true
        busy = true
        message = nil
        describing = false
        Task {
            defer { busy = false; estimating = false }
            do {
                proposal = try await MealAI.estimate(description, config: config)
            } catch {
                message = (error as? LogError)?.message ?? "Couldn’t estimate that."
            }
        }
    }

    private func lookUp(_ code: FoodBarcode.Code?) {
        guard !busy, let openedScope, openedScope == store.diaryScope else { return }
        describing = false
        message = nil
        barcodeRequest = BarcodeRequest(code: code, scope: openedScope)
    }

    private func save() {
        guard !busy, canSave else { return }
        saving = true
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        busy = true
        message = nil
        Task {
            defer { busy = false; saving = false }
            await Task.yield()
            guard canSave, openedScope == store.diaryScope else { return }
            let clean = draft.items.map { var i = $0; i.item = i.item.trimmingCharacters(in: .whitespaces); return i }
            do {
                let r = try await store.write("meal_log", MealAI.payload(clean, mealType: draft.mealType ?? Self.guessType(eatenAt), eatenAt: eatenAt, usedAI: draft.usedAI))
                if (r["ok"] as? Bool) == false {
                    message = "Couldn’t save (\((r["error"] as? String) ?? "error"))."
                } else {
                    dismiss()
                }
            } catch {
                message = (error as? LogError)?.message ?? "Couldn’t save."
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

struct ItemRow: View {
    @Binding var item: MealItem

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Food", text: $item.item).font(.headline)
            if item.item.utf16.count > 200 {
                Text("Shorten the food name to 200 characters.").foregroundStyle(LogColor.critInk)
            }
            if item.portionUnits.isEmpty {
                TextField("Amount", text: Binding(get: { item.quantity ?? "" }, set: { item.quantity = $0.isEmpty ? nil : $0 }))
                    .font(.subheadline).foregroundStyle(LogColor.ink2)
            } else {
                scannedPortion
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading),
                                     count: typeSize.isAccessibilitySize ? 2 : 3), alignment: .leading, spacing: 10) {
                ForEach(MealItem.Field.allCases, id: \.self) { field in
                    nutrient(field)
                }
            }
            if let field = item.invalidField {
                Text("Check the value for \(field.rawValue).").foregroundStyle(LogColor.critInk)
            }
            if !item.edited.isEmpty {
                Text("Edited values stay fixed when the amount changes.").font(.footnote)
                Button("Restore package values") { item.restoreLabel() }
                    .buttonStyle(.borderless)
            }
        }
        .padding(.vertical, 4)
    }

    private var scannedPortion: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let label = item.packageServing {
                Text("One serving · \(label)").font(.footnote).foregroundStyle(LogColor.ink2)
            }
            HStack {
                TextField("Amount", text: Binding(
                    get: { item.portionAmount },
                    set: { item.quantity = "\($0) \(item.portionUnit)" }))
                    .keyboardType(.decimalPad)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Amount in \(item.portionUnit)")
                if item.portionUnits.count > 1 {
                    Picker("Unit", selection: Binding(get: { item.portionUnit }, set: { item.changeUnit($0) })) {
                        ForEach(item.portionUnits, id: \.self) { unit in
                            Text(unit == "serving" ? "Servings" : unit).tag(unit)
                        }
                    }.labelsHidden().pickerStyle(.menu)
                } else {
                    Text(item.portionUnit == "serving" ? "Servings" : item.portionUnit)
                }
            }
            if item.invalidPortion {
                Text("Enter a positive amount.").font(.footnote).foregroundStyle(LogColor.critInk)
            }
        }
    }

    private func nutrient(_ field: MealItem.Field) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(field.rawValue).font(.caption2).foregroundStyle(LogColor.ink2)
            TextField("—", value: Binding(get: { item[keyPath: field.key] }, set: { item.edit(field, value: $0) }),
                      format: .number.precision(.fractionLength(0...1)))
                .keyboardType(.decimalPad)
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(item.edited.contains(field) ? LogColor.accent : LogColor.ink)
                .accessibilityLabel(field.rawValue)
                .accessibilityValue(item.edited.contains(field) ? "\(Fmt.num(item[keyPath: field.key], 1)), edited" : Fmt.num(item[keyPath: field.key], 1))
        }
    }
}
