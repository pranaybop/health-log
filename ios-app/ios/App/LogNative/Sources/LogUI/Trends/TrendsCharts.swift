import SwiftUI
import Charts
import LogCore

// MARK: - Time chart

struct TrSeries: Identifiable {
    enum Kind { case dots, line, smooth, area }
    var id: String
    var kind: Kind
    var color: Color
    var points: [TrendsCalc.Point]
    var faint: Bool = false
    var dashed: Bool = false
    var endDot: Bool = false
    var radius: CGFloat = 3
}

struct TrFocus: Identifiable {
    var id: String
    var point: TrendsCalc.Point
    var color: Color
}

struct TrRef: Identifiable {
    var value: Double
    var label: String
    var inDomain: Bool = true
    var id: String { label }
}

struct TrMark: Identifiable {
    var at: Date
    var label: String
    var id: String { label }
}

typealias TrScrub = (main: String, sub: String)

struct TrSeriesMarks: ChartContent {
    let s: TrSeries
    let pts: [TrendsCalc.Point]
    let lo: Double
    let hi: Double

    func y(_ v: Double) -> Double { min(hi, max(lo, v)) }

    var body: some ChartContent {
        if s.kind == .dots {
            ForEach(0..<pts.count, id: \.self) { i in
                PointMark(x: .value("Date", pts[i].at), y: .value("Value", y(pts[i].value)))
                    .foregroundStyle(s.faint ? s.color.opacity(0.45) : s.color)
                    .symbolSize(s.radius * s.radius * 4)
            }
        } else {
            if s.kind == .area {
                ForEach(0..<pts.count, id: \.self) { i in
                    AreaMark(x: .value("Date", pts[i].at), yStart: .value("Base", lo), yEnd: .value("Value", y(pts[i].value)))
                        .foregroundStyle(s.color.opacity(0.1))
                        .interpolationMethod(.monotone)
                }
            }
            ForEach(0..<pts.count, id: \.self) { i in
                LineMark(x: .value("Date", pts[i].at), y: .value("Value", y(pts[i].value)), series: .value("Series", s.id))
                    .foregroundStyle(s.color)
                    .interpolationMethod(s.kind == .line ? .linear : .monotone)
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round, dash: s.dashed ? [5, 4] : []))
            }
            if s.endDot, let last = pts.last {
                PointMark(x: .value("Date", last.at), y: .value("Value", y(last.value)))
                    .foregroundStyle(s.color)
                    .symbolSize(70)
            }
        }
    }
}

struct TrTimeChart: View {
    var t0: Date
    var t1: Date
    var series: [TrSeries]
    var refs: [TrRef] = []
    var marks: [TrMark] = []
    var height: CGFloat = 200
    var yTicks: Int = 4
    var yMin: Double? = nil
    var yMax: Double? = nil
    var yFloor: Double? = nil
    var fmtY: (Double) -> String = { TrendsCalc.num($0) }
    var snap: String
    var readout: TrScrub? = nil
    var scrub: ((TrendsCalc.Point, [String: TrendsCalc.Point]) -> TrScrub)? = nil
    var aria: String = "Chart"
    /// Set to make the chart scroll sideways: this much time shows at once and you swipe back
    /// through the rest. The y axis fits whatever is on screen, so it rescales as you scroll.
    var scrollWindow: TimeInterval? = nil
    /// Where the window first ends (defaults to the end of the chart).
    var scrollInitialEnd: Date? = nil
    @State var selected: Date? = nil
    @State var scrollX: Date? = nil

    var end: Date { max(t1, t0.addingTimeInterval(86400)) }

    /// The window on screen when scrolling (else the whole chart).
    var window: TimeInterval? {
        guard let w = scrollWindow, end.timeIntervalSince(t0) > w * 1.05 else { return nil }
        return w
    }
    var initialFrom: Date {
        guard let w = window else { return t0 }
        let e = min(end, scrollInitialEnd ?? end)
        return max(t0, e.addingTimeInterval(-w))
    }
    var viewFrom: Date { window == nil ? t0 : (scrollX ?? initialFrom) }
    var viewTo: Date { window.map { viewFrom.addingTimeInterval($0) } ?? end }

