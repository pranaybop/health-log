import AppKit
import SwiftUI
import LogActivity
import LogCore
import LogHealth
import LogUI
import LogWhoop

/// Grouped sidebar sections for the native macOS workspace.
enum MacSection: String, CaseIterable, Identifiable {
    // Daily
    case today
    case log
    // Analytics (replaces iOS Trends chip bar & pushed Sleep detail)
    case weight
    case nutrition
    case sleep
    case body
    case training
    case labs
    // Medication (replaces iOS Meds push-navigation tiles)
    case medsOverview
    case medsVials
    case medsInsights

    var id: String { rawValue }

    static let dailySections: [MacSection] = [.today, .log]
    static let analyticsSections: [MacSection] = [.weight, .nutrition, .sleep, .body, .training, .labs]
    static let medicationSections: [MacSection] = [.medsOverview, .medsVials, .medsInsights]

    var title: String {
        switch self {
        case .today: return "Today"
        case .log: return "Quick Log"
        case .weight: return "Weight"
        case .nutrition: return "Nutrition"
        case .sleep: return "Sleep & Recovery"
        case .body: return "Body & Vitals"
        case .training: return "Training"
        case .labs: return "Labs"
        case .medsOverview: return "Plan & Levels"
        case .medsVials: return "Vials & Mixing"
        case .medsInsights: return "Insights & History"
        }
    }

    var symbol: String {
        switch self {
        case .today: return "calendar"
        case .log: return "plus.circle"
        case .weight: return "scalemass"
        case .nutrition: return "fork.knife"
        case .sleep: return "bed.double.fill"
        case .body: return "heart.text.square"
        case .training: return "figure.run"
        case .labs: return "cross.vial"
        case .medsOverview: return "syringe"
        case .medsVials: return "testtube.2"
        case .medsInsights: return "clock.arrow.circlepath"
        }
    }

    var accentColor: Color {
        switch self {
        case .today: return LogColor.accent
        case .log: return LogColor.link
        case .weight: return LogColor.s1
        case .nutrition: return LogColor.ringCalories
        case .sleep: return LogColor.ringSleep
        case .body: return LogColor.ringReadiness
        case .training: return LogColor.s4
        case .labs: return LogColor.s3
        case .medsOverview, .medsVials, .medsInsights: return LogColor.ringDrug
        }
    }

    var shortcut: KeyEquivalent? {
        switch self {
        case .today: return "1"
        case .log: return "2"
        case .weight: return "3"
        case .nutrition: return "4"
        case .sleep: return "5"
        case .body: return "6"
        case .training: return "7"
        case .labs: return "8"
        case .medsOverview: return "9"
        default: return nil
        }
    }

    static func fromTrendsSection(_ sectionID: String) -> MacSection {
        switch sectionID {
        case "food": return .nutrition
        case "body": return .body
        case "training": return .training
        case "labs": return .labs
        case "sleep": return .sleep
        default: return .weight
        }
    }

    static func fromDemoSlug(_ slug: String) -> MacSection? {
        switch slug.lowercased() {
        case "today": return .today
        case "log": return .log
        case "meds", "medsoverview": return .medsOverview
        case "vials", "medsvials": return .medsVials
        case "medsinsights": return .medsInsights
        case "trends", "weight": return .weight
        case "food", "nutrition": return .nutrition
        case "sleep": return .sleep
        case "body": return .body
        case "training": return .training
        case "labs": return .labs
        default: return MacSection(rawValue: slug)
        }
    }
}

@MainActor
@Observable
final class MacShellState {
    static let shared = MacShellState()

    var selected: MacSection = .today
    var showAccount = false
    var showMealSheet = false
    var showAppLock = false
    var appUnlockedOnce = false
    var leftAt: Date?

    private var started = false
    private var refreshTimer: Timer?

    private init() {
        #if DEBUG
        if let demo = LogStore.shared.demoTab,
           let match = MacSection.fromDemoSlug(demo) {
            selected = match
        } else if let demoSection = LogStore.shared.demoSection {
            selected = MacSection.fromTrendsSection(demoSection)
        }
        #endif
    }

    func startIfNeeded() {
        guard !started else { return }
        started = true
        let store = LogStore.shared

        TodayTabs.onSelect = { [weak self] index in
            guard let self else { return }
            switch index {
            case 0: self.selected = .today
            case 1: self.selected = .medsOverview
            case 2:
                let saved = UserDefaults.standard.string(forKey: "log.trendsSection") ?? "weight"
                self.selected = MacSection.fromTrendsSection(saved)
            case 3: self.selected = .log
            default: self.selected = .today
            }
        }

        MacWorkspaceRouter.onOpenTrendsSection = { [weak self] sectionID, _ in
            self?.selected = MacSection.fromTrendsSection(sectionID)
        }
        MacWorkspaceRouter.onOpenSleep = { [weak self] in
            self?.selected = .sleep
        }
        MacWorkspaceRouter.onOpenMeds = { [weak self] in
            self?.selected = .medsOverview
        }

        store.onLockChange = { [weak self] locked in
            self?.handleLockChange(locked)
        }

        ReminderScheduler.shared.bind()

        if AppLock.enabled, !store.isLocked, !store.isDemo, !appUnlockedOnce {
            showAppLock = true
        }

        Task { await store.start() }
        schedulePeriodicRefresh()
    }

