import SwiftUI
import LogCore


enum MLTime {
    static func iso(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        f.timeZone = TimeZone(identifier: "UTC")
        return f.string(from: d)
    }
}

private func trimmed(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }

struct MLWeighInCard: View {
    @Environment(LogStore.self) private var store
    @State private var weight = ""
    @State private var notes = ""
    @State private var busy = false
    @State private var message: MLMessage?
    @State private var offer: WeighOffer?
    @State private var editing: EditingWeight?

    private struct EditingWeight: Identifiable {
        let id: String
        let entry: WeightEntry
    }

    private var recentWeights: [WeightEntry] {
        (store.dashboard?.weights ?? [])
            .filter { $0.id != nil }
            .sorted { ($0.measuredDate ?? .distantPast) > ($1.measuredDate ?? .distantPast) }
            .prefix(3)
            .map { $0 }
    }

    var body: some View {
        LogCard("Weigh-in") {
            MLInput(label: "Weight (lb)", text: $weight, placeholder: "0.0", keyboard: .decimalPad, big: true, identifier: "weigh.weight")
            MLInput(label: "Notes", text: $notes, maxLength: 200)
            MLSaveButton(title: "Save weigh-in", busy: busy, identifier: "weigh.save", action: save)
            MLMessageView(message: message)
            if let offer {
                WeighPhotoOffer(offer: offer) {
                    self.offer = nil
                } onSaved: {
                    self.offer = nil
                    message = MLMessage(ok: true, text: "Photo saved.")
                }
            }
            if !recentWeights.isEmpty {
                MLHairline()
                VStack(spacing: 0) {
                    ForEach(Array(recentWeights.enumerated()), id: \.offset) { i, w in
                        if i > 0 { MLHairline() }
                        if let id = w.id {
                            Button { editing = EditingWeight(id: id, entry: w) } label: {
                                HStack(spacing: 8) {
                                    PropRow(w.measuredDate.map(MLFmt.day) ?? "—", "\(Fmt.num(w.weightLb, 1)) lb")
                                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(LogColor.ink2)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint("Opens this weigh-in to edit or delete")
                        }
                    }
                }
            }
        }
        .sheet(item: $editing) { WeightEditSheet(entry: $0.entry).environment(store) }
        .modifier(MLAutoClear(message: $message))
        .onAppear {
            if TodayDebug.flag("-sampleMessages") { message = MLMessage(ok: true, text: "Logged 241.2 lb.") }
            if TodayDebug.flag("-samplePhoto") {
                message = MLMessage(ok: true, text: "Logged 241.2 lb.")
                offer = WeighOffer(weightLb: 241.2, weightId: nil, takenAt: "2026-11-24T15:00:00Z")
            }
        }
    }

    private func save() {
        guard !busy else { return }
        let w = MLNum.text(weight)
        if w.isEmpty { withAnimation { message = MLMessage(ok: false, text: "Enter a weight.") }; return }
        var payload: [String: Any] = ["weight_lb": w]
        let n = trimmed(notes)
        if !n.isEmpty { payload["notes"] = n }
        busy = true
        message = nil
        Task {
            let outcome = await MLWrite.sendDetailed(store, "weigh_in", payload, success: "Logged \(w) lb.")
            busy = false
            withAnimation { message = outcome.message }
            if outcome.message.ok {
                weight = ""
                notes = ""
                let lb = MLJSON.double(outcome.body["weight_lb"]) ?? Double(w) ?? 0
                offer = WeighOffer(
                    weightLb: lb,
                    weightId: MLJSON.string(outcome.body["id"]),
                    takenAt: MLJSON.string(outcome.body["measured_at"]) ?? MLTime.iso(Date())
                )
            }
        }
    }
}

struct MLEarnItCard: View {
    @Environment(LogStore.self) private var store
    @State private var busy = false
    @State private var message: MLMessage?

    var body: some View {
        let cur = store.dashboard?.checkins.first { $0.day == LogTime.today() }
        let status = cur?.earned == true ? "You earned it today." : cur?.earned == false ? "Marked as not earned today." : "Not marked yet today."
        LogCard("Earn It") {
            Caption(status)
            HStack(spacing: 10) {
                Button { send(true) } label: {
                    Text("Yes, earned it").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)
                .tint(LogColor.accent)
                Button { send(false) } label: {
                    Text("Not today").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 4)
                }
                .buttonStyle(.bordered)
                .tint(LogColor.accent)
            }
            .disabled(busy)
            MLMessageView(message: message)
        }
        .modifier(MLAutoClear(message: $message))
        .onAppear {
            if TodayDebug.flag("-sampleMessages") { message = MLMessage(ok: false, text: "Could not save: Couldn’t reach the log. Check your connection.") }
        }
    }

    private func send(_ earned: Bool) {
        guard !busy else { return }
        busy = true
        message = nil
        Task {
            let m = await MLWrite.send(store, "earn_it", ["earned": earned], success: earned ? "Earned it." : "Marked as not earned.")
            busy = false
            withAnimation { message = m }
        }
    }
}

struct MLDoseForm: View {
    @Binding var open: Bool
    @Environment(LogStore.self) private var store
    // nil means "the default from the data", so defaults follow a refresh and come back after a save.
    @State private var compound: String?
    @State private var mgText: String?
    @State private var unitsText: String?
    @State private var site: String?
    @State private var skipped = false
    @State private var notes = ""
    @State private var takenAt = Date()
    @State private var timeEdited = false
    @State private var busy = false
    @State private var message: MLMessage?

