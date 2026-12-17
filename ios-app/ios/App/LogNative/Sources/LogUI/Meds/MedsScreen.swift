import SwiftUI
import LogCore

private enum MedsSection: String {
    case plan, sites, vials, level, insights, history

    init?(target: String?) {
        guard let target else { return nil }
        if target.hasPrefix("regimen-") { self = .plan }
        else if ["titration", "switch", "protocol"].contains(target) { self = .history }
        else { self.init(rawValue: target) }
    }

    var title: String {
        switch self {
        case .plan: "Dose plan"
        case .sites: "Injection sites"
        case .vials: "Vial inventory"
        case .level: "Active level"
        case .insights: "Med insights"
        case .history: "History & protocols"
        }
    }

    var symbol: String {
        switch self {
        case .plan: "calendar"
        case .sites: "scope"
        case .vials: "testtube.2"
        case .level: "waveform.path.ecg"
        case .insights: "chart.bar.xaxis"
        case .history: "clock.arrow.circlepath"
        }
    }
}

public struct MedsScreen: View {
    #if DEBUG && targetEnvironment(simulator) && LOG_HOT_RELOAD
    @ObservedObject private var hotReload = HotReload.shared
    #endif
    @Environment(LogStore.self) private var store
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var selection: MedsSection?
    @State private var showLogDose = TodayDebug.scrollTo == "dose"
    @State private var reconOpen = false

    public init() {}

