import SwiftUI
import LogHealth
import LogWhoop

/// Unified Data Sources settings screen (Apple Health and WHOOP 5.0 / MG), hosted in Account & Settings.
struct DataSourcesSettingsView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: LogMetric.stack) {
                LogCard("Apple Health") {
                    HealthSyncPanel()
                }
                .id("health")
                LogCard("WHOOP 5.0 / MG") {
                    WhoopSyncPanel()
                }
                .id("whoop")
            }
            .padding(LogMetric.gutter)
        }
        .background(LogColor.bg.ignoresSafeArea())
        .navigationTitle("Data sources")
        .navigationBarTitleDisplayMode(.inline)
    }
}