    func visible(_ s: TrSeries) -> [TrendsCalc.Point] {
        s.points.filter { $0.at >= t0 && $0.at <= end && $0.value.isFinite }
    }

    static func yScale(_ points: [Double], extra: [Double] = [], ticks: Int, yMin: Double? = nil, yMax: Double? = nil, yFloor: Double? = nil) -> TrNiceScale? {
        var vals = points.filter(\.isFinite) + extra.filter(\.isFinite)
        guard let mn = vals.min(), let mx = vals.max() else { return nil }
        var lo = yMin ?? mn
        var hi = yMax ?? mx
        let pad = (hi - lo) * 0.08 == 0 ? 1 : (hi - lo) * 0.08
        if yMin == nil { lo -= pad }
        if let yFloor { lo = max(yFloor, lo) }
        if yMax == nil { hi += pad }
        var sc = TrNiceScale(lo, hi, count: ticks)
        if let yMin { sc.lo = yMin }
        if let yMax { sc.hi = max(yMax, sc.lo + 1e-6) }
        return sc
    }

    var scale: TrNiceScale? {
        var vals: [Double] = []
        let viewLo = viewFrom.addingTimeInterval(-86400), viewHi = viewTo.addingTimeInterval(86400)
        for s in series { vals += visible(s).filter { $0.at >= viewLo && $0.at <= viewHi }.map(\.value) }
        if vals.isEmpty { for s in series { vals += visible(s).map(\.value) } }
        return Self.yScale(vals, extra: refs.filter { $0.inDomain && $0.value.isFinite }.map(\.value), ticks: yTicks, yMin: yMin, yMax: yMax, yFloor: yFloor)
    }

    static func nearest(_ pts: [TrendsCalc.Point], _ t: Date) -> TrendsCalc.Point? {
        pts.min { abs($0.at.timeIntervalSince(t)) < abs($1.at.timeIntervalSince(t)) }
    }

    var focus: (point: TrendsCalc.Point, readings: [String: TrendsCalc.Point])? {
        guard let sel = selected, let snapSeries = series.first(where: { $0.id == snap }),
              let p = Self.nearest(visible(snapSeries), sel) else { return nil }
        var readings: [String: TrendsCalc.Point] = [:]
        for s in series {
            if let q = Self.nearest(visible(s), p.at), abs(q.at.timeIntervalSince(p.at)) <= 36 * 3600 { readings[s.id] = q }
        }
        return (p, readings)
    }

    var body: some View {
        let f = focus
        let live: TrScrub? = f.flatMap { scrub?($0.point, $0.readings) }
        VStack(alignment: .leading, spacing: 8) {
            if let r = readout {
                TrReadout(main: live?.main ?? r.main, sub: live?.sub ?? r.sub, live: live != nil)
            }
            if let sc = scale {
                chart(sc, focus: f)
            } else {
                EmptyNote("Not enough data in this range.")
            }
        }
    }

    /// Which side of its rule a marker's label goes on. Labels sit to the right unless the rule is
    /// near the right edge; when two rules are close (say the GLP-1 start and the retatrutide
    /// switch), the earlier label goes left and the later one right so they don't overlap.
    static func markSide(_ m: TrMark, among marks: [TrMark], t0: Date, span: TimeInterval) -> AnnotationPosition {
        let x = m.at.timeIntervalSince(t0) / span
        let near = 0.4 // a label like "Tirzepatide" spans about a quarter of a phone-width chart
        let hasCloseLater = marks.contains { $0.id != m.id && $0.at > m.at && $0.at.timeIntervalSince(m.at) / span < near }
        let hasCloseEarlier = marks.contains { $0.id != m.id && $0.at < m.at && m.at.timeIntervalSince($0.at) / span < near }
        if hasCloseLater && x > 0.12 { return .leading }
        if hasCloseEarlier { return .trailing }
        return x > 0.75 ? .leading : .trailing
    }

