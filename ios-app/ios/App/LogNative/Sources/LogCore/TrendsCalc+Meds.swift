import Foundation

// MARK: - Medication

extension Analytics.Trends {
    /// The modeled level as a share of the steady peak, fast enough to ask for every hour.
    public struct LevelModel: Sendable {
        let doses: [(at: Date, mg: Double, comp: String, halfLife: Double)]

        public init(_ d: Dashboard) {
            doses = d.doses.filter(\.counts).compactMap { x -> (at: Date, mg: Double, comp: String, halfLife: Double)? in
                guard let at = x.takenDate, let mg = x.doseMg else { return nil }
                let comp = (x.compound ?? "").lowercased()
                return (at, mg, comp, Analytics.halfLifeDays(comp, protocols: d.protocols))
            }.sorted { $0.at < $1.at }
        }

        public var isEmpty: Bool { doses.isEmpty }

        public func share(at t: Date) -> Double? {
            guard let lastIndex = doses.lastIndex(where: { $0.at <= t }) else { return nil }
            let last = doses[lastIndex]
            let peak = last.mg / (1 - pow(0.5, 7 / last.halfLife))
            guard peak > 0 else { return nil }
            var total = 0.0
            for i in 0...lastIndex where doses[i].comp == last.comp {
                let days = t.timeIntervalSince(doses[i].at) / 86400
                total += doses[i].mg * pow(0.5, days / doses[i].halfLife)
            }
            return total / peak
        }
    }

    public struct LevelBin: Hashable, Sendable {
        public var label: String
        public var sub: String
        public var lo: Double
        public var hi: Double
    }

    public static let levelBins = [
        LevelBin(label: "Low", sub: "under 55%", lo: 0, hi: 0.55),
        LevelBin(label: "Middle", sub: "55–75%", lo: 0.55, hi: 0.75),
        LevelBin(label: "High", sub: "75% and up", lo: 0.75, hi: .infinity),
    ]

    public static func binOf(_ share: Double) -> Int {
        levelBins.firstIndex { share >= $0.lo && share < $0.hi } ?? 0
    }

    public struct BinStat: Hashable, Sendable {
        public var n: Int
        public var avg: Double?
        public var perDay: Double?
        public var days: Double
    }

    public struct Appetite: Hashable, Sendable {
        public var noise: [BinStat]
        public var thoughts: [BinStat]
        public var trackedDays: Double
        public var nowShare: Double?
        public var lead: String
        public var noiseCount: Int
        public var halfLives: String
    }

    /// appetiteByLevel: food noise and food thoughts by modeled level band. nil hides the card.
    public static func appetite(_ d: Dashboard, now: Date) -> Appetite? {
        let level = LevelModel(d)
        guard !level.isEmpty else { return nil }
        var noise: [[Double]] = levelBins.map { _ in [] }
        for c in d.checkins {
            guard let v = c.foodNoise, !c.day.isEmpty else { continue }
            // Rated in the evening check-in: 8 PM that day (the payload has no check-in time).
            let at = LogTime.noon(c.day).addingTimeInterval(8 * 3600)
            guard let share = level.share(at: at) else { continue }
            noise[binOf(share)].append(v)
        }
        var thoughts = [Int](repeating: 0, count: levelBins.count)
        var hours = [Double](repeating: 0, count: levelBins.count)
        let times = d.foodThoughts.compactMap { $0.thoughtDate }.sorted()
        var trackedDays = 0.0
        if let firstTime = times.first {
            let from = LogTime.noon(LogTime.dayKey(firstTime)).addingTimeInterval(-12 * 3600)
            trackedDays = now.timeIntervalSince(from) / 86400
            var t = from
            while t < now {
                if let share = level.share(at: t) { hours[binOf(share)] += 1 }
                t = t.addingTimeInterval(3600)
            }
            for at in times { if let share = level.share(at: at) { thoughts[binOf(share)] += 1 } }
        }
        let noiseStats = noise.map { BinStat(n: $0.count, avg: Analytics.mean($0), perDay: nil, days: 0) }
        let thoughtStats = (0..<levelBins.count).map { i in
            BinStat(n: thoughts[i], avg: nil, perDay: hours[i] >= 12 ? Double(thoughts[i]) / (hours[i] / 24) : nil, days: hours[i] / 24)
        }
        let noiseN = noiseStats.reduce(0) { $0 + $1.n }
        let lo = noiseStats[0]
        let hi = noiseStats[2]
        let lead: String
        if lo.n >= 3, hi.n >= 3, let a = lo.avg, let b = hi.avg {
            let gap = a - b
            lead = abs(gap) < 0.5
                ? "Food noise is about the same at low and high levels so far."
                : "Food noise runs \(num(abs(gap), 1)) points \(gap > 0 ? "lower" : "higher") when the level is high than when it's low."
        } else if noiseN < 5 {
            lead = "Needs at least 5 check-ins with food noise to compare (\(noiseN) so far)."
        } else {
            lead = "Needs 3 check-ins at both low and high levels to compare."
        }
        return Appetite(noise: noiseStats, thoughts: thoughtStats, trackedDays: trackedDays, nowShare: level.share(at: now),
                        lead: lead, noiseCount: noiseN, halfLives: halfLifeNote(d))
    }

