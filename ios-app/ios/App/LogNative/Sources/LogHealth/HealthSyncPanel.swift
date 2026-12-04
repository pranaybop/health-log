import SwiftUI
import UIKit
import LogCore

/// The Log tab's Apple Health card: "Sync the last 30 days", the backfill button
/// ("Backfill history", "Continue backfill", "Backfill again"), the last sync or what the last
/// sync did, and the backfill progress.
///
/// Owned by the Health stage (LogHealth/). Other screens only place it.
public struct HealthSyncPanel: View {
    public init() {}

    public var body: some View {
        HealthSyncFullPanel(status: HealthSyncStatus.shared)
    }
}

enum HealthPanelStyle {
    static let errorInk = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0xF0 / 255, green: 0x71 / 255, blue: 0x67 / 255, alpha: 1)
            : UIColor(red: 0xB4 / 255, green: 0x23 / 255, blue: 0x18 / 255, alpha: 1)
    })
}

struct HealthSyncFullPanel: View {
    let status: HealthSyncStatus

    var body: some View {
        let blocked = status.blockedReason
        VStack(alignment: .leading, spacing: 10) {
            Button {
                Task { _ = await NativeHealthSync.shared.syncNow(days: 30) }
            } label: {
                Text(status.isSyncing ? "Syncing…" : "Sync the last 30 days")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(status.isSyncing || blocked != nil)
            .accessibilityIdentifier("health.sync")

            Button {
                let restart = status.backfill.done
                Task { await NativeHealthSync.shared.backfill(restart: restart) }
            } label: {
                Text(status.backfillButtonTitle)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .disabled(status.backfill.running || blocked != nil)
            .accessibilityIdentifier("health.backfill")

            Text(blocked ?? status.statusLine)
                .font(.footnote)
                .monospacedDigit()
                .foregroundStyle(status.isError && blocked == nil ? HealthPanelStyle.errorInk : Color.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("health.status")

            let line = blocked == nil ? status.backfillLine : ""
            if !line.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if status.backfill.running {
                        ProgressView()
                            .controlSize(.mini)
                    }
                    Text(line)
                        .font(.footnote)
                        .monospacedDigit()
                        .foregroundStyle(Color.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .sensoryFeedback(.success, trigger: status.manualSyncs)
    }
}
