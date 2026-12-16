import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
import LogCore

/// What the Add vials sheet opens with: sealed stock (one or many) or a vial already in use,
/// optionally prefilled from an existing vial ("Restock").
struct VialAddRequest: Identifiable {
    let id = UUID()
    var mode: VialEditSheet.Mode
    var template: Vial? = nil
    var count = 1
}

/// Add vials (a batch of sealed stock, or one already in use) or fix a vial that was added before.
struct VialEditSheet: View {
    enum Mode: String, Identifiable, CaseIterable {
        case stock, live
        var id: String { rawValue }
        var title: String { self == .stock ? "Sealed stock" : "In use" }
    }

    let vial: Vial?

    @Environment(LogStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var mode: Mode
    @State private var count: Int
    @State private var compound: String
    @State private var label: String
    @State private var totalMg: String
    @State private var totalUnits: String
    @State private var remainingMg: String
    @State private var remainingUnits: String
    @State private var conc: String
    @State private var startedOn: Date
    @State private var expires: Date?
    @State private var notes: String
    @State private var opened: Bool
    @State private var showMore: Bool
    @State private var busy = false
    @State private var message: MLMessage?
    @State private var confirmingDelete = false

    static let countChoices = [1, 5, 10, 20, 30]
    static let maxCount = 50

    /// Edit an existing vial (or add one sealed vial when `vial` is nil).
    init(vial: Vial?, startsOpen: Bool = false) {
        self.init(vial: vial, request: VialAddRequest(mode: startsOpen ? .live : .stock))
    }

    /// Add new vials in a given mode.
    init(vial: Vial? = nil, mode: Mode) {
        self.init(vial: vial, request: VialAddRequest(mode: mode))
    }

    init(vial: Vial?, request: VialAddRequest) {
        self.vial = vial
        let src = vial ?? request.template
        _mode = State(initialValue: request.mode)
        _count = State(initialValue: max(1, min(Self.maxCount, request.count)))
        _compound = State(initialValue: src?.compound ?? "tirzepatide")
        _label = State(initialValue: src?.label ?? "")
        _totalMg = State(initialValue: src?.totalMg.map { MLNum.plain($0) } ?? "")
        _totalUnits = State(initialValue: src?.totalUnits.map { MLNum.plain($0) } ?? "")
        _remainingMg = State(initialValue: vial?.remainingMg.map { MLNum.plain($0) } ?? "")
        _remainingUnits = State(initialValue: vial?.remainingUnits.map { MLNum.plain($0) } ?? "")
        _conc = State(initialValue: src?.concentrationMgPerMl.map { MLNum.plain($0) } ?? "")
        _startedOn = State(initialValue: Date())
        _expires = State(initialValue: vial?.expiredOn.flatMap { $0.isEmpty ? nil : LogTime.noon($0) })
        _notes = State(initialValue: vial?.notes ?? "")
        _opened = State(initialValue: vial.map { !MLVialsCard.isUnopened($0) } ?? (request.mode == .live))
        let hasExtras = !(src?.label ?? "").isEmpty || src?.concentrationMgPerMl != nil
        _showMore = State(initialValue: vial != nil || hasExtras)
    }

    private var isNew: Bool { vial == nil }
    private var isLive: Bool { isNew ? mode == .live : opened }
    private var batch: Int { isNew && mode == .stock ? count : 1 }

    /// Compounds you already keep vials or a regimen for, most used first (one-tap chips).
    private var recentCompounds: [String] {
        var seen: [String: Int] = [:]
        let held = (store.dashboard?.vials.compactMap(\.compound) ?? []) + (store.dashboard?.regimens.compactMap(\.compound) ?? [])
        for c in held { seen[c.lowercased(), default: 0] += 1 }
        return seen.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.prefix(4).map(\.key)
    }

    private var sizes: [Double] { Compounds.info(compound)?.sizes ?? [5, 10, 20] }

    private var titleText: String {
        let name = label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? MLFmt.compound(compound) : label
        let mg = Double(MLNum.text(totalMg)).map { " \(MLFmt.auto($0)) mg" } ?? ""
        return batch > 1 ? "\(batch) × \(name)\(mg)" : "\(name)\(mg)"
    }

    private var previewState: VialVisualState {
        if !isLive { return VialVisualState(compound: compound, fill: 1, kind: .sealed) }
        let totMg = Double(MLNum.text(totalMg))
        let remMg = MLNum.text(remainingMg).isEmpty ? totMg : Double(MLNum.text(remainingMg))
        let totU = Double(MLNum.text(totalUnits))
        let remU = MLNum.text(remainingUnits).isEmpty ? totU : Double(MLNum.text(remainingUnits))
        let ratio = VialVisualState.fillRatio(remainingMg: remMg, totalMg: totMg, remainingUnits: remU, totalUnits: totU)
        return VialVisualState(compound: compound, fill: ratio, kind: ratio <= 0.001 ? .empty : .active)
    }

    private var previewSubtitle: String {
        let tot = Double(MLNum.text(totalMg))
        if !isLive {
            if batch > 1, let tot { return "\(MLFmt.auto(tot * Double(batch))) mg total · Sealed stock" }
            return tot.map { "\(MLFmt.auto($0)) mg · Sealed stock" } ?? "Sealed stock"
        }
        let rem = MLNum.text(remainingMg).isEmpty ? tot : Double(MLNum.text(remainingMg))
        if let rem, let tot, tot > 0 {
            let pct = Int((max(0, min(1, rem / tot)) * 100).rounded())
            return "\(Fmt.num(rem, 1)) of \(Fmt.num(tot, 1)) mg left · \(pct)%"
        }
        if let rem { return "\(Fmt.num(rem, 1)) mg left" }
        return "In use"
    }

    private var saveTitle: String {
        if !isNew { return "Save changes" }
        if mode == .live { return "Add in-use vial" }
        return batch == 1 ? "Add 1 vial" : "Add \(batch) vials"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: LogMetric.stack) {
                    previewCard
                    if isNew {
                        Picker("Kind", selection: $mode.animation(.snappy)) {
                            ForEach(Mode.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("vial.mode")
                    }
                    LogCard(isNew ? "Vial" : "Details") {
                        VStack(alignment: .leading, spacing: 16) {
                            compoundField
                            strengthField
                            if isNew && mode == .stock { countField }
                            if isLive { liveFields }
                        }
                    }
                    moreCard
                    MLSaveButton(title: saveTitle, busy: busy, identifier: "vial.save", action: save)
                    MLMessageView(message: message)
                    if !isNew {
                        Button(role: .destructive) { confirmingDelete = true } label: {
                            Label("Delete this vial", systemImage: "trash")
                                .font(.subheadline.weight(.medium))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(.bordered)
                        .tint(LogColor.crit)
                        .disabled(busy)
                        .accessibilityIdentifier("vial.delete")
                    }
                }
                .padding(.horizontal, LogMetric.gutter)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(LogColor.bg.ignoresSafeArea())
            .navigationTitle(isNew ? "Add vials" : "Edit vial")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Close") { dismiss() }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { MLKeyboard.dismiss() }
                }
            }
            .confirmationDialog("Delete this vial?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive, action: delete)
            } message: {
                Text("It is removed from your stock. This cannot be undone.")
            }
        }
        .presentationDetents([.large])
    }

