import Foundation


/// One shot for the level model: a time, an amount and a compound.
public struct Shot: Hashable, Sendable {
    public var at: Date
    public var mg: Double
    public var compound: String?
    public init(at: Date, mg: Double, compound: String?) {
        self.at = at; self.mg = mg; self.compound = compound
    }
}

/// A modeled level at a time.
public struct LevelSample: Hashable, Sendable, Identifiable {
    public var id: Int
    public var t: Date
    public var v: Double
}

public struct LevelPoints: Sendable {
    /// From the logged doses only.
    public var logged: [LevelSample]
    /// With the next planned shot added (same times).
    public var withNext: [LevelSample]
    public var start: Date
    public var end: Date
    /// The shots still to come that `withNext` adds (see Analytics.projectedShots).
    public var projected: [Shot] = []
    /// The first of them: when the next shot is due.
    public var next: Date? { projected.first?.at }
}

public struct SiteRotation: Sendable {
    /// The last dose that had a site (not skipped).
    public var last: Dose?
    public var lastSite: String?
    /// The suggested next site.
    public var next: String?
    /// When each site was last used.
    public var lastUsed: [String: Date]
}

public struct TitrationStep: Sendable, Identifiable {
    public var id: Int
    public var dose: Dose
    /// nil when skipped.
    public var mg: Double?
    /// The first step, or a change of compound, amount or skipped.
    public var changed: Bool
}

public struct PlanWeek: Identifiable, Sendable {
    public var rows: [DosePlanRow]
    public var id: String { rows.first?.plannedOn ?? "" }
    public var label: String {
        if let week = rows.first?.week { return "Week " + DosePlanRow.amount(week) }
        return "Week of " + LogTime.shortDate(key: LogTime.monday(id))
    }
    public var mg: Double { rows.reduce(0) { $0 + ($1.doseMg ?? 0) } }
    public var units: Double? {
        let values = rows.compactMap(\.units)
        return values.count == rows.count ? values.reduce(0, +) : nil
    }
}

extension DosePlanRow {
    public static func amount(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        return NSDecimalNumber(string: String(value)).stringValue
    }

    public var when: String {
        guard let start = slotStart else { return LogTime.weekdayDate(LogTime.noon(plannedOn)) }
        let end = slotEnd.map { "–" + LogTime.time($0) } ?? ""
        return "\(LogTime.weekdayDate(start)) · \(LogTime.time(start))\(end) \(LogTime.zoneName)"
    }
}

public struct VialItem: Sendable {
    public var vial: Vial
    public var weeks: Double?
    public var until: Date?
}

public struct VialRunway: Sendable {
    public var ready: Bool
    public var summary: String
    public var items: [VialItem]
    public var soonest: VialItem?
}

public struct CompoundRunway: Sendable {
    public var ready: Bool
    public var items: [VialItem]
    public var mg: Double?
    public var units: Double?
    public var weeks: Double?
    public var weeklyMg: Double?
    public var weeklyUnits: Double?
}

extension Analytics {

    // MARK: Level model

    /// Modeled mg in the body at `at` from these shots.
    public static func remaining(at: Date, shots: [Shot], protocols: [ProtocolRow]) -> Double {
        shots.reduce(0) { $0 + $1.remaining(at: at, halfLifeDays: halfLifeDays($1.compound, protocols: protocols)) }
    }

    /// Doses that count (not skipped, with a time and mg), in payload order.
    public static func realShots(_ doses: [Dose]) -> [Shot] {
        doses.compactMap { (d: Dose) -> Shot? in
            guard d.skipped != true, let t = d.takenDate, let mg = d.doseMg else { return nil }
            return Shot(at: t, mg: mg, compound: d.compound)
        }
    }

    /// Only a recorded future slot contributes a projected shot. A missing clock or an
    /// unresolved entry in the past is not evidence of an injection at the current time.
    public static func projectedShots(_ d: Dashboard, now: Date = Date(), until horizon: Date) -> [Shot] {
        openPlan(d).compactMap { row in
            guard Dose.isGLP1(row.compound), let at = row.slotStart, at >= now, at < horizon,
                  let mg = row.doseMg, mg > 0 else { return nil }
            return Shot(at: at, mg: mg, compound: row.compound)
        }
    }

