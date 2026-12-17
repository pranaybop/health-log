import SwiftUI
import LogCore


struct TrFoodSectionView: View {
    var m: TrFoodModel

    var body: some View {
        VStack(alignment: .leading, spacing: LogMetric.stack) {
            #if os(macOS)
            MacTwoColumn(breakpoint: 860) {
                TrFoodTrendsCard(f: m.trends).id("food-trends")
                TrThoughtsCard(t: m.thoughts).id("food-thoughts")
            } trailing: {
                if let b = m.breakdown {
                    LogCard("Calorie breakdown") {
                        CalorieBreakdownView(b: b, targetDensity: m.targetDensity, perDay: true)
                        Caption("An average of the \(b.days) day\(b.days == 1 ? "" : "s") with food logged in the last 30. Energy from protein and carbs is 4 kcal a gram, fat 9; calories logged without macros show as not broken down.")
                    }
                    .id("breakdown")
                }
                if !m.maintenance.burn.isEmpty || !m.maintenance.logged.isEmpty {
                    TrMaintenanceCard(m: m.maintenance, target: m.calorieTarget).id("maintenance")
                }
                if let p = m.protein {
                    LogCard("Protein target") {
                        TrTileGrid(tiles: p.tiles)
                        Caption("Only days with food logged count, so a missing day doesn't drag the average down.")
                    }
                    .id("protein")
                }
            }
            #else
            TrFoodTrendsCard(f: m.trends).id("food-trends")
            if let b = m.breakdown {
                LogCard("Calorie breakdown") {
                    CalorieBreakdownView(b: b, targetDensity: m.targetDensity, perDay: true)
                    Caption("An average of the \(b.days) day\(b.days == 1 ? "" : "s") with food logged in the last 30. Energy from protein and carbs is 4 kcal a gram, fat 9; calories logged without macros show as not broken down.")
                }
                .id("breakdown")
            }
            if !m.maintenance.burn.isEmpty || !m.maintenance.logged.isEmpty {
                TrMaintenanceCard(m: m.maintenance, target: m.calorieTarget).id("maintenance")
            }
            if let p = m.protein {
                LogCard("Protein target") {
                    TrTileGrid(tiles: p.tiles)
                    Caption("Only days with food logged count, so a missing day doesn't drag the average down.")
                }
                .id("protein")
            }
            TrThoughtsCard(t: m.thoughts).id("food-thoughts")
            #endif
        }
    }
}

struct TrFoodTrendsCard: View {
    enum Metric: String, CaseIterable {
        case calories = "Calories"
        case protein = "Protein"
        case fiber = "Fiber"

        var identifier: String {
            switch self {
            case .calories: return "trends.food.calories"
            case .protein: return "trends.food.protein"
            case .fiber: return "trends.food.fiber"
            }
        }

        var color: Color {
            switch self {
            case .calories: return LogColor.s1
            case .protein: return LogColor.s2
            case .fiber: return LogColor.macroFiber
            }
        }
    }

    var f: TrendsCalc.FoodTrends
    @State var metric: Metric = .calories
    @Environment(\.dynamicTypeSize) private var textSize

    private var series: TrendsCalc.FoodSeries? {
        switch metric {
        case .calories: return f.calories
        case .protein: return f.protein
        case .fiber: return f.fiber
        }
    }

    var body: some View {
        LogCard("Daily nutrition") {
            Text("Last 30 days").font(.footnote).foregroundStyle(LogColor.ink2)
        } content: {
            if f.logged.isEmpty {
                EmptyNote("No food logged in the last 30 days.")
            } else {
                picker
                if let series {
                    chart(series)
                } else if metric == .fiber {
                    EmptyNote("Log fiber for each item in a day to see an average. Enter 0 g for foods without fiber.")
                } else {
                    EmptyNote("No \(metric.rawValue.lowercased()) logged in the last 30 days.")
                }
                Divider()
                TrDisclosure(title: "Daily totals", headers: ["Day", "kcal", "Protein", "Fiber"],
                             rows: rows, scrolls: textSize.isAccessibilitySize)
                if f.intake.values.contains(where: { $0.isPartial }) {
                    Caption("+ means some items are missing fiber. Those days are excluded from the average.")
                }
            }
        }
    }

