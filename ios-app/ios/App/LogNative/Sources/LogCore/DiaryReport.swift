import Foundation

/// A report uses local day keys. Missing measurements stay absent, even in exported files.
public struct DiaryReport: Sendable {
    public enum Metric: String, CaseIterable, Identifiable, Sendable {
        case calories, protein, carbs, fat, fiber, water, healthWater, weight, steps, sleep, restingHR, hrv
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .calories: return "Calories"
            case .protein: return "Protein"
            case .carbs: return "Carbs"
            case .fat: return "Fat"
            case .fiber: return "Fiber"
            case .water: return "Water in Log"
            case .healthWater: return "Water in Apple Health"
            case .weight: return "Weight"
            case .steps: return "Steps"
            case .sleep: return "Sleep"
            case .restingHR: return "Resting heart rate"
            case .hrv: return "Heart rate variability"
            }
        }
        public var unit: String {
            switch self {
            case .calories: return "kcal"
            case .protein, .carbs, .fat, .fiber: return "g"
            case .water, .healthWater: return "fl oz"
            case .weight: return "lb"
            case .steps: return "steps"
            case .sleep: return "h"
            case .restingHR: return "bpm"
            case .hrv: return "ms"
            }
        }
    }

    public struct Point: Identifiable, Sendable {
        public let day: String
        public let value: Double
        public let segment: Int
        public var id: String { day }
    }

    public struct Series: Identifiable, Sendable {
        public let metric: Metric
        public let points: [Point]
        public let previousMean: Double?
        public let previousCount: Int
        public var id: Metric { metric }
        public var average: Double? { Analytics.mean(points.map(\.value)) }
    }

    public let days: [String]
    public let series: [Series]
    public let previousStart: String
    public let previousEnd: String
    public let data: [String: [String: Double]]

    public init?(dashboard d: Dashboard, from: String, through: String,
                 metrics: Set<Metric>, water: [HydrationJournal.Drink]) {
        guard from <= through, !metrics.isEmpty, from.count == 10, through.count == 10,
              LogTime.dayKey(LogTime.noon(from)) == from,
              LogTime.dayKey(LogTime.noon(through)) == through else { return nil }
        let count = LogTime.dayDiff(through, from) + 1
        guard (1...365).contains(count) else { return nil }
        let first = LogTime.shift(from, -count)
        let keys = (0..<count).map { LogTime.shift(from, $0) }
        days = keys
        previousStart = first
        previousEnd = LogTime.shift(from, -1)
        var all: [String: [String: Double]] = [:]
        func set(_ metric: Metric, _ day: String, _ value: Double?) {
            guard metrics.contains(metric), day >= first, day <= through, let value, value.isFinite else { return }
            all[day, default: [:]][metric.rawValue] = value
        }
        for row in d.dailyTotals {
            set(.calories, row.date, row.calories)
            set(.protein, row.date, row.proteinG)
            set(.carbs, row.date, row.carbsG)
            set(.fat, row.date, row.fatG)
            set(.fiber, row.date, row.fiberG)
        }
        for row in d.dailyHealth {
            set(.steps, row.day, row.steps)
            set(.restingHR, row.day, row.restingHr)
            set(.hrv, row.day, row.hrvMs)
        }
        if metrics.contains(.weight) {
            // Pick the last measurement for a day, even when dashboard order changes.
            var last: [String: Date] = [:]
            for row in d.weights {
                guard let date = row.measuredDate, let lb = row.weightLb, lb.isFinite else { continue }
                let day = LogTime.dayKey(date)
                if date >= (last[day] ?? .distantPast) {
                    last[day] = date
                    set(.weight, day, lb)
                }
            }
        }
        if metrics.contains(.sleep) {
            for day in Set(d.dailyHealth.map(\.day) + ["sleep_core_min", "whoop_sleep_hours"].flatMap { key in
                (d.healthMetrics[key] ?? []).map(\.day)
            }) where day >= first && day <= through {
                set(.sleep, day, Analytics.sleepHours(d, on: day))
            }
        }
        for row in d.healthMetrics["water_oz"] ?? [] { set(.healthWater, row.day, row.value) }
        if metrics.contains(.water) {
            for (day, rows) in Dictionary(grouping: water, by: \.day) {
                set(.water, day, rows.reduce(0) { $0 + $1.ounces })
            }
        }

        let included = Set(keys)
        data = all.filter { included.contains($0.key) }
        let previous = (0..<count).map { LogTime.shift(first, $0) }
        series = Metric.allCases.filter { metrics.contains($0) }.map { metric in
            let before = previous.compactMap { all[$0]?[metric.rawValue] }
            var run = 0
            let points = keys.compactMap { day -> Point? in
                guard let value = all[day]?[metric.rawValue] else { run += 1; return nil }
                return Point(day: day, value: value, segment: run)
            }
            return Series(metric: metric, points: points, previousMean: Analytics.mean(before), previousCount: before.count)
        }
    }

    public var csv: String {
        let header = ["day"] + series.map { $0.metric.rawValue + " (" + $0.metric.unit + ")" }
        let rows = days.map { day -> String in
            let values = series.map { s in data[day]?[s.metric.rawValue].map { String($0) } ?? "" }
            return ([day] + values).joined(separator: ",")
        }
        return ([header.joined(separator: ",")] + rows).joined(separator: "\r\n") + "\r\n"
    }
}
