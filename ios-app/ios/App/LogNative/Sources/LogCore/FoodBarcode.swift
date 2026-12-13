// Ported from openNutrition by Duarte Santos (https://github.com/DuarteSantos8/openNutrition):
// barcode rules from src/lib/barcode.ts, and reading an Open Food Facts product from
// src/modules/sources/off.ts and src/lib/nutrients/calc.ts.
// openNutrition, Copyright (C) 2026 Duarte Santos, is licensed under the GNU AGPL v3.0 or later.
// This file is a work based on it and is under the same licence.

import Foundation

/// Packaged food by barcode, from Open Food Facts (open data, ODbL). Only the barcode number is
/// sent, with a generic app name; no account, key, or personal detail. The result fills a meal
/// item the person checks before saving, same as an AI estimate.
public enum FoodBarcode {
    static let host = "world.openfoodfacts.org"
    static let userAgent = "HealthLog/2.0 (iOS app)"
    static let fields = [
        "code", "product_name", "product_name_en", "product_name_de", "product_name_fr", "generic_name",
        "brands", "quantity", "product_quantity_unit", "serving_size", "serving_quantity",
        "nutriments", "nutrition",
    ].joined(separator: ",")

    // MARK: Barcode numbers (openNutrition src/lib/barcode.ts)

    public enum Format: String, Hashable, Sendable { case ean13, ean8, upcA, upcE, unknown }

    /// One product number in its canonical spelling. UPC-A and EAN-13 (and GTIN-14 with a leading
    /// 0) become 13 digits; UPC-E is expanded to UPC-A first. EAN-8 stays 8 digits: it is its own
    /// number space, so it is never zero-padded into an EAN-13.
    public struct Code: Hashable, Sendable {
        public var canonical: String
        public var format: Format
        /// Other spellings of the same product (such as the 12-digit UPC-A).
        public var aliases: [String]

        /// The canonical spelling first, then each alias once.
        public var keys: [String] {
            var seen = Set<String>()
            return ([canonical] + aliases).filter { seen.insert($0).inserted }
        }
    }

    static func digits(_ s: String) -> [Int]? {
        guard !s.isEmpty else { return nil }
        var out: [Int] = []
        for u in s.utf8 {
            guard (48...57).contains(u) else { return nil }
            out.append(Int(u) - 48)
        }
        return out
    }

    static func gtinCheckDigit(_ body: [Int]) -> Int {
        var sum = 0
        for (i, digit) in body.reversed().enumerated() { sum += digit * (i % 2 == 0 ? 3 : 1) }
        return (10 - sum % 10) % 10
    }

    static func isValidGTIN(_ code: String) -> Bool {
        guard let d = digits(code), [8, 12, 13, 14].contains(d.count), let check = d.last else { return false }
        return gtinCheckDigit(Array(d.dropLast())) == check
    }

    /// Expand an 8-digit UPC-E (number system + 6 digits + check) to the 12-digit UPC-A.
    static func expandUPCE(_ upce: String) -> String? {
        guard let d = digits(upce), d.count == 8, d[0] <= 1 else { return nil }
        let m = Array(d[1...6]), last = m[5]
        let body: [Int]
        if last <= 2 {
            body = [m[0], m[1], last, 0, 0, 0, 0, m[2], m[3], m[4]]
        } else if last == 3 {
            body = [m[0], m[1], m[2], 0, 0, 0, 0, 0, m[3], m[4]]
        } else if last == 4 {
            body = [m[0], m[1], m[2], m[3], 0, 0, 0, 0, 0, m[4]]
        } else {
            body = [m[0], m[1], m[2], m[3], m[4], 0, 0, 0, 0, last]
        }
        let upca = ([d[0]] + body + [d[7]]).map(String.init).joined()
        return isValidGTIN(upca) ? upca : nil
    }

    /// nil for anything that isn't a valid EAN-13, EAN-8, UPC-A, UPC-E or GTIN-14 (a bad check
    /// digit is a misread). `hint` is the symbology the scanner saw, when it knows.
    public static func normalize(_ raw: String, hint: Format? = nil) -> Code? {
        let s = String(String.UnicodeScalarView(raw.unicodeScalars.filter {
            !CharacterSet.whitespacesAndNewlines.contains($0) && $0 != "-"
        }))
        guard let d = digits(s), (8...14).contains(d.count) else { return nil }
        switch d.count {
        case 8:
            if hint == .upcE || (hint != .ean8 && !isValidGTIN(s)) {
                guard let upca = expandUPCE(s) else { return nil }
                return Code(canonical: "0" + upca, format: .upcE, aliases: [upca, s])
            }
            guard isValidGTIN(s) else { return nil }
            var aliases: [String] = []
            if hint != .ean8, let upca = expandUPCE(s) { aliases.append("0" + upca) }
            return Code(canonical: s, format: .ean8, aliases: aliases)
        case 12:
            guard isValidGTIN(s) else { return nil }
            return Code(canonical: "0" + s, format: .upcA, aliases: [s])
        case 13:
            guard isValidGTIN(s) else { return nil }
            return s.hasPrefix("0")
                ? Code(canonical: s, format: .upcA, aliases: [String(s.dropFirst())])
                : Code(canonical: s, format: .ean13, aliases: [])
        case 14:
            guard isValidGTIN(s), s.hasPrefix("0") else { return nil }
            return normalize(String(s.dropFirst()))
        default:
            return nil
        }
    }