    static let compounds = [MLOption(value: "tirzepatide", label: "Tirzepatide"), MLOption(value: "retatrutide", label: "Retatrutide")]
    static let sema = MLOption(value: "semaglutide", label: "Semaglutide")
    static let tesa = MLOption(value: "tesamorelin", label: "Tesamorelin")
    /// New vials offer every compound. Logging a dose still starts from `compounds`.
    static let vialCompounds = compounds + [sema, tesa]
    /// `base`, plus the compound already on the row so an older value still shows.
    static func compoundChoices(_ base: [MLOption] = compounds, including current: String) -> [MLOption] {
        var list = base
        if !list.contains(where: { $0.value == current }) {
            list.append(MLOption(value: current, label: MLFmt.cap(current)))
        }
        return list
    }

    private var active: ProtocolRow? { store.dashboard?.protocols.first { $0.status == "active" } }
    private var rot: SiteRotation? { store.dashboard.map { Analytics.siteRotation($0) } }
    private var defaultCompound: String {
        let fallback = store.dashboard?.regimens.first(where: { Dose.isGLP1($0.compound) })?.compound
            ?? store.dashboard?.doses.last?.compound ?? "tirzepatide"
        let c = active?.compound ?? fallback
        return compoundOptions.contains { $0.value == c } ? c : (compoundOptions.first?.value ?? "tirzepatide")
    }
    private var compoundValue: String { compound ?? defaultCompound }
    /// Daily peptides (tesamorelin) once a regimen for one exists.
    private var regimen: Regimen? { store.dashboard?.regimens.first { ($0.compound ?? "") == compoundValue } }
    private var isPeptide: Bool { !Dose.isGLP1(compoundValue) }
    private var compoundOptions: [MLOption] {
        let d = store.dashboard
        let hasTesa = d?.regimens.contains { $0.compound == "tesamorelin" } ?? false
        let hasSema = (d?.regimens.contains { $0.compound == "semaglutide" } ?? false)
            || (d?.doses.contains { $0.compound == "semaglutide" } ?? false)
        return Self.compounds + (hasSema ? [Self.sema] : []) + (hasTesa ? [Self.tesa] : [])
    }
    private var mgValue: String {
        if let mgText { return mgText }
        if isPeptide { return MLNum.plain(regimen?.doseMg) }
        return MLNum.plain(active?.typicalDoseMg ?? 3)
    }
    private var unitsValue: String {
        if let unitsText { return unitsText }
        if isPeptide { return MLNum.plain(regimen?.drawUnits.map { $0.rounded() }) }
        return MLNum.plain(active?.units)
    }
    private var siteValue: String {
        if let site { return site }
        if isPeptide, let d = store.dashboard { return Analytics.nextBellySite(d, compound: compoundValue) }
        return rot?.next ?? rot?.lastSite ?? ""
    }
    private var siteOptions: [String] { isPeptide ? Sites.belly : Sites.all }

