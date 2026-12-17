import SwiftUI
import LogCore

/// Settings screen for customizing Today card visibility, Trends tab layout,
/// and Apple Watch vs WHOOP sensor priority.
struct CustomizeSettingsView: View {
    @Bindable private var prefs = LogPreferences.shared

    var body: some View {
        Form {
            Section {
                Picker("Sensor priority", selection: Binding(
                    get: { prefs.sensorPriority },
                    set: { prefs.sensorPriority = $0 }
                )) {
                    ForEach(SensorPriority.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
            } header: {
                Text("Sensor priority (HRV, RHR, Sleep, Temp, SpO₂)")
            } footer: {
                Text(prefs.sensorPriority.caption)
            }

            Section("Optional Today cards") {
                Toggle("WHOOP live card", isOn: Binding(
                    get: { prefs.showTodayWhoop },
                    set: { prefs.showTodayWhoop = $0 }
                ))
                .tint(LogColor.accent)

                Toggle("Habits", isOn: Binding(
                    get: { prefs.showTodayHabits },
                    set: { prefs.showTodayHabits = $0 }
                ))
                .tint(LogColor.accent)

                Toggle("Office, home & gym", isOn: $prefs.showTodayOffice)
                    .tint(LogColor.accent)
                    .accessibilityIdentifier("settings.today.office")

                NavigationLink("View visit times") {
                    ScrollView {
                        TodayOfficeCard(now: TodayDebug.now ?? Date()).padding()
                    }
                    .background(LogColor.bg)
                    .navigationTitle("Visit times")
                }
                .accessibilityIdentifier("settings.link.visits")
            }
        }
        .navigationTitle("Layout & sensors")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("settings.customize")
    }
}
