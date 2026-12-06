import SwiftUI
import LogCore

/// Bevel-style Biomarkers sparkline stack: compact cards for Weight, HRV Baselines,
/// RHR Baselines, Body Fat Percentage, Lean Body Mass, VO2 Max, and Blood Pressure,
/// each with a trend/status label, current value, and mini sparkline chart.
struct TodayBiomarkers: View {
    let m: TodayModel

    var body: some View {
        let items = BiomarkerBuilder.items(for: m)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                TodaySectionHeader("Biomarkers")
                Spacer()
                Button("See all") { TrendsRouter.open("body", card: nil) }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(LogColor.ink2)
                    .buttonStyle(.plain)
                    .padding(.top, 6)
                    .padding(.trailing, 4)
            }

            ForEach(items) { item in
                Button { TrendsRouter.open(item.destinationSection, card: item.destinationCard) } label: {
                    BiomarkerRowCard(item: item)
                }
                .buttonStyle(.plain)
            }

            Button { TrendsRouter.open("body", card: nil) } label: {
                HStack(spacing: 4) {
                    Text("See all")
                    Image(systemName: "chevron.right").font(.caption2.weight(.bold))
                }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(LogColor.ink2)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
            }
            .buttonStyle(.plain)
        }
    }
}

struct BiomarkerItem: Identifiable, Equatable {
    enum StatusTone: Equatable { case neutral, good, info, warn, crit }

    let id: String
    let title: String
    let statusIcon: String?
    let statusLabel: String
    let statusTone: StatusTone
    let valueText: String
    let unitText: String?
    let values: [Double]
    let chartTone: StatusTone
    let destinationSection: String
    let destinationCard: String?
}

