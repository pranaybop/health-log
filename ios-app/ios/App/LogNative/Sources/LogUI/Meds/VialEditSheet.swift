import SwiftUI
import LogCore

/// Add a vial (sealed stock, or start one now) or fix a vial that was added before.
struct VialEditSheet: View {
    let vial: Vial?

    @Environment(LogStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var draft: MLVialDraft
    @State private var remainingMg: String
    @State private var remainingUnits: String
    @State private var opened: Bool
    @State private var busy = false
    @State private var message: MLMessage?

    init(vial: Vial?) {
        self.vial = vial
        _draft = State(initialValue: vial.map { MLVialDraft($0) } ?? MLVialDraft())
        _remainingMg = State(initialValue: MLNum.plain(vial?.remainingMg))
        _remainingUnits = State(initialValue: MLNum.plain(vial?.remainingUnits))
        _opened = State(initialValue: vial.map { !$0.isUnopened } ?? false)
    }

    private var isNew: Bool { vial == nil }
    private var mgLeft: Binding<String>? { isNew ? nil : $remainingMg }
    private var unitsLeft: Binding<String>? { isNew ? nil : $remainingUnits }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: LogMetric.stack) {
                    LogCard(isNew ? "New vial" : "Vial") {
                        MLVialFields(
                            draft: $draft,
                            remainingMg: mgLeft,
                            remainingUnits: unitsLeft,
                            opened: $opened,
                            openedLabel: isNew ? "Start it now" : "Started"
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
        guard var payload = draft.payload(clearBlanks: !isNew) else {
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