    /// The strength of the vial in play for this compound: an open vial first, then any vial,
    /// then a regimen's mix. Units are U-100, so 100 units is 1 mL.
    private var concentrationMgPerMl: Double? {
        MLStrength.concentration(compound: compoundValue, in: store.dashboard,
                                 fallback: regimen?.concentrationMgPerMl)
    }

    private var strengthNote: String? { MLStrength.note(concentration: concentrationMgPerMl, units: unitsValue) }

    /// Typing units fills the mg, and typing mg fills the units, once a vial strength is known.
    private func fillMg(fromUnits text: String) {
        if let mg = MLStrength.mg(units: text, concentration: concentrationMgPerMl) { mgText = mg }
    }

    private func fillUnits(fromMg text: String) {
        if let u = MLStrength.units(mg: text, concentration: concentrationMgPerMl) { unitsText = u }
    }

    var body: some View {
        let hint = rot?.next.map { "Suggested site: \(MLFmt.site($0))" } ?? "Pick the site you used"
        MLFold("Log a dose", hint: hint, open: $open) {
            VStack(alignment: .leading, spacing: 16) {
                MLField("Compound") {
                    Picker("Compound", selection: Binding(get: { compoundValue }, set: { compound = $0; mgText = nil; unitsText = nil; site = nil })) {
                        ForEach(compoundOptions, id: \.self) { o in Text(o.label).tag(o.value) }
                    }
                    .pickerStyle(.segmented)
                }
                HStack(alignment: .top, spacing: 12) {
                    MLInput(label: "Dose (mg)", text: Binding(get: { mgValue }, set: { mgText = $0; fillUnits(fromMg: $0) }), keyboard: .decimalPad)
                    MLInput(label: "Units (optional)", text: Binding(get: { unitsValue }, set: { unitsText = $0; fillMg(fromUnits: $0) }), keyboard: .numberPad)
                }
                if let strengthNote { Caption(strengthNote) }
                MLField("Injection site") {
                    MLChips(options: siteOptions.map { MLOption(value: $0, label: MLFmt.site($0)) },
                            value: Binding(get: { siteValue }, set: { site = $0 }), grid: true)
                }
                timeRow
                Toggle(isOn: $skipped) {
                    Text("Mark as skipped").foregroundStyle(LogColor.ink)
                }
                .tint(LogColor.good)
                MLInput(label: "Notes", text: $notes)
                MLSaveButton(title: "Save dose", busy: busy, action: save)
                MLMessageView(message: message)
            }
        }
        .modifier(MLAutoClear(message: $message))
    }

    private var timeRow: some View {
        HStack(spacing: 10) {
            Text("Time").font(.subheadline).foregroundStyle(LogColor.ink2)
            Spacer(minLength: 8)
            if timeEdited {
                DatePicker("Time taken", selection: $takenAt, in: ...Date(), displayedComponents: [.date, .hourAndMinute])
                    .labelsHidden()
                    .environment(\.timeZone, LogTime.zone)
                Button("Now") { timeEdited = false }
                    .font(.subheadline)
            } else {
                Text("Now").font(.subheadline).foregroundStyle(LogColor.ink)
                Button("Change") {
                    takenAt = Date()
                    timeEdited = true
                }
                .font(.subheadline)
            }
        }
    }

    private func save() {
        guard !busy else { return }
        let comp = compoundValue
        let dose = MLNum.text(mgValue)
        let u = MLNum.text(unitsValue)
        let n = trimmed(notes)
        var payload: [String: Any] = ["compound": comp, "skipped": skipped]
        if !skipped {
            if dose.isEmpty {
                withAnimation { message = MLMessage(ok: false, text: "Enter a dose in mg, or mark the shot as skipped.") }
                return
            }
            payload["dose_mg"] = dose
        } else if !dose.isEmpty {
            payload["dose_mg"] = dose
        }
        if !u.isEmpty { payload["units"] = u }
        if !siteValue.isEmpty { payload["site"] = siteValue }
        if !n.isEmpty { payload["notes"] = n }
        if timeEdited { payload["taken_at"] = MLTime.iso(min(takenAt, Date())) }
        let success = skipped ? "Logged a skipped dose." : "Logged \(comp) \(dose) mg."
        busy = true
        message = nil
        Task {
            let m = await MLWrite.send(store, "dose_log", payload, success: success)
            busy = false
            withAnimation { message = m }
            if m.ok {
                compound = nil; mgText = nil; unitsText = nil; site = nil
                skipped = false; notes = ""; timeEdited = false
            }
        }
    }
}

struct MLSideEffectForm: View {
    @Binding var open: Bool
    @Environment(LogStore.self) private var store
    @State private var effect = ""
    @State private var severity: Int? = 5
    @State private var notes = ""
    @State private var busy = false
    @State private var message: MLMessage?

