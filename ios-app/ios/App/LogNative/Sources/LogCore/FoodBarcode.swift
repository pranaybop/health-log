import Foundation

/// Packaged food by barcode, from Open Food Facts (open data, ODbL). Only the barcode number is
/// sent, with a generic app name; no account, key, or personal detail. The result fills a meal
/// item the person checks before saving, same as an AI estimate.
public enum FoodBarcode {
    static let host = "world.openfoodfacts.org"
    static let userAgent = "HealthLog/2.0 (iOS app)"
    static let fields = "product_name,brands,nutriments,serving_size,serving_quantity"

    /// Digits only, 8 to 14 long. UPC-E (the short code on small packs) is expanded to the
    /// 12-digit UPC-A that Open Food Facts stores.
    public static func normalize(_ raw: String, upcE: Bool = false) -> String? {
        let code = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard code.allSatisfy({ $0.isASCII && $0.isNumber }), (8...14).contains(code.count) else { return nil }
        if upcE, code.count == 8 { return expandUPCE(code) }
        return code
    }

    /// 0 + 6 digits + check -> 12-digit UPC-A (the standard UPC-E expansion).
    static func expandUPCE(_ code: String) -> String? {
        let d = Array(code)
        guard d.count == 8, d[0] == "0" || d[0] == "1" else { return nil }
        let m = String(d[1...6]), last = d[6], check = d[7]
        let s = Array(m)
        let body: String
        switch last {
        case "0", "1", "2": body = "\(s[0])\(s[1])\(last)0000\(s[2])\(s[3])\(s[4])"
        case "3": body = "\(s[0])\(s[1])\(s[2])00000\(s[3])\(s[4])"
        case "4": body = "\(s[0])\(s[1])\(s[2])\(s[3])00000\(s[4])"
        default: body = "\(s[0])\(s[1])\(s[2])\(s[3])\(s[4])0000\(last)"
        }
        return "\(d[0])\(body)\(check)"
    }

    public static func request(_ code: String) -> URLRequest? {
        var c = URLComponents()
        c.scheme = "https"
        c.host = host
        c.path = "/api/v2/product/\(code).json"
        c.queryItems = [URLQueryItem(name: "fields", value: fields)]
        guard let url = c.url else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        return req
    }

    /// Look the code up. Throws LogError with a sentence to show. A 12-digit UPC-A is also tried
    /// as the 13-digit EAN (a leading 0), the form most products are filed under.
    public static func lookup(_ code: String, session: URLSession = .shared) async throws -> MealItem {
        for candidate in code.count == 12 ? [code, "0" + code] : [code] {
            guard let req = request(candidate) else { continue }
            let data: Data
            let response: URLResponse
            do { (data, response) = try await session.data(for: req) }
            catch { throw LogError.network("Couldn’t reach Open Food Facts. Check your connection.") }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 404 { continue }
            guard (200..<300).contains(status) else { throw LogError.network("Open Food Facts didn’t answer. Try again in a bit.") }
            if let item = item(from: data) { return item }
        }
        throw notFound
    }

    static let notFound = LogError.server("That barcode isn’t in Open Food Facts yet. Add the item by hand.")

    /// One serving when the label gives it, else 100 g. nil without a name or calories.
    public static func item(from data: Data) -> MealItem? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              number(root["status"]) == 1,
              let product = root["product"] as? [String: Any] else { return nil }
        let n = product["nutriments"] as? [String: Any] ?? [:]
        let name = (product["product_name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let brand = (product["brands"] as? String ?? "").split(separator: ",").first
            .map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        guard !name.isEmpty else { return nil }
        let title = brand.isEmpty || name.localizedCaseInsensitiveContains(brand) ? name : "\(brand) \(name)"

        func per100(_ key: String) -> Double? { number(n["\(key)_100g"]) }
        func kcal100() -> Double? { per100("energy-kcal") ?? per100("energy").map { $0 / 4.184 } }
        let servingSize = (product["serving_size"] as? String)?.trimmingCharacters(in: .whitespaces)
        let servingGrams = number(product["serving_quantity"]).flatMap { $0 > 0 ? $0 : nil }

        var item = MealItem(item: title)
        if let kcal = number(n["energy-kcal_serving"]) ?? number(n["energy_serving"]).map({ $0 / 4.184 }) {
            item.quantity = servingSize.map { "1 serving (\($0))" } ?? "1 serving"
            item.calories = kcal
            item.proteinG = number(n["proteins_serving"])
            item.carbsG = number(n["carbohydrates_serving"])
            item.fatG = number(n["fat_serving"])
            item.fiberG = number(n["fiber_serving"])
        } else if let kcal = kcal100() {
            let scale = (servingGrams ?? 100) / 100
            if let g = servingGrams {
                item.quantity = "1 serving (\(servingSize ?? "\(Int(g.rounded())) g"))"
            } else {
                item.quantity = "100 g"
            }
            item.calories = kcal * scale
            item.proteinG = per100("proteins").map { $0 * scale }
            item.carbsG = per100("carbohydrates").map { $0 * scale }
            item.fatG = per100("fat").map { $0 * scale }
            item.fiberG = per100("fiber").map { $0 * scale }
        } else {
            return nil
        }
        item.calories = item.calories.map { $0.rounded() }
        for k in [\MealItem.proteinG, \.carbsG, \.fatG, \.fiberG] {
            item[keyPath: k] = item[keyPath: k].map { ($0 * 10).rounded() / 10 }
        }
        return item
    }

    /// Open Food Facts sends numbers as numbers or strings ("12.5").
    static func number(_ v: Any?) -> Double? {
        if let d = v as? Double, d.isFinite { return d }
        if let i = v as? Int { return Double(i) }
        if let s = v as? String, let d = Double(s.trimmingCharacters(in: .whitespaces)), d.isFinite { return d }
        return nil
    }
}
