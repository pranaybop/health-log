import SwiftUI
import Charts
import LogCore

/// The drug level over time, in mg: a sharp peak at every shot and a half-life decay after it,
/// with the weight line over the same window and a day-by-day readout.
struct MLLevelCard: View {
    let data: Dashboard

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
        if let lp = Analytics.levelPoints(data) {
            chartCard(lp)
        } else {
            LogCard("Drug level") { EmptyNote("No doses to chart yet.") }
        }
    }

    private func chartCard(_ lp: LevelPoints) -> some View {
        let now = TodayDebug.now ?? Date()
        let windowStart = now.addingTimeInterval(-range.days * 86400)
        let points = lp.logged.filter { $0.t >= windowStart && $0.t <= now }
        let nextDose = lp.next
        let windowEnd = max(now, nextDose ?? now)
        let shots = Analytics.realShots(data.doses).filter { $0.at >= windowStart }
        let weights = showWeight ? Analytics.smoothWeights(data).filter { $0.at >= windowStart } : []
        let topV = max(points.map(\.v).max() ?? 1, lp.withNext.map(\.v).max() ?? 1, 0.5)
        let ceiling = max(topV * 1.12, 0.6)
        let selected = picked ?? now
        let key = LogTime.dayKey(selected)
        let levelAt = Analytics.remaining(at: selected, doses: data.doses, protocols: data.protocols)
        let doseToday = data.doses.first { d in
            d.skipped != true && d.takenDate.map { LogTime.dayKey($0) == key } == true
        }
        let wLo = weights.map(\.lb).min()
        let wHi = weights.map(\.lb).max()
        let tail = lp.withNext.filter { p in
            guard let last = shots.last else { return false }
            return p.t >= last.at && p.t <= windowEnd
        }
        let hasPlanned = nextDose != nil && zip(lp.withNext, lp.logged).contains { abs($0.v - $1.v) > 0.01 }

        return LogCard("Drug level") {
            rangePills
            dayReadout(selected, level: levelAt, dose: doseToday)
            Chart {
                ForEach(points) { p in
                    AreaMark(x: .value("Time", p.t), yStart: .value("Base", 0.0), yEnd: .value("mg", p.v))
                        .foregroundStyle(LinearGradient(colors: [LogColor.s3.opacity(0.22), LogColor.s3.opacity(0.03)],
                                                        startPoint: .top, endPoint: .bottom))
                }
                ForEach(points) { p in
                    LineMark(x: .value("Time", p.t), y: .value("mg", p.v), series: .value("Series", "Level"))
                        .foregroundStyle(LogColor.s3)
                        .lineStyle(StrokeStyle(lineWidth: 2.4, lineCap: .round, lineJoin: .round))
                }
                if hasPlanned {
                    ForEach(tail) { p in
                        LineMark(x: .value("Time", p.t), y: .value("mg", p.v), series: .value("Series", "Planned"))
                            .foregroundStyle(LogColor.s3)
                            .lineStyle(StrokeStyle(lineWidth: 2.4, lineCap: .round, dash: [5, 4]))
                    }
                }
                if !weights.isEmpty {
                    ForEach(weights, id: \.at) { w in
                        LineMark(x: .value("Time", w.at), y: .value("Weight", weightY(w.lb, lo: wLo, hi: wHi, ceiling: ceiling)))
                            .foregroundStyle(LogColor.good.opacity(0.85))
                            .lineStyle(StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                    }
                }
                ForEach(Array(shots.enumerated()), id: \.offset) { _, s in
                    PointMark(x: .value("Shot", s.at), y: .value("mg", levelAfterShot(s)))
                        .foregroundStyle(LogColor.surface)
                        .symbolSize(52)
                    PointMark(x: .value("Shot", s.at), y: .value("mg", levelAfterShot(s)))
                        .foregroundStyle(LogColor.s3)
                        .symbolSize(26)
                }
                RuleMark(x: .value("Now", now))
                    .foregroundStyle(LogColor.axis)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 3]))
                    .annotation(position: .top, alignment: .center, spacing: 2) {
                        Text("Now").font(.caption2.weight(.semibold)).foregroundStyle(LogColor.ink2)
                    }
                if let pick = picked {
                    RuleMark(x: .value("Selected", pick))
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
            .accessibilityValue("\(Fmt.num(levelAt, 2)) mg on \(MLFmt.day(selected))")
            HStack(spacing: 14) {
                MLLegendLine(color: LogColor.s3, dashed: false, label: compoundName)
                if showWeight, wLo != nil { MLLegendLine(color: LogColor.good, dashed: false, label: "Weight") }
                Spacer(minLength: 0)
                Toggle("Weight", isOn: $showWeight)
                    .labelsHidden()
                    .tint(LogColor.accent)
                    .accessibilityLabel("Show weight")
            }
            if let trough = troughText(next: nextDose, data: data) {
                Caption(trough)
            }
            Caption(caption)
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

    private func dayReadout(_ day: Date, level: Double, dose: Dose?) -> some View {
        let now = TodayDebug.now ?? Date()
        let atToday = LogTime.dayKey(day) >= LogTime.dayKey(now)
        return HStack(alignment: .center, spacing: 12) {
            stepButton(-1, label: "Previous day", disabled: false)
            VStack(alignment: .leading, spacing: 3) {
                Text(MLFmt.day(day)).font(.subheadline.weight(.semibold)).foregroundStyle(LogColor.ink)
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("\(Fmt.num(level, 2)) mg").font(.title3.weight(.semibold)).foregroundStyle(LogColor.ink)
                    if let dose {
                        Text("Dose: \(DosePlanRow.amount(dose.doseMg)) mg")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(LogColor.s2)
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
            let now = TodayDebug.now ?? Date()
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

    /// The level just after a shot, so the dot sits on the peak instead of before it.
    private func levelAfterShot(_ s: Shot) -> Double {
        Analytics.remaining(at: s.at.addingTimeInterval(1), shots: Analytics.realShots(data.doses), protocols: data.protocols)
    }

    /// Weight drawn on the level axis: the low end sits near the bottom, the high end near the top.
    private func weightY(_ lb: Double, lo: Double?, hi: Double?, ceiling: Double) -> Double {
        guard let lo, let hi, hi > lo else { return ceiling * 0.45 }
        return ceiling * (0.12 + 0.70 * (lb - lo) / (hi - lo))
    }

    private var compoundName: String {
        let name = (data.doses.last { $0.skipped != true }?.compound ?? LogTime.journeyName).lowercased()
        return MLFmt.cap(name)
    }

    private func troughText(next: Date?, data: Dashboard) -> String? {
        guard let next else { return nil }
        let at = Analytics.remaining(at: next.addingTimeInterval(-1), doses: data.doses, protocols: data.protocols)
        return "~\(Fmt.num(at, 1)) mg by \(LogTime.weekdayDate(next))'s dose."
    }

    private var caption: String {
        let names = Analytics.compoundsInPlay(data)
        let halves = names.map { "\($0) \(Fmt.mg(Analytics.halfLifeDays($0, protocols: data.protocols))) days" }
        let model = halves.isEmpty ? "Half-life model." : "Half-life model: \(halves.joined(separator: ", "))."
        let dashed = " The dashed line adds the shots still planned: your dose plan's, on its days at the time you usually take a shot (with no plan, one usual gap after your last shot)."
        let assumed = names.contains("retatrutide") ? " Retatrutide uses only the mg in your dose plan." : ""
        return "\(model)\(dashed)\(assumed) An estimate, not a lab value."
    }
}
