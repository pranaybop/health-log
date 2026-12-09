import SwiftUI
import UIKit
import LogCore

/// Add a vial (sealed stock, or start one now) or fix a vial that was added before.
struct VialEditSheet: View {
    let vial: Vial?
    var startsOpen = false

    @Environment(LogStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var compound: String
    @State private var label: String
    @State private var totalMg: String
    @State private var totalUnits: String
    @State private var remainingMg: String
    @State private var remainingUnits: String
    @State private var conc: String
    @State private var expires: Date?
    @State private var notes: String
    @State private var opened: Bool
    @State private var busy = false
    @State private var message: MLMessage?

    init(vial: Vial?, startsOpen: Bool = false) {
        self.vial = vial
        self.startsOpen = startsOpen
        _compound = State(initialValue: vial?.compound ?? "tirzepatide")
        _label = State(initialValue: vial?.label ?? "")
        _totalMg = State(initialValue: vial?.totalMg.map { MLNum.plain($0) } ?? "")
        _totalUnits = State(initialValue: vial?.totalUnits.map { MLNum.plain($0) } ?? "")
        _remainingMg = State(initialValue: vial?.remainingMg.map { MLNum.plain($0) } ?? "")
        _remainingUnits = State(initialValue: vial?.remainingUnits.map { MLNum.plain($0) } ?? "")
        _conc = State(initialValue: vial?.concentrationMgPerMl.map { MLNum.plain($0) } ?? "")
        _expires = State(initialValue: vial?.expiredOn.flatMap { $0.isEmpty ? nil : LogTime.noon($0) })
        _notes = State(initialValue: vial?.notes ?? "")
        _opened = State(initialValue: startsOpen || !(vial.map(MLVialsCard.isUnopened) ?? true))
    }

    private var isNew: Bool { vial == nil }

    private var compounds: [MLOption] { MLDoseForm.vialCompoundChoices(including: compound) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: LogMetric.stack) {
                    LogCard(isNew ? "New vial" : "Vial") {
                        VStack(alignment: .leading, spacing: 16) {
                            MLField("Compound") {
                                Picker("Compound", selection: $compound) {
                                    ForEach(compounds, id: \.self) { o in Text(o.label).tag(o.value) }
                                }
                                .pickerStyle(.menu)
                                .tint(LogColor.ink)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .modifier(MLInputStyle())
                            }
                            MLInput(label: "Label (optional)", text: $label, maxLength: 80)
                            HStack(alignment: .top, spacing: 12) {
                                MLInput(label: "Total mg", text: $totalMg, keyboard: .decimalPad)
                                MLInput(label: "Total units", text: $totalUnits, keyboard: .numberPad)
                            }
                            if !isNew {
                                HStack(alignment: .top, spacing: 12) {
                                    MLInput(label: "Mg left", text: $remainingMg, keyboard: .decimalPad)
                                    MLInput(label: "Units left", text: $remainingUnits, keyboard: .numberPad)
                                }
                            }
                            MLInput(label: "Concentration (mg/mL)", text: $conc, keyboard: .decimalPad)
                            MLField("Expires on") {
                                HStack {
                                    if let e = expires {
                                        DatePicker("Expires on", selection: Binding(get: { e }, set: { expires = $0 }), displayedComponents: .date)
                                            .labelsHidden()
                                            .environment(\.timeZone, LogTime.zone)
                                        Spacer()
                                        Button("Clear") { expires = nil }.font(.subheadline)
                                    } else {
                                        Button("Add a date") { expires = Date() }.font(.subheadline)
                                        Spacer()
                                    }
                                }
                            }
                            Toggle(isOn: $opened) {
                                Text(isNew ? "Start it now" : "Started").foregroundStyle(LogColor.ink)
                            }
                            .tint(LogColor.good)
                            MLInput(label: "Notes", text: $notes, maxLength: 2000)
                        }
                    }
                    MLSaveButton(title: isNew ? "Add vial" : "Save changes", busy: busy, action: save)
                    MLMessageView(message: message)
                }
                .padding(.horizontal, LogMetric.gutter)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(LogColor.bg.ignoresSafeArea())
            .navigationTitle(isNew ? "Add vial" : "Edit vial")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Close") { dismiss() }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") {
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    }
                }
            }
        }
        .presentationDetents([.large])
    }

    private func save() {
        guard !busy else { return }
        let mg = MLNum.text(totalMg)
        let units = MLNum.text(totalUnits)
        if mg.isEmpty && units.isEmpty {
            withAnimation { message = MLMessage(ok: false, text: "Enter total mg or total units.") }
            return
        }
        var payload: [String: Any] = ["compound": compound]
        let l = label.trimmingCharacters(in: .whitespacesAndNewlines)
        if !l.isEmpty { payload["label"] = l }
        if !mg.isEmpty { payload["total_mg"] = mg }
        if !units.isEmpty { payload["total_units"] = units }
        let c = MLNum.text(conc)
        if !c.isEmpty { payload["concentration_mg_per_ml"] = c }
        if let e = expires { payload["expired_on"] = LogTime.dayKey(e) }
        let n = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !n.isEmpty { payload["notes"] = n }

        let action: String
        var success: String
        if isNew {
            action = opened ? "vial_start" : "vial_stock"
            success = opened ? "Vial started." : "Vial added to stock."
        } else {
            guard let id = vial?.id else { return }
            action = "vial_update"
            success = "Vial updated."
            payload["id"] = id
            payload["opened"] = opened
            let remMg = MLNum.text(remainingMg)
            if !remMg.isEmpty { payload["remaining_mg"] = remMg }
            let remUnits = MLNum.text(remainingUnits)
            if !remUnits.isEmpty { payload["remaining_units"] = remUnits }
            // An emptied field clears it, the same way an emptied note does.
            payload["label"] = l
            payload["notes"] = n
            payload["expired_on"] = expires.map { LogTime.dayKey($0) } ?? ""
        }

        busy = true
        message = nil
        Task {
            let m = await MLWrite.send(store, action, payload, success: success)
            busy = false
            if m.ok { dismiss() } else { withAnimation { message = m } }
        }
    }
}
