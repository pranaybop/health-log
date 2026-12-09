import SwiftUI
import LogCore

/// Every dose as a step on a line; a filled dot marks where the dose changed. Tapping a step
/// opens it to edit or delete, like Dosing history.
struct MLTitrationCard: View {
    let data: Dashboard
    @Environment(LogStore.self) private var store
    @State private var editing: Dose?

    var body: some View {
        let steps = Analytics.titrationHistory(data.doses)
        LogCard("Titration history") {
            if steps.isEmpty {
                EmptyNote("No doses yet.")
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(Array(steps.enumerated()), id: \.element.id) { i, s in
                        let prev = i > 0 ? steps[i - 1].mg : nil
                        if s.dose.id != nil {
                            Button { editing = s.dose } label: { row(s, prev: prev, first: i == 0) }
                                .buttonStyle(.plain)
                                .accessibilityHint("Opens this dose to edit or delete")
                        } else {
                            row(s, prev: prev, first: i == 0)
                        }
                    }
                }
                .padding(.leading, 18)
                .background(alignment: .topLeading) {
                    Rectangle().fill(LogColor.hairline).frame(width: 2)
                        .padding(.leading, 4).padding(.vertical, 6)
                }
                Caption("Tap a dose to edit or delete it. A blue dot marks a new dose.")
            }
        }
        .sheet(item: Binding(get: { editing.map(EditingDose.init) }, set: { editing = $0?.dose })) {
            DoseEditSheet(dose: $0.dose).environment(store)
        }
    }

    private struct EditingDose: Identifiable {
        let dose: Dose
        var id: String { dose.id ?? "" }
    }

    /// "Started", "Up from 2.0 mg", "Down from 3.0 mg", or nil when the dose didn't change.
    private func note(_ s: TitrationStep, prev: Double?, first: Bool) -> String? {
        guard s.changed, let mg = s.mg else { return nil }
        if first { return "Started" }
        guard let prev else { return "New dose" }
        if mg > prev { return "Up from \(Fmt.num(prev, 1)) mg" }
        if mg < prev { return "Down from \(Fmt.num(prev, 1)) mg" }
        return "New dose"
    }

    private func row(_ s: TitrationStep, prev: Double?, first: Bool) -> some View {
        let d = s.dose
        let what = d.skipped == true ? "Skipped \(MLFmt.cap(d.compound))" : "\(Fmt.num(s.mg, 1)) mg \(MLFmt.cap(d.compound))"
        return HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(d.takenDate.map(MLFmt.day) ?? "—").font(.footnote).foregroundStyle(LogColor.ink2)
                Text(what).font(.subheadline.weight(.semibold)).foregroundStyle(LogColor.ink)
                let bits = [note(s, prev: prev, first: first), d.site.flatMap { $0.isEmpty ? nil : MLFmt.site($0) }].compactMap { $0 }
                if !bits.isEmpty {
                    Text(bits.joined(separator: " · ")).font(.footnote).foregroundStyle(LogColor.ink2)
                }
            }
            Spacer(minLength: 8)
            if d.id != nil {
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(LogColor.axis)
            }
        }
        .contentShape(Rectangle())
        .overlay(alignment: .topLeading) {
            Circle().fill(s.changed ? LogColor.s3 : LogColor.axis)
                .frame(width: 10, height: 10)
                .overlay(Circle().stroke(LogColor.surface, lineWidth: 2))
                .offset(x: -18, y: 4)
        }
        .accessibilityElement(children: .combine)
    }
}

struct MLProtocolCard: View {
    let data: Dashboard

    var body: some View {
        LogCard("Protocol") {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(Array(data.protocols.enumerated()), id: \.offset) { i, p in
                    if i > 0 { MLHairline() }
                    item(p)
                }
            }
        }
    }

    private func item(_ p: ProtocolRow) -> some View {
        let freq = p.frequency ?? ""
        let dose: String
        if let mg = p.typicalDoseMg { dose = "\(Fmt.num(mg, 1)) mg \(freq)".trimmingCharacters(in: .whitespaces) }
        else if let u = p.units { dose = "\(Fmt.num(u, 0)) units \(freq)".trimmingCharacters(in: .whitespaces) }
        else { dose = "—" }
        let active = p.status == "active"
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(p.displayName ?? MLFmt.cap(p.compound)).font(.headline).foregroundStyle(LogColor.ink)
                if let st = p.status, !st.isEmpty { MLBadge(MLFmt.cap(st), active ? .good : .steady) }
            }
            VStack(spacing: 0) {
                PropRow("Dose", dose)
                MLHairline()
                PropRow("Half-life", p.halfLifeHours.map { "\(Fmt.num($0 / 24, 1)) days" } ?? "—")
                MLHairline()
                PropRow(active ? "Started" : "Starts", (p.startedOn ?? "").isEmpty ? "—" : MLFmt.shortKey(p.startedOn))
            }
            if let notes = p.notes, !notes.isEmpty { Caption(notes) }
        }
    }
}

struct MLVialsCard: View {
    let data: Dashboard