    /// The level every `stepHours`, from the first dose through two weeks after today or the last
    /// dose, plus each shot's instant (and a minute before) so peaks are sharp. nil with no doses.
    /// The end is that near date: a missing switch is not the far future, which sampled millions of
    /// points on the main thread.
    public static func levelPoints(_ d: Dashboard, stepHours: Double = 6, now: Date = Date()) -> LevelPoints? {
        let real = realShots(d.doses)
        guard let first = real.first else { return nil }
        let start = first.at
        let lastAt = real.last?.at ?? start
        let end = max(now, lastAt).addingTimeInterval(14 * 86400)
        let projected = projectedShots(d, now: now, until: end)
        let planned = real + projected
        let step = stepHours * 3600
        var times = Set<Double>()
        var t = start.timeIntervalSince1970
        while t <= end.timeIntervalSince1970 { times.insert(t); t += step }
        for s in planned {
            let st = s.at.timeIntervalSince1970
            if st > start.timeIntervalSince1970 && st <= end.timeIntervalSince1970 {
                times.insert(st - 60)
                times.insert(st)
            }
        }
        let sorted = times.sorted()
        var logged: [LevelSample] = []
        var withNext: [LevelSample] = []
        logged.reserveCapacity(sorted.count)
        withNext.reserveCapacity(sorted.count)
        for (i, ts) in sorted.enumerated() {
            let at = Date(timeIntervalSince1970: ts)
            logged.append(LevelSample(id: i, t: at, v: remaining(at: at, shots: real, protocols: d.protocols)))
            withNext.append(LevelSample(id: i, t: at, v: remaining(at: at, shots: planned, protocols: d.protocols)))
        }
        return LevelPoints(logged: logged, withNext: withNext, start: start, end: end, projected: projected)
    }

    // MARK: Sites

    /// Taken and explicitly skipped entries on the profile's calendar day, newest first.
    public static func dosesToday(_ d: Dashboard, now: Date) -> [Dose] {
        let today = LogTime.dayKey(now)
        return (d.doses + d.peptideDoses).filter { dose in
            guard let at = dose.takenDate, at <= now, LogTime.dayKey(at) == today else { return false }
            return dose.counts || dose.skipped == true
        }.sorted { ($0.takenDate ?? .distantPast) > ($1.takenDate ?? .distantPast) }
    }

    public static func siteRotation(_ d: Dashboard) -> SiteRotation {
        var lastUsed: [String: Date] = [:]
        var last: Dose?
        var lastSite: String?
        for dose in d.doses where dose.skipped != true {
            let key = siteKey(dose)
            guard Sites.all.contains(key), let at = dose.takenDate else { continue }
            lastUsed[key] = max(lastUsed[key] ?? .distantPast, at)
            if at > (last?.takenDate ?? .distantPast) {
                last = dose
                lastSite = key
            }
        }
        let next: String?
        if let lastSite, let index = Sites.all.firstIndex(of: lastSite) {
            next = Sites.all[(index + 1) % Sites.all.count]
        } else {
            next = d.protocols.first { $0.status == "active" && Dose.isGLP1($0.compound) &&
                Sites.all.contains($0.nextSite ?? "") }?.nextSite ?? Sites.all.first
        }
        return SiteRotation(last: last, lastSite: lastSite, next: next, lastUsed: lastUsed)
    }

    public static func nextSite(_ d: Dashboard, compound: String) -> String? {
        Dose.isGLP1(compound) ? siteRotation(d).next : nextBellySite(d, compound: compound)
    }

