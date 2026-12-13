import Foundation
import Observation

public extension Notification.Name {
    static let logHydrationChanged = Notification.Name("log.hydration.changed")
}

/// Manual drinks and Apple Health are separate sources. The same glass may be present in both.
@MainActor @Observable
public final class HydrationJournal {
    public static let shared = HydrationJournal()
    public struct Drink: Identifiable, Codable, Equatable, Sendable {
        public let id: UUID
        public let at: Date
        public let day: String
        public let ounces: Double
    }

    struct Book: Codable {
        var drinks: [Drink] = []
        var undone: Set<UUID> = []
        var goal: Double?
    }

    public enum Failure: LocalizedError {
        case amount, scope, inaccessible, removed, reused
        public var errorDescription: String? {
            switch self {
            case .amount: return "Use a positive amount within the limit shown."
            case .scope: return "Sign in to view your water log."
            case .inaccessible: return "Couldn’t open the water log. Unlock your iPhone and try again."
            case .removed: return "This drink was already removed."
            case .reused: return "This request was already used for a different drink."
            }
        }
    }

    @ObservationIgnored private let directory: URL?
    @ObservationIgnored private var cached: (scope: String, book: Book)?
    @ObservationIgnored private var sample = Book()
    public private(set) var revision: UInt64 = 0

    init(directory: URL? = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first) {
        self.directory = directory?.appendingPathComponent("LogDrinks", isDirectory: true)
    }

    private func url(_ scope: String) throws -> URL {
        guard scope.utf8.count == 64, scope.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              let directory else { throw Failure.scope }
        return directory.appendingPathComponent(scope + ".json")
    }

    private func load(_ scope: String) throws -> Book {
        _ = revision
        if scope == "demo" { return sample }
        if cached?.scope == scope, let book = cached?.book { return book }
        let file = try url(scope)
        let book: Book
        do {
            book = try JSONDecoder().decode(Book.self, from: Data(contentsOf: file))
        } catch let e as CocoaError where e.code == .fileReadNoSuchFile {
            book = Book()
        } catch { throw Failure.inaccessible }
        cached = (scope, book)
        return book
    }

    private func persist(_ book: Book, scope: String) throws {
        if scope == "demo" {
            sample = book
        } else {
            let file = try url(scope)
            var folder = file.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var resources = URLResourceValues()
            resources.isExcludedFromBackup = true
            try folder.setResourceValues(resources)
            try JSONEncoder().encode(book).write(to: file, options: [.atomic, .completeFileProtection])
            cached = (scope, book)
        }
        revision &+= 1
        NotificationCenter.default.post(name: .logHydrationChanged, object: self)
    }

    public func available(scope: String) -> Bool { (try? load(scope)) != nil }

    public func drinks(scope: String) throws -> [Drink] {
        try load(scope).drinks.sorted { $0.at > $1.at }
    }

    public func total(day: String, scope: String) -> Double {
        guard let book = try? load(scope) else { return 0 }
        return book.drinks.lazy.filter { $0.day == day }.reduce(0) { $0 + $1.ounces }
    }

    public func goal(scope: String) throws -> Double? { try load(scope).goal }

    public func setGoal(_ ounces: Double?, scope: String) throws {
        if let ounces, !Self.valid(ounces, max: 512) { throw Failure.amount }
        var book = try load(scope)
        book.goal = ounces
        try persist(book, scope: scope)
    }

    private static func valid(_ amount: Double, max: Double) -> Bool {
        amount.isFinite && (0.1...max).contains(amount)
    }

    public func log(ounces: Double, at: Date, id: UUID, scope: String) throws {
        guard Self.valid(ounces, max: 128), at.timeIntervalSince1970.isFinite else { throw Failure.amount }
        var book = try load(scope)
        if book.undone.contains(id) { throw Failure.removed }
        if let old = book.drinks.first(where: { $0.id == id }) {
            guard old.ounces == ounces else { throw Failure.reused }
            return
        }
        book.drinks.append(Drink(id: id, at: at, day: LogTime.dayKey(at), ounces: ounces))
        try persist(book, scope: scope)
    }

    public func remove(id: UUID, scope: String) throws {
        var book = try load(scope)
        guard let index = book.drinks.firstIndex(where: { $0.id == id }) else { throw Failure.removed }
        book.drinks.remove(at: index)
        book.undone.insert(id)
        try persist(book, scope: scope)
    }
}
