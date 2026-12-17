import Foundation

extension SleepStages {
    /// Awake time isn't part of the denominator. A measured zero is a valid sample.
    var asleepMinutes: Double? {
        guard let core, let deep, let rem, core >= 0, deep >= 0, rem >= 0 else { return nil }
        let minutes = core + deep + rem
        return minutes.isFinite && minutes > 0 ? minutes : nil
    }

    // Watch stages cannot describe a WHOOP duration. Allow only rounding of
    // the displayed tenth of an hour (3 minutes) plus whole-minute stages.
    func restorative(hours: Double?, source: String?) -> Double? {
        guard source == "Watch", let hours, let minutes = asleepMinutes, minutes > 30,
              abs(hours * 60 - minutes) <= 5, let deep, let rem else { return nil }
        return 100 * (deep + rem) / minutes
    }
}

/// Research-backed sleep analysis combining Apple Watch (Apple Health) and WHOOP metrics.
///
/// Grounded in:
/// - **AASM / CDC consensus (Watson et al., *Sleep* 2015):** 7–9 h adult sleep baseline, scaled
///   by recent cardiovascular strain / training load.
/// - **NSF Sleep Quality Guidelines (Ohayon et al., *Sleep Health* 2017):** ≥ 85% sleep efficiency
///   and ~35–45% combined restorative sleep (Deep ~15–20% + REM ~20–25%).
/// - **Sleep Regularity (Phillips et al., *Sci. Rep.* 2017; Windred et al., *Sleep* 2024):**
///   night-to-night stability predicts metabolic and weight-loss outcomes independently of duration.
/// - **Weight-Loss & Lean Mass (Nedeltcheva et al., *Ann. Intern. Med.* 2010):** sleeping < 6 h
///   during a calorie deficit shifts weight loss away from fat toward lean mass and spikes cravings.
public enum SleepCalc {

    public struct NightPoint: Hashable, Sendable, Identifiable {
        public var day: String
        public var hours: Double?
        public var needHours: Double
        public var efficiencyPct: Double?
        public var restorativePct: Double?
        public var source: String?
        public var id: String { day }
    }

    public struct Report: Hashable, Sendable {
        public var nightKey: String
        /// Composite 0–100 score (nil when no sleep data is available for this night).
        public var score: Int?
        public var band: String
        public var hours: Double?
        public var needHours: Double
        public var source: String?
        public var stages: SleepStages?
        /// (Deep + REM) / total stage time as a percentage (target 35–45%).
        public var restorativePct: Double?
        /// Asleep / time in bed as a percentage (clinical healthy target ≥ 85%).
        public var efficiencyPct: Double?
        /// 7-night duration regularity score 0–100 (higher = more consistent).
        public var consistencyScore: Int?
        /// Cumulative sleep deficit over the last 7 logged nights (hours). 0 when no night is
        /// logged; check `hasDebtData` before showing it, so no data doesn't read as "Low".
        public var debt7dHours: Double
        public var debtBand: String
        /// At least one night in the last 7 has sleep data.
        public var hasDebtData: Bool
        /// Actionable weight-loss / metabolic cue tied to recent sleep & hunger logs.
        public var metabolicCue: String
        public var metabolicIsWarning: Bool
        public var last7Nights: [NightPoint]
        public var readiness: Readiness.Day?
    }

    /// A single night for both Today and the report. Honor the selected sensor
    /// without computing the full seven-night score while swiping through Today.
    public static func resolvedSleep(_ d: Dashboard, on day: String) -> (hours: Double, source: String)? {
        let watch = d.dailyHealth.last(where: { $0.day == day })?.sleepHours
            ?? Analytics.sleepStages(d, on: day)?.asleepMinutes.map { $0 / 60 }
        let whoop = Analytics.metricValue(d, "whoop_sleep_hours", on: day)
        guard let result = LogPreferences.combine(watch: watch, whoop: whoop) else { return nil }
        return (result.value, result.source)
    }

    // Personal sleep need: 7.5 h AASM midpoint + up to +0.75 h strain bump on heavy output days.
    private static func needForDay(_ d: Dashboard, _ day: String) -> Double {
        let prev = LogTime.shift(day, -1)
        let strain = Analytics.metricValue(d, "whoop_strain", on: prev)
            ?? Analytics.metricValue(d, "whoop_strain", on: day)
            ?? 0
        let strainBump = max(0, min(0.75, (strain - 10.0) * 0.08))
        return ((7.5 + strainBump) * 10).rounded() / 10
    }

