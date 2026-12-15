import Foundation

// MARK: - Body

extension Analytics.Trends {
    public struct SignalDef: Hashable, Sendable {
        public var id: String
        public var label: String
        public var lower: String
        public var daily: Bool
        public var up: Bool
        public var unit: String
        public var digits: Int
        var unitText: String { unit == "/min" || unit == "°F" ? unit : " " + unit }
    }

    /// Sentence labels for the same signals as `Analytics.normalSignals`, in that order.
    public static let signalDefs: [SignalDef] = Analytics.normalSignals.map { s in
        SignalDef(id: s.id, label: s.label, lower: s.id == "hrv_ms" ? "HRV" : s.label.lowercased(),
                  daily: s.daily, up: s.up, unit: s.unit, digits: s.digits)
    }

    public struct SignalCheck: Hashable, Sendable {
        public var def: SignalDef
        public var value: Double
        public var median: Double
        public var diff: Double
        public var off: Bool
        /// fmtSignalDiff: "+8 bpm", "−42%", "+1.6/min"
        public var diffText: String {
            if def.id == "hrv_ms" { return "\(Analytics.Trends.signed(diff / median * 100, 0))%" }
            return Analytics.Trends.signed(diff, def.digits) + def.unitText
        }
        /// fmtSignal: "72 bpm", "17.6/min"
        public func text(_ v: Double) -> String { Analytics.Trends.num(v, def.digits) + def.unitText }
    }

    public struct OffNormal: Hashable, Sendable {
        public var key: String
        public var checked: [SignalCheck]
        public var off: [SignalCheck] { checked.filter(\.off) }
    }

    /// Each recovery signal's values by day, one series per sensor (Apple Health, then WHOOP).
    public static func signalMaps(_ d: Dashboard) -> [String: [[String: Double]]] {
        var maps: [String: [[String: Double]]] = [:]
        for s in Analytics.normalSignals { maps[s.id] = Analytics.signalSources(s, d) }
        return maps
    }

    /// offNormal: each signal on `key` against the median and spread of the 30 days before it.
    public static func offNormal(_ maps: [String: [[String: Double]]], key: String) -> OffNormal {
        var checked: [SignalCheck] = []
        for (spec, def) in zip(Analytics.normalSignals, signalDefs) {
            guard let sources = maps[spec.id], let hit = Analytics.signalOff(sources: sources, on: key, spec) else { continue }
            checked.append(SignalCheck(def: def, value: hit.value, median: hit.median, diff: hit.diff, off: hit.off))
        }
        return OffNormal(key: key, checked: checked)
    }

    public struct OffDay: Hashable, Sendable, Identifiable {
        public var key: String
        public var checked: Int
        public var off: [SignalCheck]
        public var flagged: Bool { off.count >= 2 }
        public var id: String { key }
    }

    public struct OffTrends: Hashable, Sendable {
        public var latest: OffNormal?
        public var days: [OffDay]
        public var tracked: Int
        public var flagged: [OffDay] { days.filter(\.flagged) }
    }

    public static func offNormalTrends(_ d: Dashboard, now: Date) -> OffTrends? {
        let maps = signalMaps(d)
        let today = LogTime.today(now)
        var latest: OffNormal?
        for i in 0..<3 {
            let r = offNormal(maps, key: LogTime.shift(today, -i))
            if r.checked.count >= 2 { latest = r; break }
        }
        let days: [OffDay] = (0..<60).reversed().map { i in
            let k = LogTime.shift(today, -i)
            let r = offNormal(maps, key: k)
            return OffDay(key: k, checked: r.checked.count, off: r.off)
        }
        let tracked = days.filter { $0.checked >= 2 }.count
        if latest == nil && tracked == 0 { return nil }
        return OffTrends(latest: latest, days: days, tracked: tracked)
    }