    @Environment(LogStore.self) private var store
    @State private var adding = false
    @State private var editing: EditingVial?

    private struct EditingVial: Identifiable {
        let id: String
        let vial: Vial
    }

    struct Total { var compound: String?; var mg = 0.0; var count = 0; var unopened = 0 }
    struct VialGroup { var compound: String?; var name: String; var unopened: Bool; var vials: [Vial] }

    static func isUnopened(_ v: Vial) -> Bool { (v.openedAt ?? "").isEmpty && (v.startedOn ?? "").isEmpty }

    static func totals(_ items: [VialItem]) -> [Total] {
        var out: [Total] = []
        for i in items {
            let v = i.vial
            var idx = out.firstIndex { $0.compound == v.compound }
            if idx == nil { out.append(Total(compound: v.compound)); idx = out.count - 1 }
            if let mg = v.remainingMg ?? v.totalMg { out[idx!].mg += mg }
            out[idx!].count += 1
            if isUnopened(v) { out[idx!].unopened += 1 }
        }
        return out
    }

    static func groups(_ items: [VialItem]) -> [VialGroup] {
        var keys: [String] = []
        var map: [String: VialGroup] = [:]
        for i in items {
            let v = i.vial
            let unopened = isUnopened(v)
            let name = (v.label ?? "").replacingOccurrences(of: #"\s*#\d+$"#, with: "", options: .regularExpression)
            let key = unopened
                ? "\(v.compound ?? "")|\(name)|\(v.totalMg.map { "\($0)" } ?? "")|\(v.totalUnits.map { "\($0)" } ?? "")|\(v.concentrationMgPerMl.map { "\($0)" } ?? "")"
                : "open|\(v.id ?? UUID().uuidString)"
            if map[key] == nil { keys.append(key); map[key] = VialGroup(compound: v.compound, name: name, unopened: unopened, vials: []) }
            map[key]!.vials.append(v)
        }
        return keys.compactMap { map[$0] }
    }

    static func groupDetail(_ g: VialGroup) -> String {
        if g.unopened {
            let sum = g.vials.reduce(0.0) { $0 + (($1.remainingMg ?? $1.totalMg) ?? 0) }
            let conc = g.vials.first?.concentrationMgPerMl
            let strength = conc.map { ", \(Fmt.num($0, 2)) mg/mL" } ?? ""
            return "Unopened, \(MLFmt.auto(sum)) mg\(strength)"
        }
        let v = g.vials[0]
        var bits: [String] = []
        if let rem = v.remainingMg { bits.append("\(Fmt.num(rem, 1)) of \(Fmt.num(v.totalMg, 1)) mg left") }
        if let u = v.remainingUnits { bits.append("\(Fmt.num(u, 0)) units left") }
        if let c = v.concentrationMgPerMl, c > 0 { bits.append("\(Fmt.num(c, 2)) mg/mL") }
        if let e = v.expiredOn, !e.isEmpty { bits.append("discard \(MLFmt.shortKey(e))") }
        return bits.isEmpty ? "Open" : bits.joined(separator: ", ")
    }

    var body: some View {
        let r = Analytics.vialRunway(data)
        Group {
            if !r.ready {
                LogCard("Vials", accessory: { addButton }) {
                    EmptyNote("\(r.summary) Add a vial here, or use Start a vial on the Log tab.")
                }
            } else {
                let totals = Self.totals(r.items)
                let groups = Self.groups(r.items)
                LogCard("Vials", accessory: { addButton }) {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], alignment: .leading, spacing: 10) {
                        ForEach(Array(totals.enumerated()), id: \.offset) { _, t in
                            MLTile(label: MLFmt.cap(t.compound), value: "\(MLFmt.auto(t.mg)) mg", detail: Self.totalDetail(t))
                        }
                    }
                    VStack(spacing: 0) {
                        ForEach(Array(groups.enumerated()), id: \.offset) { i, g in
                            if i > 0 { MLHairline() }
                            let title = "\(g.name.isEmpty ? MLFmt.cap(g.compound) : g.name)\(g.vials.count > 1 ? ", \(g.vials.count) vials" : "")"
                            let editableVials = g.vials.filter { $0.id != nil }
                            if editableVials.count > 1 {
                                Menu {
                                    ForEach(Array(editableVials.enumerated()), id: \.offset) { idx, v in
                                        let label = (v.label?.isEmpty == false ? v.label! : "\(MLFmt.cap(v.compound)) #\(idx + 1)")
                                        let exp = v.expiredOn.flatMap { $0.isEmpty ? nil : " · exp \(MLFmt.shortKey($0))" } ?? ""
                                        Button("\(label)\(exp)") {
                                            if let id = v.id { editing = EditingVial(id: id, vial: v) }
                                        }
                                    }
                                } label: {
                                    PropRow(title, Self.groupDetail(g))
                                }
                                .buttonStyle(.plain)
                                .accessibilityHint("Choose a vial in this group to edit")
                            } else if let first = editableVials.first, let id = first.id {
                                Button { editing = EditingVial(id: id, vial: first) } label: {
                                    PropRow(title, Self.groupDetail(g))
                                }
                                .buttonStyle(.plain)
                                .accessibilityHint("Opens this vial to edit it")
                            } else {
                                PropRow(title, Self.groupDetail(g))
                            }
                        }
                    }
                    if let until = r.soonest?.until {
                        Caption("At the planned weekly dose, supply lasts until about \(MLFmt.day(until)).")
                    }
                    if let note = Self.runwayNote(data) { Caption(note) }
                }
            }
        }
        .sheet(isPresented: $adding) { VialEditSheet(vial: nil).environment(store) }
        .sheet(item: $editing) { VialEditSheet(vial: $0.vial).environment(store) }
    }

    private var addButton: some View {
        Button { adding = true } label: {
            Label("Add", systemImage: "plus").font(.footnote.weight(.semibold))
        }
        .accessibilityLabel("Add a vial")
    }

    static func totalDetail(_ t: Total) -> String {
        let base = MLFmt.count(t.count, "vial")
        if t.unopened == t.count { return base + ", all unopened" }
        if t.unopened > 0 { return base + ", \(t.unopened) unopened" }
        return base
    }

    /// Only what needs action: supply that may run out before the switch, or a compound with no vials.
    /// The caption above already gives the usual "lasts until" date.
    static func runwayNote(_ data: Dashboard, now: Date = Date()) -> String? {
        let inPlay = Analytics.compoundsInPlay(data)
        var bits: [String] = []
        if inPlay.contains("tirzepatide"), let switchAt = LogTime.switchStart {
            let days = MLFmt.days(until: switchAt, now: now)
            let tirz = Analytics.compoundRunway(data, "tirzepatide", now: now)
            if days > 0 && !tirz.ready {
                bits.append("No tirzepatide vials are logged, so runway before \(MLFmt.short(switchAt)) can’t be calculated.")
            } else if days > 0, let weeks = tirz.weeks, Int(weeks.rounded(.down)) < Int((Double(days) / 7).rounded(.up)) {
                bits.append("Tirzepatide may run short before the switch on \(MLFmt.short(switchAt)).")
            }
        }
        if inPlay.contains("retatrutide"), !Analytics.compoundRunway(data, "retatrutide", now: now).ready {
            bits.append("No retatrutide vials are logged yet.")
        }
        return bits.isEmpty ? nil : bits.joined(separator: " ")
    }
}

