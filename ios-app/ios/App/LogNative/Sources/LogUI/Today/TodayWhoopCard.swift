import SwiftUI
import LogCore
import LogWhoop

/// Compact live WHOOP 5.0 card shown on Today when the strap is connected or has
/// readings recorded/synced for today.
struct TodayWhoopCard: View {
    let dashboard: Dashboard
    let dayKey: String

    private var client: WhoopClient { WhoopClient.shared }

    /// Whether the card should be shown on Today.
    static func shows(dashboard: Dashboard, dayKey: String) -> Bool {
        guard LogPreferences.shared.showTodayWhoop else { return false }
        let client = WhoopClient.shared
        if client.state != .disconnected || (client.summary.day == dayKey && client.summary.hasSyncableData) {
            return true
        }
        return syncedValue("whoop_hr_bpm", on: dayKey, in: dashboard) != nil
            || syncedValue("whoop_hrv_rmssd_ms", on: dayKey, in: dashboard) != nil
    }

    var body: some View {
        LogCard("WHOOP 5.0") {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                badge
                Spacer()
                if let battery = batteryPercent {
                    HStack(spacing: 6) {
                        Label(
                            isCharging ? "\(battery)% · Charging" : "\(battery)%",
                            systemImage: batteryIcon(battery, charging: isCharging)
                        )
                        .font(.footnote.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(isCharging ? LogColor.goodInk : LogColor.ink2)
                        if let pack = packBatteryPercent {
                            Text("Pack \(pack)%")
                                .font(.caption.weight(.medium))
                                .monospacedDigit()
                                .foregroundStyle(LogColor.ink2)
                        }
                    }
                }
            }

            HStack(spacing: 18) {
                stat(label: "Heart rate", value: hrText, unit: "bpm")
                stat(label: "HRV (RMSSD)", value: hrvText, unit: "ms")
                if let range = rangeText {
                    stat(label: "Range", value: range, unit: "bpm")
                }
                Spacer(minLength: 0)
            }

            if spo2Value != nil || skinTempC != nil || strainValue != nil {
                HStack(spacing: 18) {
                    if let spo2 = spo2Value {
                        stat(label: "SpO₂", value: "\(Int(spo2.rounded()))", unit: "%")
                    }
                    if let temp = skinTempC {
                        stat(label: "Skin temp", value: String(format: "%.1f", temp), unit: "°C")
                    }
                    if let strain = strainValue {
                        stat(label: "Strain", value: String(format: "%.1f", strain), unit: "")
                    }
                    Spacer(minLength: 0)
                }
            }

            if let fuel = WhoopAnalytics.fuelCue(dashboard: dashboard, dayKey: dayKey, liveStrain: strainValue) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: fuel.isUnderFueled ? "flame.fill" : "bolt.heart.fill")
                        .font(.footnote)
                        .foregroundStyle(fuel.isUnderFueled ? LogColor.warnInk : LogColor.accent)
                    Text(fuel.message)
                        .font(.footnote.weight(fuel.isUnderFueled ? .semibold : .regular))
                        .foregroundStyle(fuel.isUnderFueled ? LogColor.warnInk : LogColor.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 6)
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(fuel.isUnderFueled ? LogColor.warnSoft : LogColor.surface2, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            if let note = footerNote {
                TodayCaption(note)
            }
        }
        .accessibilityIdentifier("today.whoop")
    }

    // MARK: - Resolved values (live first, then synced Supabase health_metrics)

    private var liveHR: Int? {
        if client.state == .connected, let r = client.latestReading {
            return r.heartRate
        }
        if client.summary.day == dayKey, let hr = client.summary.latestHeartRate {
            return hr
        }
        return Self.syncedValue("whoop_hr_bpm", on: dayKey, in: dashboard).map { Int($0.rounded()) }
    }

    private var hrvMs: Double? {
        if client.summary.day == dayKey, let hrv = client.summary.hrvRmssdMs {
            return hrv
        }
        return Self.syncedValue("whoop_hrv_rmssd_ms", on: dayKey, in: dashboard)
    }

    private var batteryPercent: Int? {
        if client.summary.day == dayKey, let b = client.summary.batteryPercent {
            return b
        }
        return Self.syncedValue("whoop_battery_pct", on: dayKey, in: dashboard).map { Int($0.rounded()) }
    }

