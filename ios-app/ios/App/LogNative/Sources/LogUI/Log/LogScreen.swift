import SwiftUI
import LogCore

public struct LogScreen: View {
    #if DEBUG && targetEnvironment(simulator) && LOG_HOT_RELOAD
    @ObservedObject private var hotReload = HotReload.shared
    #endif
    @Environment(LogStore.self) private var store
    @State private var open: [String: Bool] = LogScreen.initialOpen
    @State private var checkInOpen = TodayDebug.value("-checkinDay") != nil || TodayDebug.scrollTo == "checkin"

    @State private var showSettings = ["settings", "customize", "reminders", "health", "whoop", "version"]
        .contains(TodayDebug.scrollTo ?? "")

    public init() {}

    static let folds = ["workout", "dose", "side", "measure", "vial", "recon"]

    static var initialOpen: [String: Bool] {
        guard let t = TodayDebug.scrollTo, folds.contains(t) else { return [:] }
        return [t: true]
    }

    private func folded(_ id: String) -> Binding<Bool> {
        Binding(get: { open[id] ?? false }, set: { open[id] = $0 })
    }

    public var body: some View {
        ScrollViewReader { proxy in
            ScreenScaffold("Log") {
                MealEntryShortcuts()
                MLWeighInCard().id("weigh")
                WaterLogCard().id("water")
                MLFold("Today’s check-in", hint: "Mood, appetite, energy and sleep", open: $checkInOpen) {
                    CheckinForm(day: TodayDebug.value("-checkinDay") ?? LogTime.today())
                }
                .id("checkin")
                MLEarnItCard().id("earn")
                TodaySectionHeader("More to log")
                    .id("more")
                Group {
                    MLWorkoutForm(open: folded("workout")).id("workout")
                    MLDoseForm(open: folded("dose")).id("dose")
                    MLSideEffectForm(open: folded("side")).id("side")
                    MLMeasurementForm(open: folded("measure")).id("measure")
                    MLVialForm(open: folded("vial")).id("vial")
                    MLReconForm(open: folded("recon")).id("recon")
                }
                DisclosureGroup("Settings & data sources", isExpanded: $showSettings) {
                    LogSettingsPanel()
                }
                .font(.headline)
                .padding(.vertical, 8)
                .id("settings")
            }
            .environment(\.mlKeyboardDoneShown, true)
            .modifier(MLKeyboardDoneOverlay())
            .modifier(MLScrollOnLaunch(proxy: proxy, ready: store.dashboard != nil))
            .onAppear { openWeighReminder(proxy) }
            .onReceive(NotificationCenter.default.publisher(for: ReminderRouter.opened)) { _ in openWeighReminder(proxy) }
        }
    }

    private func openWeighReminder(_ proxy: ScrollViewProxy) {
        guard ReminderRouter.pending == "weigh" else { return }
        ReminderRouter.pending = nil
        DispatchQueue.main.async { proxy.scrollTo("weigh", anchor: .top) }
    }
}

private struct MealEntryShortcuts: View {
    enum Entry: String, Identifiable {
        case scan, manual, library
        var id: String { rawValue }
    }

    @State private var entry: Entry?
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(LogStore.self) private var store

    var body: some View {
        let count = typeSize.isAccessibilitySize ? 1 : (BarcodeScanSheet.isAvailable || typeSize > .large ? 2 : 3)
        let columns = Array(repeating: GridItem(.flexible(), spacing: 8, alignment: .top), count: count)
        LazyVGrid(columns: columns, spacing: 8) {
            LogMealButton(compact: true)
            if BarcodeScanSheet.isAvailable {
                Button { entry = .scan } label: { LogActionLabel(title: "Scan", icon: "barcode.viewfinder") }
                    .accessibilityLabel("Scan a food barcode")
                    .accessibilityIdentifier("meal.scan")
            }
            Button { entry = .manual } label: { LogActionLabel(title: "Manual", icon: "square.and.pencil") }
                .accessibilityLabel("Enter food by hand")
                .accessibilityIdentifier("meal.manual")
            Button { entry = .library } label: { LogActionLabel(title: "Library", icon: "books.vertical") }
                .accessibilityLabel("Saved meals, recent foods and recipes")
                .accessibilityIdentifier("meal.library")
                .disabled(store.diaryScope == nil)
        }
        .buttonStyle(.plain)
        .sheet(item: $entry) { choice in
            MealSheet(initialScan: choice == .scan, initialManual: choice == .manual,
                      initialLibrary: choice == .library).environment(store)
        }
    }
}

struct LogSettingsPanel: View {
    @State private var customize = false
    @State private var reminders = false

    var body: some View {
        VStack(alignment: .leading, spacing: LogMetric.stack) {
            LogCard {
                VStack(alignment: .leading, spacing: 12) {
                    DisclosureGroup("Customize layout & sensors", isExpanded: $customize) {
                        CustomizeSettingsCard().padding(.top, 8)
                    }
                    .font(.headline)
                    .id("customize")
                    Rectangle().fill(LogColor.hairline).frame(height: 1)
                    DisclosureGroup("Reminders", isExpanded: $reminders) {
                        ReminderSettingsCard().padding(.top, 8)
                    }
                    .font(.headline)
                    .id("reminders")
                }
            }
            DataSourcesSettings()
            Text(MLAppVersion.text)
                .font(.footnote)
                .foregroundStyle(LogColor.ink2)
                .frame(maxWidth: .infinity)
                .padding(.top, 8)
                .id("version")
        }
        .font(.body)
    }
}