    public struct HeartPanel: Hashable, Sendable {
        public var title: String
        public var unit: String
        public var points: [Point]
        public var smooth: [Point]
        public var recent: Double?
        public var base: Double?
        public var higherIsBetter: Bool
        public var delta: Double? {
            guard let recent, let base else { return nil }
            return recent - base
        }
    }

    static func avgBetween(_ pts: [Point], _ from: String, _ to: String) -> Double? {
        Analytics.mean(pts.filter { $0.key >= from && $0.key <= to }.map(\.value))
    }

    public static func heart(_ d: Dashboard, now: Date) -> [HeartPanel] {
        let today = LogTime.today(now)
        let tirzKey = LogTime.dayKey(LogTime.tirzStart)
        func panel(_ field: KeyPath<DailyHealth, Double?>, _ title: String, _ unit: String, _ higher: Bool) -> HeartPanel? {
            let pts = d.dailyHealth.compactMap { r in r[keyPath: field].map { Point(key: r.day, value: $0) } }
            guard pts.count >= 3 else { return nil }
            return HeartPanel(title: title, unit: unit, points: pts, smooth: rolling(pts, days: 7),
                              recent: avgBetween(pts, LogTime.shift(today, -6), today),
                              base: avgBetween(pts, LogTime.shift(tirzKey, -30), LogTime.shift(tirzKey, -1)),
                              higherIsBetter: higher)
        }
        return [panel(\.restingHr, "Resting heart rate", "bpm", false), panel(\.hrvMs, "Heart rate variability", "ms", true)].compactMap { $0 }
    }

    public struct MeasureSeries: Hashable, Sendable, Identifiable {
        public var name: String
        public var unit: String
        public var points: [Point]
        public var id: String { name }
    }

    public static func measurements(_ d: Dashboard) -> [MeasureSeries] {
        let rows = d.measurements.filter { $0.metric != "body_fat_pct" && $0.metric != "lean_mass_lb" }
        var order: [String] = []
        var groups: [String: [Measurement]] = [:]
        for r in rows {
            let name = r.metric ?? ""
            if groups[name] == nil { order.append(name) }
            groups[name, default: []].append(r)
        }
        return order.map { name in
            let sorted = groups[name]!.filter { $0.measuredDate != nil && $0.value != nil }.sorted { $0.measuredDate! < $1.measuredDate! }
            return MeasureSeries(name: name, unit: sorted.first?.unit ?? "",
                                 points: sorted.map { Point(at: $0.measuredDate!, value: $0.value!) })
        }
    }
}

// MARK: - Training

extension Analytics.Trends {
    public static func steps(_ d: Dashboard, now: Date) -> (days: [Column], average: Double, count: Int)? {
        var byDay: [String: Double?] = [:]
        for r in d.dailyHealth { byDay[r.day] = r.steps }
        let days = LogTime.lastDays(30, now: now).map { k in Column(key: k, value: byDay[k] ?? nil) }
        let vals = days.compactMap { $0.value }
        guard vals.count >= 3, let avg = Analytics.mean(vals) else { return nil }
        return (days, avg, vals.count)
    }
}

// MARK: - More: explorer, earn wall, summary

extension Analytics.Trends {
    public struct CatalogMetric: Hashable, Sendable, Identifiable {
        public var id: String
        public var label: String
    }

    public static let catalog = [
        CatalogMetric(id: "weight", label: "Weight (lb)"), CatalogMetric(id: "steps", label: "Steps"),
        CatalogMetric(id: "food_noise", label: "Food noise"), CatalogMetric(id: "mood", label: "Mood"),
        CatalogMetric(id: "energy", label: "Energy"), CatalogMetric(id: "sleep_quality", label: "Sleep quality"),
        CatalogMetric(id: "resting_hr", label: "Resting HR"), CatalogMetric(id: "calories", label: "Calories"),
        CatalogMetric(id: "protein_g", label: "Protein (g)"), CatalogMetric(id: "active_calories", label: "Active calories"),
        CatalogMetric(id: "exercise_minutes", label: "Exercise minutes"),
    ]

