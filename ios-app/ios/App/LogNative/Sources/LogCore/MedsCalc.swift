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

public struct PlanStep: Hashable, Sendable {
    public var compound: String?
    public var doseMg: Double
    public var units: Double?
    public var from: String
    public var to: String
    public var weeks: Int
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
        var total = 0.0
        for s in shots where at >= s.at {
            let days = at.timeIntervalSince(s.at) / 86400
            total += s.mg * pow(0.5, days / halfLifeDays(s.compound, protocols: protocols))
        }
        return total
    }

    /// Doses that count (not skipped, with a time and mg), in payload order.
    public static func realShots(_ doses: [Dose]) -> [Shot] {
        doses.compactMap { (d: Dose) -> Shot? in
            guard d.skipped != true, let t = d.takenDate, let mg = d.doseMg else { return nil }
            return Shot(at: t, mg: mg, compound: d.compound)
        }
    }

    /// The old rule: one shot seven days after the last, ignoring the dose plan. The chart now uses
    /// `projectedShots`; this is kept for callers that only have doses.
    public static func plannedShots(_ doses: [Dose], protocols: [ProtocolRow]) -> (list: [Shot], next: Date?, withNext: [Shot]) {
        let list = realShots(doses)
        guard let last = list.last else { return (list, nil, list) }
        let next = last.at.addingTimeInterval(7 * 86400)
        if let switchAt = LogTime.switchStart, next >= switchAt { return (list, nil, list) }
        let active = protocols.first { $0.status == "active" }
        var plannedMg = last.mg
        if let a = active?.typicalDoseMg, a != 0 { plannedMg = a }
        if plannedMg == 0 { plannedMg = 3 }
        let planned = Shot(at: next, mg: plannedMg, compound: last.compound ?? "tirzepatide")
        return (list, next, list + [planned])
    }

    /// Minutes after local midnight at which shots are usually taken: the median of the last four.
    static func usualShotMinutes(_ real: [Shot]) -> Int {
        let recent = real.suffix(4).map { s -> Int in
            let c = LogTime.calendar.dateComponents([.hour, .minute], from: s.at)
            return (c.hour ?? 12) * 60 + (c.minute ?? 0)
        }.sorted()
        guard !recent.isEmpty else { return 12 * 60 }
        return recent[recent.count / 2]
    }

    /// The usual gap between shots in days: the median of the last four gaps. Weekly shots drift by
    /// a day or two; a gap outside 3...10 days is a break, not a rhythm, so it falls back to 7.
    static func usualGapDays(_ real: [Shot]) -> Double {
        let recent = Array(real.suffix(5))
        guard recent.count >= 2 else { return 7 }
        let gaps = zip(recent, recent.dropFirst())
            .map { pair in pair.1.at.timeIntervalSince(pair.0.at) / 86400 }
            .sorted()
        let median = gaps[gaps.count / 2]
        return (3...10).contains(median) ? median : 7
    }

    /// The shots still to come, for the dashed line and "by next dose". With a dose plan: each open
    /// plan row, on its planned day at the time of day you usually take a shot, with the plan's mg
    /// and compound. A row already past (a missed shot) is due now, so it starts at `now`; at most
    /// one does, and none more than 10 days old. Without a plan: one usual gap after the last shot,
    /// repeated, and not on or past the planned switch. Nothing at or after `horizon`.
    public static func projectedShots(_ d: Dashboard, now: Date = Date(), until horizon: Date) -> [Shot] {
        let real = realShots(d.doses)
        guard let last = real.last else { return [] }
        let minutes = usualShotMinutes(real)
        var out: [Shot] = []
        var dueNowUsed = false
        for row in openPlan(d) where Dose.isGLP1(row.compound) {
            guard let mg = row.doseMg, mg > 0 else { continue }
            let day = LogTime.noon(row.plannedOn)
            let planned = LogTime.calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: day) ?? day
            var at = planned
            if planned < now {
                if dueNowUsed || now.timeIntervalSince(planned) > 10 * 86400 { continue }
                dueNowUsed = true
                at = now
            }
            guard at < horizon else { continue }
            out.append(Shot(at: at, mg: mg, compound: row.compound ?? last.compound))
        }
        if !out.isEmpty { return out }

        let gap = usualGapDays(real) * 86400
        var mg = last.mg
        if let typical = d.protocols.first(where: { $0.status == "active" })?.typicalDoseMg, typical != 0 { mg = typical }
        if mg == 0 { mg = 3 }
        var at = max(last.at.addingTimeInterval(gap), now)
        while at < horizon, out.count < 8 {
            if let switchAt = LogTime.switchStart, at >= switchAt { break }
            out.append(Shot(at: at, mg: mg, compound: last.compound ?? "tirzepatide"))
            at = at.addingTimeInterval(gap)
        }
        return out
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

    public static func siteRotation(_ d: Dashboard) -> SiteRotation {
        let doses = d.doses.filter { $0.skipped != true && !($0.site ?? "").isEmpty }
            .sorted { ($0.takenDate ?? .distantPast) < ($1.takenDate ?? .distantPast) }
        let last = doses.last
        let lastSite = last?.site
        var next = d.protocols.first(where: { $0.status == "active" })?.nextSite
        if next?.isEmpty ?? true { next = nil }
        if next == nil, let ls = lastSite, let i = Sites.all.firstIndex(of: ls) {
            next = Sites.all[(i + 1) % Sites.all.count]
        }
        var lastUsed: [String: Date] = [:]
        for dose in doses {
            if let s = dose.site, let t = dose.takenDate { lastUsed[s] = t }
        }
        return SiteRotation(last: last, lastSite: lastSite, next: next, lastUsed: lastUsed)
    }

    public static func siteLabel(_ dose: Dose) -> String {
        var key = (dose.site ?? "").trimmingCharacters(in: .whitespaces)
        if key.isEmpty, let notes = dose.notes,
           let r = notes.range(of: #"site\s+([^;]+)"#, options: [.regularExpression, .caseInsensitive]) {
            let match = String(notes[r])
            key = match.replacingOccurrences(of: #"^site\s+"#, with: "", options: [.regularExpression, .caseInsensitive])
                .trimmingCharacters(in: .whitespaces)
        }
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

    public static func planRows(_ d: Dashboard) -> [DosePlanRow] {
        d.dosePlan.filter { !$0.plannedOn.isEmpty && $0.doseMg != nil }.sorted { $0.plannedOn < $1.plannedOn }
    }

    public static func planSteps(_ rows: [DosePlanRow]) -> [PlanStep] {
        var steps: [PlanStep] = []
        for r in rows {
            guard let mg = r.doseMg else { continue }
            if var last = steps.last, last.compound == r.compound, last.doseMg == mg {
                last.to = r.plannedOn
                last.weeks += 1
                steps[steps.count - 1] = last
            } else {
                steps.append(PlanStep(compound: r.compound, doseMg: mg, units: r.units, from: r.plannedOn, to: r.plannedOn, weeks: 1))
            }
        }
        return steps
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

    public static func vialRunway(_ d: Dashboard, now: Date = Date()) -> VialRunway {
        let today = LogTime.today(now)
        let activeVials = d.vials.filter { v in
            if let exp = v.expiredOn, exp.count >= 10, String(exp.prefix(10)) < today { return false }
            return true
        }
        guard !activeVials.isEmpty else {
            return VialRunway(ready: false, summary: "Add a vial to see inventory and supply runway.", items: [], soonest: nil)
        }
        let items: [VialItem] = activeVials.map { (v: Vial) -> VialItem in
            let vComp = (v.compound ?? "").lowercased()
            let proto = d.protocols.first { ($0.compound ?? "").lowercased() == vComp && $0.status == "active" }
            let weeklyMg = proto?.typicalDoseMg
            let weeklyUnits = proto?.units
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
        let target = compound.lowercased()
        let items = r.items.filter { ($0.vial.compound ?? "").lowercased() == target }
        guard !items.isEmpty else { return none }
        let proto = d.protocols.first { ($0.compound ?? "").lowercased() == target && $0.status == "active" }
            ?? protocolRow(d, target)
        let weeklyMg = proto?.typicalDoseMg
        let weeklyUnits = proto?.units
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
