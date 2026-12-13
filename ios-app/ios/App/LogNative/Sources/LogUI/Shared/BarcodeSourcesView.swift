import SwiftUI
import LogCore

struct BarcodeRequest: Identifiable {
    let id = UUID()
    let code: FoodBarcode.Code?
    let scope: String
}

/// Selecting a result appends one new item to the draft. A search never changes the meal.
struct BarcodeSourcesView: View {
    let request: BarcodeRequest
    let add: (MealItem) -> Void
    @Environment(LogStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var digits = ""
    @State private var code: FoodBarcode.Code?
    @State private var saved: PackageLabel?
    @State private var editingLabel = false
    @State private var confirmRemoval = false
    @State private var error: String?
    @State private var off: Lookup = .idle
    @State private var usda: Lookup = .idle
    @State private var loadOFF = 0
    @State private var loadUSDA = 0
    @State private var configured = false
    @State private var key = ""

    private enum Lookup {
        case idle, loading, found(FoodBarcode.Product), unavailable(String)
    }

    private var demo: Bool { request.scope == "demo" }
    private var current: Bool { request.scope == store.diaryScope }

    var body: some View {
        NavigationStack {
            Form {
                if !current {
                    Text("Reopen the barcode from the active account.")
                } else if let code {
                    LabeledContent("Barcode", value: code.canonical)
                    if let error { Text(error).foregroundStyle(LogColor.critInk) }
                    personalLabel(code)
                    if demo {
                        Text("Online sources are off in demo mode. Try a personal label here.")
                    } else {
                        source("Open Food Facts", state: off) { loadOFF += 1 }
                        source("USDA FoodData Central", state: usda) { loadUSDA += 1 }
                        usdaSettings
                    }
                } else {
                    Section {
                        TextField("Barcode number", text: $digits)
                            .keyboardType(.numberPad)
                            .accessibilityIdentifier("barcode.number")
                        Button("Check barcode") {
                            guard let normalized = FoodBarcode.normalize(digits) else {
                                error = "Check the digits, including the last one."
                                return
                            }
                            begin(normalized)
                        }
                        if let error { Text(error).foregroundStyle(LogColor.critInk) }
                    } footer: {
                        Text("Use the digits under the barcode. Only the product number goes to Open Food Facts. USDA is optional.")
                    }
                }
            }
            .navigationTitle(code == nil ? "Enter a barcode" : "Compare labels")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            // Present from the stable form instead of a lazily rendered section.
            .navigationDestination(isPresented: $editingLabel) {
                if current, let number = code {
                    PackageLabelEditor(original: saved ?? PackageLabel()) { label in
                        guard current, demo || BarcodeSources.save(label, code: number, scope: request.scope) else { return false }
                        saved = label
                        error = nil
                        return true
                    }
                }
            }
            .onAppear {
                if let scanned = request.code, code == nil, current { begin(scanned) }
            }
            .onChange(of: store.diaryScope) { _, newValue in
                if newValue != request.scope { key = ""; dismiss() }
            }
            .task(id: loadOFF) {
                guard loadOFF > 0, let code, !demo, current else { return }
                off = .loading
                let answer = await lookup { try await BarcodeSources.openFoodFacts(code) }
                if !Task.isCancelled && current { off = answer }
            }
            .task(id: loadUSDA) {
                guard loadUSDA > 0, let code, !demo, current, configured else { return }
                usda = .loading
                let answer = await lookup { try await BarcodeSources.usda(code, scope: request.scope) }
                if !Task.isCancelled && current { usda = answer }
            }
        }
    }

    private func begin(_ number: FoodBarcode.Code) {
        error = nil
        code = number
        configured = BarcodeSources.hasKey(scope: request.scope)
        saved = BarcodeSources.saved(number, scope: request.scope)
        if !demo { loadOFF += 1 }
    }

    private func lookup(_ work: () async throws -> FoodBarcode.Product) async -> Lookup {
        do { return .found(try await work()) }
        catch let failure as BarcodeSources.Failure { return .unavailable(failure.localizedDescription) }
        catch { return .unavailable("Couldn’t reach this source.") }
    }

    private func personalLabel(_ number: FoodBarcode.Code) -> some View {
        Section {
            if let product = saved?.product { result(product, source: "my label") }
            Button(saved == nil ? "Enter package values" : "Edit my label") { editingLabel = true }
                .accessibilityIdentifier("barcode.local")
            if saved != nil {
                Button("Forget this label", role: .destructive) { confirmRemoval = true }
                    .confirmationDialog("Forget this label on this iPhone?", isPresented: $confirmRemoval) {
                        Button("Forget label", role: .destructive) {
                            guard current else { return }
                            if demo || BarcodeSources.save(nil, code: number, scope: request.scope) {
                                saved = nil
                                error = nil
                            } else { error = "Couldn’t remove this label." }
                        }
                    }
            }
        } header: {
            Text("My label")
        } footer: {
            Text(demo ? "Demo labels disappear when you leave this screen." : "Saved only for this account on this iPhone. Changing a label leaves past meals alone.")
        }
    }

    @ViewBuilder
    private func source(_ title: String, state: Lookup, retry: @escaping () -> Void) -> some View {
        Section {
            switch state {
            case .idle:
                if configured { Button("Compare with USDA", action: retry) }
                else { Text("Add a USDA key below to compare the same barcode.") }
            case .loading:
                ProgressView("Checking \(title)…")
            case .found(let product):
                result(product, source: title)
            case .unavailable(let message):
                Text(message)
                Button("Try again", action: retry)
            }
        } header: {
            Text(title)
        }
    }

    @ViewBuilder
    private func result(_ product: FoodBarcode.Product, source: String) -> some View {
        if let item = FoodBarcode.item(from: product) {
            let basis = product.basisUnit == "serving" ? "Per serving" : "Per 100 \(product.basisUnit)"
            let n = product.nutrients
            VStack(alignment: .leading, spacing: 5) {
                Text(item.item).font(.headline)
                Text("\(basis) · \(Fmt.num(n.energy, 1)) cal").font(.subheadline.weight(.semibold))
                Text("Protein \(Fmt.num(n.protein, 1)) g · Carbs \(Fmt.num(n.carbohydrate, 1)) g · Fat \(Fmt.num(n.fat, 1)) g · Fiber \(Fmt.num(n.fibre, 1)) g")
                    .font(.subheadline)
                if item.incomplete || n.fibre == nil {
                    Text("A dash means the source has no value.").font(.caption).foregroundStyle(.secondary)
                }
                if product.qualityFlags.contains("energy_inconsistent") || product.qualityFlags.contains("implausible") {
                    Text("These numbers look unusual. Check the package.").font(.footnote).foregroundStyle(LogColor.critInk)
                }
            }
            Button {
                guard current else { return }
                add(item)
                dismiss()
            } label: {
                Label("Add \(item.quantity ?? "one portion") · \(Fmt.num(item.calories)) cal", systemImage: "plus.circle")
            }
            .accessibilityLabel("Add from \(source), \(item.quantity ?? "one portion"), \(Fmt.num(item.calories)) calories")
        }
    }

    private var usdaSettings: some View {
        Section {
            if configured {
                Button("Remove USDA key", role: .destructive) {
                    guard current else { return }
                    if BarcodeSources.setKey(nil, scope: request.scope) {
                        loadUSDA = 0
                        configured = false
                        usda = .idle
                        error = nil
                    } else { error = "Couldn’t remove the key." }
                }
            } else {
                Link("Get a FoodData Central key", destination: URL(string: "https://fdc.nal.usda.gov/api-key-signup/")!)
                SecureField("USDA API key", text: $key)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().privacySensitive()
                Button("Save key and compare") {
                    guard current else { return }
                    if BarcodeSources.setKey(key, scope: request.scope) {
                        configured = true
                        key = ""
                        error = nil
                        loadUSDA += 1
                    } else { error = "Couldn’t save the key. Check it and try again." }
                }.disabled(key.isEmpty)
            }
        } header: {
            Text("Optional USDA search")
        } footer: {
            Text("The key stays in this iPhone’s Keychain. When you choose to compare, Log sends the product number and your key to USDA. Nothing from your diary is sent.")
        }
    }
}

private struct PackageLabelEditor: View {
    let save: (PackageLabel) -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var values: PackageLabel
    @State private var error = false