    func chart(_ sc: TrNiceScale, focus f: (point: TrendsCalc.Point, readings: [String: TrendsCalc.Point])?) -> some View {
        let full = max(1, end.timeIntervalSince(t0))
        let ticks = TrTimeTicks(t0, end, width: 300 * CGFloat(full / (window ?? full)))
        let shownRefs = refs.filter { $0.value >= sc.lo && $0.value <= sc.hi }
        let shownMarks = marks.filter { $0.at >= t0 && $0.at <= end }
        let span = max(1, end.timeIntervalSince(t0))
        var focusPoints: [TrFocus] = []
        if let focus = f {
            for s in series where s.kind != .dots || s.id == snap {
                if let p = focus.readings[s.id] { focusPoints.append(TrFocus(id: s.id, point: p, color: s.color)) }
            }
        }
        return Chart {
            ForEach(shownRefs) { r in
                RuleMark(y: .value("Reference", r.value))
                    .foregroundStyle(LogColor.ink2.opacity(0.8))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    .annotation(position: .top, alignment: .trailing, spacing: 2) {
                        Text(r.label).font(.caption2.weight(.semibold)).foregroundStyle(LogColor.ink2)
                    }
            }
            ForEach(shownMarks) { m in
                RuleMark(x: .value("Marker", m.at))
                    .foregroundStyle(LogColor.axis)
                    .lineStyle(StrokeStyle(lineWidth: 1))
                    .annotation(position: Self.markSide(m, among: shownMarks, t0: t0, span: span), alignment: .top, spacing: 4) {
                        Text(m.label).font(.caption2.weight(.semibold)).foregroundStyle(LogColor.ink2)
                    }
            }
            ForEach(series) { s in
                TrSeriesMarks(s: s, pts: visible(s), lo: sc.lo, hi: sc.hi)
            }
            if let f {
                RuleMark(x: .value("Selected", f.point.at))
                    .foregroundStyle(LogColor.ink2.opacity(0.55))
                    .lineStyle(StrokeStyle(lineWidth: 1))
                ForEach(focusPoints) { item in
                    PointMark(x: .value("Date", item.point.at), y: .value("Value", min(sc.hi, max(sc.lo, item.point.value))))
                        .foregroundStyle(item.color)
                        .symbolSize(100)
                }
            }
        }
        .chartLegend(.hidden)
        .chartXScale(domain: t0...end)
        .chartYScale(domain: sc.lo...sc.hi)
        .chartXAxis {
            AxisMarks(values: ticks.dates) { value in
                AxisValueLabel {
                    if let d = value.as(Date.self) {
                        Text(ticks.labels[d] ?? LogTime.shortDate(d)).font(.caption2).foregroundStyle(LogColor.ink2)
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: sc.visibleTicks) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(LogColor.grid)
                AxisValueLabel {
                    if let v = value.as(Double.self) {
                        Text(fmtY(v)).font(.caption2).foregroundStyle(LogColor.ink2)
                    }
                }
            }
        }
        .chartXSelection(value: $selected)
        .modifier(TrScrollable(window: window, start: initialFrom, x: $scrollX))
        .animation(.easeOut(duration: 0.2), value: sc.lo)
        .animation(.easeOut(duration: 0.2), value: sc.hi)
        .frame(height: height)
        .accessibilityLabel(aria)
    }
}

/// Sideways scrolling for TrTimeChart when it has a window.
struct TrScrollable: ViewModifier {
    var window: TimeInterval?
    var start: Date
    @Binding var x: Date?