    var body: some View {
        MLFold("Side effect", hint: "Name it and rate it 1 to 10", open: $open) {
            VStack(alignment: .leading, spacing: 16) {
                MLInput(label: "Effect", text: $effect, placeholder: "Headache, nausea…", maxLength: 80)
                MLScale(label: "Severity", value: $severity)
                MLInput(label: "Notes", text: $notes)
                MLSaveButton(title: "Save side effect", busy: busy, action: save)
                MLMessageView(message: message)
            }
        }
        .modifier(MLAutoClear(message: $message))
    }

    private func save() {
        guard !busy else { return }
        let name = trimmed(effect)
        if name.isEmpty { withAnimation { message = MLMessage(ok: false, text: "Name the side effect.") }; return }
        var payload: [String: Any] = ["effect": name, "severity": String(severity ?? 5)]
        let n = trimmed(notes)
        if !n.isEmpty { payload["notes"] = n }
        busy = true
        message = nil
        Task {
            let m = await MLWrite.send(store, "side_effect_upsert", payload, success: "Logged \(name).")
            busy = false
            withAnimation { message = m }
            if m.ok { effect = ""; severity = 5; notes = "" }
        }
    }
}

struct MLMeasurementForm: View {
    @Binding var open: Bool
    @Environment(LogStore.self) private var store
    @State private var metric = "waist"
    @State private var value = ""
    @State private var unit = "in"
    @State private var busy = false
    @State private var message: MLMessage?
    @State private var deleting: LogCore.Measurement?

    private var recentMeasurements: [LogCore.Measurement] {
        (store.dashboard?.measurements ?? [])
            .filter { $0.id != nil }
            .sorted { ($0.measuredDate ?? .distantPast) > ($1.measuredDate ?? .distantPast) }
            .prefix(3)
            .map { $0 }
    }

    static let metrics = [
        MLOption(value: "waist", label: "Waist"), MLOption(value: "chest", label: "Chest"),
        MLOption(value: "hip", label: "Hip"), MLOption(value: "neck", label: "Neck"),
        MLOption(value: "thigh", label: "Thigh"), MLOption(value: "arm", label: "Arm"),
        MLOption(value: "body_fat_pct", label: "Body fat %"), MLOption(value: "lean_mass_lb", label: "Lean mass (lb)"),
    ]
    static let units = ["in", "cm", "lb", "kg", "%"]

    var body: some View {
        MLFold("Measurement", hint: "Waist, chest, hip and more", open: $open) {
            VStack(alignment: .leading, spacing: 16) {
                MLField("Metric") {
                    Picker("Metric", selection: $metric) {
                        ForEach(Self.metrics, id: \.self) { o in Text(o.label).tag(o.value) }
                    }
                    .pickerStyle(.menu)
                    .tint(LogColor.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .modifier(MLInputStyle())
                }
                MLInput(label: "Value", text: $value, keyboard: .decimalPad)
                MLField("Unit") {
                    Picker("Unit", selection: $unit) {
                        ForEach(Self.units, id: \.self) { u in Text(u).tag(u) }
                    }
                    .pickerStyle(.segmented)
                }
                MLSaveButton(title: "Save measurement", busy: busy, action: save)
                MLMessageView(message: message)
                if !recentMeasurements.isEmpty {
                    MLHairline()
                    VStack(spacing: 0) {
                        ForEach(recentMeasurements, id: \.id) { row in
                            let label = Self.metrics.first { $0.value == row.metric }?.label ?? MLFmt.cap(row.metric)
                            let val = "\(Fmt.num(row.value, 1)) \(row.unit ?? "")".trimmingCharacters(in: .whitespaces)
                            RemovableEntryRow(title: "\(label): \(val)", subtitle: row.measuredDate.map(MLFmt.day), busy: busy) {
                                deleting = row
                            }
                        }
                    }
                }
            }
        }
        .confirmationDialog("Delete this measurement?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            if let item = deleting, let id = item.id {
                Button("Delete", role: .destructive) {
                    deleting = nil
                    busy = true
                    Task {
                        let m = await MLWrite.send(store, "measurement_delete", ["id": id], success: "Measurement deleted.")
                        busy = false
                        withAnimation { message = m }
                    }
                }
            }
        }
        .modifier(MLAutoClear(message: $message))
    }

