import Foundation

/// A single compound's modeled amount in mg. Scheduled shots are kept apart from logged ones.
public struct CompoundLevels: Identifiable, Sendable {
    public let id: String
    public let logged: [Shot]
    public let planned: [Shot]
    public let halfLifeDays: Double

    public var name: String { id.isEmpty ? "Unspecified GLP-1" : id.capitalized }

    public func amount(at date: Date, includingPlan: Bool = false) -> Double {
        let doses = includingPlan ? logged + planned : logged
        return doses.reduce(0) { $0 + $1.remaining(at: date, halfLifeDays: halfLifeDays) }
    }

    /// Include both boundaries and both sides of a shot, even between regular samples.
    public func samples(from start: Date, to end: Date, includingPlan: Bool = false) -> [LevelSample] {
        let doses = includingPlan ? logged + planned : logged
        guard let first = doses.map(\.at).min(), first <= end else { return [] }
        let start = max(start, first)
        var times: Set<Date> = [start, end]
        var time = start
        while time < end {
            times.insert(time)
            time = time.addingTimeInterval(6 * 3600)
        }
        for shot in doses where (start...end).contains(shot.at) {
            times.insert(max(start, shot.at.addingTimeInterval(-1)))
            times.insert(shot.at)
        }
        return times.sorted().enumerated().map { index, date in
            LevelSample(id: index, t: date, v: amount(at: date, includingPlan: includingPlan))
        }
    }
}

extension Shot {
    func remaining(at date: Date, halfLifeDays: Double) -> Double {
        guard at <= date else { return 0 }
        return mg * pow(0.5, date.timeIntervalSince(at) / 86400 / halfLifeDays)
    }
}

extension Analytics {
    public static func compoundLevels(_ data: Dashboard, at now: Date, planned: [Shot] = []) -> [CompoundLevels] {
        let logged = realShots(data.doses).filter { $0.at <= now && $0.mg.isFinite && $0.mg > 0 }
        let taken = Dictionary(grouping: logged) { compoundKey($0.compound) }
        let upcoming = Dictionary(grouping: planned) { compoundKey($0.compound) }
        return Set(taken.keys).union(upcoming.keys).sorted().map { key in
            CompoundLevels(id: key, logged: taken[key] ?? [], planned: upcoming[key] ?? [],
                           halfLifeDays: halfLifeDays(key, protocols: data.protocols))
        }
    }
}
