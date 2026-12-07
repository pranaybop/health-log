import SwiftUI
import Charts
import LogCore

public struct SwitchCard: View {
    @Environment(LogStore.self) private var store
    /// Today shows the checklist only; Meds adds the half-life chart.
    private let compact: Bool

    public init(compact: Bool = false) { self.compact = compact }

    /// Whether the card shows for this data.
    static func shows(_ d: Dashboard, now: Date = Date()) -> Bool {
        guard LogTime.hasSwitch else { return false }
        guard let first = Analytics.firstRetaDose(d), let t = first.takenDate else { return true }
        return LogTime.daysUntil(t, now: now) >= -14
    }

    public var body: some View {
        if let d = store.dashboard, Self.shows(d), let start = Analytics.retaSwitchAt(d) {
            content(d, start: start)
        }
    }

    private func content(_ d: Dashboard, start: Date) -> some View {
        let days = LogTime.daysUntil(start)
        let first = Analytics.firstRetaDose(d)
        let firstPlanned = Analytics.planRows(d).first { $0.compound?.lowercased() == "retatrutide" }
        let headline: String
        if let t = first?.takenDate { headline = "First retatrutide dose logged \(MLFmt.day(t))." }
        else if days > 0 { headline = "Switch in \(MLFmt.count(days, "day")), \(MLFmt.day(start))." }
        else if days == 0 { headline = "Switch day is today." }
        else { headline = "Planned start was \(MLFmt.day(start)). No retatrutide dose is logged yet." }
        return LogCard("Retatrutide switch") {
            Text(headline).font(.headline).foregroundStyle(LogColor.ink).fixedSize(horizontal: false, vertical: true)
            if let plan = firstPlanned {
                PropRow("First planned entry", "\(plan.when) · \(Analytics.Trends.planDoseText(plan))")
            }
            if !compact {
                Text("Half-life shape").font(.subheadline.weight(.semibold)).foregroundStyle(LogColor.ink)
                MLHalfLifeChart()
                HStack(spacing: 16) {
                    MLLegendLine(color: LogColor.s3, dashed: true, label: "Tirzepatide, 5 days")
                    MLLegendLine(color: LogColor.s2, dashed: false, label: "Retatrutide, 6 days")
                }
                Caption("The chart is the share left after a dose, not milligrams, so it compares the 144-hour and 120-hour half-lives on the same scale.")
            }
        }
    }
}

/// The share left after one dose over 14 days, at 5- and 6-day half-lives.
struct MLHalfLifeChart: View {
    struct Pt: Identifiable { let id: Int; let day: Double; let tirz: Double; let reta: Double }

    static let points: [Pt] = (0...56).map { i in
        let day = Double(i) * 0.25
        return Pt(id: i, day: day, tirz: pow(0.5, day / 5), reta: pow(0.5, day / 6))
    }

    var body: some View {
        Chart {
            ForEach(Self.points) { p in
                LineMark(x: .value("Days", p.day), y: .value("Share", p.tirz), series: .value("Compound", "Tirzepatide"))
                    .foregroundStyle(LogColor.s3)
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, dash: [5, 4]))
            }
            ForEach(Self.points) { p in
                LineMark(x: .value("Days", p.day), y: .value("Share", p.reta), series: .value("Compound", "Retatrutide"))
                    .foregroundStyle(LogColor.s2)
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round))
            }
        }
        .chartXScale(domain: 0.0...14.0)
        .chartYScale(domain: 0.0...1.0)
        .chartXAxis {
            AxisMarks(values: [0.0, 7.0, 14.0]) { value in
                AxisGridLine().foregroundStyle(LogColor.grid)
                AxisValueLabel(anchor: value.index == 0 ? .topLeading : (value.index == 2 ? .topTrailing : .top)) {
                    if let v = value.as(Double.self) { Text(v == 0 ? "Dose" : "Day \(Fmt.num(v, 0))") }
                }
            }
        }
        .chartYAxis {
            AxisMarks(values: [0.0, 0.5, 1.0]) { value in
                AxisGridLine().foregroundStyle(LogColor.grid)
                AxisValueLabel {
                    if let v = value.as(Double.self) { Text("\(Fmt.num(v * 100, 0))%") }
                }
            }
        }
        .frame(height: 150)
        .accessibilityLabel("Relative remaining after a dose, tirzepatide vs retatrutide half-life")
        .accessibilityValue("After 7 days: tirzepatide \(Fmt.num(pow(0.5, 7.0 / 5) * 100, 0))%, retatrutide \(Fmt.num(pow(0.5, 7.0 / 6) * 100, 0))%")
    }
}
