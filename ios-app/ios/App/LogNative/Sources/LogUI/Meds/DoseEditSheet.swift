import SwiftUI
import LogCore

/// Fix a dose that was logged wrong, or remove it. Dosing history opens it.
struct DoseEditSheet: View {
    let dose: Dose

    @Environment(LogStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var compound: String
    @State private var mg: String
    @State private var units: String
    @State private var site: String
    @State private var skipped: Bool
    @State private var notes: String
    @State private var takenAt: Date
    @State private var busy = false
    @State private var message: MLMessage?
    @State private var confirmingDelete = false

    init(dose: Dose) {
        self.dose = dose
        _compound = State(initialValue: dose.compound ?? "tirzepatide")
        _mg = State(initialValue: dose.doseMg.map { MLNum.plain($0) } ?? "")
        _units = State(initialValue: dose.units.map { MLNum.plain($0) } ?? "")
        _site = State(initialValue: dose.site ?? "")
        _skipped = State(initialValue: dose.skipped == true)
        _notes = State(initialValue: dose.notes ?? "")
        _takenAt = State(initialValue: dose.takenDate ?? Date())
    }

    private var compoundOptions: [MLOption] { MLDoseForm.compoundChoices(including: compound) }

    private var regimen: Regimen? { store.dashboard?.regimens.first { ($0.compound ?? "") == compound } }
    private var concentration: Double? {
        MLStrength.concentration(compound: compound, in: store.dashboard, fallback: regimen?.concentrationMgPerMl)
    }
    private var strengthNote: String? {
        guard MLNum.double(units) != nil else { return nil }
        return MLStrength.note(concentration: concentration, units: units)
    }

    private func fillMg(fromUnits text: String) {
        if let value = MLStrength.mg(units: text, concentration: concentration) { mg = value }
    }

    private func fillUnits(fromMg text: String) {
        if let value = MLStrength.units(mg: text, concentration: concentration) { units = value }
    }

    private var siteOptions: [MLOption] {
        var list = Sites.all.map { MLOption(value: $0, label: MLFmt.site($0)) }
        if !site.isEmpty, !Sites.all.contains(site) {
            list.append(MLOption(value: site, label: site))
        }
        return list
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: LogMetric.stack) {
                    LogCard("Dose") {
                        VStack(alignment: .leading, spacing: 16) {
                            MLField("Compound") {
                                Picker("Compound", selection: $compound) {
                                    ForEach(compoundOptions, id: \.self) { o in Text(o.label).tag(o.value) }
                                }
                                .pickerStyle(.segmented)
                            }
                            HStack(alignment: .top, spacing: 12) {
                                MLInput(label: "Dose (mg)", text: Binding(get: { mg }, set: { mg = $0; fillUnits(fromMg: $0) }), keyboard: .decimalPad)
                                MLInput(label: "Units (optional)", text: Binding(get: { units }, set: { units = $0; fillMg(fromUnits: $0) }), keyboard: .numberPad)
                            }
                            if let strengthNote { Caption(strengthNote) }
                            Toggle(isOn: $skipped) {
                                Text("Mark as skipped").foregroundStyle(LogColor.ink)
                            }
                            .tint(LogColor.good)
                            MLField("Injection site") {
                                MLChips(options: siteOptions, value: $site, grid: true)
                            }
                            MLField("Taken") {
                                DatePicker("Taken", selection: $takenAt, in: ...Date(),
                                           displayedComponents: [.date, .hourAndMinute])
                                    .labelsHidden()
                                    .environment(\.timeZone, LogTime.zone)
                            }
                            MLInput(label: "Notes", text: $notes, maxLength: 2000)
                        }
                        .onChange(of: compound) { _, _ in fillUnits(fromMg: mg) }
                    }
                    MLSaveButton(title: "Save changes", busy: busy, action: save)
                    MLMessageView(message: message)
                    Button(role: .destructive) { confirmingDelete = true } label: {
                        Label("Delete this dose", systemImage: "trash")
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
            .background(LogColor.bg.ignoresSafeArea())
            .navigationTitle("Edit dose")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Close") { dismiss() }
                }
            }
            .confirmationDialog("Delete this dose?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive, action: delete)
            } message: {
                Text("It is removed from your log. This cannot be undone.")
            }
        }
        .presentationDetents([.large])
    }

    private func save() {
        guard !busy, let id = dose.id else { return }
        let doseText = MLNum.text(mg)
        if !skipped && doseText.isEmpty {
            withAnimation { message = MLMessage(ok: false, text: "Enter a dose in mg, or mark the shot as skipped.") }
            return
        }
        var payload: [String: Any] = ["id": id, "compound": compound, "skipped": skipped]
        if !skipped { payload["dose_mg"] = doseText }
        let u = MLNum.text(units)
        if !u.isEmpty { payload["units"] = u }
        if !site.isEmpty { payload["site"] = site }
        let n = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !n.isEmpty { payload["notes"] = n }
        payload["taken_at"] = MLTime.iso(min(takenAt, Date()))
        busy = true
        message = nil
        Task {
            let m = await MLWrite.send(store, "dose_update", payload, success: "Dose updated.")
            busy = false
            if m.ok { dismiss() } else { withAnimation { message = m } }
        }
    }

    private func delete() {
        guard !busy, let id = dose.id else { return }
        busy = true
        message = nil
        Task {
            let m = await MLWrite.send(store, "dose_delete", ["id": id], success: "Dose deleted.")
            busy = false
            if m.ok { dismiss() } else { withAnimation { message = m } }
        }
    }
}