    private var isCharging: Bool {
        client.summary.day == dayKey && client.summary.isCharging
    }

    private var packBatteryPercent: Int? {
        if client.summary.day == dayKey, let p = client.summary.packBatteryPercent {
            return p
        }
        return Self.syncedValue("whoop_pack_battery_pct", on: dayKey, in: dashboard).map { Int($0.rounded()) }
    }

    private var spo2Value: Double? {
        if client.summary.day == dayKey, let v = client.summary.spo2Percent { return v }
        return Self.syncedValue("whoop_spo2_pct", on: dayKey, in: dashboard)
    }

    private var skinTempC: Double? {
        if client.summary.day == dayKey, let v = client.summary.skinTempC { return v }
        return Self.syncedValue("whoop_skin_temp_c", on: dayKey, in: dashboard)
    }

    private var strainValue: Double? {
        if client.summary.day == dayKey, let v = client.summary.strainScore { return v }
        return Self.syncedValue("whoop_strain", on: dayKey, in: dashboard)
    }

    private var rangeText: String? {
        if client.summary.day == dayKey,
           let lo = client.summary.minHeartRate,
           let hi = client.summary.maxHeartRate {
            return "\(lo)–\(hi)"
        }
        if let lo = Self.syncedValue("whoop_min_hr_bpm", on: dayKey, in: dashboard),
           let hi = Self.syncedValue("whoop_max_hr_bpm", on: dayKey, in: dashboard) {
            return "\(Int(lo.rounded()))–\(Int(hi.rounded()))"
        }
        return nil
    }

    private var hrText: String { liveHR.map { "\($0)" } ?? "—" }
    private var hrvText: String { hrvMs.map { "\(Int($0.rounded()))" } ?? "—" }

    @ViewBuilder
    private var badge: some View {
        switch client.state {
        case .connected:
            let label = client.isOnWrist ? "Live" : "Off-wrist"
            let fg = client.isOnWrist ? LogColor.goodInk : LogColor.warnInk
            let bg = client.isOnWrist ? LogColor.goodSoft : LogColor.warnSoft
            Text(label)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(fg)
                .padding(.horizontal, 10)
                .padding(.vertical, 3)
                .background(bg, in: Capsule())
        case .waitingForData:
            Text("Waiting for data")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(LogColor.warnInk)
                .padding(.horizontal, 10)
                .padding(.vertical, 3)
                .background(LogColor.warnSoft, in: Capsule())
        case .scanning, .connecting, .handshaking:
            Text(client.state.label)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(LogColor.ink2)
                .padding(.horizontal, 10)
                .padding(.vertical, 3)
                .background(LogColor.surface2, in: Capsule())
        case .disconnected:
            Text("Synced today")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(LogColor.ink2)
                .padding(.horizontal, 10)
                .padding(.vertical, 3)
                .background(LogColor.surface2, in: Capsule())
        }
    }

    private var footerNote: String? {
        if let err = client.errorMessage { return err }
        if client.state == .connected, let r = client.latestReading, !r.valid {
            return "Strap is off-wrist (flag 0). Link stays active; readings resume once worn."
        }
        if let synced = client.lastSyncedAt {
            return "Last synced \(LogTime.time(synced))."
        }
        return nil
    }

    private func stat(label: String, value: String, unit: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption)
                .foregroundStyle(LogColor.ink2)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(.title2.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(LogColor.ink)
                if value != "—" {
                    Text(unit)
                        .font(.caption)
                        .foregroundStyle(LogColor.ink2)
                }
            }
        }
    }

    private func batteryIcon(_ pct: Int, charging: Bool) -> String {
        if charging { return "battery.100.bolt" }
        switch pct {
        case 80...100: return "battery.100"
        case 55..<80: return "battery.75"
        case 30..<55: return "battery.50"
        case 10..<30: return "battery.25"
        default: return "battery.0"
        }
    }

    private static func syncedValue(_ metric: String, on dayKey: String, in dashboard: Dashboard) -> Double? {
        guard let series = dashboard.healthMetrics[metric] else { return nil }
        return series.last(where: { $0.day == dayKey })?.value
    }
}