    private var picker: some View {
        let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 6))
        return layout {
            ForEach(Metric.allCases, id: \.self) { choice in
                let selected = metric == choice
                Button { metric = choice } label: {
                    Text(choice.rawValue)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(selected ? Color.white : LogColor.ink)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(selected ? LogColor.accent : LogColor.surface2,
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? [.isSelected] : [])
                .accessibilityIdentifier(choice.identifier)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Nutrition chart")
    }

    private func chart(_ s: TrendsCalc.FoodSeries) -> some View {
        let average = metric == .fiber ? Fmt.mg(s.average) : Fmt.num(s.average)
        let goal = s.target.map { "\(metric == .fiber ? "Goal" : "Saved goal") \(Fmt.mg($0)) \(s.unit)" }
        let hasZero = s.days.contains { $0.value == 0 }
        return VStack(alignment: .leading, spacing: 8) {
            TrColumnChart(columns: s.days, color: metric.color, target: s.target, targetLabel: goal,
                          height: 165, main: "\(average) \(s.unit) average", sub: s.readoutSub,
                          scrub: { c in
                              Self.readout(c, metric: metric, intake: f.intake[c.key])
                          }, aria: "\(s.title) per day in \(s.unit), last 30 days", showZeroDots: true)
                .id(metric)
            if metric == .fiber {
                Caption("Gaps are days with incomplete or missing fiber data." + (hasZero ? " A dot means 0 g." : ""))
            } else if hasZero {
                Caption("A dot means zero. A gap means no entry.")
            }
        }
    }

    /// The visual readout and VoiceOver share these values, including partial fiber totals.
    nonisolated static func readout(_ c: TrendsCalc.Column, metric: Metric, intake: FiberIntake?) -> TrScrub {
        let date = TrendsCalc.short(c.key)
        if metric == .fiber, let intake, intake.isPartial, let grams = intake.grams {
            return ("At least \(Fmt.mg(grams)) g", "\(date) · Partial fiber total")
        }
        guard let value = c.value else { return ("Not logged", date) }
        switch metric {
        case .calories: return ("\(Fmt.num(value)) kcal", date)
        case .protein: return ("\(Fmt.mg(value)) g", date)
        case .fiber: return ("\(Fmt.mg(value)) g", "\(date) · Complete fiber total")
        }
    }

    private var rows: [[String]] {
        f.logged.reversed().map { key in
            let intake = f.intake[key]
            let grams = intake?.grams.map { "\(Fmt.mg($0))\(intake?.isPartial == true ? "+" : "") g" } ?? "—"
            let protein = f.rows[key]?.proteinG.map { "\(Fmt.mg($0)) g" } ?? "—"
            return [TrendsCalc.short(key), TrendsCalc.num(f.rows[key]?.calories), protein, grams]
        }
    }
}

struct TrMaintenanceCard: View {
    var m: TrendsCalc.Maintenance
    var target: Double?

    var body: some View {
        let best = m.best
        let main = best.map { "About \(TrendsCalc.num(($0 / 10).rounded() * 10)) kcal a day" } ?? "Not enough data yet"
        let sub = m.fromLogs != nil ? "From your food logs and weight trend, last 4 full weeks"
            : m.watch != nil ? "Apple Watch, burned per day over the last 4 full weeks"
            : "Needs a week of Apple Watch days or two weeks of food logs"
        var series: [TrSeries] = []
        if !m.burn.isEmpty {
            series.append(TrSeries(id: "burn", kind: .dots, color: LogColor.s1, points: m.burn, faint: true, radius: 2.5))
            if m.burn.count > 2 {
                series.append(TrSeries(id: "burnS", kind: .smooth, color: LogColor.s1, points: TrendsCalc.rolling(m.burn, days: 7), endDot: true))
            }
        }
        if !m.logged.isEmpty { series.append(TrSeries(id: "eat", kind: .dots, color: LogColor.s2, points: m.logged, radius: 3.5)) }
        var burnMap: [String: Double] = [:]
        for p in m.burn { burnMap[p.key] = p.value }
        var eatMap: [String: Double] = [:]
        for p in m.logged { eatMap[p.key] = p.value }
        let refs: [TrRef] = target.map { [TrRef(value: $0, label: "Target \(TrendsCalc.num($0))")] } ?? []
        var legend: [TrLegendItem] = []
        if !m.burn.isEmpty { legend.append(TrLegendItem(key: .line(LogColor.s1), label: "Burned, Apple Watch (7-day average)")) }
        if !m.logged.isEmpty { legend.append(TrLegendItem(key: .dot(LogColor.s2), label: "Food logged")) }
        if target != nil { legend.append(TrLegendItem(key: .ref, label: "Calorie target")) }
        var rows: [(String, String)] = [
            ("Apple Watch says", m.watch.map { "\(TrendsCalc.num($0)) kcal a day (\(m.burn.count) days)" } ?? "Needs 7 full days (\(m.burn.count) so far)"),
            ("Food logs and weight say", m.fromLogs.map { "\(TrendsCalc.num($0)) kcal a day" } ?? "Needs 14 logged days in the 4 weeks (\(m.logged.count) so far)"),
        ]
        if !m.logged.isEmpty { rows.append(("You ate", "\(TrendsCalc.num(m.intake)) kcal a day on average (\(m.logged.count) logged days)")) }
        if let rate = m.rate { rows.append(("Weight trend", "\(TrendsCalc.signed(rate, 1)) lb a week")) }
        if let target, let watch = m.watch {
            let under = watch - target
            rows.append(("Eating \(TrendsCalc.num(target))", under > 0
                ? "\(TrendsCalc.num(under)) kcal under the watch, about \(TrendsCalc.num(under * 7 / TrendsCalc.kcalPerLb, 1)) lb a week if it's right"
                : "\(TrendsCalc.num(-under)) kcal over the watch's estimate"))
        }
        let t0 = LogTime.noon(m.start).addingTimeInterval(-12 * 3600)
        let t1 = LogTime.noon(m.end).addingTimeInterval(12 * 3600)
        let snapID = m.burn.isEmpty ? "eat" : "burn"
        return LogCard("Maintenance calories") {
            if series.isEmpty {
                TrReadout(main: main, sub: sub)
            } else {
                TrTimeChart(t0: t0, t1: t1, series: series, refs: refs, height: 170, snap: snapID, readout: (main, sub),
                            scrub: { p, _ in
                                let b = burnMap[p.key]
                                let e = eatMap[p.key]
                                return (b.map { "\(TrendsCalc.num($0)) kcal burned" } ?? "Watch day skipped",
                                        "\(TrendsCalc.short(p.key))\(e.map { ". Ate \(TrendsCalc.num($0)) kcal" } ?? "")")
                            },
                            aria: "Calories burned and eaten, last 4 full weeks")
                TrLegend(items: legend)
            }
            TrProps(rows: rows)
            Caption("From logs: average calories logged plus 3,500 kcal for every pound the weight trend dropped, over the last 4 full weeks. Only days with at least 800 kcal logged count, since a half-logged day would pull it down. The watch figure is total burned (active plus resting), skipping days it was barely worn, and uses the middle day so one odd reading doesn't skew it. Watch estimates can be off by a few hundred calories either way.")
        }
    }
}

struct TrThoughtsCard: View {
    var t: TrendsCalc.ThoughtsCard?

    var body: some View {
        LogCard("Food thoughts") {
            if let t {
                let main = "\(TrendsCalc.num(t.perDay, 1)) a day"
                let sub = "\(t.total) since \(TrendsCalc.short(t.firstKey))"
                if t.days.count >= 2 {
                    TrColumnChart(columns: t.days, color: LogColor.s2, height: 130, main: main, sub: sub,
                                  scrub: { c in
                                      let n = Int(c.value ?? 0)
                                      return ("\(n) food thought\(TrendsCalc.s(n))", TrendsCalc.short(c.key))
                                  },
                                  aria: "Food thoughts a day")
                } else {
                    TrReadout(main: main, sub: sub)
                }
                TrProps(rows: [("Most often around", t.peakLabel), ("Strong pull or craving", "\(t.strong) of \(t.count)")])
            } else {
                EmptyNote("Tap a button under Thinking about food? on Today when it happens. Patterns show up here.")
            }
        }
    }
}
