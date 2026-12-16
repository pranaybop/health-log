import AppKit
import SwiftUI
import LogActivity
import LogCore
import LogHealth
import LogUI
import LogWhoop

/// Sidebar sections matching the iOS Log app tabs.
enum MacSection: Int, CaseIterable, Identifiable {
    case today = 0
    case meds = 1
    case trends = 2
    case log = 3
    case sleep = 4

    var id: Int { rawValue }

    var slug: String {
        switch self {
        case .today: return "today"
        case .meds: return "meds"
        case .trends: return "trends"
        case .log: return "log"
        case .sleep: return "sleep"
        }
    }

    var title: String {
        switch self {
        case .today: return "Today"
        case .meds: return "Meds"
        case .trends: return "Trends"
        case .log: return "Log"
        case .sleep: return "Sleep"
        }
    }

    var symbol: String {
        switch self {
        case .today: return "calendar"
        case .meds: return "syringe"
        case .trends: return "chart.xyaxis.line"
        case .log: return "plus.circle"
        case .sleep: return "bed.double.fill"
        }
    }

    var shortcut: KeyEquivalent {
        KeyEquivalent(Character("\(rawValue + 1)"))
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
           let match = MacSection.allCases.first(where: { $0.slug == demo }) {
            selected = match
        }
        #endif
    }

    func startIfNeeded() {
        guard !started else { return }
        started = true
        let store = LogStore.shared

        TodayTabs.onSelect = { [weak self] index in
            guard let self, let section = MacSection(rawValue: index) else { return }
            self.selected = section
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
        NSApp.setActivationPolicy(.regular)
        Task { @MainActor in
            MacShellState.shared.startIfNeeded()
        }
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
    @AppStorage("log.mac.showMenuBar") private var showMenuBar = true
    @State private var shell = MacShellState.shared
    private let store = LogStore.shared

    var body: some Scene {
        WindowGroup("Log", id: "main") {
            MacRootView(shell: shell)
                .environment(store)
                .tint(LogColor.link)
                .frame(minWidth: 760, minHeight: 560)
                .onAppear { shell.startIfNeeded() }
        }
        .defaultSize(width: 1080, height: 780)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Log a Meal…") {
                    shell.showMealSheet = true
                }
                .keyboardShortcut("m", modifiers: [.command, .shift])
                .disabled(store.isLocked || store.needsOnboarding)

                Button("Open Log Entry") {
                    shell.selected = .log
                }
                .keyboardShortcut("n", modifiers: [.command])
                .disabled(store.isLocked || store.needsOnboarding)
            }

            CommandMenu("Navigate") {
                ForEach(MacSection.allCases) { section in
                    Button(section.title) {
                        shell.selected = section
                    }
                    .keyboardShortcut(section.shortcut, modifiers: [.command])
                    .disabled(store.isLocked || store.needsOnboarding)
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

        Settings {
            MacSettingsView(showMenuBar: $showMenuBar)
                .environment(store)
        }

        MenuBarExtra(isInserted: $showMenuBar) {
            MacMenuBarView(shell: shell)
                .environment(store)
        } label: {
            MacMenuBarLabel()
                .environment(store)
        }
        .menuBarExtraStyle(.window)
    }
}

private struct MacSettingsView: View {
    @Binding var showMenuBar: Bool
    @Environment(LogStore.self) private var store

    var body: some View {
        Form {
            Toggle("Show Log summary in the menu bar", isOn: $showMenuBar)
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