    /// dailySeries: one value a day for an explorer metric.
    public static func dailySeries(_ d: Dashboard, _ id: String) -> [String: Double] {
        var m: [String: Double] = [:]
        if id == "weight" {
            for w in Analytics.dailyWeight(Analytics.smoothWeights(d)) { m[w.day] = w.lb }
            return m
        }
        if id == "calories" || id == "protein_g" {
            for r in d.dailyTotals { if let v = id == "calories" ? r.calories : r.proteinG { m[r.date] = v } }
            return m
        }
        let fields: [String: KeyPath<Checkin, Double?>] = [
            "steps": \.steps, "food_noise": \.foodNoise, "mood": \.mood, "energy": \.energy, "sleep_quality": \.sleepQuality,
            "resting_hr": \.restingHr, "active_calories": \.activeCalories, "exercise_minutes": \.exerciseMinutes,
        ]
        if let f = fields[id] { for c in d.checkins { if let v = c[keyPath: f] { m[c.day] = v } } }
        if id == "steps" || id == "resting_hr" {
            let f: KeyPath<DailyHealth, Double?> = id == "steps" ? \.steps : \.restingHr
            for h in d.dailyHealth where m[h.day] == nil { if let v = h[keyPath: f] { m[h.day] = v } }
        }
        return m
    }

    public struct Pair: Hashable, Sendable, Identifiable {
        public var day: String
        public var x: Double
        public var y: Double
        public var id: String { day }
    }

    public static func alignedPair(_ a: [String: Double], _ b: [String: Double]) -> [Pair] {
        a.keys.filter { b[$0] != nil }.sorted().map { Pair(day: $0, x: a[$0]!, y: b[$0]!) }
    }

    public struct EarnCell: Hashable, Sendable, Identifiable {
        public var day: String
        public var earned: Bool?
        public var has: Bool
        public var isToday: Bool
        public var id: String { day }
    }

    /// earnDays: the last 8 weeks of Earn It marks.
    public static func earnDays(_ d: Dashboard, now: Date, weeks: Int = 8) -> [EarnCell] {
        var byDay: [String: Checkin] = [:]
        for c in d.checkins { byDay[c.day] = c }
        let today = LogTime.today(now)
        return LogTime.lastDays(weeks * 7, now: now).map { k in
            let row = byDay[k]
            return EarnCell(day: k, earned: row?.earned, has: row != nil, isToday: k == today)
        }
    }

    public struct SummaryTile: Hashable, Sendable, Identifiable {
        public var section: String
        public var label: String
        public var value: String
        public var sub: String
        public var spark: [Point]
        public var sparkFrom: Date
        public var sparkTo: Date
        public var id: String { label }
    }