enum BiomarkerBuilder {
    static func items(for m: TodayModel) -> [BiomarkerItem] {
        let d = m.d
        let cutoff = m.key
        let checks = Dictionary(uniqueKeysWithValues: Analytics.offNormal(d, on: cutoff).map { ($0.spec.id, $0) })

        // 1. Weight (smoothed/raw weigh-ins up to viewed day)
        let weightSeries = d.weights
            .compactMap { w -> (String, Double)? in
                guard let lb = w.weightLb, let dt = w.measuredDate else { return nil }
                let day = LogTime.dayKey(dt)
                return day <= cutoff ? (day, lb) : nil
            }
            .sorted { $0.0 < $1.0 }
            .suffix(30)
            .map(\.1)
        let weightTrend = trend(of: weightSeries, threshold: 0.4)
        let weightItem = BiomarkerItem(
            id: "weight",
            title: "Weight",
            statusIcon: weightTrend.icon,
            statusLabel: weightTrend.label,
            statusTone: .neutral,
            valueText: weightSeries.last.map { Fmt.num($0, 1) } ?? "—",
            unitText: "lbs",
            values: Array(weightSeries),
            chartTone: .neutral,
            destinationSection: "weight",
            destinationCard: nil
        )

        // 2. HRV Baselines
        let hrvSeries = dailySeries(d.dailyHealth, through: cutoff, keyPath: \.hrvMs)
        let hrvTrend = trend(of: hrvSeries, threshold: 2.0)
        let hrvOff = checks["hrv_ms"]?.off ?? false
        let hrvItem = BiomarkerItem(
            id: "hrv",
            title: "HRV Baselines",
            statusIcon: hrvOff ? nil : hrvTrend.icon,
            statusLabel: hrvOff ? "Low" : hrvTrend.label,
            statusTone: hrvOff ? .warn : .info,
            valueText: hrvSeries.last.map { Fmt.num($0, 1) } ?? "—",
            unitText: "ms",
            values: hrvSeries,
            chartTone: .info,
            destinationSection: "body",
            destinationCard: "readiness"
        )

        // 3. RHR Baselines
        let rhrSeries = dailySeries(d.dailyHealth, through: cutoff, keyPath: \.restingHr)
        let rhrTrend = trend(of: rhrSeries, threshold: 1.5)
        let rhrOff = checks["resting_hr"]?.off ?? false
        let rhrItem = BiomarkerItem(
            id: "rhr",
            title: "RHR Baselines",
            statusIcon: rhrOff ? nil : rhrTrend.icon,
            statusLabel: rhrOff ? "Elevated" : rhrTrend.label,
            statusTone: rhrOff ? .crit : (rhrTrend.direction < 0 ? .good : .neutral),
            valueText: rhrSeries.last.map { Fmt.num($0, 1) } ?? "—",
            unitText: "bpm",
            values: rhrSeries,
            chartTone: rhrOff ? .crit : .warn,
            destinationSection: "body",
            destinationCard: "readiness"
        )

        // 4. Body Fat Percentage
        let bfSeries = measurementSeries(d.measurements, metric: "body_fat_pct", through: cutoff)
        let bfTrend = trend(of: bfSeries, threshold: 0.3)
        let bfHigh = (bfSeries.last ?? 0) >= 25
        let bfItem = BiomarkerItem(
            id: "body_fat",
            title: "Body Fat Percentage",
            statusIcon: bfHigh ? nil : bfTrend.icon,
            statusLabel: bfSeries.isEmpty ? "No range" : (bfHigh ? "High" : bfTrend.label),
            statusTone: bfSeries.isEmpty ? .neutral : (bfHigh ? .crit : .good),
            valueText: bfSeries.last.map { Fmt.num($0, 1) } ?? "—",
            unitText: "%",
            values: bfSeries,
            chartTone: bfHigh ? .crit : .good,
            destinationSection: "weight",
            destinationCard: nil
        )

        // 5. Lean Body Mass
        let leanSeries = measurementSeries(d.measurements, metric: "lean_mass_lb", through: cutoff)
        let leanTrend = trend(of: leanSeries, threshold: 0.5)
        let leanItem = BiomarkerItem(
            id: "lean_mass",
            title: "Lean Body Mass",
            statusIcon: leanSeries.isEmpty ? nil : leanTrend.icon,
            statusLabel: leanSeries.isEmpty ? "No range" : leanTrend.label,
            statusTone: .neutral,
            valueText: leanSeries.last.map { Fmt.num($0, 1) } ?? "—",
            unitText: "lbs",
            values: leanSeries,
            chartTone: .neutral,
            destinationSection: "weight",
            destinationCard: nil
        )

        // 6. VO2 Max
        let vo2Series = dailySeries(d.dailyHealth, through: cutoff, keyPath: \.vo2max)
        let vo2Trend = trend(of: vo2Series, threshold: 0.5)
        let vo2Low = (vo2Series.last ?? 99) < 35
        let vo2Item = BiomarkerItem(
            id: "vo2max",
            title: "VO₂ Max",
            statusIcon: vo2Series.isEmpty || vo2Low ? nil : vo2Trend.icon,
            statusLabel: vo2Series.isEmpty ? "No range" : (vo2Low ? "Below avg" : vo2Trend.label),
            statusTone: vo2Series.isEmpty ? .neutral : (vo2Low ? .warn : .good),
            valueText: vo2Series.last.map { Fmt.num($0, 1) } ?? "—",
            unitText: nil,
            values: vo2Series,
            chartTone: vo2Low ? .warn : .good,
            destinationSection: "body",
            destinationCard: nil
        )

        // 7. Blood Pressure
        let bpSys = metricSeries(d.healthMetrics["bp_systolic"] ?? [], through: cutoff)
        let bpDia = metricSeries(d.healthMetrics["bp_diastolic"] ?? [], through: cutoff)
        let bpValue: String
        let bpStatus: String
        let bpTone: BiomarkerItem.StatusTone
        if let sys = bpSys.last, let dia = bpDia.last {
            bpValue = "\(Fmt.num(sys, 0))/\(Fmt.num(dia, 0))"
            let elevated = sys >= 130 || dia >= 80
            bpStatus = elevated ? "Elevated" : "Normal"
            bpTone = elevated ? .warn : .good
        } else {
            bpValue = "—"
            bpStatus = "No range"
            bpTone = .neutral
        }
        let bpItem = BiomarkerItem(
            id: "blood_pressure",
            title: "Blood Pressure",
            statusIcon: nil,
            statusLabel: bpStatus,
            statusTone: bpTone,
            valueText: bpValue,
            unitText: "mmHg",
            values: bpSys,
            chartTone: bpTone,
            destinationSection: "body",
            destinationCard: nil
        )

        return [weightItem, hrvItem, rhrItem, bfItem, leanItem, vo2Item, bpItem]
    }

    private static func dailySeries(_ rows: [DailyHealth], through cutoff: String, keyPath: KeyPath<DailyHealth, Double?>) -> [Double] {
        rows
            .filter { $0.day <= cutoff }
            .sorted { $0.day < $1.day }
            .compactMap { $0[keyPath: keyPath] }
            .suffix(30)
            .map { $0 }
    }

    private static func measurementSeries(_ rows: [LogCore.Measurement], metric: String, through cutoff: String) -> [Double] {
        rows
            .compactMap { row -> (String, Double)? in
                guard row.metric == metric, let v = row.value, let dt = row.measuredDate else { return nil }
                let day = LogTime.dayKey(dt)
                return day <= cutoff ? (day, v) : nil
            }
            .sorted { $0.0 < $1.0 }
            .suffix(30)
            .map(\.1)
    }

