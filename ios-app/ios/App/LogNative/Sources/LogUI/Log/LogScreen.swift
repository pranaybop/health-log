import SwiftUI
import LogCore
import LogHealth
import LogWhoop

public struct LogScreen: View {
    @Environment(LogStore.self) private var store
    @State private var open: [String: Bool] = LogScreen.initialOpen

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
                LogCard("Today’s check-in") {
                    Caption("How the day went. Everything is optional, and saving again updates today’s answers.")
                    CheckinForm(day: TodayDebug.value("-checkinDay") ?? LogTime.today())
                }
                .id("checkin")
                MLWeighInCard().id("weigh")
                MLEarnItCard().id("earn")
                Text("More to log")
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                    .foregroundStyle(LogColor.ink)
                    .padding(.horizontal, 4)
                    .padding(.top, 10)
                    .accessibilityAddTraits(.isHeader)
                    .id("more")
                Group {
                    MLWorkoutForm(open: folded("workout")).id("workout")
                    MLDoseForm(open: folded("dose")).id("dose")
                    MLSideEffectForm(open: folded("side")).id("side")
                    MLMeasurementForm(open: folded("measure")).id("measure")
                    MLVialForm(open: folded("vial")).id("vial")
                    MLReconForm(open: folded("recon")).id("recon")
                }
                Text("Settings")
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                    .foregroundStyle(LogColor.ink)
                    .padding(.horizontal, 4)
                    .padding(.top, 10)
                    .accessibilityAddTraits(.isHeader)
                    .id("settings")
                LogCard {
                    VStack(alignment: .leading, spacing: 12) {
                        DisclosureGroup("WHOOP 5.0", isExpanded: folded("set-whoop")) {
                            WhoopSyncPanel().padding(.top, 8)
                        }
                        .font(.headline)
                        .id("whoop")
                        Rectangle().fill(LogColor.hairline).frame(height: 1)
                        DisclosureGroup("Apple Health", isExpanded: folded("set-health")) {
                            VStack(alignment: .leading, spacing: 8) {
                                Caption("Syncs activity, sleep, heart and weigh-ins each time the app opens.")
                                HealthSyncPanel()
                            }
                            .padding(.top, 8)
                        }
                        .font(.headline)
                        .id("health")
                        Rectangle().fill(LogColor.hairline).frame(height: 1)
                        DisclosureGroup("Customize layout & sensors", isExpanded: folded("set-customize")) {
                            CustomizeSettingsCard().padding(.top, 8)
                        }
                        .font(.headline)
                        .id("customize")
                        Rectangle().fill(LogColor.hairline).frame(height: 1)
                        DisclosureGroup("Reminders", isExpanded: folded("set-reminders")) {
                            ReminderSettingsCard().padding(.top, 8)
                        }
                        .font(.headline)
                        .id("reminders")
                    }
                }
                Text(MLAppVersion.text)
                    .font(.footnote)
                    .foregroundStyle(LogColor.ink2)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 8)
                    .id("version")
            }
            .scrollDismissesKeyboard(.interactively)
            .environment(\.mlKeyboardDoneShown, true)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { MLKeyboard.dismiss() }
                }
            }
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