    private func save() {
        guard !busy else { return }
        let v = MLNum.text(value)
        if v.isEmpty { withAnimation { message = MLMessage(ok: false, text: "Enter a measurement.") }; return }
        let payload: [String: Any] = ["metric": metric, "value": v, "unit": unit]
        busy = true
        message = nil
        Task {
            let m = await MLWrite.send(store, "measurement", payload, success: "Saved measurement.")
            busy = false
            withAnimation { message = m }
            if m.ok { metric = "waist"; value = ""; unit = "in" }
        }
    }
}

/// Fields both vial entry points edit, and the payload they both send.
struct MLVialDraft {
    var compound = "tirzepatide"
    var label = ""
    var totalMg = ""
    var totalUnits = ""
    var conc = ""
    var expires: Date?
    var notes = ""

    init() {}

    init(_ vial: Vial) {
        compound = vial.compound ?? "tirzepatide"
        label = vial.label ?? ""
        totalMg = MLNum.plain(vial.totalMg)
        totalUnits = MLNum.plain(vial.totalUnits)
        conc = MLNum.plain(vial.concentrationMgPerMl)
        expires = vial.expiredOn.flatMap { $0.isEmpty ? nil : LogTime.noon($0) }
        notes = vial.notes ?? ""
    }

    /// Nil when total mg and total units are both empty.
    /// An edit passes `clearBlanks` so an emptied label or note is wiped.
    func payload(clearBlanks: Bool = false) -> [String: Any]? {
        let mg = MLNum.text(totalMg)
        let units = MLNum.text(totalUnits)
        guard !mg.isEmpty || !units.isEmpty else { return nil }
        let l = trimmed(label)
        let n = trimmed(notes)
        var payload: [String: Any] = ["compound": compound]
        if clearBlanks || !l.isEmpty { payload["label"] = l }
        if !mg.isEmpty { payload["total_mg"] = mg }
        if !units.isEmpty { payload["total_units"] = units }
        let c = MLNum.text(conc)
        if !c.isEmpty { payload["concentration_mg_per_ml"] = c }
        if let e = expires { payload["expired_on"] = LogTime.dayKey(e) }
        if clearBlanks || !n.isEmpty { payload["notes"] = n }
        return payload
    }
}

struct MLVialFields: View {
    @Binding var draft: MLVialDraft
    var remainingMg: Binding<String>? = nil
    var remainingUnits: Binding<String>? = nil
    var opened: Binding<Bool>? = nil
    var openedLabel = "Started"

    private var compounds: [MLOption] {
        MLDoseForm.compoundChoices(MLDoseForm.vialCompounds, including: draft.compound)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            MLField("Compound") {
                Picker("Compound", selection: $draft.compound) {
                    ForEach(compounds, id: \.self) { o in Text(o.label).tag(o.value) }
                }
                .pickerStyle(.segmented)
            }
            MLInput(label: "Label (optional)", text: $draft.label, maxLength: 80)
            HStack(alignment: .top, spacing: 12) {
                MLInput(label: "Total mg", text: $draft.totalMg, keyboard: .decimalPad)
                MLInput(label: "Total units", text: $draft.totalUnits, keyboard: .numberPad)
            }
            if let remainingMg, let remainingUnits {
                HStack(alignment: .top, spacing: 12) {
                    MLInput(label: "Mg left", text: remainingMg, keyboard: .decimalPad)
                    MLInput(label: "Units left", text: remainingUnits, keyboard: .numberPad)
                }
            }
            MLInput(label: "Concentration (mg/mL, optional)", text: $draft.conc, keyboard: .decimalPad)
            MLField("Expires on") {
                HStack {
                    if let e = draft.expires {
                        DatePicker("Expires on", selection: Binding(get: { e }, set: { draft.expires = $0 }), displayedComponents: .date)
                            .labelsHidden()
                            .environment(\.timeZone, LogTime.zone)
                        Spacer()
                        Button("Clear") { draft.expires = nil }.font(.subheadline)
                    } else {
                        Button("Add a date") { draft.expires = Date() }.font(.subheadline)
                        Spacer()
                    }
                }
            }
            if let opened {
                Toggle(isOn: opened) {
                    Text(openedLabel).foregroundStyle(LogColor.ink)
                }
                .tint(LogColor.good)
            }
            MLInput(label: "Notes", text: $draft.notes, maxLength: 2000)
        }
    }
}