    public var body: some View {
        ScreenScaffold("Meds") {
            if let data = store.medicationDashboard {
                receiptNotice
                let now = TodayDebug.now ?? Date()
                let groups = RegimenCard.grouped(Analytics.regimenStatuses(data, now: now))
                let due = groups.filter { $0.0.dueToday && !$0.0.loggedToday }
                let upcoming = Analytics.openPlan(data).filter { $0.isUpcoming(at: now) }.count
                let sealed = data.vials.filter(MLVialsCard.isUnopened).count
                let open = data.vials.filter { !MLVialsCard.isUnopened($0) && !MLVialsCard.isFinished($0) }.count
                #if os(macOS)
                MacTwoColumn(breakpoint: 840) {
                    if due.isEmpty || !Analytics.dosesToday(data, now: now).isEmpty ||
                        Analytics.nextPlanned(data, now: now) != nil {
                        MLNextDoseHero(data: data)
                    }
                    ForEach(due, id: \.0) { group in
                        RegimenCard(status: group.0, compact: true).id("regimen-\(group.0.regimen.compound ?? "")")
                    }
                    if MLDosePlanCard.shows(data) {
                        MLDosePlanCard(data: data).id("plan-preview")
                    }
                } trailing: {
                    HStack(alignment: .top, spacing: 10) {
                        tile(.plan, title: "Dose plan", detail: "\(upcoming) upcoming")
                        tile(.vials, title: "Vials", detail: "\(open) open · \(sealed) sealed")
                    }
                    HStack(spacing: 2) {
                        shortcut(.sites, title: "Sites")
                        shortcut(.level, title: "Estimates")
                        shortcut(.history, title: "History")
                    }
                    .padding(5)
                    .background(LogColor.surface, in: RoundedRectangle(cornerRadius: 18))
                    MLLevelCard(data: data).id("level-preview")
                    MLVialsCard(data: data).id("vials-preview")
                }
                #else
                if due.isEmpty || !Analytics.dosesToday(data, now: now).isEmpty ||
                    Analytics.nextPlanned(data, now: now) != nil {
                    MLNextDoseHero(data: data)
                }
                ForEach(due, id: \.0) { group in
                    RegimenCard(status: group.0, compact: true).id("regimen-\(group.0.regimen.compound ?? "")")
                }

                let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(alignment: .top, spacing: 10))
                layout {
                    tile(.plan, title: "Dose plan", detail: "\(upcoming) upcoming")
                    tile(.vials, title: "Vials", detail: "\(open) open · \(sealed) sealed")
                }

                let shortcuts = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 2))
                shortcuts {
                    shortcut(.sites, title: "Sites")
                    shortcut(.level, title: "Estimates")
                    shortcut(.insights, title: "Insights")
                    shortcut(.history, title: "History")
                }
                .padding(5)
                .background(LogColor.surface, in: RoundedRectangle(cornerRadius: 18))
                #endif
            } else {
                LogCard { HStack(spacing: 10) { ProgressView(); EmptyNote("Loading your log…") } }
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { showLogDose = true } label: {
                    Label("Log dose", systemImage: "plus")
                        .labelStyle(.titleAndIcon)
                }
                .accessibilityIdentifier("meds.logDose")
            }
        }
        .sheet(isPresented: $showLogDose) {
            NavigationStack {
                ScrollView {
                    MLDoseForm(open: .constant(true))
                        .padding(LogMetric.gutter)
                }
                .scrollDismissesKeyboard(.interactively)
                .background(LogColor.bg.ignoresSafeArea())
                .navigationTitle("Log a dose")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Done") { showLogDose = false } }
                }
                .modifier(MLKeyboardDoneOverlay())
            }
            .environment(store)
            .presentationDetents([.large])
        }
        .navigationDestination(item: $selection) { section in
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: LogMetric.stack) {
                        if let data = store.medicationDashboard {
                            receiptNotice
                            detail(section, data: data)
                        }
                        else { ProgressView() }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    #if os(macOS)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 16)
                    #else
                    .padding(LogMetric.gutter)
                    #endif
                }
                .background(LogColor.bg)
                .modifier(MLScrollOnLaunch(proxy: proxy, ready: store.dashboard != nil))
            }
            .navigationTitle(section.title)
            .navigationBarTitleDisplayMode(.inline)
        }
        .onAppear { openReminder() }
        .task {
            if let initial = MedsSection(target: TodayDebug.scrollTo), selection == nil { selection = initial }
            if !store.isDemo && !store.isRefreshing { await store.refresh() }
        }
        .onReceive(NotificationCenter.default.publisher(for: ReminderRouter.opened)) { _ in openReminder() }
    }

    @ViewBuilder private var receiptNotice: some View {
        if store.awaitingMedicationRefresh {
            Label("Recorded · waiting for refresh", systemImage: "checkmark.circle")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(LogColor.ink2)
                .accessibilityIdentifier("meds.awaitingRefresh")
        }
    }

    private func tile(_ section: MedsSection, title: String, detail: String) -> some View {
        Button { selection = section } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Image(systemName: section.symbol)
                        .font(.body.weight(.semibold)).foregroundStyle(LogColor.link)
                        .frame(width: 32, height: 32)
                        .background(LogColor.accentSoft, in: RoundedRectangle(cornerRadius: 9))
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption2.bold()).foregroundStyle(LogColor.ink2)
                }
                Text(title).font(.headline).foregroundStyle(LogColor.ink).padding(.top, 7)
                Text(detail).font(.footnote).foregroundStyle(LogColor.ink2)
            }
            .padding(15)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(LogColor.surface, in: RoundedRectangle(cornerRadius: 18))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("meds.section.\(section.rawValue)")
    }

    private func shortcut(_ section: MedsSection, title: String) -> some View {
        Button { selection = section } label: {
            Label {
                Text(title).font(.footnote.weight(.medium)).foregroundStyle(LogColor.ink)
            } icon: {
                Image(systemName: section.symbol).font(.subheadline).foregroundStyle(LogColor.link)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(section.title)
        .accessibilityIdentifier("meds.section.\(section.rawValue)")
    }

    @ViewBuilder
    private func detail(_ section: MedsSection, data: Dashboard) -> some View {
        switch section {
        case .plan:
            if MLDosePlanCard.shows(data) { MLDosePlanCard(data: data).id("plan") }
            let groups = RegimenCard.grouped(Analytics.regimenStatuses(data, now: TodayDebug.now ?? Date()))
            ForEach(groups, id: \.0) { group in
                RegimenCard(status: group.0, later: group.1).id("regimen-\(group.0.regimen.compound ?? "")")
            }
            if !MLDosePlanCard.shows(data) && groups.isEmpty { EmptyNote("No dose plan yet.") }
        case .sites: MLSitesCard(data: data).id("sites")
        case .vials:
            MLVialsCard(data: data).id("vials")
            MLReconForm(open: $reconOpen).id("recon")
        case .level: MLLevelCard(data: data).id("level")
        case .insights:
            TrMedsSectionView(m: TrMedsModel(data, now: TodayDebug.now ?? Date())).id("insights")
        case .history:
            if let synced = store.dashboard { MLDoseHistoryCard(data: synced).id("history") }
            MLTitrationCard(data: data).id("titration")
            if !data.protocols.isEmpty { MLProtocolCard(data: data).id("protocol") }
        }
    }

    private func openReminder() {
        guard ReminderRouter.pending == "meds" else { return }
        ReminderRouter.pending = nil
        selection = .plan
    }
}

#if os(macOS)
/// Sidebar-driven medication views on macOS (replaces iOS push-navigation tiles).
public enum MacMedsTab: String, Sendable {
    case overview
    case vials
    case insights

    var title: String {
        switch self {
        case .overview: return "Plan & Levels"
        case .vials: return "Vials & Mixing"
        case .insights: return "Med Insights & History"
        }
    }
}

public struct MacMedsWorkspaceScreen: View {
    @Environment(LogStore.self) private var store
    @State private var showLogDose = TodayDebug.scrollTo == "dose"
    @State private var reconOpen = true
    public let tab: MacMedsTab

    public init(tab: MacMedsTab) {
        self.tab = tab
    }

    public var body: some View {
        ScreenScaffold(tab.title) {
            if let data = store.medicationDashboard {
                if store.awaitingMedicationRefresh {
                    Label("Recorded · waiting for refresh", systemImage: "checkmark.circle")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(LogColor.ink2)
                }
                content(for: data)
            } else {
                LogCard { HStack(spacing: 10) { ProgressView(); EmptyNote("Loading your log…") } }
            }
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button { showLogDose = true } label: {
                    Label("Log Dose", systemImage: "plus")
                }
                .help("Log a dose")
            }
        }
        .sheet(isPresented: $showLogDose) {
            NavigationStack {
                ScrollView {
                    MLDoseForm(open: .constant(true))
                        .padding(LogMetric.gutter)
                }
                .background(LogColor.bg.ignoresSafeArea())
                .navigationTitle("Log a dose")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Done") { showLogDose = false } }
                }
            }
            .environment(store)
            .macSheetSize(width: 500, height: 560)
        }
        .task {
            if !store.isDemo && !store.isRefreshing { await store.refresh() }
        }
    }

    @ViewBuilder
    private func content(for data: Dashboard) -> some View {
        let now = TodayDebug.now ?? Date()
        switch tab {
        case .overview:
            let groups = RegimenCard.grouped(Analytics.regimenStatuses(data, now: now))
            let due = groups.filter { $0.0.dueToday && !$0.0.loggedToday }
            MacTwoColumn(breakpoint: 860) {
                if due.isEmpty || !Analytics.dosesToday(data, now: now).isEmpty ||
                    Analytics.nextPlanned(data, now: now) != nil {
                    MLNextDoseHero(data: data)
                }
                ForEach(due, id: \.0) { group in
                    RegimenCard(status: group.0, compact: true).id("regimen-\(group.0.regimen.compound ?? "")")
                }
                if MLDosePlanCard.shows(data) {
                    MLDosePlanCard(data: data).id("plan")
                }
                if !groups.isEmpty {
                    ForEach(groups, id: \.0) { group in
                        RegimenCard(status: group.0, later: group.1).id("regimen-full-\(group.0.regimen.compound ?? "")")
                    }
                }
            } trailing: {
                MLLevelCard(data: data).id("level")
                MLSitesCard(data: data).id("sites")
            }
        case .vials:
            MacTwoColumn(breakpoint: 860) {
                MLVialsCard(data: data).id("vials")
            } trailing: {
                MLReconForm(open: $reconOpen).id("recon")
            }
        case .insights:
            MacTwoColumn(breakpoint: 860) {
                TrMedsSectionView(m: TrMedsModel(data, now: now)).id("insights")
            } trailing: {
                if let synced = store.dashboard { MLDoseHistoryCard(data: synced).id("history") }
                MLTitrationCard(data: data).id("titration")
                if !data.protocols.isEmpty { MLProtocolCard(data: data).id("protocol") }
            }
        }
    }
}
#endif