    // MARK: Sections

    private var previewCard: some View {
        LogCard {
            HStack(spacing: 16) {
                vialStack
                VStack(alignment: .leading, spacing: 8) {
                    Text(titleText)
                        .font(.headline.weight(.bold))
                        .foregroundStyle(LogColor.ink)
                        .lineLimit(2)
                        .contentTransition(.numericText())
                    Text(previewSubtitle)
                        .font(.subheadline)
                        .foregroundStyle(LogColor.ink2)
                    if !isNew { editQuickActions }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .animation(.snappy, value: batch)
        }
    }

    /// One vial, or a fanned row of up to five for a batch.
    private var vialStack: some View {
        let shown = min(batch, 5)
        return ZStack(alignment: .bottomLeading) {
            ForEach(0..<shown, id: \.self) { i in
                VialGraphic(state: previewState, width: shown > 1 ? 40 : 64, height: shown > 1 ? 66 : 104)
                    .offset(x: CGFloat(i) * 14)
                    .zIndex(Double(shown - i))
            }
        }
        .frame(width: shown > 1 ? 40 + CGFloat(shown - 1) * 14 : 64, height: 104, alignment: .bottomLeading)
        .overlay(alignment: .topTrailing) {
            if batch > 5 {
                Text("×\(batch)")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(LogColor.accent, in: Capsule())
            }
        }
        .accessibilityHidden(true)
    }

    private var editQuickActions: some View {
        HStack(spacing: 8) {
            if !opened {
                pill("Start vial", prominent: true) {
                    opened = true
                    if MLNum.text(remainingMg).isEmpty { remainingMg = totalMg }
                }
            } else {
                if !MLNum.text(totalMg).isEmpty {
                    pill("Full", prominent: true) { remainingMg = totalMg }
                }
                pill("Mark empty", prominent: false) {
                    remainingMg = "0"
                    if !MLNum.text(totalUnits).isEmpty { remainingUnits = "0" }
                }
            }
        }
    }

    private var compoundField: some View {
        MLField("Compound") {
            VStack(alignment: .leading, spacing: 10) {
                let recents = recentCompounds.filter { $0 != compound.lowercased() }
                if !recents.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            chip(MLFmt.compound(compound), on: true) {}
                            ForEach(recents, id: \.self) { c in
                                chip(MLFmt.compound(c), on: false) { pickCompound(c) }
                            }
                        }
                    }
                }
                Menu {
                    ForEach(Compounds.Family.allCases, id: \.self) { family in
                        Section(family.rawValue) {
                            ForEach(Compounds.inFamily(family)) { info in
                                Button {
                                    pickCompound(info.key)
                                } label: {
                                    if info.key == compound.lowercased() {
                                        Label(info.label, systemImage: "checkmark")
                                    } else {
                                        Text(info.label)
                                    }
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 10) {
                        Circle().fill(VialVisualState.color(for: compound)).frame(width: 10, height: 10)
                        Text(MLFmt.compound(compound))
                            .font(.body.weight(.semibold))
                            .foregroundStyle(LogColor.ink)
                        Text(Compounds.info(compound)?.family.rawValue ?? "")
                            .font(.footnote)
                            .foregroundStyle(LogColor.ink2)
                            .lineLimit(1)
                        Spacer()
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(LogColor.ink2)
                    }
                    .modifier(MLInputStyle())
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("Compound, \(MLFmt.compound(compound))")
                .accessibilityIdentifier("vial.compound")
            }
        }
    }

    private var strengthField: some View {
        VStack(alignment: .leading, spacing: 10) {
            MLField("Strength per vial") {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(sizes, id: \.self) { mg in
                            let text = MLNum.plain(mg)
                            chip("\(MLFmt.auto(mg)) mg", on: MLNum.text(totalMg) == text) {
                                totalMg = text
                                if isNew { remainingMg = "" }
                            }
                        }
                    }
                }
            }
            HStack(alignment: .top, spacing: 12) {
                MLInput(label: "Total mg", text: $totalMg, keyboard: .decimalPad, identifier: "vial.totalMg")
                MLInput(label: "Total units", text: $totalUnits, keyboard: .numberPad)
            }
        }
    }

    private var countField: some View {
        MLField("How many vials") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    stepButton("minus", enabled: count > 1) { count = max(1, count - 1) }
                    Text("\(count)")
                        .font(.logNumber(28, weight: .semibold))
                        .foregroundStyle(LogColor.ink)
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .frame(minWidth: 48)
                        .accessibilityIdentifier("vial.count")
                    stepButton("plus", enabled: count < Self.maxCount) { count = min(Self.maxCount, count + 1) }
                    Spacer()
                }
                HStack(spacing: 8) {
                    ForEach(Self.countChoices, id: \.self) { n in
                        chip("\(n)", on: count == n) { count = n }
                            .accessibilityIdentifier("vial.count.\(n)")
                    }
                }
            }
        }
    }

    private var liveFields: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let tot = Double(MLNum.text(totalMg)), tot > 0 {
                MLField("How full is it?") {
                    HStack(spacing: 8) {
                        ForEach([1.0, 0.75, 0.5, 0.25], id: \.self) { f in
                            let text = MLNum.plain((tot * f * 100).rounded() / 100)
                            let current = MLNum.text(remainingMg).isEmpty ? MLNum.plain(tot) : MLNum.text(remainingMg)
                            chip(f == 1 ? "Full" : "\(Int(f * 100))%", on: current == text) {
                                remainingMg = text
                                if let tu = Double(MLNum.text(totalUnits)) { remainingUnits = MLNum.plain((tu * f).rounded()) }
                            }
                        }
                    }
                }
            }
            HStack(alignment: .top, spacing: 12) {
                MLInput(label: "Mg left", text: $remainingMg, placeholder: MLNum.text(totalMg), keyboard: .decimalPad, identifier: "vial.remainingMg")
                MLInput(label: "Units left", text: $remainingUnits, placeholder: MLNum.text(totalUnits), keyboard: .numberPad)
            }
            if isNew {
                MLField("Started on") {
                    DatePicker("Started on", selection: $startedOn, in: ...Date(), displayedComponents: .date)
                        .labelsHidden()
                        .environment(\.timeZone, LogTime.zone)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private var moreCard: some View {
        LogCard {
            VStack(alignment: .leading, spacing: 16) {
                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    withAnimation(.snappy) { showMore.toggle() }
                } label: {
                    HStack {
                        Text("Label, concentration, expiry, notes")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(LogColor.ink)
                        Spacer()
                        Image(systemName: "chevron.down")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(LogColor.ink2)
                            .rotationEffect(.degrees(showMore ? 180 : 0))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if showMore {
                    MLInput(label: batch > 1 ? "Label for each (optional)" : "Label (optional)", text: $label, maxLength: 80)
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
                    if !isNew {
                        Toggle(isOn: $opened.animation(.snappy)) {
                            Text("In use").foregroundStyle(LogColor.ink)
                        }
                        .tint(LogColor.accent)
                    }
                    MLInput(label: "Notes", text: $notes, maxLength: 2000)
                }
            }
        }
    }

    // MARK: Small pieces

    private func pickCompound(_ c: String) {
        UISelectionFeedbackGenerator().selectionChanged()
        withAnimation(.snappy) {
            compound = c
            // Drop a strength this compound doesn't come in, so a stale size isn't saved by accident.
            if isNew, let mg = Double(MLNum.text(totalMg)), !(Compounds.info(c)?.sizes.contains(mg) ?? true) {
                totalMg = ""
                remainingMg = ""
            }
        }
    }

    private func chip(_ text: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button {
            UISelectionFeedbackGenerator().selectionChanged()
            withAnimation(.snappy) { action() }
        } label: {
            Text(text)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(on ? Color.white : LogColor.ink)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(on ? LogColor.accent : LogColor.surface2, in: Capsule())
                .overlay(Capsule().strokeBorder(LogColor.cardBorder.opacity(on ? 0 : 0.5), lineWidth: 0.75))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func pill(_ text: String, prominent: Bool, action: @escaping () -> Void) -> some View {
        Button {
            UISelectionFeedbackGenerator().selectionChanged()
            withAnimation(.snappy) { action() }
        } label: {
            Text(text)
                .font(.caption.weight(.semibold))
                .foregroundStyle(prominent ? LogColor.link : LogColor.ink2)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(prominent ? LogColor.accentSoft : LogColor.surface2, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func stepButton(_ icon: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button {
            UISelectionFeedbackGenerator().selectionChanged()
            withAnimation(.snappy) { action() }
        } label: {
            Image(systemName: icon)
                .font(.body.weight(.bold))
                .foregroundStyle(enabled ? LogColor.link : LogColor.ink2)
                .frame(width: 44, height: 44)
                .background(LogColor.surface2, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(icon == "plus" ? "One more vial" : "One fewer vial")
    }

    // MARK: Save

    private func save() {
        guard !busy else { return }
        let mg = MLNum.text(totalMg)
        let units = MLNum.text(totalUnits)
        if mg.isEmpty && units.isEmpty {
            withAnimation { message = MLMessage(ok: false, text: "Pick a strength, or enter total mg or units.") }
            return
        }
        let remMg = MLNum.text(remainingMg)
        if isLive, let r = Double(remMg), let t = Double(mg), r > t {
            withAnimation { message = MLMessage(ok: false, text: "Mg left can’t be more than the vial’s total.") }
            return
        }
        var payload: [String: Any] = ["compound": compound.lowercased()]
        let l = label.trimmingCharacters(in: .whitespacesAndNewlines)
        if !l.isEmpty { payload["label"] = l }
        if !mg.isEmpty { payload["total_mg"] = mg }
        if !units.isEmpty { payload["total_units"] = units }
        let c = MLNum.text(conc)
        if !c.isEmpty { payload["concentration_mg_per_ml"] = c }
        if let e = expires { payload["expired_on"] = LogTime.dayKey(e) }
        let n = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !n.isEmpty { payload["notes"] = n }
        let remUnits = MLNum.text(remainingUnits)

        let action: String
        let success: String
        if isNew {
            if mode == .live {
                action = "vial_start"
                success = "In-use vial added."
                if !remMg.isEmpty { payload["remaining_mg"] = remMg }
                if !remUnits.isEmpty { payload["remaining_units"] = remUnits }
                payload["started_on"] = LogTime.dayKey(startedOn)
            } else {
                action = "vial_stock"
                success = batch == 1 ? "Vial added to stock." : "\(batch) vials added to stock."
                if batch > 1 { payload["count"] = batch }
            }
        } else {
            guard let id = vial?.id else { return }
            action = "vial_update"
            success = "Vial updated."
            payload["id"] = id
            payload["opened"] = opened
            if !remMg.isEmpty { payload["remaining_mg"] = remMg }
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
            if m.ok {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                dismiss()
            } else {
                withAnimation { message = m }
            }
        }
    }

    private func delete() {
        guard !busy, let id = vial?.id else { return }
        busy = true
        message = nil
        Task {
            let m = await MLWrite.send(store, "vial_delete", ["id": id], success: "Vial deleted.")
            busy = false
            if m.ok {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                dismiss()
            } else {
                withAnimation { message = m }
            }
        }
    }
}
