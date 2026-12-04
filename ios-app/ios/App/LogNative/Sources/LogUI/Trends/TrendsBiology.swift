import SwiftUI
import LogCore

/// Trends > Biology tab: Bevel-style Biological Age radial dial followed by the
/// Biomarkers sparkline stack (Weight, HRV, RHR, Body Fat %, Lean Body Mass, VO2 Max, Blood Pressure).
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