    /// Half-lives of the compounds on this log, read from the protocol when it has one.
    static func halfLifeNote(_ d: Dashboard) -> String {
        let names = Analytics.compoundsInPlay(d)
        guard let first = names.first else { return "its half-life" }
        func days(_ c: String) -> String {
            let v = Analytics.halfLifeDays(c, protocols: d.protocols)
            return v.rounded() == v ? num(v, 0) : num(v, 1)
        }
        var parts = ["\(days(first)) days for \(first)"]
        for c in names.dropFirst() { parts.append("\(days(c)) for \(c)") }
        return "half-life " + parts.joined(separator: ", ")
    }

    public struct WeekRow: Hashable, Sendable, Identifiable {
        public var id: String
        public var label: String
        public var averages: [Double?]
        public var counts: [Int]
    }

    /// Sorted shot days (not skipped), for "days since the shot".
    static func shotDays(_ d: Dashboard) -> [String] {
        Array(Set(d.doses.filter { $0.skipped != true }.compactMap { $0.takenDate.map(LogTime.dayKey) })).sorted()
    }

    /// shotDayIndex: 0 on a shot day, up to 6 after; nil otherwise.
    static func shotDayIndex(_ shots: [String], _ key: String) -> Int? {
        guard let best = shots.last(where: { $0 <= key }) else { return nil }
        let n = LogTime.dayDiff(key, best)
        return (0...6).contains(n) ? n : nil
    }

    /// nil hides the card (no real doses); rows with no data at all mean the empty note.
    public static func shotWeek(_ d: Dashboard, now: Date) -> [WeekRow]? {
        guard d.doses.contains(where: { $0.skipped != true }) else { return nil }
        let shots = shotDays(d)
        var sums: [String: [Double]] = [:]
        var ns: [String: [Int]] = [:]
        let ids = ["noise", "thoughts", "effects", "energy"]
        for id in ids { sums[id] = [Double](repeating: 0, count: 7); ns[id] = [Int](repeating: 0, count: 7) }
        func add(_ row: String, _ key: String, _ v: Double?) {
            guard let v, v.isFinite, let i = shotDayIndex(shots, key) else { return }
            sums[row]![i] += v
            ns[row]![i] += 1
        }
        for c in d.checkins {
            add("noise", c.day, c.foodNoise)
            add("energy", c.day, c.energy)
        }
        var thoughtDays: [String: Double] = [:]
        for t in d.foodThoughts { if let at = t.thoughtDate { thoughtDays[LogTime.dayKey(at), default: 0] += 1 } }
        if let first = thoughtDays.keys.min() {
            for k in dayRange(first, LogTime.today(now)) { add("thoughts", k, thoughtDays[k] ?? 0) }
        }
        var effects: [String: Double] = [:]
        for e in d.sideEffects {
            guard let v = e.severity, let k = e.recordedOn else { continue }
            effects[k] = max(effects[k] ?? 0, v)
        }
        for (k, v) in effects { add("effects", k, v) }
        let labels = ["noise": "Food noise", "thoughts": "Food thoughts", "effects": "Side effects", "energy": "Energy"]
        return ids.map { id in
            let sum = sums[id]!
            let n = ns[id]!
            return WeekRow(id: id, label: labels[id]!, averages: (0..<7).map { n[$0] > 0 ? sum[$0] / Double(n[$0]) : nil }, counts: n)
        }
    }

    public struct WindowStats: Hashable, Sendable {
        public var delta: Double?
        public var noise: Double?
        public var energy: Double?
        public var effectAvg: Double?
        public var rhr: Double?
        public var hrv: Double?
        public var burn: Double?
        public var sleep: Double?
    }

