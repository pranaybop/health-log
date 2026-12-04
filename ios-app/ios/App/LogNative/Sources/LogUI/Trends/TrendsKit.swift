import SwiftUI
import Charts
import LogCore


typealias TrendsCalc = Analytics.Trends

// MARK: - Scales

struct TrNiceScale {
    var ticks: [Double]
    var lo: Double
    var hi: Double

    init(_ low: Double, _ high: Double, count: Int) {
        var lo0 = low
        var hi0 = high
        if !(hi0 - lo0 > max(abs(lo0), abs(hi0)) * 1e-9) {
            let mid = (lo0 + hi0) / 2
            hi0 = mid + 1
            lo0 = mid - 1
        }
        let raw = (hi0 - lo0) / Double(max(1, count))
        let mag = pow(10, (log10(raw)).rounded(.down))
        let n = raw / mag
        let unit: Double = n <= 1 ? 1 : n <= 2 ? 2 : n <= 2.5 ? 2.5 : n <= 5 ? 5 : 10
        let step = unit * mag
        let start = (lo0 / step).rounded(.down) * step
        let end = (hi0 / step).rounded(.up) * step
        var out: [Double] = []
        var v = start
        while v <= end + step / 2 && out.count < 50 {
            out.append((v * 1e6).rounded() / 1e6)
            v += step
        }
        ticks = out
        lo = start
        hi = max(end, start + step)
    }

    var visibleTicks: [Double] { ticks.filter { $0 >= lo - 1e-9 && $0 <= hi + 1e-9 } }
}

struct TrTimeTicks {
    var dates: [Date] = []
    var labels: [Date: String] = [:]

    init(_ t0: Date, _ t1: Date, width: CGFloat = 300) {
        let spanDays = t1.timeIntervalSince(t0) / 86400
        let maxTicks = max(2.0, (Double(width) / 56).rounded(.down))
        let units: [(kind: String, n: Int, days: Double)] = [
            ("day", 1, 1), ("day", 2, 2), ("week", 1, 7), ("week", 2, 14), ("month", 1, 30.4), ("month", 3, 91),
            ("month", 6, 182), ("year", 1, 365), ("year", 2, 730),
        ]
        let unit = units.first { spanDays / $0.days <= maxTicks } ?? units[units.count - 1]
        let startKey = LogTime.dayKey(t0)
        let parts = startKey.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return }
        var found: [(Date, String)] = []
        if unit.kind == "day" || unit.kind == "week" {
            var key = startKey
            if unit.kind == "week" { while LogTime.monday(key) != key { key = LogTime.shift(key, 1) } }
            while LogTime.noon(key) <= t1 && found.count < 60 {
                let t = LogTime.noon(key)
                if t >= t0 { found.append((t, LogTime.shortDate(key: key))) }
                key = LogTime.shift(key, unit.kind == "week" ? 7 * unit.n : unit.n)
            }
        } else if unit.kind == "month" {
            var y = parts[0]
            var m = parts[1] + 1
            if m > 12 { m = 1; y += 1 }
            while (m - 1) % unit.n != 0 { m += 1; if m > 12 { m = 1; y += 1 } }
            let names = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
            while found.count < 60 {
                let t = LogTime.noon(String(format: "%04d-%02d-01", y, m))
                if t > t1 { break }
                found.append((t, m == 1 ? String(y) : names[m - 1]))
                m += unit.n
                while m > 12 { m -= 12; y += 1 }
            }
        } else {
            var y = parts[0] + 1
            while y % unit.n != 0 { y += 1 }
            while found.count < 60 {
                let t = LogTime.noon(String(format: "%04d-01-01", y))
                if t > t1 { break }
                found.append((t, String(y)))
                y += unit.n
            }
        }
        let span = max(1, t1.timeIntervalSince(t0))
        for (t, label) in found {
            let f = t.timeIntervalSince(t0) / span
            if f < 0.04 || f > 0.96 { continue }
            dates.append(t)
            labels[t] = label
        }
    }
}

// MARK: - TrReadout

