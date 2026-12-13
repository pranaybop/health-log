import Foundation
import CryptoKit

/// A package as printed, for offline labels and USDA's per-serving labelNutrients.
/// Unknown nutrients must stay missing through portion changes.
public struct PackageLabel: Codable, Equatable, Sendable {
    public var name = ""
    public var unit = "g"
    public var size: Double?
    public var calories: Double?
    public var protein: Double?
    public var carbs: Double?
    public var fat: Double?
    public var fiber: Double?

    public init() {}

    public var product: FoodBarcode.Product? {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.utf16.count <= 200, ["g", "ml", "serving"].contains(unit),
              let amount = unit == "serving" ? 1.0 : size, amount.isFinite, amount > 0, amount <= 10000,
              let calories, calories.isFinite, (0...5000).contains(calories),
              [protein, carbs, fat, fiber].compactMap({ $0 }).allSatisfy({ $0.isFinite && (0...1000).contains($0) })
        else { return nil }
        let base = FoodBarcode.Nutrients(energy: calories, protein: protein, carbohydrate: carbs, fat: fat, fibre: fiber)
        let per = unit == "serving" ? base : base.scaled(100 / amount)
        guard [per.energy, per.protein, per.carbohydrate, per.fat, per.fibre].compactMap({ $0 }).allSatisfy(\.isFinite)
        else { return nil }
        var flags: [String] = []
        if FoodBarcode.energyLooksInconsistent(per) { flags.append("energy_inconsistent") }
        if unit == "g", (per.energy ?? 0) > 900 || [per.protein, per.carbohydrate, per.fat, per.fibre].compactMap({ $0 }).contains(where: { $0 > 100 }) {
            flags.append("implausible")
        }
        let serving = FoodBarcode.Serving(label: "\(FoodBarcode.plain(amount)) \(unit)", quantity: amount, unit: unit)
        let p = FoodBarcode.Product(name: title, brand: nil, basisUnit: unit, nutrients: per, energyDerived: false,
                                    serving: serving, qualityFlags: flags)
        guard let item = FoodBarcode.item(from: p), item.invalidField == nil, !item.invalidPortion else { return nil }
        return p
    }
}

public enum BarcodeSources {
    public enum Failure: Error, LocalizedError, Equatable {
        case missing, incomplete, unavailable, keyRequired, rejected, tooMany, malformed
        public var errorDescription: String? {
            switch self {
            case .missing: return "No exact barcode match."
            case .incomplete: return "This listing has no usable calorie label."
            case .unavailable: return "Couldn’t reach this source. Try again later."
            case .keyRequired: return "Enter your USDA key to search FoodData Central."
            case .rejected: return "USDA declined this key. Check it and try again."
            case .tooMany: return "This source has reached its request limit. Try again later."
            case .malformed: return "This source returned an unreadable result."
            }
        }
    }

    // Keychain names are pseudonymous. No code, health data, or credential gets logged.
    static func slot(_ scope: String, for code: FoodBarcode.Code? = nil) -> String {
        let suffix = code.map { "label-" + $0.canonical } ?? "usda"
        let id = SHA256.hash(data: Data((scope + "/" + suffix).utf8))
        return "barcode.v1." + Data(id).base64EncodedString()
    }

    public static func hasKey(scope: String) -> Bool {
        scope != "demo" && !scope.isEmpty && KeychainItem.read(slot(scope)) != nil
    }

