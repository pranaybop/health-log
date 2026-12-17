import SwiftUI
import LogCore

/// Settings screen for customizing Today card visibility, Trends tab layout,
/// and Apple Watch vs WHOOP sensor priority.
struct CustomizeSettingsView: View {
    private var prefs: LogPreferences { LogPreferences.shared }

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

            Section {
                Toggle(isOn: Binding(
                    get: { prefs.focusedTrends },
                    set: { prefs.focusedTrends = $0 }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Focused Trends")
                        Text("Keep secondary sections tucked into a compact menu.")
                            .font(.caption)
                            .foregroundStyle(LogColor.ink2)
                    }
                }
                .tint(LogColor.accent)
            } header: {
                Text("Trends")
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

                Toggle("Office, home & gym", isOn: Binding(
                    get: { prefs.showTodayOffice },
                    set: { prefs.showTodayOffice = $0 }
                ))
                .tint(LogColor.accent)
            }
        }
        .navigationTitle("Layout & sensors")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("settings.customize")
    }
}
