import SwiftUI
import Charts
import LogCore

/// Today's one weight chart: the smoothed trend with weigh-ins as dots, and one row of range
/// pills. The full chart (compare overlays, projection, history) stays in Trends › Weight.
struct WeightRangeCard: View {
    let points: [WeightPoint]
    let goal: Double?
    /// Losing is the good direction (goal below start).
    let losing: Bool
    let now: Date

    enum Range: String, CaseIterable, Identifiable {
        case w1 = "1W", m1 = "1M", m3 = "3M", m6 = "6M", y1 = "1Y", all = "All"
        var id: String { rawValue }
        var days: Double? {
            switch self {
            case .w1: return 7
            case .m1: return 30
            case .m3: return 91
            case .m6: return 182
            case .y1: return 365
            case .all: return nil
            }
        }
        var phrase: String {
            switch self {
            case .w1: return "1 week"
            case .m1: return "1 month"
            case .m3: return "3 months"
            case .m6: return "6 months"
            case .y1: return "1 year"
            case .all: return "all time"
            }
        }
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var range: Range = .m3

    var body: some View {
        let shown = range.days.map { d in points.filter { $0.at >= now.addingTimeInterval(-d * 86400) } } ?? points
        VStack(alignment: .leading, spacing: 12) {
            #if os(macOS)
            HStack {
                Text("Weight history").font(.headline)
                Spacer()
                Picker("Time range", selection: $range) {
                    ForEach(Range.allCases) { r in Text(r.phrase).tag(r) }
                }
                .labelsHidden().fixedSize()
            }
            #else
            header(shown)
            #endif
            if shown.count >= 2 {
                chart(shown)
            } else {
                Text("Not enough weigh-ins in this range.")
                    .font(.subheadline).foregroundStyle(LogColor.ink2)
                    .frame(maxWidth: .infinity, minHeight: 150)
            }
            #if os(macOS)
            HStack(spacing: 16) {
                Label("Weigh-in", systemImage: "circle.fill")
                Label("Smoothed trend", systemImage: "minus")
            }
            .font(.caption).foregroundStyle(LogColor.ink2)
            #else
            pills
            #endif
        }
        #if !os(macOS)
        .padding(LogMetric.cardPad)
        .background(LogColor.surface, in: RoundedRectangle(cornerRadius: LogMetric.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: LogMetric.cardRadius, style: .continuous)
                .strokeBorder(LogColor.cardBorder.opacity(0.65), lineWidth: 0.75)
        )
        #endif
        .sensoryFeedback(.selection, trigger: range)
    }

    private func header(_ shown: [WeightPoint]) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("Weight").font(.footnote.weight(.semibold)).foregroundStyle(LogColor.ink2)
            if let a = shown.first, let b = shown.last, shown.count >= 2 {
                let change = b.trend - a.trend
                let good = losing ? change < 0 : change > 0
                Text("\(change < 0 ? "▼" : "▲") \(Fmt.num(abs(change), 1)) lb · \(range.phrase)")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(abs(change) < 0.05 ? LogColor.ink2 : good ? LogColor.goodInk : LogColor.critInk)
            }
            Spacer(minLength: 4)
            if let last = points.last {
                Text(Fmt.num(last.trend, 1)).font(.logNumber(15, weight: .semibold)).foregroundStyle(LogColor.ink)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func chart(_ shown: [WeightPoint]) -> some View {
        let values = shown.flatMap { [$0.lb, $0.trend] }
        let lo = values.min() ?? 0
        let hi = values.max() ?? 1
        let pad = max(1, (hi - lo) * 0.15)
        let goalVisible = goal.map { $0 >= lo - pad && $0 <= hi + pad } ?? false
        return Chart {
            ForEach(shown, id: \.at) { p in
                PointMark(x: .value("Date", p.at), y: .value("Weigh-in", p.lb))
                    .symbolSize(14)
                    .foregroundStyle(LogColor.accent.opacity(0.45))
            }
            ForEach(shown, id: \.at) { p in
                LineMark(x: .value("Date", p.at), y: .value("Trend", p.trend))
                    .interpolationMethod(.catmullRom)
                    .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .foregroundStyle(LogColor.accent)
            }
            if goalVisible, let goal {
                RuleMark(y: .value("Goal", goal))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    .foregroundStyle(LogColor.ink2)
            }
        }
        .chartYScale(domain: (lo - pad)...(hi + pad))
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { _ in
                AxisGridLine().foregroundStyle(LogColor.grid)
                AxisValueLabel().foregroundStyle(LogColor.ink2)
            }
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 3)) { _ in
                AxisValueLabel(format: .dateTime.month(.abbreviated).day()).foregroundStyle(LogColor.ink2)
            }
        }
        .frame(height: 170)
        .accessibilityLabel("Weight trend, \(range.phrase)")
    }

    private var pills: some View {
        HStack(spacing: 6) {
            ForEach(Range.allCases) { r in
                Button {
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) { range = r }
                } label: {
                    Text(r.rawValue)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(r == range ? Color.white : LogColor.ink2)
                        .frame(maxWidth: .infinity, minHeight: 30)
                        .background(r == range ? LogColor.accent : LogColor.surface2, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(r == range ? .isSelected : [])
            }
        }
    }
}