    init(original: PackageLabel, save: @escaping (PackageLabel) -> Bool) {
        _values = State(initialValue: original)
        self.save = save
    }

    var body: some View {
        Form {
            Section("One serving") {
                TextField("Product name", text: $values.name)
                Picker("Unit", selection: $values.unit) {
                    Text("Grams").tag("g")
                    Text("Milliliters").tag("ml")
                    Text("Serving only").tag("serving")
                }
                if values.unit != "serving" { field("Amount in \(values.unit)", $values.size) }
            }
            Section {
                field("Calories", $values.calories)
                field("Protein (g)", $values.protein)
                field("Carbs (g)", $values.carbs)
                field("Fat (g)", $values.fat)
                field("Fiber (g)", $values.fiber)
            } header: {
                Text("Per serving")
            } footer: {
                Text("Enter the calories on the package. Leave unknown nutrients blank.")
            }
            if error { Text("Couldn’t save this label. Check the values and try again.").foregroundStyle(LogColor.critInk) }
        }
        .navigationTitle("My package label")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    if save(values) { dismiss() } else { error = true }
                }.disabled(values.product == nil)
            }
        }
    }

    private func field(_ title: String, _ value: Binding<Double?>) -> some View {
        LabeledContent(title) {
            TextField("—", value: value, format: .number.precision(.fractionLength(0...3)))
                .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                .accessibilityLabel(title)
        }
    }
}
