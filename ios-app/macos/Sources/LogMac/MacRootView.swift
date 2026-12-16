import SwiftUI
import LogActivity
import LogCore
import LogUI

struct MacRootView: View {
    @Bindable var shell: MacShellState
    @Environment(LogStore.self) private var store
    @Environment(\.openURL) private var openURL

    var body: some View {
        Group {
            if store.isLocked || store.needsOnboarding {
                GateView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(LogColor.bg)
            } else {
                NavigationSplitView {
                    sidebar
                        .navigationSplitViewColumnWidth(min: 205, ideal: 230, max: 265)
                } detail: {
                    detailContent
                        .toolbar { detailToolbar }
                }
                .navigationSplitViewStyle(.balanced)
            }
        }
        .modifier(MacPrivacyCover(shell: shell, canPrompt: !shell.showAccount && !shell.showMealSheet))
        .mealLoggingFallback(mode: store.mealLoggingMode, using: openURL, isPresented: $shell.showMealFallback) {
            if shell.canAccessWorkspace { shell.showMealSheet = true }
        }
        .sheet(isPresented: $shell.showAccount) {
            MacAccountSheet()
                .modifier(MacPrivacyCover(shell: shell))
                .environment(store)
                .tint(LogColor.link)
        }
        .sheet(isPresented: $shell.showMealSheet) {
            MacMealSheet()
                .modifier(MacPrivacyCover(shell: shell))
                .environment(store)
                .tint(LogColor.link)
        }
    }

    private var sidebar: some View {
        List(selection: Binding<MacSection?>(
            get: { shell.selected },
            set: { if let v = $0 { shell.selected = v } }
        )) {
            Section("Daily") {
                ForEach(MacSection.dailySections) { section in
                    sidebarRow(section)
                }
            }

            Section("Analytics") {
                ForEach(MacSection.analyticsSections) { section in
                    sidebarRow(section)
                }
            }

            Section("Medication") {
                ForEach(MacSection.medicationSections) { section in
                    sidebarRow(section)
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            sidebarFooter
        }
    }

    private func sidebarRow(_ section: MacSection) -> some View {
        Label {
            Text(section.title)
                .font(.system(size: 13, weight: shell.selected == section ? .semibold : .regular))
        } icon: {
            Image(systemName: section.symbol)
                .foregroundStyle(section.accentColor)
        }
        .tag(section)
    }

    private var sidebarFooter: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let summary = SidebarLiveSummary.make(store: store) {
                Button {
                    shell.selected = .today
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(summary.calorieHeadline)
                                .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(LogColor.ink)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            if let weight = summary.weightText {
                                Text(weight)
                                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(LogColor.ink2)
                            }
                        }
                        if let fill = summary.calorieFill {
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(LogColor.surface2)
                                    Capsule()
                                        .fill(fill > 1.0 ? LogColor.warn : LogColor.ringCalories)
                                        .frame(width: max(4, min(1, fill) * geo.size.width))
                                }
                            }
                            .frame(height: 5)
                        }
                        if let detail = summary.detailLine {
                            Text(detail)
                                .font(.system(size: 11))
                                .foregroundStyle(LogColor.ink2)
                                .lineLimit(1)
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(LogColor.surface.opacity(0.85), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(LogColor.cardBorder.opacity(0.7), lineWidth: 0.75)
                    )
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 12)
                .padding(.top, 8)
            }

            Divider()

