import SwiftUI
import UIKit
import LogCore

/// Settings panel for connecting a WHOOP 5.0 / MG strap, viewing live telemetry,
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

            if client.state == .connected || client.summary.hasSyncableData {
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
                .accessibilityIdentifier("whoop.connect")

                if client.summary.hasSyncableData {
                    Button {
                        Task { _ = await client.syncNow(manual: true) }
                    } label: {
                        Text(client.isSyncing ? "Syncing…" : "Sync")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .disabled(client.isSyncing)
                    .accessibilityIdentifier("whoop.sync")
                }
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
            } else if let synced = client.lastSyncedAt {
                Text("Last synced \(LogTime.time(synced))")
                    .font(.footnote)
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
                    Text("• WHOOP 5.0 holds one Bluetooth bond at a time. To re-pair, first unpair inside the WHOOP app (Device Settings → Advanced → Unpair); removing it only in iOS Settings isn't enough.")
                    Text("• Keep the strap off-wrist with green LEDs off, hold by the sides without covering the sensors, and tap firmly 5–8 times until only the blue LED flashes.")
                    Text("• The official WHOOP app won't sync concurrently while Log holds the active BLE connection.")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 4)
            }
            .font(.footnote.weight(.medium))
            .foregroundStyle(.secondary)
        }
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
        case .connected: return "Disconnect"
        }
    }

    private var metricsRow: some View {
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
                label: "Range",
                value: rangeText,
                unit: "bpm"
            )
            Spacer(minLength: 0)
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
