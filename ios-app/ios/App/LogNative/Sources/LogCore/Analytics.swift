import Foundation


public enum Sites {
    /// Rotation order.
    public static let all = ["Abd LR", "Abd LL", "Abd UR", "Abd UL", "Love L", "Love R"]
    public static let labels: [String: String] = [
        "Abd LR": "Lower right belly", "Abd LL": "Lower left belly",
        "Abd UR": "Upper right belly", "Abd UL": "Upper left belly",
        "Love L": "Left love handle", "Love R": "Right love handle",
    ]
    public static func label(_ site: String?) -> String { site.map { labels[$0] ?? $0 } ?? "—" }
}

/// A dated value on a calendar day, for charts and averages.
public struct DayValue: Hashable, Sendable {
    public var key: String
    public var value: Double
    public init(key: String, value: Double) { self.key = key; self.value = value }
}

/// A weigh-in with its smoothed trend.
public struct WeightPoint: Hashable, Sendable {
    public var at: Date
    public var lb: Double
    public var trend: Double
    public var day: String { LogTime.dayKey(at) }
}

public enum Analytics {

    // MARK: Medication

    /// Half-life in days: the protocol row's half_life_hours, else 7 for semaglutide, 6 for retatrutide, and 5 otherwise.
    public static func halfLifeDays(_ compound: String?, protocols: [ProtocolRow]) -> Double {
        let c = (compound ?? "").lowercased()
        if let p = protocols.first(where: { ($0.compound ?? "").lowercased() == c }), let h = p.halfLifeHours, h > 0 {
            return h / 24
        }
        if c == "semaglutide" { return 7 }
        return c == "retatrutide" ? 6 : 5
    }

    /// Modeled mg in the body at `at`: each dose decays from the moment it was taken.
    public static func remaining(at: Date, doses: [Dose], protocols: [ProtocolRow]) -> Double {
        var total = 0.0
        for d in doses where d.counts {
            guard let t = d.takenDate, let mg = d.doseMg, at >= t else { continue }
            let days = at.timeIntervalSince(t) / 86400
            total += mg * pow(0.5, days / halfLifeDays(d.compound, protocols: protocols))
        }
        return total
    }

    /// Match each entry to its closest same-compound slot. Repeated entries for one slot
    /// cannot spill into another. Older date-only plans match on the recorded local day.
    public static func openPlan(_ d: Dashboard) -> [DosePlanRow] {
        let rows = planRows(d)
        let byCompound = Dictionary(grouping: rows) { compoundKey($0.compound) }
        var closed = Set<DosePlanRow>()
        for dose in d.doses + d.peptideDoses where dose.counts || dose.skipped == true {
            let compound = compoundKey(dose.compound)
            guard !compound.isEmpty, let candidates = byCompound[compound], let at = dose.takenDate else { continue }
            if let slot = matchingSlot(in: candidates, at: at) {
                closed.insert(slot)
            } else {
                // A same-day log can be early or late. Only infer a slot when it is unambiguous.
                let day = LogTime.dayKey(at)
                let sameDay = candidates.filter { $0.plannedOn == day }
                if sameDay.count == 1, let only = sameDay.first { closed.insert(only) }
            }
        }
        return rows.filter { !closed.contains($0) }
    }

    private static func matchingSlot(in rows: [DosePlanRow], at: Date) -> DosePlanRow? {
        let day = LogTime.dayKey(at)
        var nearest: DosePlanRow?
        var shortest = Double.infinity
        for row in rows {
            let distance: Double
            if let slot = row.slotStart {
                distance = abs(slot.timeIntervalSince(at))
                guard distance <= 12 * 3600 else { continue }
            } else {
                guard row.plannedOn == day else { continue }
                distance = 0
            }
            if distance < shortest {
                nearest = row
                shortest = distance
            } else if distance == shortest {
                nearest = nil
            }
        }
        return nearest
    }

    public static func loggingSlot(_ d: Dashboard, compound: String, at: Date) -> DosePlanRow? {
        let rows = planRows(d).filter { compoundKey($0.compound) == compoundKey(compound) }
        guard let row = matchingSlot(in: rows, at: at), openPlan(d).contains(row) else { return nil }
        return row
    }

