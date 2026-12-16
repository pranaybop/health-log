import SwiftUI
import LogCore

public struct LogScreen: View {
    #if DEBUG && targetEnvironment(simulator) && LOG_HOT_RELOAD
    @ObservedObject private var hotReload = HotReload.shared
    #endif
    @Environment(LogStore.self) private var store
    @State private var open: [String: Bool] = LogScreen.initialOpen
    @State private var checkInOpen = TodayDebug.value("-checkinDay") != nil || TodayDebug.scrollTo == "checkin"

    public init() {}

    static let folds = ["workout", "side", "measure"]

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
                #if os(macOS)
                MacTwoColumn(breakpoint: 840) {
                    MLWeighInCard().id("weigh")
                    MLFold("Today’s check-in", hint: "Mood, appetite, energy and sleep", open: $checkInOpen) {
                        CheckinForm(day: TodayDebug.value("-checkinDay") ?? LogTime.today())
                    }
                    .id("checkin")
                } trailing: {
                    TodaySectionHeader("More to log")
                        .id("more")
                    MLWorkoutForm(open: folded("workout")).id("workout")
                    MLSideEffectForm(open: folded("side")).id("side")
                    MLMeasurementForm(open: folded("measure")).id("measure")
                }
                #else
                LogQuickActions(weigh: {
                    withAnimation { proxy.scrollTo("weigh", anchor: .top) }
                }, checkIn: {
                    checkInOpen = true
                    withAnimation { proxy.scrollTo("checkin", anchor: .top) }
                })
                MLWeighInCard().id("weigh")
                MLFold("Today’s check-in", hint: "Mood, appetite, energy and sleep", open: $checkInOpen) {
                    CheckinForm(day: TodayDebug.value("-checkinDay") ?? LogTime.today())
                }
                .id("checkin")
                TodaySectionHeader("More to log")
                    .id("more")
                Group {
                    MLWorkoutForm(open: folded("workout")).id("workout")
                    MLSideEffectForm(open: folded("side")).id("side")
                    MLMeasurementForm(open: folded("measure")).id("measure")
                }
                #endif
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
