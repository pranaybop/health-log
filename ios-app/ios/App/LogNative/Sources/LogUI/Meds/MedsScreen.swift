import SwiftUI
import LogCore

private enum MedsSection: String {
    case plan, sites, vials, level, history

    init?(target: String?) {
        guard let target else { return nil }
        if target.hasPrefix("regimen-") { self = .plan }
        else if ["titration", "switch", "protocol"].contains(target) { self = .history }
        else { self.init(rawValue: target) }
    }
}

public struct MedsScreen: View {
    @Environment(LogStore.self) private var store
    @State private var expanded = MedsSection(target: TodayDebug.scrollTo)

    public init() {}

    public var body: some View {
        ScrollViewReader { proxy in
            ScreenScaffold("Meds") {
                if let data = store.medicationDashboard {
                    let groups = RegimenCard.grouped(Analytics.regimenStatuses(data, now: TodayDebug.now ?? Date()))
                    let due = groups.filter { $0.0.dueToday && !$0.0.loggedToday }
                    if due.isEmpty || !Analytics.dosesToday(data, now: TodayDebug.now ?? Date()).isEmpty ||
                        Analytics.nextPlanned(data, now: TodayDebug.now ?? Date()) != nil {
                        MLNextDoseHero(data: data).id("next")
                    }
                    ForEach(due, id: \.0) { group in
                        RegimenCard(status: group.0, compact: true).id("regimen-\(group.0.regimen.compound ?? "")")
                    }
                    LogCard {
                        section(.plan, "Dose plan & regimens", "calendar") {
                            if MLDosePlanCard.shows(data) { MLDosePlanCard(data: data).id("plan") }
                            ForEach(groups.filter { !$0.0.dueToday || $0.0.loggedToday }, id: \.0) { group in
                                RegimenCard(status: group.0, later: group.1)
                                    .id("regimen-\(group.0.regimen.compound ?? "")")
                            }
                            if !MLDosePlanCard.shows(data) && groups.isEmpty { EmptyNote("No dose plan yet.") }
                        }
                        MLHairline()
                        section(.sites, "Injection sites", "scope") { MLSitesCard(data: data).id("sites") }
                        MLHairline()
                        section(.vials, "Vial inventory", "shippingbox") { MLVialsCard(data: data).id("vials") }
                        MLHairline()
                        section(.level, "Active level", "waveform.path.ecg") { MLLevelCard(data: data).id("level") }
                        MLHairline()
                        section(.history, "History & protocols", "clock.arrow.circlepath") {
                            // Only synced entries have a server ID for editing.
                            if let synced = store.dashboard { MLDoseHistoryCard(data: synced).id("history") }
                            MLTitrationCard(data: data).id("titration")
                            SwitchCard().id("switch")
                            if !data.protocols.isEmpty { MLProtocolCard(data: data).id("protocol") }
                        }
                    }
                } else {
                    LogCard { HStack(spacing: 10) { ProgressView(); EmptyNote("Loading your log…") } }
                }
            }
            .modifier(MLScrollOnLaunch(proxy: proxy, ready: store.dashboard != nil))
            .task { if !store.isDemo && !store.isRefreshing { await store.refresh() } }
            .onAppear { openDoseReminder(proxy) }
            .onReceive(NotificationCenter.default.publisher(for: ReminderRouter.opened)) { _ in openDoseReminder(proxy) }
        }
    }

    @ViewBuilder
    private func section<Content: View>(_ id: MedsSection, _ title: String, _ icon: String,
                                       @ViewBuilder content: () -> Content) -> some View {
        Button {
            withAnimation { expanded = expanded == id ? nil : id }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon).frame(width: 23).foregroundStyle(LogColor.link)
                Text(title).font(.body.weight(.semibold))
                Spacer()
                Image(systemName: expanded == id ? "chevron.up" : "chevron.down")
                    .font(.caption.weight(.semibold)).foregroundStyle(LogColor.ink2)
            }
            .foregroundStyle(LogColor.ink)
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(expanded == id ? "Expanded" : "Collapsed")
        .accessibilityIdentifier("meds.section.\(id.rawValue)")
        if expanded == id { content() }
    }

    private func openDoseReminder(_ proxy: ScrollViewProxy) {
        guard ReminderRouter.pending == "meds" else { return }
        ReminderRouter.pending = nil
        expanded = .plan
        DispatchQueue.main.async { proxy.scrollTo("plan", anchor: .top) }
    }
}