    private static func metricSeries(_ rows: [MetricPoint], through cutoff: String) -> [Double] {
        rows
            .filter { $0.day <= cutoff }
            .sorted { $0.day < $1.day }
            .suffix(30)
            .map(\.value)
    }

    private struct TrendResult {
        let direction: Int
        let label: String
        let icon: String?
    }

    private static func trend(of values: [Double], threshold: Double) -> TrendResult {
        guard values.count >= 4 else {
            return values.isEmpty
                ? TrendResult(direction: 0, label: "No range", icon: nil)
                : TrendResult(direction: 0, label: "Baseline", icon: nil)
        }
        let split = max(2, values.count / 2)
        let prior = values.prefix(split)
        let recent = values.suffix(values.count - split)
        let priorAvg = prior.reduce(0, +) / Double(prior.count)
        let recentAvg = recent.reduce(0, +) / Double(recent.count)
        let diff = recentAvg - priorAvg
        if diff >= threshold {
            return TrendResult(direction: 1, label: "Increasing", icon: "arrow.up.right.circle.fill")
        }
        if diff <= -threshold {
            return TrendResult(direction: -1, label: "Decreasing", icon: "arrow.down.right.circle.fill")
        }
        return TrendResult(direction: 0, label: "Steady", icon: "minus.circle.fill")
    }
}

private struct BiomarkerRowCard: View {
    let item: BiomarkerItem

    private func color(for tone: BiomarkerItem.StatusTone) -> Color {
        switch tone {
        case .neutral: return LogColor.ink2
        case .good: return LogColor.ringReadiness
        case .info: return LogColor.macroProtein
        case .warn: return LogColor.ringCalories
        case .crit: return LogColor.macroFat
        }
    }

    var body: some View {
        let statusColor = color(for: item.statusTone)
        let lineColor = color(for: item.chartTone)
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(item.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(LogColor.ink)
                    .lineLimit(1)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    HStack(spacing: 4) {
                        if let icon = item.statusIcon {
                            Image(systemName: icon)
                                .font(.caption2.weight(.semibold))
                        }
                        Text(item.statusLabel)
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(statusColor)

                    HStack(alignment: .firstTextBaseline, spacing: 2) {
                        Text(item.valueText)
                            .font(.logNumber(15, weight: .bold))
                            .foregroundStyle(LogColor.ink)
                        if let unit = item.unitText {
                            Text(unit)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(LogColor.ink2)
                        }
                    }
                }
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            BiomarkerSparkline(values: item.values, color: lineColor)
                .frame(width: 108, height: 36)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(LogColor.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(LogColor.cardBorder.opacity(0.65), lineWidth: 0.75)
        )
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

private struct BiomarkerSparkline: View {
    let values: [Double]
    let color: Color

    var body: some View {
        if values.count >= 2 {
            GeometryReader { geo in
                let w = geo.size.width
                let h = geo.size.height
                let minV = values.min() ?? 0
                let maxV = values.max() ?? 1
                let span = max(maxV - minV, 0.0001)
                let padY: CGFloat = 5
                let plotH = max(1, h - padY * 2)
                let pts: [CGPoint] = values.enumerated().map { idx, val in
                    let x = w * CGFloat(idx) / CGFloat(max(1, values.count - 1))
                    let norm = (val - minV) / span
                    let y = padY + plotH * CGFloat(1 - norm)
                    return CGPoint(x: x, y: y)
                }

                ZStack {
                    Path { p in
                        guard let first = pts.first, let last = pts.last else { return }
                        p.move(to: CGPoint(x: first.x, y: h))
                        p.addLine(to: first)
                        for pt in pts.dropFirst() { p.addLine(to: pt) }
                        p.addLine(to: CGPoint(x: last.x, y: h))
                        p.closeSubpath()
                    }
                    .fill(
                        LinearGradient(
                            colors: [color.opacity(0.24), color.opacity(0.0)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )

                    Path { p in
                        guard let first = pts.first else { return }
                        p.move(to: first)
                        for pt in pts.dropFirst() { p.addLine(to: pt) }
                    }
                    .stroke(color, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))

                    if let last = pts.last {
                        Circle()
                            .fill(LogColor.surface)
                            .frame(width: 7, height: 7)
                            .overlay(Circle().strokeBorder(color, lineWidth: 2))
                            .position(last)
                    }
                }
            }
            .accessibilityHidden(true)
        } else {
            VStack(spacing: 8) {
                ForEach(0..<3, id: \.self) { _ in
                    Capsule()
                        .fill(LogColor.surface2)
                        .frame(height: 3)
                }
            }
            .padding(.vertical, 6)
            .accessibilityHidden(true)
        }
    }
}
