import Foundation

// Shared with the watch target as source. No Keychain items or account identifiers cross
// the link. A new phone process, a sign-out or an account change invalidates the lease.
public enum WatchRequest: Codable, Sendable {
    case today
    case save(WatchSample)
}

public enum WatchReply: Codable, Sendable {
    case today(WatchDay)
    case result(WatchOutcome)
}

public enum WatchOutcome: String, Codable, Sendable {
    case saved, queued, pending, invalid, locked, expired, unconfirmed
}

public struct WatchDay: Codable, Sendable {
    public let lease: UUID
    public let reading: Date
    public let foodDate: String
    public let calories: Double?
    public let calorieGoal: Double?
    public let protein: Double?
    public let proteinGoal: Double?
    public let waterOz: Double?
    public let waterGoal: Double?
    public let lastWeight: Double?
    public let cached: Bool

    public init(lease: UUID, reading: Date, foodDate: String, calories: Double?, calorieGoal: Double?,
                protein: Double?, proteinGoal: Double?, waterOz: Double?, waterGoal: Double?, lastWeight: Double?, cached: Bool) {
        self.lease = lease
        self.reading = reading
        self.foodDate = foodDate
        self.calories = calories
        self.calorieGoal = calorieGoal
        self.protein = protein
        self.proteinGoal = proteinGoal
        self.waterOz = waterOz
        self.waterGoal = waterGoal
        self.lastWeight = lastWeight
        self.cached = cached
    }

    public func isCurrent(at now: Date) -> Bool {
        (-10...300).contains(now.timeIntervalSince(reading))
    }
}

public struct WatchSample: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable, Identifiable {
        case water, weight

        public var id: Self { self }
        public var range: ClosedRange<Double> { self == .water ? 1...32 : 50...600 }
    }

    public let id: UUID
    public let lease: UUID
    public let timestamp: Date
    public let kind: Kind
    public let amount: Double

    public init(id: UUID = UUID(), lease: UUID, timestamp: Date, kind: Kind, amount: Double) {
        self.id = id
        self.lease = lease
        self.timestamp = timestamp
        self.kind = kind
        self.amount = amount
    }
}

#if !os(watchOS)
public enum WatchSharing {
    public static let key = "log.watch.scope.v1"
    public static let changed = Notification.Name("LogWatchSharingChanged")

    public static func allowed(scope: String?, defaults: UserDefaults = .standard) -> Bool {
        guard let scope, !scope.isEmpty, scope != "demo" else { return false }
        return defaults.string(forKey: key) == scope
    }
}

/// Reserve an operation before suspending. A lost reply can be retried, including
/// for a weigh-in already enqueued offline, without writing a second copy.
public struct WatchGate {
    public enum Action: Equatable {
        case write
        case reply(WatchOutcome)
    }

    private var scope: String?
    private var lease = UUID()
    private var issued: Date?
    private var receipts: [UUID: (sample: WatchSample, outcome: WatchOutcome)] = [:]

    public init() {}

    public mutating func invalidate() { self = WatchGate() }

    public mutating func begin(scope: String, now: Date) -> UUID {
        if self.scope != scope || issued.map({ !(0...300).contains(now.timeIntervalSince($0)) }) == true {
            invalidate()
            self.scope = scope
        }
        issued = now
        return lease
    }

    public mutating func admit(_ sample: WatchSample, scope: String?, now: Date) -> Action {
        guard let scope, !scope.isEmpty, scope != "demo" else {
            invalidate()
            return .reply(.locked)
        }
        guard self.scope == scope else {
            invalidate()
            return .reply(.expired)
        }
        guard sample.lease == lease, let issued, (0...300).contains(now.timeIntervalSince(issued)),
              (-10...120).contains(now.timeIntervalSince(sample.timestamp)),
              LogTime.dayKey(now) == LogTime.dayKey(sample.timestamp)
        else { return .reply(.expired) }
        guard sample.amount.isFinite, sample.kind.range.contains(sample.amount) else { return .reply(.invalid) }
        receipts = receipts.filter { now.timeIntervalSince($0.value.sample.timestamp) <= 120 }
        if let prior = receipts[sample.id] {
            return .reply(prior.sample == sample ? prior.outcome : .invalid)
        }
        guard receipts.count < 50 else { return .reply(.invalid) }
        receipts[sample.id] = (sample, .pending)
        return .write
    }

    public mutating func finish(_ sample: WatchSample, outcome: WatchOutcome) {
        guard sample.lease == lease, receipts[sample.id]?.sample == sample else { return }
        receipts[sample.id] = (sample, outcome)
    }
}
#endif
