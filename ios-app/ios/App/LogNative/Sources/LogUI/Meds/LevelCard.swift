import SwiftUI
import Charts
import LogCore

/// The drug level over time, in mg: a sharp peak at every shot and a half-life decay after it,
/// with the weight line over the same window and a day-by-day readout.
struct MLLevelCard: View {
    let data: Dashboard
    var now: Date? = nil

    @State private var range: LevelRange = .month
    @State private var showWeight = true
    @State private var picked: Date?
    @State private var snapshot: ChartSnapshot?

    private enum LevelRange: Int, CaseIterable, Identifiable {
        case week = 7, month = 30, quarter = 90, long = 120
        var id: Int { rawValue }
        var label: String { "\(rawValue)d" }
        var days: Double { Double(rawValue) }
    }

    private struct ShotPeak: Identifiable {
        let id: Int
        let shot: Shot
        let peak: Double
    }

    private struct ChartSnapshot {
        let now: Date
        let windowStart: Date
        let windowEnd: Date
        let points: [LevelSample]
        let tail: [LevelSample]
        let hasPlanned: Bool
        let allShots: [Shot]
        let shotPeaks: [ShotPeak]
        let allWeights: [WeightPoint]
        let ceiling: Double
        let doseByDay: [String: Dose]
        let troughText: String?
        let compoundName: String
        let caption: String
    }

    private var cacheFingerprint: Int {
        var h = Hasher()
        h.combine(range)
        h.combine(now)
        for d in data.doses {
            h.combine(d.id)
            h.combine(d.takenAt)
            h.combine(d.doseMg)
            h.combine(d.skipped)
            h.combine(d.compound)
        }
        for w in data.weights {
            h.combine(w.id)
            h.combine(w.weightLb)
            h.combine(w.measuredAt)
        }
        for p in data.protocols {
            h.combine(p.id)
            h.combine(p.halfLifeHours)
        }
        for dp in data.dosePlan {
            h.combine(dp)
        }
        return h.finalize()
    }

    var body: some View {
        Group {
            if let snap = snapshot {
                chartCard(snap)
            } else {
                LogCard("Drug level") { EmptyNote("No doses to chart yet.") }
            }
        }
        .onAppear { rebuild() }
        .onChange(of: cacheFingerprint) { _, _ in rebuild() }
    }

    private func rebuild() {
        let refNow = now ?? TodayDebug.now ?? Date()
        guard let lp = Analytics.levelPoints(data, now: refNow) else {
            snapshot = nil
            return
        }
        let windowStart = refNow.addingTimeInterval(-range.days * 86400)
        let points = lp.logged.filter { $0.t >= windowStart && $0.t <= refNow }
        let nextDose = lp.next
        let windowEnd = max(refNow, nextDose ?? refNow)
        let allShots = Analytics.realShots(data.doses)
        let windowShots = allShots.filter { $0.at >= windowStart }
        let shotPeaks = windowShots.enumerated().map { idx, s in
            ShotPeak(id: idx, shot: s, peak: Analytics.remaining(at: s.at.addingTimeInterval(1), shots: allShots, protocols: data.protocols))
        }
        let allWeights = Analytics.smoothWeights(data).filter { $0.at >= windowStart }
        let topV = max(points.map(\.v).max() ?? 1, lp.withNext.map(\.v).max() ?? 1, 0.5)
        let ceiling = max(topV * 1.12, 0.6)
        let tail = lp.withNext.filter { p in
            guard let last = windowShots.last else { return false }
            return p.t >= last.at && p.t <= windowEnd
        }
        let hasPlanned = nextDose != nil && zip(lp.withNext, lp.logged).contains { abs($0.v - $1.v) > 0.01 }
        var doseByDay: [String: Dose] = [:]
        for d in data.doses where d.skipped != true {
            if let taken = d.takenDate {
                let k = LogTime.dayKey(taken)
                if doseByDay[k] == nil { doseByDay[k] = d }
            }
        }
        let trough: String? = nextDose.map { next in
            let at = Analytics.remaining(at: next.addingTimeInterval(-1), shots: allShots, protocols: data.protocols)
            return "~\(Fmt.num(at, 1)) mg by \(LogTime.weekdayDate(next))'s dose."
        }
        snapshot = ChartSnapshot(
            now: refNow,
            windowStart: windowStart,
            windowEnd: windowEnd,
            points: points,
            tail: tail,
            hasPlanned: hasPlanned,
            allShots: allShots,
            shotPeaks: shotPeaks,
            allWeights: allWeights,
            ceiling: ceiling,
            doseByDay: doseByDay,
            troughText: trough,
            compoundName: compoundName,
            caption: caption
        )
    }

    private func chartCard(_ snap: ChartSnapshot) -> some View {
        let now = snap.now
        let windowStart = snap.windowStart
        let windowEnd = snap.windowEnd
        let points = snap.points
        let weights = showWeight ? snap.allWeights : []
        let ceiling = snap.ceiling
        let selected = picked ?? now
        let key = LogTime.dayKey(selected)
        let levelAt = Analytics.remaining(at: selected, shots: snap.allShots, protocols: data.protocols)
        let doseToday = snap.doseByDay[key]
        let wLo = weights.map(\.lb).min()
        let wHi = weights.map(\.lb).max()

        return LogCard("Drug level") {
            rangePills
            dayReadout(selected, level: levelAt, dose: doseToday, now: now)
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
                if snap.hasPlanned {
                    ForEach(snap.tail) { p in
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
                ForEach(snap.shotPeaks) { item in
                    PointMark(x: .value("Shot", item.shot.at), y: .value("mg", item.peak))
                        .foregroundStyle(LogColor.surface)
                        .symbolSize(52)
                    PointMark(x: .value("Shot", item.shot.at), y: .value("mg", item.peak))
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
                MLLegendLine(color: LogColor.s3, dashed: false, label: snap.compoundName)
                if showWeight, wLo != nil { MLLegendLine(color: LogColor.good, dashed: false, label: "Weight") }
                Spacer(minLength: 0)
                Toggle("Weight", isOn: $showWeight)
                    .labelsHidden()
                    .tint(LogColor.accent)
                    .accessibilityLabel("Show weight")
            }
            if let trough = snap.troughText {
                Caption(trough)
            }
            Caption(snap.caption)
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

    private func dayReadout(_ day: Date, level: Double, dose: Dose?, now: Date) -> some View {
        HStack(alignment: .center, spacing: 12) {
            stepButton(-1, label: "Previous day", now: now, disabled: false)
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
            stepButton(1, label: "Next day", now: now,
                       disabled: LogTime.dayKey(day) >= LogTime.dayKey(now))
        }
        .padding(.bottom, 2)
    }

    private func stepButton(_ delta: Int, label: String, now: Date, disabled: Bool) -> some View {
        Button {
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

    private var compoundName: String {
        let name = (data.doses.last { $0.skipped != true }?.compound ?? LogTime.journeyName).lowercased()
        return MLFmt.cap(name)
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
