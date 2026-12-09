import SwiftUI
import Charts
import LogCore

extension CompoundLevels {
    func amountText(at date: Date, includingPlan: Bool = false) -> String {
        let mg = amount(at: date, includingPlan: includingPlan)
        return mg > 0 && mg < 0.01 ? "<0.01 mg" : "\(Fmt.num(mg, 2)) mg"
    }

    fileprivate var color: Color {
        switch id {
        case "tirzepatide": LogColor.s3
        case "retatrutide": LogColor.s2
        case "semaglutide": LogColor.s4
        default: LogColor.ink2
        }
    }
}
struct MLLevelCard: View {
    let data: Dashboard
    var now: Date? = nil

    @State private var range: LevelRange = .month
    @State private var showWeight = true
    @State private var picked: Date?

    private enum LevelRange: Int, CaseIterable, Identifiable {
        case week = 7, month = 30, quarter = 90, long = 120
        var id: Int { rawValue }
        var label: String { "\(rawValue)d" }
        var days: Double { Double(rawValue) }
    }

    var body: some View {
        let now = self.now ?? TodayDebug.now ?? Date()
        let planned = Analytics.projectedShots(data, now: now, until: now.addingTimeInterval(14 * 86400))
        let drugs = Analytics.compoundLevels(data, at: now, planned: planned)
        if drugs.contains(where: { !$0.logged.isEmpty }) {
            chartCard(drugs, now: now, next: planned.map(\.at).min())
        } else {
            LogCard("Estimated drug amounts") { EmptyNote("No doses to chart yet.") }
        }
    }

    private struct Curve: Identifiable {
        let drug: CompoundLevels
        let points: [LevelSample]
        let forecast: [LevelSample]
        var id: String { drug.id }
    }

