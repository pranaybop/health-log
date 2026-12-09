import SwiftUI
import LogHealth
import LogWhoop

struct DataSourcesSettings: View {
    var body: some View {
        Group {
            Text("Data sources")
                .font(.system(size: 22, weight: .bold, design: .rounded))
                .foregroundStyle(LogColor.ink)
                .padding(.horizontal, 4)
                .padding(.top, 10)
                .accessibilityAddTraits(.isHeader)
            LogCard("Apple Health") {
                HealthSyncPanel()
            }
            .id("health")
            LogCard("WHOOP 5.0 / MG") {
                WhoopSyncPanel()
            }
            .id("whoop")
        }
    }
}