    func body(content: Content) -> some View {
        if let window {
            content
                .chartScrollableAxes(.horizontal)
                .chartXVisibleDomain(length: window)
                .chartScrollPosition(x: Binding(get: { x ?? start }, set: { x = $0 }))
        } else {
            content
        }
    }
}

// MARK: - Column chart

/// The x axis is dates, not day-key strings: Swift Charts draws a label for every category on a
/// string axis whatever `AxisMarks(values:)` says, so 30 days piled up into unreadable text.
/// On a date axis the explicit values are honored, so only three labels show.
struct TrColumnChart: View {
    var columns: [TrendsCalc.Column]
    var color: Color
    var target: Double? = nil
    var targetLabel: String? = nil
    var height: CGFloat = 150
    var fmtY: (Double) -> String = { TrendsCalc.num($0) }
    var main: String
    var sub: String
    var scrub: ((TrendsCalc.Column) -> TrScrub)? = nil
    var aria: String = "Columns"
    @State var selected: Date? = nil

    var scale: TrNiceScale {
        var vals = columns.compactMap { $0.value }.filter(\.isFinite)
        if let target { vals.append(target) }
        var sc = TrNiceScale(0, max(1, vals.max() ?? 1) * 1.05, count: 3)
        sc.lo = 0
        return sc
    }

    static func date(_ key: String) -> Date { LogTime.noon(String(key.prefix(10))) }

    /// First, middle and last day.
    var labelDates: [Date] {
        guard !columns.isEmpty else { return [] }
        let idx = [0, (columns.count - 1) / 2, columns.count - 1]
        var out: [Date] = []
        for i in idx {
            let d = Self.date(columns[i].key)
            if !out.contains(d) { out.append(d) }
        }
        return out
    }

    func anchor(_ d: Date) -> UnitPoint {
        if d == labelDates.first, labelDates.count > 1 { return .topLeading }
        if d == labelDates.last, labelDates.count > 1 { return .topTrailing }
        return .top
    }

    /// The column nearest the finger, within half a day.
    func column(at d: Date?) -> TrendsCalc.Column? {
        guard let d else { return nil }
        let best = columns.min { abs(Self.date($0.key).timeIntervalSince(d)) < abs(Self.date($1.key).timeIntervalSince(d)) }
        guard let best, abs(Self.date(best.key).timeIntervalSince(d)) <= 13 * 3600 else { return nil }
        return best
    }

    var body: some View {
        let sc = scale
        let picked = column(at: selected)
        let live: TrScrub? = picked.flatMap { scrub?($0) }
        let barWidth = MarkDimension.ratio(columns.count > 20 ? 0.7 : 0.6)
        VStack(alignment: .leading, spacing: 8) {
            TrReadout(main: live?.main ?? main, sub: live?.sub ?? sub, live: live != nil)
            Chart {
                ForEach(columns) { c in
                    BarMark(x: .value("Day", Self.date(c.key), unit: .day),
                            y: .value("Value", max(0, c.value ?? 0)),
                            width: barWidth)
                        .foregroundStyle(picked == nil || picked?.key == c.key ? color : color.opacity(0.45))
                        .cornerRadius(3)
                }
                if let target {
                    RuleMark(y: .value("Target", target))
                        .foregroundStyle(LogColor.ink2.opacity(0.8))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                        .annotation(position: .top, alignment: .leading, spacing: 2) {
                            Text(targetLabel ?? "Target \(fmtY(target))")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(LogColor.ink2)
                        }
                }
            }
            .chartLegend(.hidden)
            .chartYScale(domain: 0...sc.hi)
            .chartXAxis {
                AxisMarks(values: labelDates) { value in
                    AxisValueLabel(anchor: anchor(value.as(Date.self) ?? .distantPast), collisionResolution: .disabled) {
                        if let d = value.as(Date.self) {
                            Text(LogTime.shortDate(d)).font(.caption2).foregroundStyle(LogColor.ink2)
                        }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: sc.visibleTicks) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(LogColor.grid)
                    AxisValueLabel {
                        if let v = value.as(Double.self) {
                            Text(fmtY(v)).font(.caption2).foregroundStyle(LogColor.ink2)
                        }
                    }
                }
            }
            .chartXSelection(value: $selected)
            .environment(\.calendar, LogTime.calendar)
            .frame(height: height)
            .accessibilityLabel(aria)
        }
    }
}

// MARK: - Scatter

struct TrScatter: View {
    var pairs: [TrendsCalc.Pair]
    var main: String
    var sub: String
    var scrub: (TrendsCalc.Pair) -> TrScrub
    var aria: String = "Scatter"
    @State var selected: Double? = nil