    // MARK: Reading a product (openNutrition src/modules/sources/off.ts)

    /// The label values the app keeps. Per 100 g or ml, or per serving when that is all the label gives.
    public struct Nutrients: Hashable, Sendable {
        public var energy: Double?
        public var protein: Double?
        public var carbohydrate: Double?
        public var fat: Double?
        public var fibre: Double?

        var isEmpty: Bool { energy == nil && protein == nil && carbohydrate == nil && fat == nil && fibre == nil }

        func scaled(_ f: Double) -> Nutrients {
            Nutrients(energy: energy.map { $0 * f }, protein: protein.map { $0 * f },
                      carbohydrate: carbohydrate.map { $0 * f }, fat: fat.map { $0 * f }, fibre: fibre.map { $0 * f })
        }
    }

    public struct Serving: Hashable, Sendable {
        public var label: String
        public var quantity: Double
        /// "g", "ml" or "serving".
        public var unit: String
    }

    public struct Product: Hashable, Sendable {
        public var name: String
        public var brand: String?
        /// What `nutrients` is per: 100 "g", 100 "ml", or one "serving".
        public var basisUnit: String
        public var nutrients: Nutrients
        /// Energy worked out from kilojoules (the label had no kcal).
        public var energyDerived: Bool
        public var serving: Serving?
        /// per_serving_only, no_nutrition_data, energy_inconsistent, implausible.
        public var qualityFlags: [String]
    }

    /// Open Food Facts nutriment key -> ours. Their _100g values are grams (energy in kcal or kJ).
    static let offMap: [(String, WritableKeyPath<Nutrients, Double?>)] = [
        ("proteins", \.protein), ("carbohydrates", \.carbohydrate), ("fat", \.fat), ("fiber", \.fibre),
    ]

