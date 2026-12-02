import SwiftUI
import LogCore

/// Fields shared by Start a vial on Log and the vial sheet on Meds.
struct MLVialFields: View {
    @Binding var compound: String
    var compounds: [MLOption]
    @Binding var label: String
    @Binding var totalMg: String
    @Binding var totalUnits: String
    var remainingMg: Binding<String>? = nil
    var remainingUnits: Binding<String>? = nil
    @Binding var conc: String
    @Binding var expires: Date?
    var opened: Binding<Bool>? = nil
    var openedTitle = "Started"
    @Binding var notes: String

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            MLField("Compound") {
                Picker("Compound", selection: $compound) {
                    ForEach(compounds, id: \.self) { o in Text(o.label).tag(o.value) }
                }
                .pickerStyle(.segmented)
            }
            MLInput(label: "Label (optional)", text: $label, maxLength: 80)
            HStack(alignment: .top, spacing: 12) {
                MLInput(label: "Total mg", text: $totalMg, keyboard: .decimalPad)
                MLInput(label: "Total units", text: $totalUnits, keyboard: .numberPad)
            }
            if let remainingMg, let remainingUnits {
                HStack(alignment: .top, spacing: 12) {
                    MLInput(label: "Mg left", text: remainingMg, keyboard: .decimalPad)
                    MLInput(label: "Units left", text: remainingUnits, keyboard: .numberPad)
                }
            }
            MLInput(label: "Concentration (mg/mL, optional)", text: $conc, keyboard: .decimalPad)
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
            if let opened {
                Toggle(isOn: opened) {
                    Text(openedTitle).foregroundStyle(LogColor.ink)
                }
                .tint(LogColor.good)
            }
            MLInput(label: "Notes", text: $notes, maxLength: 2000)
        }
    }
}

/// The vial fields both saves send. Nil when neither total is filled in.
enum MLVialPayload {
    static func make(compound: String, label: String, totalMg: String, totalUnits: String,
                     conc: String, expires: Date?, notes: String) -> [String: Any]? {
        let mg = MLNum.text(totalMg)
        let units = MLNum.text(totalUnits)
        if mg.isEmpty && units.isEmpty { return nil }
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
        return payload
    }
}

/// Add a vial (sealed stock, or start one now) or fix a vial that was added before.
struct VialEditSheet: View {
    let vial: Vial?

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

    init(vial: Vial?) {
        self.vial = vial
        _compound = State(initialValue: vial?.compound ?? "tirzepatide")
        _label = State(initialValue: vial?.label ?? "")
        _totalMg = State(initialValue: vial?.totalMg.map { MLNum.plain($0) } ?? "")
        _totalUnits = State(initialValue: vial?.totalUnits.map { MLNum.plain($0) } ?? "")
        _remainingMg = State(initialValue: vial?.remainingMg.map { MLNum.plain($0) } ?? "")
        _remainingUnits = State(initialValue: vial?.remainingUnits.map { MLNum.plain($0) } ?? "")
        _conc = State(initialValue: vial?.concentrationMgPerMl.map { MLNum.plain($0) } ?? "")
        _expires = State(initialValue: vial?.expiredOn.flatMap { $0.isEmpty ? nil : LogTime.noon($0) })
        _notes = State(initialValue: vial?.notes ?? "")
        _opened = State(initialValue: !(vial.map(MLStrength.isUnopened) ?? true))
    }

    private var isNew: Bool { vial == nil }

    private var compounds: [MLOption] { MLDoseForm.compoundChoices(including: compound) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: LogMetric.stack) {
                    LogCard(isNew ? "New vial" : "Vial") {
                        MLVialFields(
                            compound: $compound,
                            compounds: compounds,
                            label: $label,
                            totalMg: $totalMg,
                            totalUnits: $totalUnits,
                            remainingMg: isNew ? nil as Binding<String>? : $remainingMg,
                            remainingUnits: isNew ? nil as Binding<String>? : $remainingUnits,
                            conc: $conc,
                            expires: $expires,
                            opened: $opened,
                            openedTitle: isNew ? "Start it now" : "Started",
                            notes: $notes
                        )
                    }
                    MLSaveButton(title: isNew ? "Add vial" : "Save changes", busy: busy, action: save)
                    MLMessageView(message: message)
                }
                .padding(.horizontal, LogMetric.gutter)
                .padding(.bottom, 24)
            }
            .background(LogColor.bg.ignoresSafeArea())
            .navigationTitle(isNew ? "Add vial" : "Edit vial")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Close") { dismiss() }
                }
            }
        }
        .presentationDetents([.large])
    }

    private func save() {
        guard !busy else { return }
        guard var payload = MLVialPayload.make(compound: compound, label: label, totalMg: totalMg,
                                                totalUnits: totalUnits, conc: conc, expires: expires, notes: notes) else {
            withAnimation { message = MLMessage(ok: false, text: "Enter total mg or total units.") }
            return
        }
        let action: String
        let success: String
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
            payload["label"] = label.trimmingCharacters(in: .whitespacesAndNewlines)
            payload["notes"] = notes.trimmingCharacters(in: .whitespacesAndNewlines)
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
