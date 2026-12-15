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
        var top: [(Date, WeightEntry)] = []
        for w in store.dashboard?.weights ?? [] where w.id != nil {
            let at = w.measuredDate ?? .distantPast
            if top.count < 3 || at > top[top.count - 1].0 {
                let idx = top.firstIndex { at > $0.0 } ?? top.count
                top.insert((at, w), at: idx)
                if top.count > 3 { top.removeLast() }
            }
        }
        return top.map(\.1)
    }

    /// Placeholder for the weight field: the last weigh-in as a gray hint, or nothing.
    /// A "0.0" placeholder looked like a real value.
    static func hint(lastWeight: Double?) -> String {
        guard let lb = lastWeight, lb > 0 else { return "" }
        return Fmt.num(lb, 1)
    }

    var body: some View {
        LogCard("Weigh-in") {
            MLInput(label: "Weight (lb)", text: $weight, placeholder: Self.hint(lastWeight: recentWeights.first?.weightLb), keyboard: .decimalPad, big: true, identifier: "weigh.weight")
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
                    HStack(spacing: 6) {
                        if cur?.earned == true {
                            Image(systemName: "checkmark.circle.fill").font(.subheadline)
                        }
                        Text("Yes, earned it").font(.headline)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .tint(LogColor.accent)
                Button { send(false) } label: {
                    HStack(spacing: 6) {
                        if cur?.earned == false {
                            Image(systemName: "xmark.circle.fill").font(.subheadline)
                        }
                        Text("Not today").font(.headline)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .tint(cur?.earned == false ? LogColor.crit : LogColor.accent)
            }
            .disabled(busy)
            MLMessageView(message: message)
        }
        .modifier(MLAutoClear(message: $message))
        .onAppear {
            if TodayDebug.flag("-sampleMessages") { message = MLMessage(ok: false, text: "Couldn’t reach the log. Check your connection.") }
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
    /// The base compounds, plus the one already on the row so an older value still shows.
    static func compoundChoices(including current: String) -> [MLOption] {
        var list = compounds
        if !list.contains(where: { $0.value == current }) {
            list.append(MLOption(value: current, label: Compounds.label(current)))
        }
        return list
    }
    static let tesa = MLOption(value: "tesamorelin", label: "Tesamorelin")
    static let sema = MLOption(value: "semaglutide", label: "Semaglutide")
    static let vialCompounds = compounds + [sema, tesa]
    static func vialCompoundChoices(including current: String) -> [MLOption] {
        var list = vialCompounds
        if !current.isEmpty, !list.contains(where: { $0.value == current }) {
            list.append(MLOption(value: current, label: MLFmt.cap(current)))
        }
        return list
    }
    static let belly = ["Abd UR", "Abd LR", "Abd LL", "Abd UL"]

    private var active: ProtocolRow? { store.dashboard?.protocols.first { $0.status == "active" } }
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
        var list = Self.compounds + (hasSema ? [Self.sema] : []) + (hasTesa ? [Self.tesa] : [])
        // Any other known peptide you keep vials or a regimen for.
        let held = (d?.regimens.compactMap(\.compound) ?? []) + (d?.vials.compactMap(\.compound) ?? [])
        for c in held where Compounds.isKnown(c) && !list.contains(where: { $0.value == c }) {
            list.append(MLOption(value: c, label: Compounds.label(c)))
        }
        return list
    }
    private var planned: DosePlanRow? {
        guard let data = store.medicationDashboard else { return nil }
        let reference = timeEdited ? takenAt : (TodayDebug.now ?? Date())
        return Analytics.loggingSlot(data, compound: compoundValue, at: reference)
    }
    private var mgValue: String {
        if let mgText { return mgText }
        if isPeptide { return MLNum.plain(regimen?.doseMg) }
        return MLNum.plain(planned?.doseMg)
    }
    private var unitsValue: String {
        if let unitsText { return unitsText }
        if isPeptide { return MLNum.plain(regimen?.drawUnits.map { $0.rounded() }) }
        return MLNum.plain(planned?.units)
    }
    private var siteValue: String {
        if let site { return site }
        return store.medicationDashboard.flatMap { Analytics.nextSite($0, compound: compoundValue) } ?? ""
    }
    private var siteOptions: [String] { isPeptide ? Self.belly : Sites.all }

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
        let hint = siteValue.isEmpty ? "Pick the site you used" : "Suggested site: \(MLFmt.site(siteValue))"
        MLFold("Log a dose", hint: hint, icon: "syringe", open: $open) {
            VStack(alignment: .leading, spacing: 16) {
                MLField("Compound") {
                    MLCompoundPicker(options: compoundOptions, selection: Binding(get: { compoundValue }, set: { compound = $0; mgText = nil; unitsText = nil; site = nil }))
                }
                HStack(alignment: .top, spacing: 12) {
                    MLInput(label: "Dose (mg)", text: Binding(get: { mgValue }, set: { mgText = $0; fillUnits(fromMg: $0) }), keyboard: .decimalPad)
                    MLInput(label: "Units (optional)", text: Binding(get: { unitsValue }, set: { unitsText = $0; fillMg(fromUnits: $0) }), keyboard: .decimalPad)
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
                .tint(LogColor.accent)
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
        if !skipped, !siteValue.isEmpty { payload["site"] = siteValue }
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
    @State private var quickNote = ""
    @State private var excludedCodes: Set<String> = []
    @State private var effect = ""
    @State private var severity: Int? = 5
    @State private var notes = ""
    @State private var busy = false
    @State private var message: MLMessage?

    private var parsed: SymptomParseResult {
        SymptomParser.parse(quickNote, defaultSeverity: severity ?? 5)
    }

    private var selectedParsed: [ParsedSymptom] {
        parsed.active.filter { !excludedCodes.contains($0.icpc3Code) }
    }

    var body: some View {
        MLFold("Side effect", hint: "Type a quick note or pick an effect", icon: "waveform.path.ecg", open: $open) {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    MLInput(label: "Quick note (understands “no …”)", text: $quickNote, placeholder: "Mild nausea after shot, no headache…", maxLength: 240, identifier: "side.quickNote")
                    if !parsed.isEmpty {
                        parsedPreview
                    }
                }
                MLHairline()
                MLInput(label: "Effect (manual)", text: $effect, placeholder: "Headache, nausea…", maxLength: 80)
                MLScale(label: "Severity", value: $severity)
                MLInput(label: "Notes", text: $notes)
                MLSaveButton(title: saveButtonTitle, busy: busy, action: save)
                MLMessageView(message: message)
            }
        }
        .onChange(of: quickNote) { _, _ in
            excludedCodes = excludedCodes.intersection(Set(parsed.active.map(\.icpc3Code)))
        }
        .modifier(MLAutoClear(message: $message))
    }

    private var saveButtonTitle: String {
        if trimmed(effect).isEmpty && !selectedParsed.isEmpty {
            return selectedParsed.count == 1 ? "Save \(selectedParsed[0].name.lowercased())" : "Save \(selectedParsed.count) symptoms"
        }
        return "Save side effect"
    }

    private var parsedPreview: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !parsed.active.isEmpty {
                FlowLayout(spacing: 6, lineSpacing: 6) {
                    ForEach(parsed.active) { item in
                        let included = !excludedCodes.contains(item.icpc3Code)
                        Button {
                            if included { excludedCodes.insert(item.icpc3Code) }
                            else { excludedCodes.remove(item.icpc3Code) }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: included ? "checkmark.circle.fill" : "circle")
                                    .font(.caption2)
                                Text("\(item.name) · \(item.severity)/10")
                                    .font(.caption.weight(.semibold))
                                Text(item.icpc3Code)
                                    .font(.caption2.monospaced())
                                    .opacity(0.75)
                            }
                            .foregroundStyle(included ? LogColor.goodInk : LogColor.ink2)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(included ? LogColor.goodSoft : LogColor.surface2, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            if !parsed.negated.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "minus.circle")
                        .font(.caption)
                        .foregroundStyle(LogColor.ink2)
                    Text("Skipped (negated): \(parsed.negated.map(\.name).joined(separator: ", "))")
                        .font(.caption)
                        .foregroundStyle(LogColor.ink2)
                }
            }
            if !parsed.vitals.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "heart.text.square")
                        .font(.caption)
                        .foregroundStyle(LogColor.link)
                    Text("Noted in text: \(parsed.vitals.map { "\($0.kind) \($0.summary)" }.joined(separator: " · "))")
                        .font(.caption)
                        .foregroundStyle(LogColor.ink2)
                }
            }
        }
    }

    private func save() {
        guard !busy else { return }
        let manualName = trimmed(effect)
        if !manualName.isEmpty {
            var payload: [String: Any] = ["effect": manualName, "severity": String(severity ?? 5)]
            let combinedNotes = [trimmed(notes), trimmed(quickNote)].filter { !$0.isEmpty }.joined(separator: " · ")
            if !combinedNotes.isEmpty { payload["notes"] = combinedNotes }
            busy = true
            message = nil
            Task {
                let m = await MLWrite.send(store, "side_effect_upsert", payload, success: "Logged \(manualName).")
                busy = false
                withAnimation { message = m }
                if m.ok { effect = ""; severity = 5; notes = ""; quickNote = ""; excludedCodes = [] }
            }
            return
        }

        let toSave = selectedParsed
        guard !toSave.isEmpty else {
            withAnimation { message = MLMessage(ok: false, text: "Name the side effect or describe an active symptom.") }
            return
        }
        busy = true
        message = nil
        let rawNote = trimmed(quickNote)
        let extra = trimmed(notes)
        Task {
            var lastMessage = MLMessage(ok: true, text: "")
            var savedNames: [String] = []
            for item in toSave {
                let noteParts = ["[\(item.icpc3Code)]", rawNote, extra].filter { !$0.isEmpty }
                let payload: [String: Any] = [
                    "effect": item.name,
                    "severity": String(item.severity),
                    "notes": noteParts.joined(separator: " · "),
                ]
                let m = await MLWrite.send(store, "side_effect_upsert", payload, success: "Logged \(item.name).")
                lastMessage = m
                if m.ok { savedNames.append(item.name) }
                else { break }
            }
            busy = false
            if savedNames.count == toSave.count {
                let summary = savedNames.count == 1 ? "Logged \(savedNames[0])." : "Logged \(savedNames.joined(separator: ", "))."
                withAnimation { message = MLMessage(ok: true, text: summary) }
                quickNote = ""; excludedCodes = []; notes = ""; severity = 5
            } else {
                withAnimation { message = lastMessage }
            }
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
        var top: [(Date, LogCore.Measurement)] = []
        for m in store.dashboard?.measurements ?? [] where m.id != nil {
            let at = m.measuredDate ?? .distantPast
            if top.count < 3 || at > top[top.count - 1].0 {
                let idx = top.firstIndex { at > $0.0 } ?? top.count
                top.insert((at, m), at: idx)
                if top.count > 3 { top.removeLast() }
            }
        }
        return top.map(\.1)
    }

    static let metrics = [
        MLOption(value: "waist", label: "Waist"), MLOption(value: "chest", label: "Chest"),
        MLOption(value: "hip", label: "Hip"), MLOption(value: "neck", label: "Neck"),
        MLOption(value: "thigh", label: "Thigh"), MLOption(value: "arm", label: "Arm"),
        MLOption(value: "body_fat_pct", label: "Body fat"), MLOption(value: "lean_mass_lb", label: "Lean mass"),
    ]

    /// Units that make sense for a metric. Body measurements are lengths; body fat is a
    /// percentage; lean mass is stored and charted in pounds, so it only takes lb.
    static func units(for metric: String) -> [String] {
        switch metric {
        case "body_fat_pct": return ["%"]
        case "lean_mass_lb": return ["lb"]
        default: return ["in", "cm"]
        }
    }

    /// "Waist: 38.5 in", "Body fat: 35.2%", "Lean mass: 154.6 lb".
    static func rowTitle(metric: String?, value: Double?, unit: String?) -> String {
        let label = metrics.first { $0.value == metric }?.label ?? MLFmt.cap(metric)
        let number = Fmt.num(value, 1)
        let u = (unit ?? "").trimmingCharacters(in: .whitespaces)
        if u.isEmpty { return "\(label): \(number)" }
        return u == "%" ? "\(label): \(number)%" : "\(label): \(number) \(u)"
    }

    var body: some View {
        MLFold("Measurement", hint: "Waist, chest, hip and more", icon: "ruler", open: $open) {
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
                let units = Self.units(for: metric)
                MLInput(label: units.count == 1 ? "Value (\(units[0]))" : "Value", text: $value, keyboard: .decimalPad)
                if units.count > 1 {
                    MLField("Unit") {
                        Picker("Unit", selection: $unit) {
                            ForEach(units, id: \.self) { u in Text(u).tag(u) }
                        }
                        .pickerStyle(.segmented)
                    }
                }
                MLSaveButton(title: "Save measurement", busy: busy, action: save)
                MLMessageView(message: message)
                if !recentMeasurements.isEmpty {
                    MLHairline()
                    VStack(spacing: 0) {
                        ForEach(recentMeasurements, id: \.id) { row in
                            RemovableEntryRow(title: Self.rowTitle(metric: row.metric, value: row.value, unit: row.unit), subtitle: row.measuredDate.map(MLFmt.day), busy: busy) {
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
        .onChange(of: metric) { _, new in unit = Self.unit(unit, for: new) }
        .modifier(MLAutoClear(message: $message))
    }

    /// Keeps the chosen unit when it fits the metric (in or cm across body measurements),
    /// otherwise falls back to the metric's first unit.
    static func unit(_ current: String, for metric: String) -> String {
        let allowed = units(for: metric)
        return allowed.contains(current) ? current : allowed[0]
    }

    private func save() {
        guard !busy else { return }
        let v = MLNum.text(value)
        if v.isEmpty { withAnimation { message = MLMessage(ok: false, text: "Enter a measurement.") }; return }
        let payload: [String: Any] = ["metric": metric, "value": v, "unit": Self.unit(unit, for: metric)]
        busy = true
        message = nil
        Task {
            let m = await MLWrite.send(store, "measurement", payload, success: "Saved measurement.")
            busy = false
            withAnimation { message = m }
            if m.ok { metric = "waist"; value = ""; unit = Self.unit(unit, for: "waist") }
        }
    }
}

struct MLVialForm: View {
    @Binding var open: Bool
    @Environment(LogStore.self) private var store
    @State private var adding: VialAddRequest?

    var body: some View {
        MLFold("Add vials", hint: "Stock or in-use, one or many", icon: "cross.vial", open: $open) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Add a batch of sealed vials (10 at a time or more), or a vial you’re already using.")
                    .font(.subheadline)
                    .foregroundStyle(LogColor.ink2)
                HStack(spacing: 10) {
                    Button {
                        adding = VialAddRequest(mode: .stock)
                    } label: {
                        Label("Sealed stock", systemImage: "shippingbox")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .accessibilityIdentifier("log.vials.stock")
                    Button {
                        adding = VialAddRequest(mode: .live)
                    } label: {
                        Label("In use", systemImage: "drop.fill")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .accessibilityIdentifier("log.vials.live")
                }
            }
        }
        .sheet(item: $adding) { VialEditSheet(vial: nil, request: $0).environment(store) }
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
        MLFold("Reconstitution calculator", hint: "Units to draw for a dose. Not saved", icon: "function", open: $open) {
            VStack(alignment: .leading, spacing: 16) {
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


}

enum MLAppVersion {
    static var text: String { text(Bundle.main.infoDictionary ?? [:]) }

    /// "Log 2.0 (build 247, a1b2c3d)". Development copies keep their build and commit too, so a
    /// tester can always tell which IPA they're on. The placeholder build "1" is left out.
    static func text(_ info: [String: Any]) -> String {
        func value(_ key: String) -> String? {
            guard let s = info[key] as? String, !s.isEmpty, !s.hasPrefix("$(") else { return nil }
            return s
        }
        let version = value("CFBundleShortVersionString").flatMap { $0 == "dev" ? nil : $0 }
        let name = version.map { "Log \($0)" } ?? "Log, development copy"
        let build = value("CFBundleVersion").flatMap { $0 == "1" ? nil : "build \($0)" }
        let commit = value("LogGitCommit").map { String($0.prefix(7)) }
        let details = [build, commit].compactMap { $0 }
        return details.isEmpty ? name : "\(name) (\(details.joined(separator: ", ")))"
    }
}
