import SwiftUI
import UIKit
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
                                MLInput(label: "Dose (mg)", text: $mg, keyboard: .decimalPad)
                                MLInput(label: "Units (optional)", text: $units, keyboard: .numberPad)
                            }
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
            .scrollDismissesKeyboard(.interactively)
            .background(LogColor.bg.ignoresSafeArea())
            .navigationTitle("Edit dose")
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
        var payload: [String: Any] = [
            "id": id,
            "compound": compound,
            "skipped": skipped,
            "units": MLNum.text(units),
            "site": site,
            "notes": notes.trimmingCharacters(in: .whitespacesAndNewlines),
            "taken_at": MLTime.iso(min(takenAt, Date())),
        ]
        if !skipped { payload["dose_mg"] = doseText }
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