    static func siteKey(_ dose: Dose) -> String {
        var key = (dose.site ?? "").trimmingCharacters(in: .whitespaces)
        if key.isEmpty, let notes = dose.notes,
           let r = notes.range(of: #"site\s+([^;]+)"#, options: [.regularExpression, .caseInsensitive]) {
            let match = String(notes[r])
            key = match.replacingOccurrences(of: #"^site\s+"#, with: "", options: [.regularExpression, .caseInsensitive])
                .trimmingCharacters(in: .whitespaces)
        }
        return key
    }

    public static func siteLabel(_ dose: Dose) -> String {
        let key = siteKey(dose)
        if key.isEmpty { return "—" }
        return Sites.labels[key] ?? key
    }

    // MARK: Titration and plan

    public static func titrationHistory(_ doses: [Dose]) -> [TitrationStep] {
        let list = doses.filter { $0.takenDate != nil }.sorted { $0.takenDate! < $1.takenDate! }
        var steps: [TitrationStep] = []
        var prev: (compound: String?, mg: Double?, skipped: Bool)?
        for (i, d) in list.enumerated() {
            let skipped = d.skipped == true
            let mg: Double? = skipped ? nil : d.doseMg
            var changed = true
            if let p = prev {
                changed = p.compound != d.compound || p.mg != mg || p.skipped != skipped
            }
            steps.append(TitrationStep(id: i, dose: d, mg: mg, changed: changed))
            prev = (d.compound, mg, skipped)
        }
        return steps
    }

    /// Only the doses where the strength or compound changed: the first dose, then 2 → 3 mg and so
    /// on. Skipped doses and repeats at the same strength are left to Dosing history.
    public static func strengthChanges(_ doses: [Dose]) -> [TitrationStep] {
        var kept: [TitrationStep] = []
        var last: (compound: String?, mg: Double)?
        for step in titrationHistory(doses) {
            guard step.dose.skipped != true, let mg = step.mg else { continue }
            let compound = step.dose.compound?.lowercased()
            if let last, last.compound == compound, last.mg == mg { continue }
            kept.append(step)
            last = (compound, mg)
        }
        return kept
    }

    /// Plans grouped by compound. Plans with a dose today or later come first (soonest first);
    /// plans whose last planned day is already past come back separately as `ended`, newest first.
    public static func planGroups(_ rows: [DosePlanRow], today: String) -> (active: [[DosePlanRow]], ended: [[DosePlanRow]]) {
        var order: [String] = []
        var byCompound: [String: [DosePlanRow]] = [:]
        for row in rows.sorted(by: { $0.plannedOn < $1.plannedOn }) {
            let key = row.compound?.lowercased() ?? ""
            if byCompound[key] == nil { order.append(key) }
            byCompound[key, default: []].append(row)
        }
        let plans = order.compactMap { byCompound[$0] }
        func nextDay(_ plan: [DosePlanRow]) -> String { plan.first { $0.plannedOn >= today }?.plannedOn ?? "" }
        let active = plans.filter { ($0.last?.plannedOn ?? "") >= today }.sorted { nextDay($0) < nextDay($1) }
        let ended = plans.filter { ($0.last?.plannedOn ?? "") < today }
            .sorted { ($0.last?.plannedOn ?? "") > ($1.last?.plannedOn ?? "") }
        return (active, ended)
    }

    public static func planRows(_ d: Dashboard) -> [DosePlanRow] {
        d.dosePlan.filter { !$0.plannedOn.isEmpty && $0.doseMg != nil }.sorted { $0.plannedOn < $1.plannedOn }
    }

    /// Week numbers in the plan include exceptional first weeks that cross calendar boundaries.
    public static func planWeeks(_ rows: [DosePlanRow]) -> [PlanWeek] {
        let groups = Dictionary(grouping: rows) { row in
            row.week.map { "week-\($0)" } ?? LogTime.monday(row.plannedOn)
        }
        return groups.values.map { PlanWeek(rows: $0.sorted { $0.plannedOn < $1.plannedOn }) }
            .sorted { $0.id < $1.id }
    }

    public static func recordedMg(_ d: Dashboard, compound: String, since startDay: String, now: Date) -> Double {
        (d.doses + d.peptideDoses).reduce(0) { sum, dose in
            guard dose.counts, compoundKey(dose.compound) == compoundKey(compound),
                  let at = dose.takenDate, at >= LogTime.startOfDay(startDay), at <= now else { return sum }
            return sum + (dose.doseMg ?? 0)
        }
    }

    private static func rateWeek(_ d: Dashboard, for compound: String?, now: Date) -> PlanWeek? {
        let weeks = planWeeks(planRows(d).filter { compoundKey($0.compound) == compoundKey(compound) })
        let today = LogTime.today(now)
        guard let last = weeks.last, let end = last.rows.last, today <= end.plannedOn else { return nil }
        return weeks.last(where: { $0.id <= today }) ?? weeks.first
    }

    // MARK: Switch

    public static func protocolRow(_ d: Dashboard, _ compound: String) -> ProtocolRow? {
        let target = compound.lowercased()
        return d.protocols.first { ($0.compound ?? "").lowercased() == target }
    }

    public static func firstRetaDose(_ d: Dashboard) -> Dose? {
        d.doses.filter { $0.skipped != true && $0.takenDate != nil && ($0.compound ?? "").lowercased() == "retatrutide" }
            .min { $0.takenDate! < $1.takenDate! }
    }

    // MARK: Vials

    private static func inventoryRate(_ d: Dashboard, compound: String?, now: Date) -> (mg: Double?, units: Double?) {
        if let week = rateWeek(d, for: compound, now: now) { return (week.mg, week.units) }
        let active = d.protocols.first { $0.status == "active" && compoundKey($0.compound) == compoundKey(compound) }
        return (active?.typicalDoseMg, active?.units)
    }

    public static func vialRunway(_ d: Dashboard, now: Date = Date()) -> VialRunway {
        let today = LogTime.today(now)
        let activeVials = d.vials.filter { vial in
            guard let expiry = vial.expiredOn, expiry.count >= 10 else { return true }
            return String(expiry.prefix(10)) >= today
        }
        guard !activeVials.isEmpty else {
            return VialRunway(ready: false, summary: "Add a vial to see inventory and supply runway.", items: [], soonest: nil)
        }
        let items: [VialItem] = activeVials.map { (v: Vial) -> VialItem in
            let (weeklyMg, weeklyUnits) = inventoryRate(d, compound: v.compound, now: now)
            var weeks: Double?
            if let w = weeklyMg, w > 0, let rem = v.remainingMg { weeks = rem / w }
            else if let w = weeklyUnits, w > 0, let rem = v.remainingUnits { weeks = rem / w }
            let until = weeks.map { now.addingTimeInterval($0 * 7 * 86400) }
            return VialItem(vial: v, weeks: weeks, until: until)
        }
        let soonest = items.filter { $0.until != nil }.min { $0.until! < $1.until! }
        return VialRunway(ready: true, summary: "", items: items, soonest: soonest)
    }

    public static func compoundRunway(_ d: Dashboard, _ compound: String, now: Date = Date()) -> CompoundRunway {
        let r = vialRunway(d, now: now)
        let none = CompoundRunway(ready: false, items: [], mg: nil, units: nil, weeks: nil, weeklyMg: nil, weeklyUnits: nil)
        guard r.ready else { return none }
        let items = r.items.filter { compoundKey($0.vial.compound) == compoundKey(compound) }
        guard !items.isEmpty else { return none }
        let (weeklyMg, weeklyUnits) = inventoryRate(d, compound: compound, now: now)
        var mg = 0.0, units = 0.0
        var hasMg = false, hasUnits = false
        for i in items {
            if let m = i.vial.remainingMg ?? i.vial.totalMg { mg += m; hasMg = true }
            if let u = i.vial.remainingUnits ?? i.vial.totalUnits { units += u; hasUnits = true }
        }
        var weeks: Double?
        if let w = weeklyMg, w > 0, hasMg { weeks = mg / w }
        else if let w = weeklyUnits, w > 0, hasUnits { weeks = units / w }
        return CompoundRunway(ready: true, items: items, mg: hasMg ? mg : nil, units: hasUnits ? units : nil,
                              weeks: weeks, weeklyMg: weeklyMg, weeklyUnits: weeklyUnits)
    }
}

/// Units, mg and a vial's strength. Units are U-100, so 100 units is 1 mL.
public enum DoseStrength {
    /// The mg in a drawn volume of units.
    public static func mg(units: Double, concentrationMgPerMl c: Double?) -> Double? {
        guard let c, c > 0 else { return nil }
        return units / 100 * c
    }

    /// The units to draw for a dose in mg.
    public static func units(mg: Double, concentrationMgPerMl c: Double?) -> Double? {
        guard let c, c > 0 else { return nil }
        return mg / c * 100
    }
}
