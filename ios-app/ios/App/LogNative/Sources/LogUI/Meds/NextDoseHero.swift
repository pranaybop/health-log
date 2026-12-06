import SwiftUI
import LogCore

struct MLNextDoseHero: View {
    @Environment(LogStore.self) private var store
    let data: Dashboard
    @State private var busy = false
    @State private var message: MLMessage?
    @State private var selectedSite: String?

    var body: some View {
        let now = TodayDebug.now ?? Date()
        let today = Analytics.dosesToday(data, now: now)
        let next = Analytics.nextPlanned(data, now: now)
        VStack(alignment: .leading, spacing: 9) {
            ForEach(today, id: \.self) { dose in
                let skipped = dose.skipped == true
                Label(skipped ? "Skipped today" : "Taken today",
                      systemImage: skipped ? "minus.circle" : "checkmark.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .accessibilityIdentifier("meds.today.status")
                Text(amount(dose.compound, mg: dose.doseMg)).font(.title3.bold())
                if let time = dose.takenDate {
                    let site = Analytics.siteLabel(dose)
                    Text(skipped || site == "—" ? LogTime.time(time) : "\(LogTime.time(time)) · \(site)")
                        .font(.subheadline).foregroundStyle(LogColor.heroInk2)
                }
            }
            if let next, let compound = next.compound {
                if !today.isEmpty { Divider().overlay(LogColor.heroInk2.opacity(0.4)) }
                let days = LogTime.dayDiff(next.plannedOn, LogTime.today(now))
                let due = days == 0 && Analytics.loggingSlot(data, compound: compound, at: now) == next
                let suggested = Analytics.nextSite(data, compound: compound)
                let site = due ? (selectedSite ?? suggested) : suggested
                Text(days == 0 ? "Next dose · today" : "Next dose · \(next.when)")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(LogColor.heroInk2)
                    .accessibilityIdentifier("dose.when")
                Text(amount(compound, mg: next.doseMg))
                    .font(today.isEmpty ? .title2.bold() : .headline)
                if let units = next.units {
                    Text("\(DosePlanRow.amount(units)) units").font(.subheadline)
                }
                if due, let site {
                    Menu {
                        ForEach(Dose.isGLP1(compound) ? Sites.all : MLDoseForm.belly, id: \.self) { option in
                            Button(MLFmt.site(option)) { selectedSite = option }
                        }
                    } label: {
                        HStack {
                            Text("Site · \(MLFmt.site(site))")
                            Image(systemName: "chevron.up.chevron.down").font(.caption)
                        }
                    }
                    .accessibilityIdentifier("meds.chooseSite")
                    Button(busy ? "Saving…" : "Record as taken") { log(next, site: site) }
                        .buttonStyle(.borderedProminent).tint(LogColor.accent)
                        .disabled(busy)
                } else if let site {
                    Text("Next site · \(MLFmt.site(site))").font(.subheadline)
                        .accessibilityIdentifier("meds.nextSite")
                }
            } else if let last = today.first(where: { $0.skipped != true }),
                      let compound = last.compound, let site = Analytics.nextSite(data, compound: compound) {
                Text("Next site · \(MLFmt.site(site))").font(.subheadline)
                    .accessibilityIdentifier("meds.nextSite")
            } else if today.isEmpty {
                Text("No upcoming dose in your plan").font(.headline)
            }
            if let message {
                Text(message.text).font(.footnote).accessibilityIdentifier("meds.saveResult")
            }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(LogMetric.cardPad)
        .background(LogColor.hero, in: RoundedRectangle(cornerRadius: LogMetric.cardRadius))
        .onChange(of: next) { _, _ in selectedSite = nil }
    }

    private func amount(_ compound: String?, mg: Double?) -> String {
        guard let mg else { return MLFmt.compound(compound) }
        return "\(MLFmt.compound(compound)) \(DosePlanRow.amount(mg)) mg"
    }

    private func log(_ row: DosePlanRow, site: String) {
        guard !busy, let compound = row.compound, let current = store.medicationDashboard,
              Analytics.loggingSlot(current, compound: compound, at: TodayDebug.now ?? Date()) == row else { return }
        var payload: [String: Any] = ["compound": compound, "skipped": false, "site": site]
        if let mg = row.doseMg { payload["dose_mg"] = MLNum.plain(mg) }
        if let u = row.units { payload["units"] = MLNum.plain(u) }
        busy = true
        message = nil
        Task {
            message = await MLWrite.send(store, "dose_log", payload, success: "Saved with \(MLFmt.site(site)).")
            busy = false
        }
    }
}