    var body: some View {
        let xs = TrNiceScale(pairs.map(\.x).min() ?? 0, pairs.map(\.x).max() ?? 1, count: 4)
        let ys = TrNiceScale(pairs.map(\.y).min() ?? 0, pairs.map(\.y).max() ?? 1, count: 4)
        let picked: TrendsCalc.Pair? = selected.flatMap { x in pairs.min { abs($0.x - x) < abs($1.x - x) } }
        let live: TrScrub? = picked.map(scrub)
        VStack(alignment: .leading, spacing: 8) {
            TrReadout(main: live?.main ?? main, sub: live?.sub ?? sub, live: live != nil)
            Chart {
                ForEach(pairs) { p in
                    PointMark(x: .value("Across", p.x), y: .value("Up", p.y))
                        .foregroundStyle(LogColor.s1.opacity(picked == nil ? 0.85 : 0.4))
                        .symbolSize(70)
                }
                if let p = picked {
                    PointMark(x: .value("Across", p.x), y: .value("Up", p.y))
                        .foregroundStyle(LogColor.s1)
                        .symbolSize(150)
                }
            }
            .chartLegend(.hidden)
            .chartXScale(domain: xs.lo...xs.hi)
            .chartYScale(domain: ys.lo...ys.hi)
            .chartXAxis {
                AxisMarks(values: xs.visibleTicks) { value in
                    AxisValueLabel {
                        if let v = value.as(Double.self) { Text(Self.tick(v)).font(.caption2).foregroundStyle(LogColor.ink2) }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: ys.visibleTicks) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(LogColor.grid)
                    AxisValueLabel {
                        if let v = value.as(Double.self) { Text(Self.tick(v)).font(.caption2).foregroundStyle(LogColor.ink2) }
                    }
                }
            }
            .chartXSelection(value: $selected)
            .frame(height: 220)
            .accessibilityLabel(aria)
        }
    }

    static func tick(_ v: Double) -> String { TrendsCalc.num(v, v.truncatingRemainder(dividingBy: 1) != 0 ? 1 : 0) }
}

// MARK: - TrSparkline

struct TrSparkline: View {
    var points: [TrendsCalc.Point]
    var from: Date
    var to: Date
    var width: CGFloat = 76
    var height: CGFloat = 30

    var body: some View {
        let lo = points.map(\.value).min() ?? 0
        let hi = points.map(\.value).max() ?? 1
        let pad = hi == lo ? 1.0 : (hi - lo) * 0.12
        let end = max(to, from.addingTimeInterval(3600))
        Chart {
            ForEach(0..<points.count, id: \.self) { i in
                LineMark(x: .value("Date", points[i].at), y: .value("Value", points[i].value))
                    .foregroundStyle(LogColor.s1)
                    .lineStyle(StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            }
            if let last = points.last {
                PointMark(x: .value("Date", last.at), y: .value("Value", last.value))
                    .foregroundStyle(LogColor.s1)
                    .symbolSize(22)
            }
        }
        .chartLegend(.hidden)
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartXScale(domain: from...end)
        .chartYScale(domain: (lo - pad)...(hi + pad))
        .frame(width: width, height: height)
        .accessibilityHidden(true)
    }
}