    static func windowStats(_ d: Dashboard, from: String, to: String, now: Date) -> WindowStats {
        func inWin(_ k: String?) -> Bool { guard let k else { return false }; return k >= from && k <= to }
        let weights = Analytics.smoothWeights(d).filter { inWin($0.day) }
        var delta: Double?
        if let a = weights.first?.lb, let b = weights.last?.lb { delta = b - a }
        let checkins = d.checkins.filter { inWin($0.day) }
        let effects = d.sideEffects.filter { inWin($0.recordedOn) }
        let health = d.dailyHealth.filter { inWin($0.day) }
        let burnDays = completeBurnDays(d, from: from, to: to, now: now)
        let sleep = dayRange(from, to).compactMap { Analytics.sleepHours(d, on: $0) }
        return WindowStats(
            delta: delta,
            noise: Analytics.mean(checkins.compactMap { $0.foodNoise }),
            energy: Analytics.mean(checkins.compactMap { $0.energy }),
            effectAvg: Analytics.mean(effects.compactMap { $0.severity }),
            rhr: Analytics.mean(health.compactMap { $0.restingHr }),
            hrv: Analytics.mean(health.compactMap { $0.hrvMs }),
            burn: burnDays.count >= 3 ? Analytics.median(burnDays.map(\.value)) : nil,
            sleep: Analytics.mean(sleep))
    }

    public struct RetaVsTirz: Hashable, Sendable {
        public var lead: String
        public var tirz: WindowStats
        public var reta: WindowStats?
    }

    public static func retaVsTirz(_ d: Dashboard, now: Date) -> RetaVsTirz? {
        let inPlay = Analytics.compoundsInPlay(d)
        guard LogTime.switchStart != nil || inPlay.contains("retatrutide") else { return nil }
        let journey = LogTime.journeyName.lowercased()
        let today = LogTime.today(now)
        let reta0 = Analytics.firstRetaDose(d)?.takenDate.map(LogTime.dayKey)
        let tirz1 = LogTime.shift(reta0 ?? today, -1)
        let tirz0 = LogTime.shift(tirz1, -27)
        let a = windowStats(d, from: tirz0, to: tirz1, now: now)
        var b: WindowStats?
        let lead: String
        if let reta0 {
            b = windowStats(d, from: reta0, to: LogTime.shift(reta0, 13), now: now)
            let retaDays = min(14, LogTime.dayDiff(today, reta0) + 1)
            lead = "Last 4 weeks on \(journey) (\(short(tirz0))–\(short(tirz1))) vs the first \(max(1, retaDays)) day\(s(retaDays)) on retatrutide."
        } else if let planned = Analytics.retaSwitchAt(d) {
            let column = LogTime.switchStart != nil ? LogTime.switchName.lowercased() : "retatrutide"
            lead = "Your \(journey) baseline for the last 4 full weeks (\(short(tirz0))–\(short(tirz1))). The \(column) column starts with your first dose (planned \(LogTime.weekdayDate(planned)))."
        } else {
            lead = "Your tirzepatide baseline for the last 4 full weeks (\(short(tirz0))–\(short(tirz1)))."
        }
        return RetaVsTirz(lead: lead, tirz: a, reta: b)
    }

    public struct Cycle: Hashable, Sendable {
        public var index: Int
        public var startAt: Date
        public var startMg: Double?
        public var startDay: String
        public var endDay: String
        public var open: Bool
    }

    /// cyclesFromDoses: each shot (not skipped) to the next one; the last is open.
    public static func cycles(_ d: Dashboard, now: Date) -> [Cycle] {
        let shots = d.doses.filter { $0.skipped != true && $0.takenDate != nil }.sorted { $0.takenDate! < $1.takenDate! }
        return shots.indices.map { i in
            let at = shots[i].takenDate!
            let next = i + 1 < shots.count ? shots[i + 1].takenDate : nil
            return Cycle(index: i + 1, startAt: at, startMg: shots[i].doseMg, startDay: LogTime.dayKey(at),
                         endDay: next.map(LogTime.dayKey) ?? LogTime.today(now), open: next == nil)
        }
    }

    public struct CycleRecap: Hashable, Sendable, Identifiable {
        public var cycle: Cycle
        public var delta: Double?
        public var ate: String?
        public var moved: String?
        public var feel: String?
        public var foodNoise: Double?
        public var steps: Double?
        public var vsPrevWeight: Double?
        public var id: Int { cycle.index }
    }

    static func mode(_ values: [String?]) -> String? {
        var counts: [String: Int] = [:]
        var order: [String] = []
        for v in values {
            guard let v, !v.isEmpty else { continue }
            if counts[v] == nil { order.append(v) }
            counts[v, default: 0] += 1
        }
        var best: String?
        for v in order where best == nil || counts[v]! > counts[best!]! { best = v }
        return best
    }

