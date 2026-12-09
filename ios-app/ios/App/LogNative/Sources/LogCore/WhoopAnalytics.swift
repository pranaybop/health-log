import Foundation

/// Weight-loss & recovery insights combining WHOOP telemetry with logged meals, targets, and doses.
public enum WhoopAnalytics {

    // MARK: - Today: Strain vs. Fueling

    public struct FuelCue: Equatable, Sendable {
        public var strain: Double
        public var calories: Double
        public var calorieTarget: Double?
        public var protein: Double
        public var proteinTarget: Double?
        public var isUnderFueled: Bool
        public var message: String
    }

    /// Compare today's WHOOP strain against logged calories & protein to flag high-output
    /// under-eating days (where muscle loss and rebound cravings happen).
    public static func fuelCue(dashboard: Dashboard, dayKey: String, liveStrain: Double? = nil) -> FuelCue? {
        let strain = liveStrain ?? Analytics.metricValue(dashboard, "whoop_strain", on: dayKey)
        guard let strain, strain.isFinite, strain > 0 else { return nil }

        let totals = dashboard.dailyTotals.first { $0.date == dayKey }
        let kcal = totals?.calories ?? 0
        let protein = totals?.proteinG ?? 0
        let targets = Analytics.targets(dashboard)
        let kcalTarget = targets.calories
        let protTarget = targets.protein

        let highStrain = strain >= 12.0
        let lowProtein = protTarget.map { $0 > 0 && protein < $0 * 0.75 } ?? false
        let lowKcal = kcalTarget.map { $0 > 0 && kcal < $0 * 0.70 } ?? false
        let underFueled = highStrain && (lowProtein || lowKcal)

        let strainStr = String(format: "%.1f", strain)
        let message: String
        if underFueled {
            var gaps: [String] = []
            if let pt = protTarget, pt > protein {
                gaps.append("\(Int((pt - protein).rounded()))g protein")
            }
            if let ct = kcalTarget, ct > kcal {
                gaps.append("\(Int((ct - kcal).rounded())) kcal")
            }
            let gapText = gaps.isEmpty ? "" : " — \(gaps.joined(separator: " / ")) left to hit target"
            message = "High strain (\(strainStr)): fuel up to protect muscle\(gapText)."
        } else {
            var parts: [String] = ["Strain \(strainStr)"]
            if let pt = protTarget {
                parts.append("\(Int(protein.rounded()))/\(Int(pt.rounded()))g protein")
            } else if protein > 0 {
                parts.append("\(Int(protein.rounded()))g protein")
            }
            if let ct = kcalTarget {
                parts.append("\(Int(kcal.rounded()))/\(Int(ct.rounded())) kcal")
            } else if kcal > 0 {
                parts.append("\(Int(kcal.rounded())) kcal")
            }
            message = parts.joined(separator: " · ")
        }

        return FuelCue(
            strain: strain,
            calories: kcal,
            calorieTarget: kcalTarget,
            protein: protein,
            proteinTarget: protTarget,
            isUnderFueled: underFueled,
            message: message
        )
    }

    // MARK: - Trends: Shot-day RHR / HRV Recovery Correlation

    public struct DoseRecovery: Equatable, Sendable {
        public var doseCount: Int
        public var postShotDays: Int
        public var baselineDays: Int
        public var postShotRHR: Double?
        public var baselineRHR: Double?
        public var postShotHRV: Double?
        public var baselineHRV: Double?
        public var rhrDelta: Double?
        public var hrvDelta: Double?
        public var summary: String
    }

    /// Correlate enriched Resting HR and HRV (Apple Watch + WHOOP) in the 48h after a dose
    /// (`D0–D2`) versus later in the dosing week (`D3–D6`).
    public static func doseRecovery(dashboard: Dashboard) -> DoseRecovery? {
        let shotDays = Set(dashboard.doses.filter { $0.skipped != true }.compactMap { $0.takenDate.map { LogTime.dayKey($0) } })
        guard !shotDays.isEmpty else { return nil }

        // Build enriched RHR & HRV series (same logic as Readiness / TodayCalc).
        var rhrByDay: [String: Double] = [:]
        var hrvByDay: [String: Double] = [:]
        for h in dashboard.dailyHealth {
            if let r = h.restingHr { rhrByDay[h.day] = r }
            if let v = h.hrvMs { hrvByDay[h.day] = v }
        }
        for p in dashboard.healthMetrics["whoop_min_hr_bpm"] ?? [] where p.value.isFinite && rhrByDay[p.day] == nil {
            rhrByDay[p.day] = p.value
        }
        for p in dashboard.healthMetrics["whoop_hrv_rmssd_ms"] ?? [] where p.value.isFinite {
            hrvByDay[p.day] = hrvByDay[p.day].map { ($0 + p.value) / 2.0 } ?? p.value
        }

        // Partition days into D0..D2 after any shot vs D3..D6 baseline.
        var postWindow = Set<String>()
        var baseWindow = Set<String>()
        for shot in shotDays {
            for offset in 0...2 { postWindow.insert(LogTime.shift(shot, offset)) }
            for offset in 3...6 { baseWindow.insert(LogTime.shift(shot, offset)) }
        }
        baseWindow.subtract(postWindow)

        let postRHRs = postWindow.compactMap { rhrByDay[$0] }
        let baseRHRs = baseWindow.compactMap { rhrByDay[$0] }
        let postHRVs = postWindow.compactMap { hrvByDay[$0] }
        let baseHRVs = baseWindow.compactMap { hrvByDay[$0] }

        guard (!postRHRs.isEmpty && !baseRHRs.isEmpty) || (!postHRVs.isEmpty && !baseHRVs.isEmpty) else {
            return nil
        }

        func mean(_ xs: [Double]) -> Double? {
            guard !xs.isEmpty else { return nil }
            return xs.reduce(0, +) / Double(xs.count)
        }

        let pRHR = mean(postRHRs), bRHR = mean(baseRHRs)
        let pHRV = mean(postHRVs), bHRV = mean(baseHRVs)
        let rhrDelta = (pRHR != nil && bRHR != nil) ? pRHR! - bRHR! : nil
        let hrvDelta = (pHRV != nil && bHRV != nil) ? pHRV! - bHRV! : nil

        var clauses: [String] = []
        if let d = rhrDelta {
            let sign = d >= 0 ? "+" : ""
            clauses.append("Resting HR runs \(sign)\(String(format: "%.1f", d)) bpm")
        }
        if let d = hrvDelta {
            let sign = d >= 0 ? "+" : ""
            clauses.append("HRV \(sign)\(Int(d.rounded())) ms")
        }
        let summary = "\(clauses.joined(separator: " and ")) in the 48h after a shot compared to later in the week."

        return DoseRecovery(
            doseCount: shotDays.count,
            postShotDays: max(postRHRs.count, postHRVs.count),
            baselineDays: max(baseRHRs.count, baseHRVs.count),
            postShotRHR: pRHR,
            baselineRHR: bRHR,
            postShotHRV: pHRV,
            baselineHRV: bHRV,
            rhrDelta: rhrDelta,
            hrvDelta: hrvDelta,
            summary: summary
        )
    }
}