            HStack(spacing: 8) {
                Circle()
                    .fill(store.refreshFailed ? LogColor.crit : (store.isRefreshing ? LogColor.warn : LogColor.good))
                    .frame(width: 7, height: 7)
                Text(statusLine)
                    .font(.caption)
                    .foregroundStyle(LogColor.ink2)
                    .lineLimit(1)
                Spacer()
                Button {
                    shell.showAccount = true
                } label: {
                    Image(systemName: "gearshape")
                        .font(.caption)
                        .foregroundStyle(LogColor.ink2)
                }
                .buttonStyle(.plain)
                .help("Account & Settings (⌘,)")
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 10)
        }
    }

    @ViewBuilder
    private var detailContent: some View {
        NavigationStack {
            Group {
                switch shell.selected {
                case .today:
                    TodayScreen()
                case .log:
                    LogScreen()
                case .weight:
                    TrendsScreen(fixedSection: "weight", title: "Weight & Forecast")
                case .nutrition:
                    TrendsScreen(fixedSection: "food", title: "Nutrition")
                case .sleep:
                    MacSleepWorkspaceScreen()
                case .body:
                    TrendsScreen(fixedSection: "body", title: "Body & Vitals")
                case .training:
                    TrendsScreen(fixedSection: "training", title: "Training")
                case .labs:
                    TrendsScreen(fixedSection: "labs", title: "Labs & Genetics")
                case .medsOverview:
                    MacMedsWorkspaceScreen(tab: .overview)
                case .medsVials:
                    MacMedsWorkspaceScreen(tab: .vials)
                case .medsInsights:
                    MacMedsWorkspaceScreen(tab: .insights)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(LogColor.bg)
        }
        .id(shell.selected)
    }

    @ToolbarContentBuilder
    private var detailToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                shell.logMeal(using: openURL)
            } label: {
                Label("Log meal", systemImage: "plus")
                    .labelStyle(.titleAndIcon)
            }
            .buttonStyle(.borderedProminent)
            .tint(LogColor.accent)
            .disabled(!shell.canLogMeal)
            .help("Log a meal (⇧⌘M)")

            Button {
                shell.refreshNow()
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
            .help("Refresh from Supabase (⌘R)")
            .disabled(store.isRefreshing)

            Button {
                shell.showAccount = true
            } label: {
                Label("Account", systemImage: "person.crop.circle")
            }
            .help("Account & Settings (⌘,)")
        }
    }

    private var statusLine: String {
        if store.refreshFailed { return "Offline" }
        if store.isRefreshing { return "Syncing…" }
        if store.isDemo { return "Demo data" }
        if let t = store.dataTime { return "Synced · \(LogTime.time(t))" }
        if let email = store.accountEmail { return email }
        return "Synced"
    }
}

/// A sheet sits above the main window. Keep its draft in place, cover both
/// surfaces, and let just the frontmost one start authentication.
private struct MacPrivacyCover: ViewModifier {
    let shell: MacShellState
    var canPrompt = true

    func body(content: Content) -> some View {
        content
            .disabled(shell.hidesPrivateData)
            .accessibilityHidden(shell.hidesPrivateData)
            .overlay {
                if shell.showAppLock && canPrompt {
                    AppLockCover { shell.unlockApp() }
                } else if shell.hidesPrivateData {
                    LogColor.bg.ignoresSafeArea()
                }
            }
    }
}

private struct SidebarLiveSummary {
    let calorieHeadline: String
    let calorieFill: Double?
    let weightText: String?
    let detailLine: String?

    @MainActor
    static func make(store: LogStore) -> SidebarLiveSummary? {
        guard let d = store.dashboard else { return nil }
        let snap = WidgetSnapshot.forWorkspace(d)
        let cal = snap.calories
        let calTarget = snap.calorieTarget

        let headline: String
        let fill: Double?
        if let cal, let calTarget, calTarget > 0 {
            let left = calTarget - cal
            headline = left >= 0
                ? "\(Fmt.num(left, 0)) kcal left"
                : "\(Fmt.num(-left, 0)) kcal over"
            fill = cal / calTarget
        } else if let cal, cal > 0 {
            headline = "\(Fmt.num(cal, 0)) kcal logged"
            fill = nil
        } else if let calTarget, calTarget > 0 {
            headline = "\(Fmt.num(calTarget, 0)) kcal left"
            fill = 0
        } else {
            headline = "No meals yet"
            fill = nil
        }

        let weightText = snap.trend.map { "\(Fmt.num($0, 1)) lb" }

        var details: [String] = []
        if let pro = snap.protein, pro > 0 {
            if let pTarget = snap.proteinTarget, pTarget > 0 {
                details.append("Protein \(Fmt.num(pro, 0)) / \(Fmt.num(pTarget, 0)) g")
            } else {
                details.append("Protein \(Fmt.num(pro, 0)) g")
            }
        } else if let email = store.accountEmail {
            details.append(email)
        }

        return SidebarLiveSummary(
            calorieHeadline: headline,
            calorieFill: fill,
            weightText: weightText,
            detailLine: details.first
        )
    }
}