    /// cycleRecaps: weight change and how each cycle went.
    public static func cycleRecaps(_ d: Dashboard, now: Date) -> [CycleRecap] {
        let daily = Analytics.dailyWeight(Analytics.smoothWeights(d))
        func weightOn(_ day: String) -> WeightPoint? { daily.last { $0.day <= day } }
        var out: [CycleRecap] = []
        for c in cycles(d, now: now) {
            let checkins = d.checkins.filter { $0.day >= c.startDay && ($0.day < c.endDay || (c.open && $0.day == c.endDay)) }
            var delta: Double?
            if let w0 = weightOn(c.startDay), let w1 = weightOn(c.endDay) { delta = w1.lb - w0.lb }
            var rec = CycleRecap(cycle: c, delta: delta,
                                 ate: mode(checkins.map(\.ateVsUsual)), moved: mode(checkins.map(\.movedVsUsual)), feel: mode(checkins.map(\.doseFeel)),
                                 foodNoise: Analytics.mean(checkins.compactMap { $0.foodNoise }), steps: Analytics.mean(checkins.compactMap { $0.steps }),
                                 vsPrevWeight: nil)
            if let prev = out.last, let a = rec.delta, let b = prev.delta { rec.vsPrevWeight = a - b }
            out.append(rec)
        }
        return out
    }

    public struct WearOff: Hashable, Sendable {
        public var ready: Bool
        public var summary: String
        public var details: [String]
    }

    /// wearOff: fading tags or rising food noise late in completed cycles (days 5-7).
    public static func wearOff(_ d: Dashboard, now: Date) -> WearOff {
        let all = cycles(d, now: now)
        if all.count < 2 {
            return WearOff(ready: false, summary: "Needs 2 completed cycles with late-cycle check-ins for wear-off detection.", details: [])
        }
        var flagged = 0
        var considered = 0
        var details: [String] = []
        for c in all where !c.open {
            let checkins = d.checkins.filter { $0.day >= c.startDay && $0.day < c.endDay }
            let early = checkins.filter { LogTime.dayDiff($0.day, c.startDay) <= 3 }
            let late = checkins.filter { LogTime.dayDiff($0.day, c.startDay) >= 5 }
            let lateFeel = late.filter { $0.doseFeel == "fading" || $0.doseFeel == "not_feeling_it" }.count
            let earlyN = Analytics.mean(early.compactMap { $0.foodNoise })
            let lateN = Analytics.mean(late.compactMap { $0.foodNoise })
            if lateFeel == 0 && lateN == nil { continue }
            considered += 1
            var noiseRise = false
            if let a = earlyN, let b = lateN { noiseRise = b - a >= 2 }
            let fading = lateFeel > 0
            if noiseRise || fading {
                flagged += 1
                let text = (fading ? "fading tags" : "") + (fading && noiseRise ? " and " : "") + (noiseRise ? "late-cycle food noise rose" : "")
                details.append("Cycle \(c.index): \(text).")
            }
        }
        if considered == 0 {
            return WearOff(ready: false, summary: "Needs late-cycle food-noise or feel tags (days 5–7) to detect wear-off.", details: [])
        }
        return WearOff(ready: true, summary: "Wear-off pattern in \(flagged) of \(considered) completed cycle\(s(considered)).", details: details)
    }

    public struct FeelReport: Hashable, Sendable {
        public var ready: Bool
        public var summary: String
        public var count: Int
        public var mood: MeanN?
        public var energy: MeanN?
        public var foodNoise: MeanN?
        public var sleepQuality: MeanN?
    }

    /// feelReport: average scores once 7 days have them.
    public static func feelReport(_ d: Dashboard) -> FeelReport {
        let rows = d.checkins.filter { $0.mood != nil || $0.energy != nil || $0.foodNoise != nil || $0.sleepQuality != nil }
        if rows.count < 7 {
            let n = 7 - rows.count
            return FeelReport(ready: false, summary: "Needs \(n) more day\(s(n)) with mood, energy, food noise or sleep scores.", count: rows.count)
        }
        func avg(_ f: KeyPath<Checkin, Double?>) -> MeanN? {
            let v = rows.compactMap { $0[keyPath: f] }
            return Analytics.mean(v).map { MeanN(mean: $0, n: v.count) }
        }
        return FeelReport(ready: true, summary: "", count: rows.count, mood: avg(\.mood), energy: avg(\.energy),
                          foodNoise: avg(\.foodNoise), sleepQuality: avg(\.sleepQuality))
    }

    /// planDoseText: "Tirzepatide 3.0 mg (30 units)"
    public static func planDoseText(_ r: DosePlanRow) -> String {
        "\(capitalize(r.compound ?? "")) \(DosePlanRow.amount(r.doseMg)) mg\(r.units.map { " (\(DosePlanRow.amount($0)) units)" } ?? "")"
    }
}