/// The line above a chart: the latest value, or the selected one while you drag.
struct TrReadout: View {
    let main: String
    let sub: String
    var live: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(main)
                .font(.logNumber(22))
                .foregroundStyle(live ? LogColor.link : LogColor.ink)
            if !sub.isEmpty {
                Text(sub)
                    .font(.footnote)
                    .foregroundStyle(LogColor.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - TrLegend

enum TrKey {
    case line(Color)
    case dashed(Color)
    case dot(Color)
    case faintDot(Color)
    case rect(Color)
    case outlined(Color, Color)
    case ref
}

struct TrLegendItem: Identifiable {
    var key: TrKey
    var label: String
    var id: String { label }
}

struct TrSwatch: View {
    var key: TrKey
    var body: some View {
        switch key {
        case .line(let c):
            Capsule().fill(c).frame(width: 16, height: 2)
        case .dashed(let c):
            HStack(spacing: 3) { ForEach(0..<3, id: \.self) { _ in Capsule().fill(c).frame(width: 4, height: 2) } }.frame(width: 16)
        case .dot(let c):
            Circle().fill(c).frame(width: 9, height: 9)
        case .faintDot(let c):
            Circle().fill(c.opacity(0.45)).frame(width: 9, height: 9)
        case .rect(let c):
            RoundedRectangle(cornerRadius: 3).fill(c).frame(width: 10, height: 10)
        case .outlined(let fill, let stroke):
            RoundedRectangle(cornerRadius: 3).fill(fill).overlay(RoundedRectangle(cornerRadius: 3).stroke(stroke, lineWidth: 1)).frame(width: 10, height: 10)
        case .ref:
            HStack(spacing: 3) { ForEach(0..<3, id: \.self) { _ in Capsule().fill(LogColor.ink2).frame(width: 3, height: 1.5) } }.frame(width: 16)
        }
    }
}

struct TrLegend: View {
    var items: [TrLegendItem]
    var body: some View {
        FlowLayout(spacing: 14, lineSpacing: 6) {
            ForEach(items) { item in
                HStack(spacing: 6) {
                    TrSwatch(key: item.key)
                    Text(item.label).font(.caption).foregroundStyle(LogColor.ink2).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Text pieces

/// A lead sentence at the top of a card.
struct TrLead: View {
    var text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.body).foregroundStyle(LogColor.ink).fixedSize(horizontal: false, vertical: true)
    }
}

struct TrSubHead: View {
    var text: String
    var key: TrKey? = nil
    init(_ text: String, key: TrKey? = nil) { self.text = text; self.key = key }
    var body: some View {
        HStack(spacing: 6) {
            if let key { TrSwatch(key: key) }
            Text(text).font(.subheadline.weight(.semibold)).foregroundStyle(LogColor.ink)
        }
        .accessibilityAddTraits(.isHeader)
    }
}

enum TrTone { case good, watch, steady, crit, quiet }

struct TrBadge: View {
    var text: String
    var tone: TrTone
    init(_ text: String, tone: TrTone) { self.text = text; self.tone = tone }
    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(Self.ink(tone))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Self.soft(tone), in: Capsule())
    }
    static func ink(_ t: TrTone) -> Color {
        switch t {
        case .good: return LogColor.goodInk
        case .watch: return LogColor.warnInk
        case .steady: return LogColor.link
        case .crit: return LogColor.critInk
        case .quiet: return LogColor.ink2
        }
    }
    static func soft(_ t: TrTone) -> Color {
        switch t {
        case .good: return LogColor.goodSoft
        case .watch: return LogColor.warnSoft
        case .steady: return LogColor.accentSoft
        case .crit: return LogColor.critSoft
        case .quiet: return LogColor.surface2
        }
    }
}

struct TrWatchNote: View {
    var title: String
    var text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(LogColor.warnInk)
            Text(text).font(.footnote).foregroundStyle(LogColor.ink).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(LogColor.warnSoft, in: RoundedRectangle(cornerRadius: LogMetric.innerRadius, style: .continuous))
    }
}

struct TrTileGrid: View {
    var tiles: [TrendsCalc.Tile]
    var columns: Int = 2
    var size: CGFloat = 22
    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .topLeading), count: columns), alignment: .leading, spacing: 10) {
            ForEach(tiles) { t in
                TrTile(label: t.label, value: t.value, detail: t.detail, size: size)
            }
        }
    }
}

struct TrTile: View {
    var label: String
    var value: String
    var detail: String?
    var size: CGFloat = 22
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption.weight(.medium)).foregroundStyle(LogColor.ink2)
            Text(value).font(.logNumber(size)).foregroundStyle(LogColor.ink).lineLimit(1).minimumScaleFactor(0.6)
            if let detail { Text(detail).font(.caption).foregroundStyle(LogColor.ink2).fixedSize(horizontal: false, vertical: true) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(LogColor.surface2, in: RoundedRectangle(cornerRadius: LogMetric.innerRadius, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

struct TrProps: View {
    var rows: [(String, String)]
    var body: some View {
        VStack(spacing: 0) {
            ForEach(0..<rows.count, id: \.self) { i in
                if i > 0 { Divider().overlay(LogColor.hairline) }
                PropRow(rows[i].0, rows[i].1)
            }
        }
    }
}

/// A bulleted list of receipts.
struct TrReceipts: View {
    var items: [String]
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(0..<items.count, id: \.self) { i in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("•").foregroundStyle(LogColor.ink2)
                    Text(items[i]).foregroundStyle(LogColor.ink).fixedSize(horizontal: false, vertical: true)
                }
                .font(.subheadline)
            }
        }
    }
}

/// A table that fits the card width: the first column left, the rest right-aligned numbers.
struct TrTable: View {
    var headers: [String]
    var rows: [[String]]
    var compact: Bool = false
    var leftColumns: Int = 1

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: compact ? 8 : 12, verticalSpacing: compact ? 6 : 8) {
            GridRow {
                ForEach(0..<headers.count, id: \.self) { i in
                    Text(headers[i])
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(LogColor.ink2)
                        .gridColumnAlignment(i < leftColumns ? .leading : .trailing)
                }
            }
            Divider().overlay(LogColor.hairline)
            ForEach(0..<rows.count, id: \.self) { r in
                GridRow {
                    ForEach(0..<rows[r].count, id: \.self) { i in
                        Text(rows[r][i])
                            .font(cellFont(i))
                            .foregroundStyle(LogColor.ink)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    func cellFont(_ i: Int) -> Font {
        if i < leftColumns { return compact ? Font.caption : Font.footnote }
        return Font.logNumber(compact ? 12 : 14, weight: .medium)
    }
}

struct TrDisclosure: View {
    var title: String
    var headers: [String]
    var rows: [[String]]
    var scrolls: Bool = false
    @State var open = false

    var body: some View {
        DisclosureGroup(isExpanded: $open) {
            Group {
                if scrolls {
                    ScrollView(.horizontal, showsIndicators: false) {
                        TrTable(headers: headers, rows: rows, compact: true).fixedSize(horizontal: true, vertical: false)
                    }
                } else {
                    TrTable(headers: headers, rows: rows, compact: true)
                }
            }
            .padding(.top, 8)
        } label: {
            Text(title).font(.subheadline.weight(.medium)).foregroundStyle(LogColor.link)
        }
        .tint(LogColor.link)
    }
}