    /// An explicit date keeps missing historical nights empty. The current day
    /// can still show yesterday when the latest night has yet to sync.
    public static func report(_ d: Dashboard, now: Date = Date(), viewing day: String? = nil) -> Report {
        let night = Analytics.nightKey(d, view: day ?? LogTime.today(now), now: now)

        func efficiency(_ day: String, asleep: Double?) -> Double? {
            guard let asleep, asleep > 0,
                  let inBed = Analytics.metricValue(d, "sleep_in_bed_h", on: day),
                  inBed > 0 else { return nil }
            return min(100, (asleep / inBed) * 100.0)
        }

        // Last 7 nights ending at `night` (oldest first).
        let days7 = (0..<7).reversed().map { LogTime.shift(night, -$0) }
        var nights: [NightPoint] = []
        var loggedHours: [Double] = []
        var debt = 0.0
        for day in days7 {
            let need = needForDay(d, day)
            let sl = resolvedSleep(d, on: day)
            if let h = sl?.hours {
                loggedHours.append(h)
                debt += max(0, need - h)
            }
            nights.append(NightPoint(
                day: day,
                hours: sl?.hours,
                needHours: need,
                efficiencyPct: efficiency(day, asleep: sl?.hours),
                restorativePct: Analytics.sleepStages(d, on: day)?.restorative(hours: sl?.hours, source: sl?.source),
                source: sl?.source
            ))
        }

        // 7-night duration regularity (proxy for Sleep Regularity Index).
        let consistency: Int? = {
            guard loggedHours.count >= 3 else { return nil }
            let mean = loggedHours.reduce(0, +) / Double(loggedHours.count)
            let variance = loggedHours.reduce(0.0) { $0 + ($1 - mean) * ($1 - mean) } / Double(loggedHours.count)
            let sd = variance.squareRoot()
            // 0 h SD -> 100; 2.0 h SD -> 50; >= 4 h SD -> 0.
            return Int(max(0, min(100, 100.0 - sd * 25.0)).rounded())
        }()

        let curSleep = resolvedSleep(d, on: night)
        let curNeed = needForDay(d, night)
        let curStages = Analytics.sleepStages(d, on: night)
        let curRest = curStages?.restorative(hours: curSleep?.hours, source: curSleep?.source)
        let curEff = efficiency(night, asleep: curSleep?.hours)

        // Composite 0–100 Sleep Score (re-normalized over available sub-scores).
        let score: Int? = {
            guard let h = curSleep?.hours else { return nil }
            var weighted = 0.0
            var totalW = 0.0

            let durScore = min(100.0, (h / curNeed) * 100.0)
            weighted += durScore * 0.40; totalW += 0.40

            if let rest = curRest {
                // Target 35–45% Deep+REM: >= 40% is 100, scales linearly below 40%.
                let restScore = min(100.0, (rest / 40.0) * 100.0)
                weighted += restScore * 0.25; totalW += 0.25
            }
            if let eff = curEff {
                // NSF healthy threshold >= 85%: >= 90% is 100, 70% is 60.
                let effScore = max(0, min(100.0, (eff - 40.0) * 2.0))
                weighted += effScore * 0.20; totalW += 0.20
            }
            if let cons = consistency {
                weighted += Double(cons) * 0.15; totalW += 0.15
            }
            return Int((weighted / totalW).rounded())
        }()

        let band: String = {
            guard let s = score else { return "No sleep logged" }
            if s >= 80 { return "Optimal" }
            if s >= 65 { return "Solid" }
            return "Short"
        }()

        let debtBand: String = {
            if loggedHours.isEmpty { return "Needs a night of sleep data" }
            if debt < 2.0 { return "Low" }
            if debt < 5.0 { return "Moderate" }
            return "High"
        }()

        // Weight-loss & metabolic sleep cue (Nedeltcheva et al. 2010).
        let avg7 = loggedHours.isEmpty ? nil : loggedHours.reduce(0, +) / Double(loggedHours.count)
        let metabolicIsWarning = (curSleep?.hours ?? 7.5) < 6.0 || debt >= 4.0
        let metabolicCue: String
        func f1(_ v: Double) -> String { String(format: "%.1f", v) }
        if let h = curSleep?.hours, h < 6.0 {
            metabolicCue = "Under 6 h last night (\(f1(h)) h). Research shows short sleep during a cut increases hunger hormones and shifts loss toward lean mass—prioritize protein and an earlier bedtime tonight."
        } else if debt >= 4.0 {
            metabolicCue = "7-day sleep debt is \(f1(debt)) h. Elevated sleep debt raises cortisol and water retention, which can mask fat loss on the scale—aim for \(f1(curNeed)) h tonight."
        } else if let avg7 {
            metabolicCue = "7-night average is \(f1(avg7)) h with \(debtBand.lowercased()) sleep debt (\(f1(debt)) h)—strong foundation for fat loss and muscle retention."
        } else {
            metabolicCue = "Wear your Apple Watch or WHOOP overnight to unlock sleep debt, efficiency, and recovery scoring."
        }

        return Report(
            nightKey: night,
            score: score,
            band: band,
            hours: curSleep?.hours,
            needHours: curNeed,
            source: curSleep?.source,
            stages: curStages,
            restorativePct: curRest,
            efficiencyPct: curEff,
            consistencyScore: consistency,
            debt7dHours: (debt * 10).rounded() / 10,
            debtBand: debtBand,
            hasDebtData: !loggedHours.isEmpty,
            metabolicCue: metabolicCue,
            metabolicIsWarning: metabolicIsWarning,
            last7Nights: nights,
            readiness: Readiness.day(night, d: d)
        )
    }
}
