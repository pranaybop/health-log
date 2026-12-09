import Foundation

public struct HevyWorkout: Decodable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let startTime: String
    public let endTime: String
    public let exercises: [HevyExercise]

    public var start: Date? { LogTime.parse(startTime) }
    public var end: Date? { LogTime.parse(endTime) }
    public var hasStrengthSets: Bool {
        exercises.contains { $0.sets.contains { ($0.reps ?? 0) > 0 } }
    }
}

public struct HevyExercise: Decodable, Sendable {
    public let exerciseTemplateId: String
    public let title: String
    public let sets: [HevySet]
}

public struct HevySet: Decodable, Sendable {
    public let type: String
    public let weightKg: Double?
    public let reps: Int?
}

public enum HevyHistory {
    public struct Lift: Identifiable, Sendable {
        public let id: String
        public let title: String
        public let sets: [LiftSet]
    }

    public struct LiftSet: Identifiable, Sendable {
        public let id: String
        public let date: Date
        public let weightLb: Double
        public let reps: Int
    }

    struct Page: Decodable {
        let pageCount: Int
        let workouts: [HevyWorkout]
    }

    public static func key(scope: String) -> String? {
        KeychainItem.read("hevy-key-\(scope)").flatMap { String(data: $0, encoding: .utf8) }
    }

    @discardableResult
    public static func saveKey(_ key: String, scope: String) -> Bool {
        KeychainItem.write("hevy-key-\(scope)", Data(key.utf8))
        return self.key(scope: scope) == key
    }

    public static func disconnect(scope: String) {
        KeychainItem.delete("hevy-key-\(scope)")
    }

    public static func fetch(key: String) async throws -> [HevyWorkout] {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 15
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        return try await fetchPages { page in
            var location = URLComponents()
            location.scheme = "https"
            location.host = "api.hevyapp.com"
            location.path = "/v1/workouts"
            location.queryItems = [.init(name: "page", value: String(page)), .init(name: "pageSize", value: "10")]
            guard let url = location.url else { throw HevyError.unavailable }
            var request = URLRequest(url: url)
            request.setValue(key, forHTTPHeaderField: "api-key")
            let (data, response) = try await session.data(for: request)
            switch (response as? HTTPURLResponse)?.statusCode {
            case 200: return data
            case 401, 403: throw HevyError.keyRejected
            case 429: throw HevyError.rateLimited
            default: throw HevyError.unavailable
            }
        }
    }

    // Hevy paginates workouts independently of their start date. Sort locally and keep one per ID.
    static func fetchPages(_ data: (Int) async throws -> Data) async throws -> [HevyWorkout] {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        var seen = Set<String>()
        var workouts: [HevyWorkout] = []
        for page in 1...10 {
            try Task.checkCancellation()
            let response = try decoder.decode(Page.self, from: try await data(page))
            workouts += response.workouts.filter { seen.insert($0.id).inserted }
            if page >= response.pageCount || response.workouts.isEmpty { break }
        }
        return workouts.sorted { ($0.start ?? .distantPast) > ($1.start ?? .distantPast) }
    }

    /// Keep workouts that do not substantially overlap a Hevy strength session. The training view
    /// displays Hevy for a matched session, and Apple Health or manual records for the rest.
    public static func unmatchedWorkouts(_ log: [Workout], hevy: [HevyWorkout]) -> [Workout] {
        let strength = hevy.filter(\.hasStrengthSets).compactMap { workout -> (Date, Date?)? in
            guard let start = workout.start else { return nil }
            return (start, workout.end)
        }
        return log.filter { workout in
            guard (GoalCoach.isStrength(workout) || workout.source?.lowercased() == "hevy"),
                  let start = workout.startedDate else { return true }
            let end = LogTime.parse(workout.endedAt) ?? workout.durationMin.map { start.addingTimeInterval($0 * 60) }
            return !strength.contains { hevyStart, hevyEnd in
                guard abs(start.timeIntervalSince(hevyStart)) <= 30 * 60 else { return false }
                guard let end, let hevyEnd, end > start, hevyEnd > hevyStart else {
                    return abs(start.timeIntervalSince(hevyStart)) <= 2 * 60
                }
                let shorter = min(end.timeIntervalSince(start), hevyEnd.timeIntervalSince(hevyStart))
                return min(end, hevyEnd).timeIntervalSince(max(start, hevyStart)) >= shorter * 0.75
            }
        }
    }

    public static func lifts(_ workouts: [HevyWorkout]) -> [Lift] {
        var history: [String: Lift] = [:]
        for workout in workouts {
            guard let date = workout.start else { continue }
            var best: [String: (title: String, weightKg: Double, reps: Int)] = [:]
            for exercise in workout.exercises {
                for set in exercise.sets where set.type != "warmup" {
                    guard let weight = set.weightKg, weight.isFinite, weight >= 0, let reps = set.reps, reps > 0 else { continue }
                    if let current = best[exercise.exerciseTemplateId],
                       (current.weightKg, current.reps) >= (weight, reps) { continue }
                    best[exercise.exerciseTemplateId] = (exercise.title, weight, reps)
                }
            }
            for (id, set) in best {
                let point = LiftSet(id: workout.id, date: date, weightLb: set.weightKg * 2.2046226218, reps: set.reps)
                let previous = history[id]
                history[id] = Lift(id: id, title: previous?.title ?? set.title, sets: (previous?.sets ?? []) + [point])
            }
        }
        return history.values.sorted {
            if $0.sets.count != $1.sets.count { return $0.sets.count > $1.sets.count }
            if $0.title != $1.title { return $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            return $0.id < $1.id
        }
    }

    public enum HevyError: LocalizedError {
        case keyRejected, rateLimited, unavailable

        public var errorDescription: String? {
            switch self {
            case .keyRejected: "Hevy rejected that key. Check your key in Hevy settings."
            case .rateLimited: "Hevy is busy. Try refreshing in a minute."
            case .unavailable: "Couldn’t load your Hevy workouts."
            }
        }
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