struct MLVialForm: View {
    @Binding var open: Bool
    @Environment(LogStore.self) private var store
    @State private var draft = MLVialDraft()
    @State private var busy = false
    @State private var message: MLMessage?

    var body: some View {
        MLFold("Start a vial", hint: "Track supply runway", open: $open) {
            VStack(alignment: .leading, spacing: 16) {
                MLVialFields(draft: $draft)
                MLSaveButton(title: "Save vial", busy: busy, action: save)
                MLMessageView(message: message)
            }
        }
        .modifier(MLAutoClear(message: $message))
    }

    private func save() {
        guard !busy else { return }
        guard let payload = draft.payload() else {
            withAnimation { message = MLMessage(ok: false, text: "Enter total mg or total units.") }
            return
        }
        busy = true
        message = nil
        Task {
            let m = await MLWrite.send(store, "vial_start", payload, success: "Vial added.")
            busy = false
            withAnimation { message = m }
            if m.ok { draft = MLVialDraft() }
        }
    }
}

struct MLReconForm: View {
    @Binding var open: Bool
    @Environment(LogStore.self) private var store
    @State private var vialMg = ""
    @State private var diluent = "1"
    @State private var wantMg = ""

    static let idle = "This stays on your device and is not saved. Assumes 100 units = 1 mL."

    var body: some View {
        MLFold("Reconstitution calculator", hint: "Units to draw for a dose. Not saved", open: $open) {
            VStack(alignment: .leading, spacing: 16) {
                Caption(Self.mixNote(store.dashboard))
                MLInput(label: "Vial amount (mg)", text: $vialMg, keyboard: .decimalPad)
                MLInput(label: "Diluent (mL)", text: $diluent, keyboard: .decimalPad)
                MLInput(label: "Desired dose (mg)", text: $wantMg, keyboard: .decimalPad)
                Text(result)
                    .font(.subheadline)
                    .foregroundStyle(LogColor.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                    .background(LogColor.surface2, in: RoundedRectangle(cornerRadius: LogMetric.innerRadius, style: .continuous))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.updatesFrequently)
            }
        }
    }

    private var result: String {
        let v = MLNum.double(vialMg) ?? 0
        let m = MLNum.double(diluent) ?? 0
        let w = MLNum.double(wantMg) ?? 0
        guard v > 0, m > 0, w > 0 else { return Self.idle }
        let units = (w / v) * m * 100
        let conc = v / m
        return "Draw \(Fmt.num(units, 1)) units. That’s \(Fmt.num(conc, 2)) mg/mL after mixing. Not saved."
    }

    static func mixNote(_ d: Dashboard?) -> String {
        let p = d.flatMap { Analytics.protocolRow($0, "retatrutide") }
        guard let units = p?.units, let mg = p?.typicalDoseMg, units > 0 else {
            return "For the retatrutide start: mix the vial with 1 mL, then use the units in your plan."
        }
        let conc = mg / (units / 100)
        return "For the retatrutide start: \(Fmt.num(units, 0)) units is \(Fmt.num(mg, 1)) mg at \(Fmt.num(conc, 0)) mg/mL (a \(Fmt.num(conc, 0)) mg vial mixed with 1 mL)."
    }
}

enum MLAppVersion {
    static var text: String {
        let info = Bundle.main.infoDictionary ?? [:]
        guard let v = info["CFBundleShortVersionString"] as? String, !v.isEmpty, v != "dev" else { return "Log, development copy" }
        let b = (info["CFBundleVersion"] as? String).flatMap { $0.isEmpty ? nil : " (build \($0))" } ?? ""
        return "Log \(v)\(b)"
    }
}
