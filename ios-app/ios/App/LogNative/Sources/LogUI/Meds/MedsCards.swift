import SwiftUI
import LogCore

/// Each change of strength or compound as a step on a line (2 → 3 mg). Every dose at the same
/// strength is already in Dosing history, so it isn't repeated here. Tapping a step opens that
/// dose to edit or delete.
struct MLTitrationCard: View {
    let data: Dashboard
    @Environment(LogStore.self) private var store
    @State private var editing: Dose?

    var body: some View {
        let steps = Analytics.strengthChanges(data.doses)
        LogCard("Titration history") {
            if steps.isEmpty {
                EmptyNote("No doses yet.")
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(Array(steps.enumerated()), id: \.element.id) { i, s in
                        let prev = i > 0 ? steps[i - 1] : nil
                        if s.dose.id != nil {
                            Button { editing = s.dose } label: { row(s, prev: prev) }
                                .buttonStyle(.plain)
                                .accessibilityHint("Opens this dose to edit or delete")
                        } else {
                            row(s, prev: prev)
                        }
                    }
                }
                .padding(.leading, 18)
                .background(alignment: .topLeading) {
                    Rectangle().fill(LogColor.hairline).frame(width: 2)
                        .padding(.leading, 4).padding(.vertical, 6)
                }
                Caption("Shows each change of strength. Every dose is in Dosing history. Tap a step to edit or delete it.")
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

    /// "Started", "Switched from Tirzepatide", "Up from 2 mg" or "Down from 3 mg".
    static func note(_ s: TitrationStep, prev: TitrationStep?) -> String {
        guard let prev, let prevMg = prev.mg, let mg = s.mg else { return "Started" }
        if prev.dose.compound?.lowercased() != s.dose.compound?.lowercased() {
            return "Switched from \(MLFmt.compound(prev.dose.compound))"
        }
        if mg > prevMg { return "Up from \(DosePlanRow.amount(prevMg)) mg" }
        if mg < prevMg { return "Down from \(DosePlanRow.amount(prevMg)) mg" }
        return "New dose"
    }

    private func row(_ s: TitrationStep, prev: TitrationStep?) -> some View {
        let d = s.dose
        let what = "\(DosePlanRow.amount(s.mg)) mg \(MLFmt.compound(d.compound))"
        return HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(d.takenDate.map(MLFmt.day) ?? "—").font(.footnote).foregroundStyle(LogColor.ink2)
                Text(what).font(.subheadline.weight(.semibold)).foregroundStyle(LogColor.ink)
                let bits = [Self.note(s, prev: prev), d.site.flatMap { $0.isEmpty ? nil : MLFmt.site($0) }].compactMap { $0 }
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
            Circle().fill(LogColor.s3)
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
        if let mg = p.typicalDoseMg { dose = "\(DosePlanRow.amount(mg)) mg \(freq)".trimmingCharacters(in: .whitespaces) }
        else if let u = p.units { dose = "\(DosePlanRow.amount(u)) units \(freq)".trimmingCharacters(in: .whitespaces) }
        else { dose = "—" }
        let active = p.status == "active"
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(p.displayName ?? MLFmt.compound(p.compound)).font(.headline).foregroundStyle(LogColor.ink)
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
    @State private var adding: VialAddRequest?
    @State private var editing: EditingVial?
    @State private var showAllSealed = false
    @State private var showFinished = false
    @State private var selectingSealed = false
    @State private var selectedSealed: Set<String> = []
    @State private var pendingBulkDelete: [String] = []
    @State private var pendingBulkTitle = ""
    @State private var confirmingBulkDelete = false
    @State private var deletingBulk = false
    @State private var bulkMessage: MLMessage?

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
        let allVials = data.vials
        let activeVials = allVials.filter { !Self.isUnopened($0) && !Self.isFinished($0) }
        let sealedVials = allVials.filter { Self.isUnopened($0) }
        let finishedVials = allVials.filter { !Self.isUnopened($0) && Self.isFinished($0) }

        Group {
            if allVials.isEmpty {
                LogCard("Vials", accessory: { addButton }) {
                    EmptyNote("\(r.summary) Tap Add to log a vial or sealed stock.")
                }
            } else {
                let totals = Self.totals(r.items)
                LogCard("Vials", accessory: { addButton }) {
                    if !totals.isEmpty {
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], alignment: .leading, spacing: 10) {
                            ForEach(Array(totals.enumerated()), id: \.offset) { _, t in
                                compoundSummaryTile(t)
                            }
                        }
                    }

                    // Active / opened vials — full visual cards with liquid fill graphic
                    if !activeVials.isEmpty {
                        VStack(spacing: 10) {
                            ForEach(Array(activeVials.enumerated()), id: \.offset) { _, vial in
                                activeVialCard(vial)
                            }
                        }
                    }

                    // Show one representation at a time so each vial has a single tap action.
                    if !sealedVials.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text("Sealed stock (\(sealedVials.count))")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(LogColor.ink2)
                                Spacer()
                                if sealedVials.count > 1 || showAllSealed {
                                    Button(showAllSealed ? "Done" : "Manage") {
                                        withAnimation(.snappy(duration: 0.25)) {
                                            showAllSealed.toggle()
                                            if !showAllSealed {
                                                selectingSealed = false
                                                selectedSealed.removeAll()
                                            }
                                        }
                                    }
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(LogColor.link)
                                    .contentShape(Rectangle())
                                    .buttonStyle(.plain)
                                    .accessibilityIdentifier("meds.vials.manage")
                                }
                            }

                            if !showAllSealed {
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 10) {
                                        ForEach(Array(sealedVials.enumerated()), id: \.offset) { _, vial in
                                            sealedMiniCard(vial)
                                        }
                                    }
                                    .padding(.vertical, 2)
                                }
                            } else {
                                let sealedIds = sealedVials.compactMap(\.id)
                                let selectedLive = selectedSealed.intersection(sealedIds)
                                let allSelected = !sealedIds.isEmpty && selectedLive.count == sealedIds.count
                                VStack(spacing: 0) {
                                    HStack(spacing: 12) {
                                        if selectingSealed {
                                            Button(allSelected ? "Deselect all" : "Select all") {
                                                if allSelected { selectedSealed.removeAll() }
                                                else { selectedSealed = Set(sealedIds) }
                                            }
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(LogColor.link)
                                            .buttonStyle(.plain)
                                            .accessibilityIdentifier("meds.vials.selectAll")

                                            Spacer()

                                            Button("Cancel") {
                                                withAnimation(.snappy(duration: 0.2)) {
                                                    selectingSealed = false
                                                    selectedSealed.removeAll()
                                                }
                                            }
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(LogColor.ink2)
                                            .buttonStyle(.plain)

                                            Button(role: .destructive) {
                                                let ids = Array(selectedLive)
                                                guard !ids.isEmpty else { return }
                                                pendingBulkDelete = ids
                                                pendingBulkTitle = ids.count == 1 ? "Delete 1 sealed vial?" : "Delete \(ids.count) sealed vials?"
                                                confirmingBulkDelete = true
                                            } label: {
                                                Text(selectedLive.isEmpty ? "Delete" : "Delete (\(selectedLive.count))")
                                                    .font(.caption.weight(.semibold))
                                                    .foregroundStyle(selectedLive.isEmpty ? LogColor.ink2 : Color.white)
                                                    .padding(.horizontal, 10)
                                                    .padding(.vertical, 5)
                                                    .background(selectedLive.isEmpty ? LogColor.surface : LogColor.crit, in: Capsule())
                                            }
                                            .buttonStyle(.plain)
                                            .disabled(selectedLive.isEmpty || deletingBulk)
                                            .accessibilityIdentifier("meds.vials.deleteSelected")
                                        } else {
                                            Text("Edit individual vials")
                                                .font(.caption)
                                                .foregroundStyle(LogColor.ink2)
                                            Spacer()
                                            if !sealedIds.isEmpty {
                                                Button("Select") {
                                                    withAnimation(.snappy(duration: 0.2)) {
                                                        selectingSealed = true
                                                        selectedSealed.removeAll()
                                                    }
                                                }
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(LogColor.link)
                                                .buttonStyle(.plain)
                                                .accessibilityIdentifier("meds.vials.select")
                                            }
                                        }
                                    }
                                    .padding(.vertical, 8)
                                    MLHairline()
                                    ForEach(Array(sealedVials.enumerated()), id: \.offset) { i, vial in
                                        if i > 0 { MLHairline() }
                                        individualVialRow(vial, badge: "Sealed", selectable: selectingSealed)
                                    }
                                }
                                .padding(.horizontal, 12)
                                .background(LogColor.surface2.opacity(0.6), in: RoundedRectangle(cornerRadius: LogMetric.innerRadius, style: .continuous))
                            }
                        }
                    }

                    // Finished / empty vials (remaining == 0) — still reachable & editable
                    if !finishedVials.isEmpty {
                        let finishedIds = finishedVials.compactMap(\.id)
                        DisclosureGroup(isExpanded: $showFinished) {
                            VStack(spacing: 0) {
                                ForEach(Array(finishedVials.enumerated()), id: \.offset) { i, vial in
                                    if i > 0 { MLHairline() }
                                    individualVialRow(vial, badge: "Empty")
                                }
                                if finishedIds.count > 1 {
                                    MLHairline()
                                    Button(role: .destructive) {
                                        pendingBulkDelete = finishedIds
                                        pendingBulkTitle = "Delete all \(finishedIds.count) finished vials?"
                                        confirmingBulkDelete = true
                                    } label: {
                                        Label("Delete all finished", systemImage: "trash")
                                            .font(.footnote.weight(.semibold))
                                            .frame(maxWidth: .infinity)
                                            .padding(.vertical, 8)
                                    }
                                    .buttonStyle(.plain)
                                    .foregroundStyle(LogColor.crit)
                                    .disabled(deletingBulk)
                                    .accessibilityIdentifier("meds.vials.deleteFinished")
                                }
                            }
                            .padding(.top, 4)
                        } label: {
                            Text("Finished vials (\(finishedVials.count))")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(LogColor.ink2)
                        }
                        .tint(LogColor.ink2)
                    }

                    MLMessageView(message: bulkMessage)

                    if let until = r.soonest?.until {
                        Caption("At this week’s planned rate, the shortest vial estimate runs to \(MLFmt.day(until)).")
                    }
                    if let note = Self.runwayNote(data) { Caption(note) }
                    Caption("Tap any vial to edit, start, or delete it.")
                }
            }
        }
        .sheet(item: $adding) { VialEditSheet(vial: nil, request: $0).environment(store) }
        .sheet(item: $editing) { VialEditSheet(vial: $0.vial).environment(store) }
        .confirmationDialog(pendingBulkTitle, isPresented: $confirmingBulkDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { deleteBulk(pendingBulkDelete) }
        } message: {
            Text("They are removed from your stock. This cannot be undone.")
        }
        .sensoryFeedback(.selection, trigger: showAllSealed)
    }

    static func isFinished(_ v: Vial) -> Bool {
        if let rem = v.remainingMg { return rem <= 0.001 }
        if let remU = v.remainingUnits { return remU <= 0.001 }
        return false
    }

    private func compoundSummaryTile(_ t: Total) -> some View {
        let accent = VialVisualState.color(for: t.compound)
        let rate = Analytics.compoundRunway(data, t.compound ?? "", now: TodayDebug.now ?? Date())
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Circle().fill(accent).frame(width: 7, height: 7)
                Text(MLFmt.compound(t.compound))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(LogColor.ink2)
                    .lineLimit(1)
            }
            Text("\(MLFmt.auto(t.mg)) mg")
                .font(.logNumber(20, weight: .bold))
                .foregroundStyle(LogColor.ink)
            Text(Self.totalDetail(t))
                .font(.caption)
                .foregroundStyle(LogColor.ink2)
                .lineLimit(1)
            if let weeks = rate.weeks, let mg = rate.weeklyMg {
                Caption("\(Fmt.num(weeks, 1)) weeks at \(DosePlanRow.amount(mg)) mg/week")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(LogColor.surface2, in: RoundedRectangle(cornerRadius: LogMetric.innerRadius, style: .continuous))
    }

    private func activeVialCard(_ vial: Vial) -> some View {
        let visual = VialVisualState.make(vial: vial)
        let accent = VialVisualState.color(for: vial.compound)
        let title = (vial.label ?? "").isEmpty ? MLFmt.compound(vial.compound) : vial.label!
        let pct = Int((visual.fill * 100).rounded())
        return Button { openEditor(for: vial) } label: {
            HStack(spacing: 14) {
                VialGraphic(state: visual, width: 44, height: 72)

                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(MLFmt.compound(vial.compound))
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(accent)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(accent.opacity(0.16), in: Capsule())
                        Text("\(pct)%")
                            .font(.caption.weight(.bold))
                            .monospacedDigit()
                            .foregroundStyle(LogColor.ink2)
                    }
                    Text(title)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(LogColor.ink)
                        .lineLimit(1)
                    Text(vialSubline(vial))
                        .font(.caption)
                        .foregroundStyle(LogColor.ink2)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(LogColor.surface)
                            Capsule()
                                .fill(accent)
                                .frame(width: max(4, g.size.width * CGFloat(visual.fill)))
                        }
                    }
                    .frame(height: 5)
                    .padding(.top, 2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(LogColor.ink2)
            }
            .padding(12)
            .background(LogColor.surface2, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(LogColor.cardBorder.opacity(0.6), lineWidth: 0.75)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(vial.id == nil)
        .accessibilityIdentifier("meds.vial.\(vial.id ?? "")")
        .accessibilityHint("Opens this vial to edit or delete it")
    }

    private func sealedMiniCard(_ vial: Vial) -> some View {
        let visual = VialVisualState.make(vial: vial)
        let title = (vial.label ?? "").isEmpty ? MLFmt.compound(vial.compound) : vial.label!
        let amt = (vial.remainingMg ?? vial.totalMg).map { "\(MLFmt.auto($0)) mg" } ?? "Sealed"
        return Button { openEditor(for: vial) } label: {
            VStack(spacing: 6) {
                VialGraphic(state: visual, width: 34, height: 56)
                Text(title)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(LogColor.ink)
                    .lineLimit(1)
                Text(amt)
                    .font(.caption2.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(LogColor.ink2)
            }
            .frame(width: 84)
            .padding(.vertical, 10)
            .padding(.horizontal, 6)
            .background(LogColor.surface2, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(LogColor.cardBorder.opacity(0.55), lineWidth: 0.75)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(vial.id == nil)
        .accessibilityIdentifier("meds.vial.\(vial.id ?? "")")
        .accessibilityLabel("\(title), \(amt), sealed")
        .accessibilityHint("Opens this vial to edit, start, or delete it")
    }

    private func individualVialRow(_ vial: Vial, badge: String, selectable: Bool = false) -> some View {
        let visual = VialVisualState.make(vial: vial)
        let title = (vial.label ?? "").isEmpty ? MLFmt.compound(vial.compound) : vial.label!
        let isPicked = vial.id.map { selectedSealed.contains($0) } ?? false
        return Button {
            if selectable, let id = vial.id {
                if isPicked { selectedSealed.remove(id) } else { selectedSealed.insert(id) }
            } else {
                openEditor(for: vial)
            }
        } label: {
            HStack(spacing: 10) {
                if selectable {
                    Image(systemName: isPicked ? "checkmark.circle.fill" : "circle")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(isPicked ? LogColor.crit : LogColor.ink2)
                }
                VialGraphic(state: visual, width: 22, height: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(LogColor.ink)
                        .lineLimit(1)
                    Text(vialSubline(vial))
                        .font(.caption)
                        .foregroundStyle(LogColor.ink2)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Text(badge)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(LogColor.ink2)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(LogColor.surface, in: Capsule())
                if !selectable {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(LogColor.ink2)
                }
            }
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(vial.id == nil)
        .accessibilityIdentifier("meds.vial.row.\(vial.id ?? "")")
        .accessibilityAddTraits(selectable && isPicked ? .isSelected : [])
        .accessibilityHint(selectable ? "Toggles selection for deletion" : "Opens this vial to edit or delete it")
    }

    private func deleteBulk(_ ids: [String]) {
        guard !deletingBulk, !ids.isEmpty else { return }
        deletingBulk = true
        bulkMessage = nil
        Task {
            var last: MLMessage = MLMessage(ok: true, text: ids.count == 1 ? "Vial deleted." : "\(ids.count) vials deleted.")
            for start in stride(from: 0, to: ids.count, by: 50) {
                let chunk = Array(ids[start..<min(start + 50, ids.count)])
                let m = await MLWrite.send(
                    store,
                    "vial_delete",
                    ["ids": chunk],
                    success: ids.count == 1 ? "Vial deleted." : "\(ids.count) vials deleted."
                )
                last = m
                if !m.ok { break }
            }
            deletingBulk = false
            withAnimation {
                if last.ok {
                    selectingSealed = false
                    selectedSealed.removeAll()
                }
                bulkMessage = last
            }
        }
    }

    private func vialSubline(_ v: Vial) -> String {
        var bits: [String] = []
        if Self.isUnopened(v) {
            if let tot = v.remainingMg ?? v.totalMg { bits.append("\(MLFmt.auto(tot)) mg sealed") }
        } else if let rem = v.remainingMg {
            bits.append("\(Fmt.num(rem, 1)) of \(Fmt.num(v.totalMg, 1)) mg left")
        }
        if let u = v.remainingUnits, !Self.isUnopened(v) { bits.append("\(Fmt.num(u, 0)) u left") }
        if let c = v.concentrationMgPerMl, c > 0 { bits.append("\(Fmt.num(c, 1)) mg/mL") }
        if let e = v.expiredOn, !e.isEmpty { bits.append("exp \(MLFmt.shortKey(e))") }
        return bits.isEmpty ? MLFmt.compound(v.compound) : bits.joined(separator: " · ")
    }

    private func openEditor(for vial: Vial) {
        guard let id = vial.id else { return }
        editing = EditingVial(id: id, vial: vial)
    }

    /// The vial to copy for a one-tap restock: the newest sealed one, else the newest of any.
    private var restockTemplate: Vial? {
        let withSize = data.vials.filter { $0.totalMg != nil || $0.totalUnits != nil }
        return withSize.last(where: { Self.isUnopened($0) }) ?? withSize.last
    }

    private var addButton: some View {
        Menu {
            Button {
                adding = VialAddRequest(mode: .stock)
            } label: {
                Label("Sealed stock (one or many)", systemImage: "shippingbox")
            }
            Button {
                adding = VialAddRequest(mode: .live)
            } label: {
                Label("Vial already in use", systemImage: "drop.fill")
            }
            if let t = restockTemplate {
                let size = t.totalMg.map { " \(MLFmt.auto($0)) mg" } ?? ""
                Section("Restock") {
                    ForEach([10, 5], id: \.self) { n in
                        Button {
                            adding = VialAddRequest(mode: .stock, template: t, count: n)
                        } label: {
                            Label("\(n) × \(MLFmt.compound(t.compound))\(size)", systemImage: "plus.square.on.square")
                        }
                    }
                }
            }
        } label: {
            Label("Add", systemImage: "plus")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(LogColor.link)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(LogColor.accentSoft, in: Capsule())
                .contentShape(Capsule())
        }
        .accessibilityLabel("Add vials")
        .accessibilityIdentifier("meds.vials.add")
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
                    if all.count > Self.firstRows {
                        MLHairline()
                        Button(showAll ? "Show fewer" : "Show all \(all.count)") {
                            withAnimation(.snappy(duration: 0.25)) { showAll.toggle() }
                        }
                        .font(.subheadline.weight(.semibold))
                        .tint(LogColor.link)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 10)
                        .contentShape(Rectangle())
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
                    Text(d.skipped == true ? "Skipped" : "Taken")
                        .fontWeight(.semibold)
                    if d.skipped != true, let amount = d.doseMg {
                        Text("\(DosePlanRow.amount(amount)) mg").font(.footnote)
                    }
                    Text(MLFmt.compound(d.compound)).font(.footnote).foregroundStyle(LogColor.ink2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(d.skipped == true ? "—" : Analytics.siteLabel(d))
                    .frame(maxWidth: .infinity, alignment: .leading)
                if d.id != nil {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(LogColor.ink2)
                }
            }
            .font(.subheadline)
            .foregroundStyle(LogColor.ink)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .accessibilityElement(children: .combine)
    }
}