    private func chartCard(_ drugs: [CompoundLevels], now: Date, next: Date?) -> some View {
        let windowStart = now.addingTimeInterval(-range.days * 86400)
        let windowEnd = next ?? now
        let curves = drugs.map { drug in
            Curve(drug: drug, points: drug.samples(from: windowStart, to: now),
                  forecast: next.map { drug.samples(from: now, to: $0, includingPlan: true) } ?? [])
        }
        let weights = showWeight ? Analytics.smoothWeights(data).filter { (windowStart...now).contains($0.at) } : []
        let top = curves.flatMap { $0.points + $0.forecast }.map(\.v).max() ?? 0
        let ceiling = max(top * 1.12, 0.6)
        let selected = min(max(picked ?? now, windowStart), windowEnd)
        let visible = drugs.filter { drug in
            drug.logged.contains { $0.at <= selected } || (selected > now && drug.planned.contains { $0.at <= selected })
        }
        let wLo = weights.map(\.lb).min()
        let wHi = weights.map(\.lb).max()
        return LogCard("Estimated drug amounts") {
            rangePills
            dayReadout(selected, drugs: visible, now: now)
            Chart {
                ForEach(curves) { curve in
                    ForEach(curve.points) { p in
                        LineMark(x: .value("Time", p.t), y: .value("mg", p.v), series: .value("Drug", curve.drug.name))
                            .foregroundStyle(curve.drug.color)
                            .lineStyle(StrokeStyle(lineWidth: 2.4, lineJoin: .round))
                    }
                    ForEach(curve.forecast) { p in
                        LineMark(x: .value("Time", p.t), y: .value("mg", p.v),
                                 series: .value("Forecast", curve.drug.name + " forecast"))
                            .foregroundStyle(curve.drug.color)
                            .lineStyle(StrokeStyle(lineWidth: 2, dash: [5, 4]))
                    }
                    ForEach(Set(curve.drug.logged.map(\.at)).sorted().filter { $0 >= windowStart }, id: \.self) { time in
                        PointMark(x: .value("Shot", time), y: .value("mg", curve.drug.amount(at: time)))
                            .foregroundStyle(curve.drug.color)
                            .symbolSize(26)
                    }
                    if let next, curve.drug.planned.contains(where: { $0.at == next }) {
                        PointMark(x: .value("Planned", next), y: .value("mg", curve.drug.amount(at: next, includingPlan: true)))
                            .foregroundStyle(curve.drug.color)
                            .symbol(.diamond)
                    }
                }
                if !weights.isEmpty {
                    ForEach(weights, id: \.at) { w in
                        LineMark(x: .value("Time", w.at), y: .value("Weight", weightY(w.lb, lo: wLo, hi: wHi, ceiling: ceiling)))
                            .foregroundStyle(LogColor.good.opacity(0.85))
                            .lineStyle(StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                    }
                }
                RuleMark(x: .value("Now", now))
                    .foregroundStyle(LogColor.axis)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 3]))
                    .annotation(position: .top, alignment: .center, spacing: 2) {
                        Text("Now").font(.caption2.weight(.semibold)).foregroundStyle(LogColor.ink2)
                    }
                if picked != nil {
                    RuleMark(x: .value("Selected", selected))
                        .foregroundStyle(LogColor.ink2.opacity(0.4))
                        .lineStyle(StrokeStyle(lineWidth: 1))
                }
            }
            .chartXScale(domain: windowStart...max(windowEnd, windowStart.addingTimeInterval(86400)))
            .chartYScale(domain: 0...ceiling)
            .chartXSelection(value: $picked)
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                    AxisGridLine().foregroundStyle(LogColor.grid)
                    AxisValueLabel {
                        if let v = value.as(Double.self) { Text(Fmt.num(v, v < 10 ? 1 : 0)) }
                    }
                }
                if let lo = wLo, let hi = wHi, hi > lo {
                    AxisMarks(position: .trailing, values: [weightY(hi, lo: lo, hi: hi, ceiling: ceiling),
                                                           weightY(lo, lo: lo, hi: hi, ceiling: ceiling)]) { value in
                        AxisValueLabel {
                            if let v = value.as(Double.self) {
                                Text(v >= weightY((lo + hi) / 2, lo: lo, hi: hi, ceiling: ceiling) ? "\(Fmt.num(hi, 0))" : "\(Fmt.num(lo, 0))")
                                    .font(.caption2)
                                    .foregroundStyle(LogColor.good)
                            }
                        }
                    }
                }
            }
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                    AxisGridLine().foregroundStyle(LogColor.grid)
                    AxisValueLabel(format: .dateTime.month(.abbreviated).day())
                }
            }
            .environment(\.timeZone, LogTime.zone)
            .frame(height: 210)
            .padding(.top, 6)
            .accessibilityLabel("Estimated drug level over time")
            .accessibilityValue(visible.map { "\($0.name) \($0.amountText(at: selected, includingPlan: selected > now))" }.joined(separator: ", "))
            ForEach(curves.filter { !$0.points.isEmpty || !$0.forecast.isEmpty }) { curve in
                MLLegendLine(color: curve.drug.color, dashed: false, label: curve.drug.name)
            }
            Toggle("Show weight", isOn: $showWeight).tint(LogColor.good)
            if let next {
                let before = next.addingTimeInterval(-1)
                let trough = drugs.filter { !$0.logged.isEmpty }.map { "\($0.name) \($0.amountText(at: before))" }
                Caption("Before the next planned dose on \(MLFmt.day(next)): \(trough.joined(separator: ", ")).")
                Caption("Dashed lines show the forecast. A diamond marks a planned dose.")
            }
            Caption("Estimated mg remaining from logged doses and each drug’s half-life. Blood concentrations require a lab measurement.")
        }
        .sensoryFeedback(.selection, trigger: range)
    }

    private var rangePills: some View {
        HStack(spacing: 8) {
            ForEach(LevelRange.allCases) { r in
                Button {
                    withAnimation(.snappy(duration: 0.2)) { range = r }
                } label: {
                    Text(r.label)
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .foregroundStyle(range == r ? LogColor.s3 : LogColor.ink2)
                        .background(range == r ? LogColor.s3.opacity(0.16) : LogColor.surface2, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Last \(r.rawValue) days")
                .accessibilityAddTraits(range == r ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
        .padding(.bottom, 4)
    }

    private func dayReadout(_ day: Date, drugs: [CompoundLevels], now: Date) -> some View {
        let atToday = LogTime.dayKey(day) >= LogTime.dayKey(now)
        return HStack(alignment: .center, spacing: 12) {
            stepButton(-1, label: "Previous day", disabled: day <= now.addingTimeInterval(-range.days * 86400))
            VStack(alignment: .leading, spacing: 5) {
                Text(day > now ? "Forecast · \(MLFmt.day(day))" : MLFmt.day(day)).font(.subheadline.weight(.semibold))
                if drugs.isEmpty { Text("No doses logged yet.").font(.footnote) }
                ForEach(drugs) { drug in
                    LabeledContent(drug.name, value: drug.amountText(at: day, includingPlan: day > now))
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("meds.amount.\(drug.id)")
                    let doses = drug.logged.filter { LogTime.dayKey($0.at) == LogTime.dayKey(day) }
                    if !doses.isEmpty {
                        Text("Logged: " + doses.map { "\(DosePlanRow.amount($0.mg)) mg" }.joined(separator: ", "))
                            .font(.footnote).foregroundStyle(LogColor.ink2)
                    }
                }
            }
            Spacer(minLength: 0)
            stepButton(1, label: "Next day", disabled: atToday)
        }
        .padding(.bottom, 2)
    }

    private func stepButton(_ delta: Int, label: String, disabled: Bool) -> some View {
        Button {
            let now = self.now ?? TodayDebug.now ?? Date()
            let base = picked ?? now
            let next = LogTime.noon(LogTime.shift(LogTime.dayKey(base), delta))
            let floor = now.addingTimeInterval(-range.days * 86400)
            picked = min(max(next, floor), now)
        } label: {
            Image(systemName: delta < 0 ? "chevron.left" : "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(LogColor.ink2)
                .frame(width: 32, height: 32)
                .background(LogColor.surface2, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.35 : 1)
        .accessibilityLabel(label)
    }

    /// Weight drawn on the level axis: the low end sits near the bottom, the high end near the top.
    private func weightY(_ lb: Double, lo: Double?, hi: Double?, ceiling: Double) -> Double {
        guard let lo, let hi, hi > lo else { return ceiling * 0.45 }
        return ceiling * (0.12 + 0.70 * (lb - lo) / (hi - lo))
    }
}
