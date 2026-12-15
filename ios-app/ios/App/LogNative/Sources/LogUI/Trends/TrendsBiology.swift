import SwiftUI
import LogCore

struct TrBiologySectionView: View {
    let dashboard: Dashboard
    let now: Date

    var body: some View {
        let model = TodayModelCache.model(for: dashboard, offset: 0, now: now)
        VStack(alignment: .leading, spacing: LogMetric.stack) {
            TodayBiologicalAge(m: model).id("bioage")
            TodayBiomarkers(m: model).id("biomarkers")
        }
    }
}
