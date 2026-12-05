import SwiftUI
import LogCore

/// Settings card for customizing Today card visibility, Trends tab declutter,
/// and Apple Watch vs WHOOP sensor priority.
struct CustomizeSettingsCard: View {
    private var prefs: LogPreferences { LogPreferences.shared }

    var body: some View {
        LogCard("Customize layout & sensors") {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Sensor priority (HRV, RHR, Sleep, Temp, SpO₂)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(LogColor.ink)
                    Picker("Sensor priority", selection: Binding(
                        get: { prefs.sensorPriority },
                        set: { prefs.sensorPriority = $0 }
                    )) {
                        ForEach(SensorPriority.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    Text(prefs.sensorPriority.caption)
                        .font(.caption)
                        .foregroundStyle(LogColor.ink2)
                }

                Rectangle().fill(LogColor.hairline).frame(height: 1)

                Toggle(isOn: Binding(
                    get: { prefs.focusedTrends },
                    set: { prefs.focusedTrends = $0 }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Focused Trends")
                            .font(.subheadline.weight(.medium))
                        Text("Show 5 core tabs in the pill bar; keep extra sections in a compact menu.")
                            .font(.caption)
                            .foregroundStyle(LogColor.ink2)
                    }
                }

                Rectangle().fill(LogColor.hairline).frame(height: 1)

                Text("Today cards")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(LogColor.ink)

                Toggle("WHOOP live card", isOn: Binding(
                    get: { prefs.showTodayWhoop },
                    set: { prefs.showTodayWhoop = $0 }
                ))
                .font(.subheadline)

                Toggle("Habits", isOn: Binding(
                    get: { prefs.showTodayHabits },
                    set: { prefs.showTodayHabits = $0 }
                ))
                .font(.subheadline)

                Toggle("Office, home & gym", isOn: Binding(
                    get: { prefs.showTodayOffice },
                    set: { prefs.showTodayOffice = $0 }
                ))
                .font(.subheadline)

                Toggle("Check-in & feel nudges", isOn: Binding(
                    get: { prefs.showTodayNudges },
                    set: { prefs.showTodayNudges = $0 }
                ))
                .font(.subheadline)
            }
        }
        .accessibilityIdentifier("settings.customize")
    }
}