    public static func summary(_ d: Dashboard, now: Date, calorieTarget: Double?, proteinTarget: Double?) -> [SummaryTile] {
        let today = LogTime.today(now)
        let t30 = now.addingTimeInterval(-30 * 86400)
        var tiles: [SummaryTile] = []

        let sm = Analytics.smoothWeights(d)
        // The same 4-week pace as Today and the Weight card, so every screen shows one number.
        let rate = Analytics.recentPace(sm, days: 28)?.weekly
        tiles.append(SummaryTile(section: "weight", label: "Weight trend",
                                 value: sm.last.map { "\(num($0.trend, 1)) lb" } ?? "—",
                                 sub: rate.map { "\(signed($0, 1)) lb a week, last 4 weeks" } ?? "Needs more weigh-ins",
                                 spark: sm.filter { $0.at >= t30 }.map { Point(at: $0.at, value: $0.trend) }, sparkFrom: t30, sparkTo: now))

        let week = LogTime.lastDays(7, now: now).compactMap { Analytics.totals(on: $0, d) }.filter { $0.calories != nil }
        let kcal = Analytics.mean(week.compactMap { $0.calories })
        let pro: Double? = week.isEmpty ? nil : week.reduce(0.0) { $0 + ($1.proteinG ?? 0) } / Double(week.count)
        let hits = proteinTarget.map { t in week.filter { ($0.proteinG ?? -1) >= t }.count }
        var foodSpark: [Point] = []
        for k in LogTime.lastDays(30, now: now) {
            if let c = Analytics.totals(on: k, d)?.calories { foodSpark.append(Point(key: k, value: c)) }
        }
        var foodSub = "Log meals to see averages"
        if kcal != nil {
            foodSub = "\(num(pro)) g protein a day"
            if let hits { foodSub += ", target hit \(hits) of \(week.count)" }
        } else if let last = foodSpark.last {
            foodSub = "Last logged \(LogTime.shortDate(key: last.key))"
        }
        let foodValue = kcal.map { "\(num($0)) kcal" } ?? "Not logged"
        // "Not logged" this week shouldn't sit on a line drawn from older meals.
        tiles.append(SummaryTile(section: "food", label: "Food, last 7 days", value: foodValue, sub: foodSub,
                                 spark: kcal == nil ? [] : foodSpark.filter { $0.at >= t30 }, sparkFrom: t30, sparkTo: now))

        let m = maintenance(d, now: now)
        let mFrom = LogTime.noon(m.start).addingTimeInterval(-12 * 3600)
        tiles.append(SummaryTile(section: "food", label: "Maintenance",
                                 value: m.best.map { "\(num(($0 / 10).rounded() * 10)) kcal" } ?? "—",
                                 sub: m.fromLogs != nil ? "From food logs and weight" : m.watch != nil ? "Apple Watch estimate" : "Needs more data",
                                 spark: m.burn.filter { $0.at >= mFrom }, sparkFrom: mFrom, sparkTo: now))

        let level = LevelModel(d)
        let share = level.share(at: now)
        let next = Analytics.nextPlanned(d, now: now)
        let levelPts: [Point] = (0...13).reversed().compactMap { i in
            let at = now.addingTimeInterval(-Double(i) * 86400)
            return level.share(at: at).map { Point(at: at, value: $0) }
        }
        let lFrom = now.addingTimeInterval(-14 * 86400)
        var medSub = "Estimated level now"
        if let next {
            let word = Analytics.planIsOverdue(next, now: now) ? "Overdue" : "Next"
            medSub = "\(word): \(planDoseText(next)), \(LogTime.weekdayDate(LogTime.noon(next.plannedOn)))"
        }
        let medValue = share.map { "\(num($0 * 100))% of peak" } ?? "No doses yet"
        tiles.append(SummaryTile(section: "meds", label: "Medication", value: medValue, sub: medSub,
                                 spark: levelPts.count > 1 ? levelPts : [], sparkFrom: lFrom, sparkTo: now))

        let maps = signalMaps(d)
        var rec = offNormal(maps, key: today)
        if rec.checked.count < 2 { rec = offNormal(maps, key: LogTime.shift(today, -1)) }
        let rhr = d.dailyHealth.compactMap { r in r.restingHr.map { Point(key: r.day, value: $0) } }.filter { $0.at >= t30 }
        let recValue = rec.checked.count < 2 ? "—" : rec.off.count >= 2 ? "\(rec.off.count) of \(rec.checked.count) off" : "Normal"
        let recSub = rec.checked.count < 2 ? "Needs Apple Health data"
            : !rec.off.isEmpty ? rec.off.map { "\($0.def.lower) \($0.diffText)" }.joined(separator: ", ")
            : "\(rec.checked.count) signals in their usual range"
        tiles.append(SummaryTile(section: "body", label: "Recovery", value: recValue, sub: recSub,
                                 spark: rhr.count > 1 ? rhr : [], sparkFrom: t30, sparkTo: now))
        return tiles
    }
}