struct MLDoseHistoryCard: View {
    let data: Dashboard
    @Environment(LogStore.self) private var store
    @State private var editing: EditingDose?
    @State private var showAll = false

    /// GLP-1 shots and daily peptides together, newest first; every row opens the edit sheet.
    static func all(_ d: Dashboard) -> [Dose] {
        (d.doses + d.peptideDoses).sorted { ($0.takenDate ?? .distantPast) > ($1.takenDate ?? .distantPast) }
    }
    static let firstRows = 8

    private struct EditingDose: Identifiable {
        let id: String
        let dose: Dose
    }

    var body: some View {
        let all = Self.all(data)
        let shown = showAll ? all : Array(all.prefix(Self.firstRows))
        LogCard("Dosing history") {
            if all.isEmpty {
                EmptyNote("No doses logged yet.")
            } else {
                VStack(spacing: 0) {
                    HStack(spacing: 12) {
                        Text("When").frame(maxWidth: .infinity, alignment: .leading)
                        Text("Dose").frame(maxWidth: .infinity, alignment: .leading)
                        Text("Site").frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(LogColor.ink2)
                    .padding(.bottom, 6)
                    ForEach(Array(shown.enumerated()), id: \.offset) { _, d in
                        if let id = d.id {
                            Button { editing = EditingDose(id: id, dose: d) } label: { row(d) }
                                .buttonStyle(.plain)
                                .accessibilityHint("Opens this dose to edit or delete")
                        } else {
                            row(d)
                        }
                    }
                    if all.count > shown.count {
                        MLHairline()
                        Button("Show all \(all.count)") { withAnimation { showAll = true } }
                            .font(.subheadline.weight(.semibold))
                            .tint(LogColor.link)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 10)
                    }
                }
                Caption("Tap a dose to change anything about it, or delete it.")
            }
        }
        .sheet(item: $editing) { DoseEditSheet(dose: $0.dose).environment(store) }
    }

    private func row(_ d: Dose) -> some View {
        VStack(spacing: 0) {
            MLHairline()
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(d.takenDate.map(MLFmt.day) ?? "—")
                    .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .leading, spacing: 1) {
                    Text(d.skipped == true ? "Skipped" : "\(Fmt.num(d.doseMg, 1)) mg")
                    Text(MLFmt.cap(d.compound)).font(.footnote).foregroundStyle(LogColor.ink2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(Analytics.siteLabel(d))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.subheadline)
            .foregroundStyle(LogColor.ink)
            .padding(.vertical, 8)
        }
        .accessibilityElement(children: .combine)
    }
}
