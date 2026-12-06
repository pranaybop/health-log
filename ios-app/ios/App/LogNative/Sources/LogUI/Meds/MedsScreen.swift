import SwiftUI
import LogCore

public struct MedsScreen: View {
    @Environment(LogStore.self) private var store
    @State private var showPlanDetails = TodayDebug.scrollTo == "titration" || TodayDebug.scrollTo == "switch" || TodayDebug.scrollTo == "protocol"

    public init() {}

    public var body: some View {
        ScrollViewReader { proxy in
            ScreenScaffold("Meds") {
                if let d = store.dashboard {
                    if MLNextDoseHero.shows(d) { MLNextDoseHero(data: d).id("next") }

                    TodaySectionHeader("Active Level")
                    MLLevelCard(data: d).id("level")
                    ForEach(RegimenCard.grouped(Analytics.regimenStatuses(d)), id: \.0) { g in
                        RegimenCard(status: g.0, later: g.1).id("regimen-\(g.0.regimen.compound ?? "")")
                    }

                    TodaySectionHeader("Your Vials")
                    MLVialsCard(data: d).id("vials")

                    TodaySectionHeader("Schedule & Sites")
                    MLSitesCard(data: d).id("sites")
                    if MLDosePlanCard.shows(d) { MLDosePlanCard(data: d).id("plan") }

                    TodaySectionHeader("History")
                    MLDoseHistoryCard(data: d).id("history")

                    LogCard {
                        DisclosureGroup(isExpanded: $showPlanDetails) {
                            VStack(alignment: .leading, spacing: LogMetric.stack) {
                                MLTitrationCard(data: d).id("titration")
                                SwitchCard().id("switch")
                                if !d.protocols.isEmpty { MLProtocolCard(data: d).id("protocol") }
                            }
                            .padding(.top, 10)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Titration, Switch & Protocols")
                                    .font(.headline.weight(.bold))
                                    .foregroundStyle(LogColor.ink)
                                Text("Dose history timeline, compound switch, and active protocols")
                                    .font(.caption)
                                    .foregroundStyle(LogColor.ink2)
                            }
                        }
                        .tint(LogColor.ink2)
                    }
                } else {
                    LogCard { HStack(spacing: 10) { ProgressView(); EmptyNote("Loading your log…") } }
                }
            }
            .modifier(MLScrollOnLaunch(proxy: proxy, ready: store.dashboard != nil))
            .onAppear { openDoseReminder(proxy) }
            .onReceive(NotificationCenter.default.publisher(for: ReminderRouter.opened)) { _ in openDoseReminder(proxy) }
        }
    }

    private func openDoseReminder(_ proxy: ScrollViewProxy) {
        guard ReminderRouter.pending == "meds" else { return }
        ReminderRouter.pending = nil
        DispatchQueue.main.async { proxy.scrollTo("plan", anchor: .top) }
    }
}