    /// Numbers arrive as numbers or strings ("12,5"); negative, endless or true/false is no number.
    static func num(_ v: Any?) -> Double? {
        let n: Double?
        if let s = v as? String {
            n = Double(s.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces))
        } else if let x = v as? NSNumber, CFGetTypeID(x) != CFBooleanGetTypeID() {
            n = x.doubleValue
        } else {
            n = nil
        }
        guard let n, n.isFinite, n >= 0 else { return nil }
        return n
    }

    static func readNutrients(_ nm: [String: Any], _ suffix: String) -> (Nutrients, energyDerived: Bool) {
        var out = Nutrients()
        var derived = false
        for (key, path) in offMap {
            if let v = num(nm[key + suffix]) { out[keyPath: path] = v }
        }
        let kcal = num(nm["energy-kcal" + suffix])
        let kj = num(nm["energy-kj" + suffix]) ?? num(nm["energy" + suffix])
        if let kcal {
            out.energy = kcal
        } else if let kj {
            out.energy = kj / 4.184
            derived = true
        }
        return (out, derived)
    }

    /// Newer products keep the label values in `nutrition.input_sets` and can leave `nutriments`
    /// empty. This rebuilds the old shape from the label set: source "packaging", as sold, per
    /// 100 g, else per 100 ml, else per serving. Open Food Facts' own estimates stay out.
    static func nutrimentsFromInputSets(_ p: [String: Any]) -> [String: Any]? {
        let sets = ((p["nutrition"] as? [String: Any])?["input_sets"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }
        let label = sets.filter {
            $0["source"] as? String == "packaging"
                && ($0["preparation"] as? String ?? "as_sold") == "as_sold"
                && $0["nutrients"] is [String: Any]
        }
        let pick = label.first { $0["per"] as? String == "100g" }
            ?? label.first { $0["per"] as? String == "100ml" }
            ?? label.first { $0["per"] as? String == "serving" }
        guard let set = pick, let nutrients = set["nutrients"] as? [String: Any] else { return nil }
        let suffix = set["per"] as? String == "serving" ? "_serving" : "_100g"
        var out: [String: Any] = [:]
        for (name, raw) in nutrients {
            let r = raw as? [String: Any]
            guard let v = num(r?["value"]) else { continue }
            let unit = (r?["unit"] as? String ?? "g").lowercased()
            if name == "energy-kcal" || unit == "kcal" {
                out["energy-kcal" + suffix] = v
            } else if name == "energy-kj" || name == "energy" || unit == "kj" {
                out["energy-kj" + suffix] = v
            } else {
                out[name + suffix] = unit == "mg" ? v / 1000 : ["µg", "mcg", "ug"].contains(unit) ? v / 1e6 : v
            }
        }
        return out.isEmpty ? nil : out
    }

    static func isLiquid(_ p: [String: Any]) -> Bool {
        let u = (p["product_quantity_unit"] as? String ?? "").lowercased()
        if ["ml", "l", "cl"].contains(u) { return true }
        if ["g", "kg"].contains(u) { return false }
        let q = p["quantity"] as? String ?? ""
        return q.range(of: #"\d\s*(ml|cl|dl|l)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Energy from the macros (Atwater general factors). Only used to flag a label that disagrees.
    static func atwaterKcal(_ n: Nutrients) -> Double? {
        guard let p = n.protein, let c = n.carbohydrate, let f = n.fat else { return nil }
        return p * 4 + c * 4 + f * 9 + (n.fibre ?? 0) * 2
    }

    /// True when stated energy and the macros disagree by more than 25 % (and 40 kcal).
    static func energyLooksInconsistent(_ n: Nutrients) -> Bool {
        guard let a = atwaterKcal(n), let e = n.energy else { return false }
        let diff = abs(a - e)
        return diff > 40 && diff > 0.25 * max(a, e)
    }

    static func text(_ v: Any?) -> String {
        if let s = v as? String { return s }
        if let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() { return n.stringValue }
        return ""
    }

    /// "60" for 60, "30.5" for 30.5.
    static func plain(_ q: Double) -> String {
        q < 1e9 && q.rounded() == q ? String(Int(q)) : String(q)
    }

    /// nil without a name or a code.
    public static func product(from p: [String: Any]) -> Product? {
        let code = text(p["code"])
        let rawName = ["product_name", "product_name_en", "product_name_de", "product_name_fr", "generic_name"]
            .map { text(p[$0]) }.first { !$0.isEmpty } ?? ""
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !code.isEmpty else { return nil }

        let legacy = (p["nutriments"] as? [String: Any]).flatMap { $0.isEmpty ? nil : $0 }
        let nm = legacy ?? nutrimentsFromInputSets(p) ?? [:]
        let baseUnit = isLiquid(p) ? "ml" : "g"
        var (nutrients, derived) = readNutrients(nm, "_100g")
        var basisUnit = baseUnit
        var quality: [String] = []

        let servingQty = num(p["serving_quantity"])
        let servingSize = text(p["serving_size"])
        var serving: Serving?
        if let q = servingQty, q > 0 {
            let label = servingSize.isEmpty ? "\(plain(q)) \(baseUnit)" : servingSize
            serving = Serving(label: String(label.prefix(80)), quantity: q, unit: baseUnit)
        }

        if nutrients.isEmpty {
            let (perServing, servingDerived) = readNutrients(nm, "_serving")
            if !perServing.isEmpty {
                quality.append("per_serving_only")
                if let q = servingQty, q > 0 {
                    nutrients = perServing.scaled(100 / q)
                } else {
                    basisUnit = "serving"
                    nutrients = perServing
                    serving = Serving(label: String((servingSize.isEmpty ? "1 serving" : servingSize).prefix(80)),
                                      quantity: 1, unit: "serving")
                }
                derived = servingDerived
            } else {
                quality.append("no_nutrition_data")
            }
        }
        if energyLooksInconsistent(nutrients) { quality.append("energy_inconsistent") }
        // kJ typed as kcal, or a pack's values typed as per 100 g: nothing has more than 900 kcal or 100 g protein in 100 g
        if basisUnit != "serving",
           (nutrients.energy ?? 0) > 900 || (nutrients.protein ?? 0) > 100
            || (nutrients.fat ?? 0) > 100 || (nutrients.carbohydrate ?? 0) > 100 {
            quality.append("implausible")
        }

        let brand = text(p["brands"]).split(separator: ",").first
            .map { $0.trimmingCharacters(in: .whitespaces) }.flatMap { $0.isEmpty ? nil : String($0.prefix(120)) }
        return Product(name: String(name.prefix(200)), brand: brand, basisUnit: basisUnit, nutrients: nutrients,
                       energyDerived: derived, serving: serving, qualityFlags: quality)
    }

    // MARK: Into a meal item (the app's own)

    /// One serving when the label gives one, else 100 g or ml. nil without calories.
    public static func item(from product: Product) -> MealItem? {
        guard product.nutrients.energy != nil else { return nil }
        let name = product.name, brand = product.brand ?? ""
        let title = brand.isEmpty || name.localizedCaseInsensitiveContains(brand) ? name : "\(brand) \(name)"

        var item = MealItem(item: title)
        item.label = product
        item.quantity = product.serving?.label ?? (product.basisUnit == "serving" ? "1 serving" : "100 \(product.basisUnit)")
        return item
    }

    static func round1(_ v: Double) -> Double { (v * 10).rounded() / 10 }

    /// A line to show next to the item when the label looks wrong.
    static func warning(_ flags: [String]) -> String? {
        flags.contains("implausible") || flags.contains("energy_inconsistent")
            ? "Open Food Facts’ numbers for this one look off. Check them against the package."
            : nil
    }

    // MARK: Looking it up

    public struct Found: Sendable {
        public var item: MealItem
        public var warning: String?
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

    /// The product in an API answer, or nil when Open Food Facts doesn't have it.
    public static func product(fromResponse data: Data, code: String) -> Product? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              num(root["status"]) != 0,
              var p = root["product"] as? [String: Any] else { return nil }
        if text(p["code"]).isEmpty { p["code"] = text(root["code"]).isEmpty ? code : text(root["code"]) }
        return product(from: p)
    }

    /// Look the code up. Throws LogError with a sentence to show.
    public static func lookup(_ code: Code, session: URLSession = .shared) async throws -> Found {
        guard let req = request(code.canonical) else { throw notFound }
        let data: Data
        let response: URLResponse
        do { (data, response) = try await session.data(for: req) }
        catch { throw LogError.network("Couldn’t reach Open Food Facts. Check your connection.") }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 { throw notFound }
        guard (200..<300).contains(status) else { throw LogError.network("Open Food Facts didn’t answer. Try again in a bit.") }
        guard let p = product(fromResponse: data, code: code.canonical) else { throw notFound }
        guard let item = item(from: p) else { throw noCalories }
        return Found(item: item, warning: warning(p.qualityFlags))
    }

    static let notFound = LogError.server("That barcode isn’t in Open Food Facts yet. Add the item by hand.")
    static let noCalories = LogError.server("Open Food Facts has this product but no calories for it. Add the item by hand.")
}

extension MealItem {
    public var portionUnits: [String] {
        guard let label else { return [] }
        if label.basisUnit == "serving" { return ["serving"] }
        return label.serving == nil ? [label.basisUnit] : [label.basisUnit, "serving"]
    }

    public var packageServing: String? { label?.serving?.label }

    private var originalServing: Bool {
        guard let quantity, let serving = label?.serving else { return false }
        // A plain label such as “30 g” is also a valid editable measurement.
        // Keep the measurement unit selected when the user returns to 30 g.
        return quantity == serving.label && quantity != "\(FoodBarcode.plain(serving.quantity)) \(serving.unit)"
    }

    public var portionUnit: String {
        if originalServing { return "serving" }
        return quantity?.split(separator: " ").last.map(String.init) ?? (portionUnits.first ?? "")
    }

    public var portionAmount: String {
        if originalServing { return "1" }
        guard let quantity, let space = quantity.lastIndex(of: " ") else { return "" }
        return String(quantity[..<space])
    }

    // Edit the original label's units or the number of its advertised servings.
    // A blank or unknown amount must never leave the old numbers in the payload.
    private var labelAmount: Double? {
        let value = portionAmount.replacingOccurrences(of: ",", with: ".")
        guard portionUnits.contains(portionUnit),
              value.range(of: #"^(?:[0-9]+\.?[0-9]*|\.[0-9]+)$"#, options: .regularExpression) != nil,
              let amount = Double(value), amount.isFinite, amount > 0 else { return nil }
        if portionUnit != "serving" { return amount }
        let converted = amount * (label?.serving?.quantity ?? 1)
        return converted.isFinite ? converted : nil
    }

    public var invalidPortion: Bool { label != nil && labelAmount == nil }

    public mutating func changeUnit(_ unit: String) {
        guard unit != portionUnit, portionUnits.contains(unit) else { return }
        guard let amount = labelAmount, let serving = label?.serving else {
            quantity = " \(unit)"
            return
        }
        let value = unit == "serving" ? amount / serving.quantity : amount
        quantity = "\(FoodBarcode.plain((value * 10000).rounded() / 10000)) \(unit)"
    }

    mutating func updatePortion() {
        guard let label else { return }
        let n = labelAmount.map { label.nutrients.scaled(label.basisUnit == "serving" ? $0 : $0 / 100) }
        if !edited.contains(.calories) { calories = n?.energy?.rounded() }
        if !edited.contains(.protein) { proteinG = n?.protein.map(FoodBarcode.round1) }
        if !edited.contains(.carbs) { carbsG = n?.carbohydrate.map(FoodBarcode.round1) }
        if !edited.contains(.fat) { fatG = n?.fat.map(FoodBarcode.round1) }
        if !edited.contains(.fiber) { fiberG = n?.fibre.map(FoodBarcode.round1) }
    }
}