    static func compoundKey(_ name: String?) -> String {
        (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    public static func nextPlanned(_ d: Dashboard, compound: String? = nil, now: Date = Date()) -> DosePlanRow? {
        openPlan(d).first { row in
            row.isUpcoming(at: now) && (compound == nil || compoundKey(row.compound) == compoundKey(compound))
        }
    }

    /// True when that planned day is already over and the dose is still open.
    public static func planIsOverdue(_ row: DosePlanRow, now: Date = Date()) -> Bool {
        row.plannedOn < LogTime.today(now)
    }

    /// The retatrutide switch: the first logged dose, then an explicit profile
    /// setting, then the protocol row's started_on. A built-in date is only the last fallback.
    public static func retaSwitchAt(_ d: Dashboard) -> Date? {
        if let at = firstRetaDose(d)?.takenDate { return at }
        if let key = d.profile?.settings?.switchOn, let t = LogTime.parse(key) { return t }
        if let started = protocolRow(d, "retatrutide")?.startedOn, !started.isEmpty {
            return LogTime.noon(String(started.prefix(10)))
        }
        return LogTime.switchStart
    }

    /// Compounds on a dose, protocol, vial, plan, regimen, or the planned switch, first-seen order.
    public static func compoundsInPlay(_ d: Dashboard) -> [String] {
        var names: [String] = []
        func add(_ raw: String?) {
            let c = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !c.isEmpty, !names.contains(c) else { return }
            names.append(c)
        }
        for dose in d.doses { add(dose.compound) }
        for row in d.protocols { add(row.compound) }
        for vial in d.vials { add(vial.compound) }
        for row in d.dosePlan { add(row.compound) }
        for row in d.regimens { add(row.compound) }
        if LogTime.switchStart != nil { add(LogTime.switchName) }
        return names
    }

    // MARK: Weight

    /// Weigh-ins sorted by time with an exponentially smoothed trend (tau in days): each reading
    /// moves the trend by 1 - e^(-dt/tau), so a long gap counts almost fully and same-day repeats barely.
    public static func smoothWeights(_ d: Dashboard, tau: Double = 7) -> [WeightPoint] {
        let parsed = d.weights.compactMap { w -> (Date, Double)? in
            guard let at = w.measuredDate, let lb = w.weightLb else { return nil }
            return (at, lb)
        }.sorted { $0.0 < $1.0 }
        var out: [WeightPoint] = []
        var trend: Double?
        var prev: Date?
        for (at, lb) in parsed {
            if let t = trend, let p = prev {
                let dt = max(0, at.timeIntervalSince(p) / 86400)
                trend = t + (1 - exp(-dt / tau)) * (lb - t)
            } else {
                trend = lb
            }
            prev = at
            out.append(WeightPoint(at: at, lb: lb, trend: trend!))
        }
        return out
    }

    /// The trend as of `at` (the last weigh-in at or before it).
    public static func trend(at: Date, in points: [WeightPoint]) -> Double? {
        points.last(where: { $0.at <= at })?.trend
    }

    /// A weigh-in this many days before a window still anchors its start; an older one doesn't.
    public static let maxAnchorGapDays = 7.0

    /// Where a window (`cutoff` to `end`, nominally `days` long) starts on the trend: the last
    /// weigh-in at or before the cutoff when it is recent (spanning `days`), else the first weigh-in
    /// inside the window after a gap in weigh-ins (spanning the days from it to `end`).
    public static func windowAnchor(_ points: [WeightPoint], cutoff: Date, end: Date, days: Double) -> (trend: Double, days: Double)? {
        if let p = points.last(where: { $0.at <= cutoff }), cutoff.timeIntervalSince(p.at) <= maxAnchorGapDays * 86400 {
            return (p.trend, days)
        }
        guard let p = points.first(where: { $0.at > cutoff && $0.at <= end }) else { return nil }
        return (p.trend, end.timeIntervalSince(p.at) / 86400)
    }

    /// Trend change per week over the last `days` days (negative = losing). After a gap in
    /// weigh-ins the change is divided by the days it really covers, never spread over `days`.
    public static func trendRate(_ points: [WeightPoint], days: Double) -> Double? {
        guard points.count >= 2, let last = points.last,
              let anchor = windowAnchor(points, cutoff: last.at.addingTimeInterval(-days * 86400), end: last.at, days: days),
              anchor.days >= Swift.max(3, days / 2) else { return nil }
        return (last.trend - anchor.trend) / anchor.days * 7
    }

    // MARK: Series helpers

    /// A log.health_metrics series, sorted, finite values only.
    public static func metric(_ d: Dashboard, _ id: String) -> [DayValue] {
        (d.healthMetrics[id] ?? []).filter { $0.value.isFinite }.map { DayValue(key: $0.day, value: $0.value) }.sorted { $0.key < $1.key }
    }

    public static func median(_ values: [Double]) -> Double? {
        let v = values.filter(\.isFinite).sorted()
        guard !v.isEmpty else { return nil }
        let m = v.count / 2
        return v.count % 2 == 1 ? v[m] : (v[m - 1] + v[m]) / 2
    }

    public static func mean(_ values: [Double]) -> Double? {
        let v = values.filter(\.isFinite)
        return v.isEmpty ? nil : v.reduce(0, +) / Double(v.count)
    }

    // MARK: Food

    /// The meals of one food day (a late snack before the person's day start counts for the day before).
    public static func meals(on key: String, _ d: Dashboard) -> [Meal] {
        d.meals.filter { $0.eatenDate.map(LogTime.foodDayKey) == key }
    }

    /// The day's totals: the daily_totals row, else summed from that day's meals.
    public static func totals(on key: String, _ d: Dashboard) -> DailyTotal? {
        if let row = d.dailyTotals.first(where: { $0.date == key }) { return row }
        let m = meals(on: key, d)
        guard !m.isEmpty else { return nil }
        func sum(_ f: KeyPath<Meal, Double?>) -> Double { m.reduce(0) { $0 + ($1[keyPath: f] ?? 0) } }
        var t = DailyTotal(date: key)
        t.calories = sum(\.calories); t.proteinG = sum(\.proteinG); t.carbsG = sum(\.carbsG)
        t.fatG = sum(\.fatG)
        t.fiberG = FiberIntake(items: m.map(\.fiberG)).grams
        t.mealCount = Double(m.count)
        return t
    }

    /// Calorie and protein targets: the active log.goals rows (set with goal_set).
    public static func targets(_ d: Dashboard) -> (calories: Double?, protein: Double?) {
        func goal(_ kinds: [String]) -> Double? {
            d.goals.first { kinds.contains(($0.kind ?? "").lowercased()) && ($0.status ?? "active").lowercased() == "active" && $0.target != nil }?.target
        }
        return (goal(["calories", "calorie", "kcal"]), goal(["protein", "protein_g"]))
    }
}

extension DailyTotal {
    public init(date: String) { self.date = date }
}