    /// Remove a previous key by passing nil. Never return the saved secret to a view.
    public static func setKey(_ value: String?, scope: String) -> Bool {
        guard scope != "demo", !scope.isEmpty else { return false }
        let account = slot(scope)
        guard let value else {
            KeychainItem.delete(account)
            return KeychainItem.read(account) == nil
        }
        let key = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...128).contains(key.utf8.count), key.utf8.allSatisfy({ (33...126).contains($0) }) else { return false }
        let bytes = Data(key.utf8)
        KeychainItem.write(account, bytes)
        return KeychainItem.read(account) == bytes
    }

    public static func saved(_ code: FoodBarcode.Code, scope: String) -> PackageLabel? {
        guard scope != "demo", !scope.isEmpty, let bytes = KeychainItem.read(slot(scope, for: code)) else { return nil }
        return try? JSONDecoder().decode(PackageLabel.self, from: bytes)
    }

    public static func save(_ label: PackageLabel?, code: FoodBarcode.Code, scope: String) -> Bool {
        guard scope != "demo", !scope.isEmpty else { return false }
        let account = slot(scope, for: code)
        guard let label else {
            KeychainItem.delete(account)
            return KeychainItem.read(account) == nil
        }
        guard label.product != nil, let bytes = try? JSONEncoder().encode(label) else { return false }
        KeychainItem.write(account, bytes)
        return KeychainItem.read(account) == bytes
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.urlCredentialStorage = nil
        return URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }()

    // Reject redirects, unrelated matches, network errors and missing fields independently.
    static func check(status: Int, usda: Bool) throws {
        switch status {
        case 200..<300: return
        case 404: throw Failure.missing
        case 401 where usda, 403 where usda: throw Failure.rejected
        case 429: throw Failure.tooMany
        default: throw Failure.unavailable
        }
    }

    private static func fetch(_ request: URLRequest, key: String? = nil) async throws -> Data {
        var request = request
        if let key { request.setValue(key, forHTTPHeaderField: "X-Api-Key") }
        let response: (Data, URLResponse)
        do { response = try await session.data(for: request) }
        catch { throw Failure.unavailable }
        try check(status: (response.1 as? HTTPURLResponse)?.statusCode ?? 0, usda: key != nil)
        return response.0
    }

    public static func openFoodFacts(_ code: FoodBarcode.Code) async throws -> FoodBarcode.Product {
        guard let req = FoodBarcode.request(code.canonical) else { throw Failure.missing }
        let data = try await fetch(req)
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Failure.malformed }
        guard FoodBarcode.num(root["status"]) != 0 else { throw Failure.missing }
        guard let row = root["product"] as? [String: Any] else { throw Failure.malformed }
        let actual = FoodBarcode.text(row["code"] ?? root["code"])
        guard actual.isEmpty || matches(actual, code) else { throw Failure.missing }
        guard let product = FoodBarcode.product(fromResponse: data, code: code.canonical),
              product.nutrients.energy != nil else { throw Failure.incomplete }
        return product
    }

    // USDA FoodData Central branded foods. https://fdc.nal.usda.gov/api-guide/
    // Query the UPC-A spelling first. Do not treat an EAN-8 as the same code as an expanded UPC-E.
    static func matches(_ raw: String, _ code: FoodBarcode.Code) -> Bool {
        if raw == code.canonical { return true }
        if raw.count == 8 || code.canonical.count == 8 { return false }
        return FoodBarcode.normalize(raw)?.canonical == code.canonical
    }

    static func queries(_ code: FoodBarcode.Code) -> [String] {
        let number = code.canonical
        if number.count == 8 { return [number] }
        var keys = [number, "0" + number]
        if number.hasPrefix("0") { keys.insert(String(number.dropFirst()), at: 0) }
        return keys
    }

    static func searchRequest(_ gtin: String) -> URLRequest? {
        guard FoodBarcode.isValidGTIN(gtin),
              var c = URLComponents(string: "https://api.nal.usda.gov/fdc/v1/foods/search") else { return nil }
        c.queryItems = [URLQueryItem(name: "query", value: gtin), URLQueryItem(name: "dataType", value: "Branded"),
                        URLQueryItem(name: "pageSize", value: "25"), URLQueryItem(name: "sortBy", value: "publishedDate"),
                        URLQueryItem(name: "sortOrder", value: "desc")]
        return c.url.map { URLRequest(url: $0, timeoutInterval: 10) }
    }

    static func matchID(_ data: Data, code: FoodBarcode.Code) throws -> Int? {
        guard let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let foods = body["foods"] as? [[String: Any]] else { throw Failure.malformed }
        // Results were requested in descending publication order. The same GTIN can have revisions.
        guard let row = foods.first(where: {
            $0["dataType"] as? String == "Branded" && matches(FoodBarcode.text($0["gtinUpc"]), code)
        }) else { return nil }
        guard let id = row["fdcId"] as? Int, id > 0 else { throw Failure.malformed }
        return id
    }

    static func fromUSDA(_ data: Data, code: FoodBarcode.Code) throws -> FoodBarcode.Product {
        guard let food = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Failure.malformed }
        guard food["dataType"] as? String == "Branded",
              matches(FoodBarcode.text(food["gtinUpc"]), code) else { throw Failure.missing }
        guard let nutrients = food["labelNutrients"] as? [String: Any] else { throw Failure.incomplete }
        func value(_ name: String) -> Double? { FoodBarcode.num((nutrients[name] as? [String: Any])?["value"]) }
        var label = PackageLabel()
        label.name = String(FoodBarcode.text(food["description"]).trimmingCharacters(in: .whitespacesAndNewlines).prefix(190))
        let unit = FoodBarcode.text(food["servingSizeUnit"]).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let size = FoodBarcode.num(food["servingSize"]), size > 0, ["g","ml"].contains(unit) {
            label.size = size
            label.unit = unit
        } else {
            // A serving with no known mass or volume must never get compared as 100 g.
            label.unit = "serving"
        }
        label.calories = value("calories")
        label.protein = value("protein")
        label.carbs = value("carbohydrates")
        label.fat = value("fat")
        label.fiber = value("fiber")
        guard var product = label.product else { throw Failure.incomplete }
        product.brand = [food["brandName"], food["brandOwner"]].map {
            FoodBarcode.text($0).trimmingCharacters(in: .whitespacesAndNewlines)
        }.first(where: { !$0.isEmpty }).map { String($0.prefix(80)) }
        return product
    }

    public static func usda(_ code: FoodBarcode.Code, scope: String) async throws -> FoodBarcode.Product {
        guard scope != "demo", !scope.isEmpty, let bytes = KeychainItem.read(slot(scope)),
              let key = String(data: bytes, encoding: .utf8) else { throw Failure.keyRequired }
        for number in queries(code) {
            try Task.checkCancellation()
            guard let query = searchRequest(number) else { continue }
            let rows = try await fetch(query, key: key)
            guard let id = try matchID(rows, code: code) else { continue }
            guard let url = URL(string: "https://api.nal.usda.gov/fdc/v1/food/\(id)") else { throw Failure.malformed }
            let data = try await fetch(URLRequest(url: url, timeoutInterval: 10), key: key)
            return try fromUSDA(data, code: code)
        }
        throw Failure.missing
    }
}
