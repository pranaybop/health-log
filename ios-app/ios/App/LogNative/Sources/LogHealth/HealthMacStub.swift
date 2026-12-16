#if os(macOS)
import Foundation
import SwiftUI
import LogCore

/// macOS stub for Apple Health sync. HealthKit is iOS/watchOS-only; your iPhone syncs
/// Apple Health data to Supabase and the Mac app reads it directly from there.
public final class NativeHealthSync: @unchecked Sendable {
    public static let shared = NativeHealthSync()
    public static let backgroundTaskId = "com.pranaybop.log.healthsync"

    public static func registerBackgroundTasks() {}
    public static func scheduleBackgroundRefresh() {}

    public func chronologicalAge(now: Date = Date()) -> Double? { nil }

    public func sync(days: Int) async -> HealthSyncResult {
        HealthSyncResult()
    }

    public func syncNow(days: Int) async -> HealthSyncResult {
        await sync(days: days)
    }

    public func backfill(restart: Bool) async {}
}

public enum HealthSyncStatus {
    public static func resetSaved() {}
}

public struct HealthSyncPanel: View {
    public var compact: Bool

    public init(compact: Bool = false) {
        self.compact = compact
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "heart.fill")
                    .foregroundStyle(.pink)
                Text("Apple Health")
                    .font(.headline)
            }
            Text("Apple Health sync runs on your iPhone and automatically appears here via your account.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(compact ? 12 : 16)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}
#endif
