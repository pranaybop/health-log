import SwiftUI
import LogCore

struct MLDosePlanCard: View {
    let data: Dashboard
    @Environment(LogStore.self) private var store
    @State private var reminders = ReminderModel.shared
    @State private var busy = false
    @State private var message: MLMessage?

    static func shows(_ d: Dashboard) -> Bool { !Analytics.planRows(d).isEmpty }

    private var now: Date { TodayDebug.now ?? Date() }

    var body: some View {
        let rows = Analytics.planRows(data)
        let open = Set(Analytics.openPlan(data))
        let groups = Analytics.planGroups(rows, today: LogTime.today(now))
        // The screen title already says "Dose plan", so the card has none of its own.
        LogCard {
            ForEach(groups.active, id: \.self) { plan in
                compoundPlan(plan.first?.compound?.lowercased() ?? "", rows: plan, open: open, ended: false)
            }
            if !groups.ended.isEmpty {
                DisclosureGroup {
                    ForEach(groups.ended, id: \.self) { plan in
                        compoundPlan(plan.first?.compound?.lowercased() ?? "", rows: plan, open: open, ended: true)
                    }
                } label: {
                    Text("Past plans · \(groups.ended.count)").font(.subheadline.weight(.semibold))
                }
                .accessibilityIdentifier("dose.plan.past")
            }
            if reminders.offersShotPrompt && open.contains(where: { ($0.slotStart ?? .distantPast) > now }) {
                remindOffer
            }
            MLMessageView(message: message)
        }
        .modifier(MLAutoClear(message: $message))
    }

    @ViewBuilder
    private func compoundPlan(_ compound: String, rows: [DosePlanRow], open: Set<DosePlanRow>, ended: Bool) -> some View {
        if let first = rows.first, let last = rows.last {
            let weeks = Analytics.planWeeks(rows)
            let frequency = Set(weeks.map { $0.rows.count })
            let cadence = frequency.count == 1 ? " · \(weeks.first?.rows.count ?? 0) per week" : ""
            let used = Analytics.recordedMg(data, compound: compound, since: first.plannedOn, now: now)
            let total = weeks.reduce(0) { $0 + $1.mg }
            Text(MLFmt.compound(compound)).font(.headline)
            Text("\(MLFmt.count(rows.count, "shot")) over \(MLFmt.count(weeks.count, "week"))\(cadence)").font(.subheadline)
            PropRow(ended ? "Plan ended" : "Plan ends", LogTime.weekdayDate(LogTime.noon(last.plannedOn)) + ", " + String(last.plannedOn.prefix(4)))
            PropRow("Planned total", "\(DosePlanRow.amount(total)) mg")
            PropRow("Logged as taken since plan start", "\(DosePlanRow.amount(used)) mg")
            if let next = rows.first(where: { open.contains($0) && $0.isUpcoming(at: now) }) {
                Text("Next: \(next.when) · \(Analytics.Trends.planDoseText(next))")
                    .font(.subheadline.weight(.semibold))
                    .accessibilityIdentifier("dose.plan.next")
            }
            // A finished plan doesn't ask you to clear old entries.
            if !ended, let overdue = rows.last(where: { open.contains($0) && !$0.isUpcoming(at: now) }) {
                Text("Past entry without a log · \(overdue.when)")
                    .font(.footnote).accessibilityIdentifier("dose.plan.unlogged")
                skipButton(overdue)
            }
            ForEach(weeks) { week in
                DisclosureGroup {
                    ForEach(week.rows, id: \.self) { row in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(row.when)
                            Text(Analytics.Trends.planDoseText(row))
                            if let draw = row.vialDraw, !draw.isEmpty { Caption(draw) }
                            if let note = row.notes, !note.isEmpty { Caption(note) }
                            Caption(open.contains(row) ? (row.isUpcoming(at: now) ? "Scheduled" : "No log") : "Recorded")
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 4)
                    }
                } label: {
                    Text("\(week.label) · \(MLFmt.count(week.rows.count, "shot")) · \(DosePlanRow.amount(week.mg)) mg total")
                        .font(.subheadline)
                }
            }
        }
    }

    private var remindOffer: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Remind me at the times in my plan.")
                .font(.footnote).foregroundStyle(LogColor.ink2).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button("Remind me") { Task { await reminders.enableShot() } }
                    .buttonStyle(.borderedProminent)
                    .tint(LogColor.accent)
                    .accessibilityIdentifier("dose.remind")
                Button("Not now") { reminders.dismissShotPrompt() }
                    .buttonStyle(.bordered)
            }
        }
    }

    private func skipButton(_ row: DosePlanRow) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { skip(row) } label: {
                Text("Mark this entry as skipped").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(busy)
            .accessibilityIdentifier("dose.skip")
        }
    }

    /// Same dose_log write as the dose form's skip switch, dated on the planned day so this week clears.
    private func skip(_ row: DosePlanRow) {
        guard !busy else { return }
        var payload: [String: Any] = [
            "compound": row.compound ?? "",
            "skipped": true,
            "taken_at": MLTime.iso(row.slotStart ?? LogTime.noon(row.plannedOn)),
            "notes": "Skipped planned dose",
        ]
        if let mg = row.doseMg { payload["dose_mg"] = mg }
        if let units = row.units { payload["units"] = units }
        busy = true
        message = nil
        Task {
            let m = await MLWrite.send(store, "dose_log", payload, success: "Skipped the planned dose.")
            busy = false
            withAnimation { message = m }
        }
    }

}