    func didBecomeActive() {
        let store = LogStore.shared
        Task { await store.refresh() }
        ReminderScheduler.shared.reschedule(store.dashboard)
        if AppLock.enabled, !store.isLocked, !store.isDemo,
           let left = leftAt, Date().timeIntervalSince(left) > 60 {
            showAppLock = true
        }
        schedulePeriodicRefresh()
    }

    func didResignActive() {
        refreshTimer?.invalidate()
        refreshTimer = nil
        if !showAppLock {
            leftAt = Date()
        }
    }

    func unlockApp() {
        appUnlockedOnce = true
        showAppLock = false
    }

    var openMainWindowAction: (() -> Void)?

    func openMainWindow() {
        if let existing = NSApp.windows.first(where: { $0.canBecomeMain }) {
            existing.deminiaturize(nil)
            existing.makeKeyAndOrderFront(nil)
        } else {
            openMainWindowAction?()
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    func refreshNow() {
        Task { await LogStore.shared.refresh() }
    }

    private func handleLockChange(_ locked: Bool) {
        if locked {
            appUnlockedOnce = false
            showAppLock = false
            showAccount = false
            showMealSheet = false
            LogStore.shared.cancelWearableCatchUp()
            HomeWidgets.clear()
            WhoopClient.shared.signOut()
            HealthSyncStatus.resetSaved()
        } else {
            appUnlockedOnce = true
            Task { await LogStore.shared.start() }
        }
    }

    private func schedulePeriodicRefresh() {
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { _ in
            Task { @MainActor in await LogStore.shared.refresh() }
        }
    }
}

final class LogMacAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        DispatchQueue.main.async {
            MacShellState.shared.startIfNeeded()
            MacStatusBarController.shared.start()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            MacShellState.shared.openMainWindow()
        }
        return true
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        Task { @MainActor in
            MacShellState.shared.didBecomeActive()
        }
    }

    func applicationDidResignActive(_ notification: Notification) {
        Task { @MainActor in
            MacShellState.shared.didResignActive()
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.scheme?.lowercased() == "pranaybop-log" {
            Task { @MainActor in
                DeepLink.open(url)
            }
        }
    }
}

@main
struct LogMacApp: App {
    @NSApplicationDelegateAdaptor(LogMacAppDelegate.self) private var appDelegate
    private let shell = MacShellState.shared
    private let store = LogStore.shared

    var body: some Scene {
        WindowGroup("Log", id: "main") {
            MacMainWindowContainer(shell: shell)
                .environment(store)
                .tint(LogColor.link)
                .frame(minWidth: 880, minHeight: 620)
        }
        .defaultSize(width: 1280, height: 860)
        .windowToolbarStyle(.unified)
        .commands {
            LogMacCommands(shell: shell, store: store)
        }

        Settings {
            MacSettingsView()
                .environment(store)
        }
    }
}

private struct MacMainWindowContainer: View {
    var shell: MacShellState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        MacRootView(shell: shell)
            .onAppear {
                shell.openMainWindowAction = { openWindow(id: "main") }
                shell.startIfNeeded()
            }
    }
}

private struct LogMacCommands: Commands {
    var shell: MacShellState
    var store: LogStore

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Log a Meal…") {
                shell.showMealSheet = true
            }
            .keyboardShortcut("m", modifiers: [.command, .shift])
            .disabled(store.isLocked || store.needsOnboarding)

            Button("Open Quick Log") {
                shell.selected = .log
            }
            .keyboardShortcut("n", modifiers: [.command])
            .disabled(store.isLocked || store.needsOnboarding)
        }

        CommandMenu("Navigate") {
            ForEach(MacSection.allCases) { section in
                if let shortcut = section.shortcut {
                    Button(section.title) {
                        shell.selected = section
                    }
                    .keyboardShortcut(shortcut, modifiers: [.command])
                    .disabled(store.isLocked || store.needsOnboarding)
                } else {
                    Button(section.title) {
                        shell.selected = section
                    }
                    .disabled(store.isLocked || store.needsOnboarding)
                }
            }

            Divider()

            Button("Refresh Data") {
                shell.refreshNow()
            }
            .keyboardShortcut("r", modifiers: [.command])
            .disabled(store.isLocked)

            Button("Account & Settings…") {
                shell.showAccount = true
            }
            .keyboardShortcut(",", modifiers: [.command])
            .disabled(store.isLocked || store.needsOnboarding)
        }
    }
}

private struct MacSettingsView: View {
    @AppStorage(MacStatusBarController.preferenceKey) private var showMenuBar = true
    @Environment(LogStore.self) private var store

    var body: some View {
        Form {
            Toggle("Show Log summary in the menu bar", isOn: $showMenuBar)
                .onChange(of: showMenuBar) { _, newValue in
                    MacStatusBarController.shared.setEnabled(newValue)
                }
            if let email = store.accountEmail {
                LabeledContent("Signed in as", value: email)
            } else if !store.isLocked {
                LabeledContent("Session", value: store.isDemo ? "Demo data" : "Passcode")
            }
            LabeledContent("Sync", value: "Supabase (shared with iPhone)")
        }
        .formStyle(.grouped)
        .frame(width: 420, height: 180)
    }
}
