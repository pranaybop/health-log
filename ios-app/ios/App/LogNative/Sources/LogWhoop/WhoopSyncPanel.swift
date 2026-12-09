import SwiftUI
import UIKit
import LogCore

/// Settings panel for connecting a WHOOP 5.0 / MG strap, viewing live telemetry
/// (HR, RMSSD/SDNN HRV, battery, 6-axis IMU motion), configuring haptic alarms,
/// and syncing daily WHOOP readings to Supabase (`log.health_metrics`).
public struct WhoopSyncPanel: View {
    public init() {}

    public var body: some View {
        WhoopSyncPanelBody(client: WhoopClient.shared)
    }
}

private enum WhoopPanelStyle {
    static let errorInk = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0xF0 / 255, green: 0x71 / 255, blue: 0x67 / 255, alpha: 1)
            : UIColor(red: 0xB4 / 255, green: 0x23 / 255, blue: 0x18 / 255, alpha: 1)
    })
    static let liveInk = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0x34 / 255, green: 0xD3 / 255, blue: 0x99 / 255, alpha: 1)
            : UIColor(red: 0x05 / 255, green: 0x96 / 255, blue: 0x69 / 255, alpha: 1)
    })
}

private struct WhoopSyncPanelBody: View {
    let client: WhoopClient
    @State private var showSetupHelp = false
    @State private var showAlarmControls = false
    @State private var alarmPickerDate = Calendar.current.date(byAdding: .hour, value: 8, to: Date()) ?? Date()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Circle()
                    .fill(statusDotColor)
                    .frame(width: 8, height: 8)
                Text(statusTitle)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if let battery = client.summary.batteryPercent {
                    Label("\(battery)%", systemImage: batteryIcon(battery))
                        .font(.footnote.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }

            if client.isSyncing {
                Label("Uploading readings…", systemImage: "arrow.up.circle")
                    .font(.footnote)
            }
            Text(lastSyncLine)
                .font(.footnote)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("whoop.lastSync")

            if client.isActive || client.summary.hasSyncableData {
                metricsRow
            }

            HStack(spacing: 8) {
                Button {
                    if client.state == .disconnected {
                        client.connect()
                    } else {
                        client.disconnect()
                    }
                } label: {
                    Text(primaryButtonTitle)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(client.isOffloading)
                .accessibilityIdentifier("whoop.connect")

                if client.hasReadingsToSync {
                    Button {
                        Task { _ = await client.syncNow(manual: true) }
                    } label: {
                        Text(client.isSyncing ? "Syncing…" : "Sync readings")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .disabled(client.isSyncing || client.isOffloading)
                    .accessibilityIdentifier("whoop.sync")
                }
            }

            Button {
                client.offloadHistory()
            } label: {
                Text(client.isOffloading ? "Reading strap history…" : "Sync strap history")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .disabled(client.isOffloading)
            .accessibilityIdentifier("whoop.offload")

            Toggle(isOn: Binding(
                get: { client.autoOffloadEnabled },
                set: { client.autoOffloadEnabled = $0 }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Auto-offload history")
                        .font(.subheadline)
                    Text(autoOffloadSubtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityIdentifier("whoop.autoOffload")

            if let offloadMsg = client.offloadStatus {
                Text(offloadMsg)
                    .font(.footnote)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            if client.isActive {
                HStack(spacing: 8) {
                    Button {
                        client.toggleImuStreaming()
                    } label: {
                        Label(
                            client.imuStreaming ? "Stop 6-axis IMU" : "Start 6-axis IMU",
                            systemImage: client.imuStreaming ? "waveform.path.ecg" : "gyroscope"
                        )
                        .font(.footnote.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    if let g = client.latestMotionG {
                        Text(String(format: "%.2fg", g))
                            .font(.footnote.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Button("Buzz") { client.buzzStrap() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    Button("HR Broadcast") { client.enableHRBroadcast() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    Spacer()
                }

                DisclosureGroup(alarmDisclosureTitle, isExpanded: $showAlarmControls) {
                    VStack(alignment: .leading, spacing: 8) {
                        DatePicker("Wake time", selection: $alarmPickerDate, displayedComponents: [.date, .hourAndMinute])
                            .font(.footnote)
                        HStack(spacing: 8) {
                            Button("Set alarm") {
                                Task { await client.setAlarm(at: alarmPickerDate) }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(client.alarmBusy)

                            if client.scheduledAlarmDate != nil {
                                Button("Clear", role: .destructive) {
                                    Task { await client.clearAlarm() }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(client.alarmBusy)
                            }

                            Button("Stop buzz") {
                                Task { await client.stopAlarmVibration() }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(client.alarmBusy)
                        }
                        if let msg = client.alarmMessage {
                            Text(msg)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.top, 4)
                }
                .font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)
            }

            if let error = client.errorMessage {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(WhoopPanelStyle.errorInk)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("whoop.error")
            } else if let msg = client.syncMessage {
                Text(msg)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let debug = client.lastSampleDebug, client.isActive {
                Text(debug)
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            if client.hasSavedStrap && client.state == .disconnected {
                Button("Forget saved strap", role: .destructive) {
                    client.forgetStrap()
                }
                .font(.footnote)
                .accessibilityIdentifier("whoop.forget")
            }

            DisclosureGroup("Pairing & bonding tips", isExpanded: $showSetupHelp) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("• Keep your WHOOP 5.0 paired in the official WHOOP app on this iPhone (do not unpair it). iOS shares the encrypted bond with Log.")
                    Text("• If the strap is flashing blue, it is unpaired and won't stream HR over iOS CoreBluetooth — re-pair it in the WHOOP app first, wear it, then tap Connect here.")
                    Text("• Live HR, R-R intervals (RMSSD & SDNN HRV), battery, 6-axis IMU motion, and haptic alarms work directly over BLE.")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 4)
            }
            .font(.footnote.weight(.medium))
            .foregroundStyle(.secondary)
        }
    }

    private var lastSyncLine: String {
        guard let date = client.lastSyncedAt else { return "No successful sync yet" }
        return "Last synced \(LogTime.shortDate(date)), \(LogTime.time(date))"
    }

    private var autoOffloadSubtitle: String {
        if let last = client.lastOffloadAt {
            return "Runs automatically on open & hourly in background · last \(LogTime.time(last))"
        }
        return "Runs automatically on app open & hourly in background."
    }

    private var alarmDisclosureTitle: String {
        if let d = client.scheduledAlarmDate {
            return "Haptic alarm · \(LogTime.time(d))"
        }
        return "Haptic alarm"
    }

    private var statusTitle: String {
        let name = client.strapName ?? "WHOOP 5.0"
        switch client.state {
        case .disconnected:
            return client.hasSavedStrap ? "\(name) · Disconnected" : "Not connected"
        case .scanning:
            return "Scanning for WHOOP 5.0…"
        case .connecting:
            return "Connecting to \(name)…"
        case .handshaking:
            return "Opening session…"
        case .waitingForData:
            return "\(name) · Waiting for data…"
        case .connected:
            if let r = client.latestReading {
                return r.valid ? "\(name) · Live" : "\(name) · Off-wrist"
            }
            return "\(name) · Connected"
        }
    }

    private var statusDotColor: Color {
        switch client.state {
        case .connected:
            return client.isOnWrist ? WhoopPanelStyle.liveInk : .orange
        case .waitingForData:
            return .orange
        case .scanning, .connecting, .handshaking:
            return .blue
        case .disconnected:
            return Color.secondary.opacity(0.45)
        }
    }

    private var primaryButtonTitle: String {
        switch client.state {
        case .disconnected: return client.hasSavedStrap ? "Reconnect WHOOP 5.0" : "Connect WHOOP 5.0"
        case .scanning: return "Stop scanning"
        case .connecting, .handshaking: return "Cancel"
        case .waitingForData, .connected: return "Disconnect"
        }
    }

    private var metricsRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 14) {
                metricCell(
                    label: "HR",
                    value: client.latestReading.map { "\($0.heartRate)" } ?? client.summary.latestHeartRate.map { "\($0)" } ?? "—",
                    unit: "bpm"
                )
                metricCell(
                    label: "HRV",
                    value: client.summary.hrvRmssdMs.map { "\(Int($0.rounded()))" } ?? "—",
                    unit: "ms"
                )
                metricCell(
                    label: "SDNN",
                    value: client.summary.hrvSdnnMs.map { "\(Int($0.rounded()))" } ?? "—",
                    unit: "ms"
                )
                metricCell(
                    label: "Range",
                    value: rangeText,
                    unit: "bpm"
                )
                Spacer(minLength: 0)
            }
            if client.summary.stressScore != nil || client.summary.hrvPnn50Pct != nil || client.summary.respiratoryRate != nil || client.summary.estimatedVo2Max != nil {
                HStack(spacing: 14) {
                    if let stress = client.summary.stressScore {
                        metricCell(label: "Stress", value: String(format: "%.1f", stress), unit: "")
                    }
                    if let pnn50 = client.summary.hrvPnn50Pct {
                        metricCell(label: "pNN50", value: "\(Int(pnn50.rounded()))", unit: "%")
                    }
                    if let resp = client.summary.respiratoryRate {
                        metricCell(label: "Breath", value: String(format: "%.1f", resp), unit: "/m")
                    }
                    if let vo2 = client.summary.estimatedVo2Max {
                        metricCell(label: "VO₂", value: String(format: "%.0f", vo2), unit: "")
                    }
                    Spacer(minLength: 0)
                }
            }
            if client.summary.spo2Percent != nil || client.summary.skinTempC != nil || client.summary.strainScore != nil || client.summary.steps != nil {
                HStack(spacing: 14) {
                    if let spo2 = client.summary.spo2Percent {
                        metricCell(label: "SpO₂", value: "\(Int(spo2.rounded()))", unit: "%")
                    }
                    if let temp = client.summary.skinTempC {
                        metricCell(label: "Skin", value: String(format: "%.1f", temp), unit: "°C")
                    }
                    if let strain = client.summary.strainScore {
                        metricCell(label: "Strain", value: String(format: "%.1f", strain), unit: "")
                    }
                    if let steps = client.summary.steps {
                        metricCell(label: "Steps", value: "\(steps)", unit: "")
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.vertical, 6)
    }

    private var rangeText: String {
        if let lo = client.summary.minHeartRate, let hi = client.summary.maxHeartRate {
            return "\(lo)–\(hi)"
        }
        return "—"
    }

    private func metricCell(label: String, value: String, unit: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(.title3.weight(.semibold))
                    .monospacedDigit()
                if value != "—" {
                    Text(unit)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func batteryIcon(_ pct: Int) -> String {
        switch pct {
        case 80...100: return "battery.100"
        case 55..<80: return "battery.75"
        case 30..<55: return "battery.50"
        case 10..<30: return "battery.25"
        default: return "battery.0"
        }
    }
}
