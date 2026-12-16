import SwiftUI
import LogCore
import LogUI

struct MacRootView: View {
    @Bindable var shell: MacShellState
    @Environment(LogStore.self) private var store

    var body: some View {
        ZStack {
            if store.isLocked || store.needsOnboarding {
                GateView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(LogColor.bg)
            } else {
                NavigationSplitView {
                    sidebar
                        .navigationSplitViewColumnWidth(min: 190, ideal: 215, max: 250)
                } detail: {
                    detailContent
                        .toolbar { detailToolbar }
                }
                .navigationSplitViewStyle(.balanced)
            }

            if shell.showAppLock && !store.isLocked && !store.isDemo {
                AppLockCover {
                    shell.unlockApp()
                }
                .transition(.opacity)
            }
        }
        .sheet(isPresented: $shell.showAccount) {
            MacAccountSheet()
                .environment(store)
                .tint(LogColor.link)
        }
        .sheet(isPresented: $shell.showMealSheet) {
            MacMealSheet()
                .environment(store)
                .tint(LogColor.link)
        }
    }

    private var sidebar: some View {
        List(selection: Binding<MacSection?>(
            get: { shell.selected },
            set: { if let v = $0 { shell.selected = v } }
        )) {
            Section("Log") {
                ForEach(MacSection.allCases) { section in
                    Label(section.title, systemImage: section.symbol)
                        .tag(section)
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            VStack(alignment: .leading, spacing: 6) {
                Divider()
                HStack(spacing: 8) {
                    Circle()
                        .fill(store.isRefreshing ? LogColor.warn : LogColor.good)
                        .frame(width: 7, height: 7)
                    Text(statusLine)
                        .font(.caption)
                        .foregroundStyle(LogColor.ink2)
                        .lineLimit(1)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 10)
            }
        }
    }

    @ViewBuilder
    private var detailContent: some View {
        NavigationStack {
            Group {
                switch shell.selected {
                case .today:
                    TodayScreen()
                        .frame(maxWidth: 820)
                case .meds:
                    MedsScreen()
                        .frame(maxWidth: 820)
                case .trends:
                    TrendsScreen()
                        .frame(maxWidth: 980)
                case .log:
                    LogScreen()
                        .frame(maxWidth: 760)
                case .sleep:
                    SleepScreen()
                        .frame(maxWidth: 860)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(LogColor.bg)
        }
        .id(shell.selected)
    }

    @ToolbarContentBuilder
    private var detailToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                shell.showMealSheet = true
            } label: {
                Label("Log Meal", systemImage: "fork.knife")
            }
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
        if store.isRefreshing { return "Syncing…" }
        if store.isDemo { return "Demo data" }
        if let email = store.accountEmail { return email }
        return "Synced"
    }
}
