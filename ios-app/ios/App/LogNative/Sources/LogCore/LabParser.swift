import Foundation

/// Text from one page of a PDF or one OCR'd lab photo.
public struct LabPageText: Sendable, Hashable {
    public var pageNumber: Int
    public var text: String

    public init(pageNumber: Int, text: String) {
        self.pageNumber = pageNumber
        self.text = text
    }
}

/// One editable row extracted from a lab report before the user confirms and saves it.
public struct LabDraftRow: Sendable, Hashable, Identifiable {
    public var id = UUID()
    public var include: Bool = true
    public var rawName: String
    public var valueText: String
    public var rawUnit: String
    public var refLowText: String
    public var refHighText: String
    public var pageNumber: Int?
    public var sourceLine: String?

    public init(
        rawName: String,
        valueText: String,
        rawUnit: String,
        refLowText: String = "",
        refHighText: String = "",
        pageNumber: Int? = nil,
        sourceLine: String? = nil,
        include: Bool = true
    ) {
        self.include = include
        self.rawName = rawName
        self.valueText = valueText
        self.rawUnit = rawUnit
        self.refLowText = refLowText
        self.refHighText = refHighText
        self.pageNumber = pageNumber
        self.sourceLine = sourceLine
    }

    public var numericValue: Double? {
        Double(valueText.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ""))
    }

    public var resolution: LabResolution { LabCatalog.resolve(rawName) }

    public func standardizedPreview(collectedOn: String) -> LabReading? {
        guard let val = numericValue, val.isFinite else { return nil }
        let low = Double(refLowText.trimmingCharacters(in: .whitespacesAndNewlines))
        let high = Double(refHighText.trimmingCharacters(in: .whitespacesAndNewlines))
        return LabReading.standardized(
            rawName: rawName,
            rawValue: val,
            rawUnit: rawUnit,
            collectedOn: collectedOn,
            refLow: low,
            refHigh: high,
            pageNumber: pageNumber,
            sourceLine: sourceLine
        )
    }
}

public struct LabParseResult: Sendable {
    public var detectedLabName: String?
    public var detectedDate: String?
    public var rows: [LabDraftRow]
    public var pageCount: Int

    public init(detectedLabName: String?, detectedDate: String?, rows: [LabDraftRow], pageCount: Int) {
        self.detectedLabName = detectedLabName
        self.detectedDate = detectedDate
        self.rows = rows
        self.pageCount = pageCount
    }
}

/// Deterministic offline parser for lab report text (PDFKit text, Vision OCR output, CSV/TSV).
/// Keeps every extracted row tied to its exact 1-based page number and raw source line.
public enum LabParser {
    private static let knownLabs: [(needle: String, label: String)] = [
        ("quest diagnostics", "Quest Diagnostics"),
        ("labcorp", "LabCorp"),
        ("laboratory corporation of america", "LabCorp"),
        ("cleveland heartlab", "Cleveland HeartLab"),
        ("boston heart", "Boston Heart"),
        ("function health", "Function Health"),
        ("mayo clinic", "Mayo Clinic Labs"),
        ("kaiser permanente", "Kaiser Permanente"),
        ("mychart", "MyChart"),
        ("ut southwestern", "UT Southwestern"),
        ("baylor scott", "Baylor Scott & White"),
    ]

    private static let unitPattern =
        #"(?:mg/dL|g/dL|g/L|mg/L|ug/dL|µg/dL|mcg/dL|ug/L|µg/L|mcg/L|ng/mL|ng/dL|ng/L|pg/mL|pg/dL|mmol/L|umol/L|µmol/L|nmol/L|pmol/L|mmol/mol|mEq/L|mIU/L|uIU/mL|µIU/mL|mcIU/mL|mU/L|IU/L|U/L|K/uL|K/µL|M/uL|M/µL|10\^3/uL|10\*3/uL|x10E3/uL|10\^6/uL|x10E6/uL|10\^9/L|10\^12/L|mL/min/1\.73m\^?2|mL/min/1\.73|mL/min|fL|pg|%)"#

    public static func parse(pages: [LabPageText]) -> LabParseResult {
        let joined = pages.map(\.text).joined(separator: "\n")
        let labName = detectLabName(in: joined)
        let date = detectCollectionDate(in: joined)
        var rows: [LabDraftRow] = []
        var seenKeys: Set<String> = []

        for page in pages {
            let lines = page.text.components(separatedBy: .newlines)
            for rawLine in lines {
                let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                guard line.count >= 4, !isHeaderOrFooter(line) else { continue }
                if let parsed = parseCSVLine(line, pageNumber: page.pageNumber) ?? parseTabularLine(line, pageNumber: page.pageNumber) {
                    let dedupe = "\(LabCatalog.normalizeName(parsed.rawName))|\(parsed.valueText)|\(LabCatalog.normalizeUnit(parsed.rawUnit))"
                    if !seenKeys.contains(dedupe) {
                        seenKeys.insert(dedupe)
                        rows.append(parsed)
                    }
                }
            }
        }
        return LabParseResult(detectedLabName: labName, detectedDate: date, rows: rows, pageCount: max(1, pages.count))
    }

    public static func detectLabName(in text: String) -> String? {
        let lower = text.lowercased()
        for entry in knownLabs where lower.contains(entry.needle) {
            return entry.label
        }
        return nil
    }

    public static func detectCollectionDate(in text: String) -> String? {
        let patterns = [
            #"(?:collect(?:ed|ion)|specimen|drawn|report|service)\s*(?:date|on)?\s*[:#-]?\s*(\d{4}-\d{2}-\d{2})"#,
            #"(?:collect(?:ed|ion)|specimen|drawn|report|service)\s*(?:date|on)?\s*[:#-]?\s*(\d{1,2}/\d{1,2}/\d{2,4})"#,
            #"\b(\d{4}-\d{2}-\d{2})\b"#,
            #"\b(\d{1,2}/\d{1,2}/20\d{2})\b"#,
        ]
        for pattern in patterns {
            if let match = firstCapture(pattern: pattern, in: text, caseInsensitive: true),
               let iso = normalizeDate(match) {
                return iso
            }
        }
        return nil
    }

    private static func normalizeDate(_ raw: String) -> String? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.count == 10, s.contains("-"), LogTime.parse(s) != nil {
            return s
        }
        let parts = s.split(separator: "/").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        let month = parts[0]
        let day = parts[1]
        var year = parts[2]
        if year < 100 { year += 2000 }
        guard (1...12).contains(month), (1...31).contains(day), (1990...2100).contains(year) else { return nil }
        let formatted = String(format: "%04d-%02d-%02d", year, month, day)
        return LogTime.parse(formatted) != nil ? formatted : nil
    }

    private static func isHeaderOrFooter(_ line: String) -> Bool {
        let lower = line.lowercased()
        let prefixes = [
            "patient", "dob", "date of birth", "account", "specimen", "accession", "physician",
            "ordering", "page ", "printed", "address", "phone", "fax", "clia", "lab director",
            "test name", "component", "reference range", "your value", "standard range",
            "collection date", "collected", "received", "reported"
        ]
        if prefixes.contains(where: { lower.hasPrefix($0) }) { return true }
        if lower.contains("reference interval") && lower.contains("units") { return true }
        return false
    }

    private static func parseCSVLine(_ line: String, pageNumber: Int) -> LabDraftRow? {
        guard line.contains(",") || line.contains("\t") else { return nil }
        let sep: Character = line.contains("\t") ? "\t" : ","
        let cols = line.split(separator: sep, omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\""))) }
        guard cols.count >= 2 else { return nil }
        let name = cols[0]
        guard !name.isEmpty, name.rangeOfCharacter(from: .letters) != nil else { return nil }
        // Skip CSV header rows.
        if name.lowercased() == "test" || name.lowercased() == "name" || name.lowercased() == "biomarker" { return nil }
        let valueClean = cols[1].replacingOccurrences(of: #"^[<>≤≥]\s*"#, with: "", options: .regularExpression)
        guard let val = Double(valueClean), val.isFinite else { return nil }
        let unit = cols.count >= 3 ? cols[2] : ""
        let range = cols.count >= 4 ? parseReferenceRange(cols[3]) : (nil, nil)
        let res = LabCatalog.resolve(name)
        if res.rejectedAsCategory { return nil }
        guard res.resolved || !unit.isEmpty else { return nil }
        return LabDraftRow(
            rawName: name,
            valueText: valueClean,
            rawUnit: unit,
            refLowText: range.0.map(formatBound) ?? "",
            refHighText: range.1.map(formatBound) ?? "",
            pageNumber: pageNumber,
            sourceLine: line
        )
    }

    private static func parseTabularLine(_ line: String, pageNumber: Int) -> LabDraftRow? {
        // Match: <Name> <separator> [<>]?<Number> [H|L]? <Unit> [optional reference range]
        let pattern = #"^([A-Za-z0-9\p{Han}\p{Hiragana}\p{Katakana}][A-Za-z0-9\p{Han}\p{Hiragana}\p{Katakana}\s,\(\)\-\/\.%']+?)\s+(?:[<>≤≥]\s*)?(-?\d+(?:\.\d+)?)\s*(?:[HLhl]\s+)?(\#(unitPattern))\b(.*)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let ns = line as NSString
        let full = NSRange(location: 0, length: ns.length)
        if let m = regex.firstMatch(in: line, range: full), m.numberOfRanges >= 5 {
            let name = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ":-")))
            let valStr = ns.substring(with: m.range(at: 2))
            let unit = ns.substring(with: m.range(at: 3))
            let tail = ns.substring(with: m.range(at: 4))
            return buildValidatedRow(name: name, valueText: valStr, unit: unit, tail: tail, pageNumber: pageNumber, sourceLine: line)
        }

        // Fallback: known biomarker name followed by a number without an explicit unit (e.g., "Hemoglobin A1c  5.4  4.0-5.6").
        let noUnitPattern = #"^([A-Za-z][A-Za-z0-9\s,\(\)\-\/\.']+?)\s+(?:[<>≤≥]\s*)?(-?\d+(?:\.\d+)?)(?:\s+[HLhl])?(?:\s+(.*))?$"#
        guard let fallbackRegex = try? NSRegularExpression(pattern: noUnitPattern) else { return nil }
        guard let m = fallbackRegex.firstMatch(in: line, range: full), m.numberOfRanges >= 3 else { return nil }
        let name = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ":-")))
        let res = LabCatalog.resolve(name)
        guard res.resolved else { return nil }
        let valStr = ns.substring(with: m.range(at: 2))
        let tail = m.range(at: 3).location != NSNotFound ? ns.substring(with: m.range(at: 3)) : ""
        return buildValidatedRow(name: name, valueText: valStr, unit: res.analyte?.canonicalUnit ?? "", tail: tail, pageNumber: pageNumber, sourceLine: line)
    }

    private static func buildValidatedRow(name: String, valueText: String, unit: String, tail: String, pageNumber: Int, sourceLine: String) -> LabDraftRow? {
        guard name.count >= 2, name.count <= 80, name.rangeOfCharacter(from: .letters) != nil else { return nil }
        // Reject dates or phone-like numbers mistaken for lab names.
        if name.range(of: #"^\d"#, options: .regularExpression) != nil && !name.lowercased().hasPrefix("25") { return nil }
        let res = LabCatalog.resolve(name)
        if res.rejectedAsCategory { return nil }
        guard let val = Double(valueText), val.isFinite, val >= 0 else { return nil }
        let range = parseReferenceRange(tail)
        return LabDraftRow(
            rawName: name,
            valueText: valueText,
            rawUnit: unit,
            refLowText: range.0.map(formatBound) ?? "",
            refHighText: range.1.map(formatBound) ?? "",
            pageNumber: pageNumber,
            sourceLine: sourceLine
        )
    }

    public static func parseReferenceRange(_ text: String) -> (Double?, Double?) {
        // Pair: "65-99", "4.0 - 5.6", "(70 to 99)"
        let pair = #"(\d+(?:\.\d+)?)\s*(?:-|–|to)\s*(\d+(?:\.\d+)?)"#
        if let regex = try? NSRegularExpression(pattern: pair, options: [.caseInsensitive]),
           let m = regex.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)),
           m.numberOfRanges >= 3 {
            let ns = text as NSString
            let lo = Double(ns.substring(with: m.range(at: 1)))
            let hi = Double(ns.substring(with: m.range(at: 2)))
            if let lo, let hi, lo < hi { return (lo, hi) }
        }
        // Upper bound only: "<100", "<= 150"
        if let hiStr = firstCapture(pattern: #"(?:<|<=|≤)\s*(\d+(?:\.\d+)?)"#, in: text),
           let hi = Double(hiStr) {
            return (nil, hi)
        }
        // Lower bound only: ">40", ">= 60"
        if let loStr = firstCapture(pattern: #"(?:>|>=|≥)\s*(\d+(?:\.\d+)?)"#, in: text),
           let lo = Double(loStr) {
            return (lo, nil)
        }
        return (nil, nil)
    }

    private static func firstCapture(pattern: String, in text: String, caseInsensitive: Bool = false) -> String? {
        let opts: NSRegularExpression.Options = caseInsensitive ? [.caseInsensitive] : []
        guard let regex = try? NSRegularExpression(pattern: pattern, options: opts) else { return nil }
        let ns = text as NSString
        guard let m = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              m.numberOfRanges >= 2, m.range(at: 1).location != NSNotFound else { return nil }
        return ns.substring(with: m.range(at: 1))
    }

    private static func formatBound(_ v: Double) -> String {
        v.rounded() == v ? String(Int(v)) : String(v)
    }
}

/// Optional AI-assisted lab text parser using the user's own saved AI key (MealAIConfig).
/// Every returned row still runs through deterministic offline LOINC + UCUM standardization.
public enum LabAIExtractor {
    private static let prompt = """
    Extract clinical lab test results from the report text below. Return ONLY valid JSON with this exact shape:
    {"lab_name": string or null, "collected_on": "YYYY-MM-DD" or null, "readings": [{"name": string, "value": number, "unit": string, "ref_low": number or null, "ref_high": number or null, "page": integer, "source_line": string}]}
    Rules:
    - Copy each test name, numeric value, and unit exactly as printed; do not convert units or guess LOINC codes.
    - Skip panel headers (such as Lipid Panel or Comprehensive Metabolic Panel) and non-numeric notes.
    - Include the 1-based page number where each reading appeared.
    """

    public static func extract(config: MealAIConfig, pages: [LabPageText]) async throws -> LabParseResult {
        let combined = pages.map { "--- PAGE \($0.pageNumber) ---\n\($0.text)" }.joined(separator: "\n\n")
        let clipped = String(combined.prefix(24000))
        let model = AIRequest.model(config)
        let body: [String: Any]
        switch config.provider {
        case .anthropic:
            body = [
                "model": model,
                "max_tokens": 2048,
                "system": prompt,
                "messages": [["role": "user", "content": clipped]],
            ]
        case .google:
            body = [
                "systemInstruction": ["parts": [["text": prompt]]],
                "contents": [["role": "user", "parts": [["text": clipped]]]],
                "generationConfig": ["responseMimeType": "application/json"],
            ]
        case .openai, .xai:
            body = [
                "model": model,
                "messages": [
                    ["role": "system", "content": prompt],
                    ["role": "user", "content": clipped],
                ],
                "response_format": ["type": "json_object"],
            ]
        }
        let req = try AIRequest.make(config, model: model, timeout: 45, body: body)
        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw LogError.server("AI extraction returned status \(http.statusCode).")
        }
        let text = try extractText(data: data, provider: config.provider)
        return try decodeJSON(text, pageCount: pages.count)
    }

    private static func extractText(data: Data, provider: MealAIProvider) throws -> String {
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LogError.server("Unexpected response from AI provider.")
        }
        switch provider {
        case .anthropic:
            if let content = obj["content"] as? [[String: Any]],
               let first = content.first(where: { ($0["type"] as? String) == "text" }),
               let text = first["text"] as? String {
                return text
            }
        case .google:
            if let cands = obj["candidates"] as? [[String: Any]],
               let content = cands.first?["content"] as? [String: Any],
               let parts = content["parts"] as? [[String: Any]],
               let text = parts.first?["text"] as? String {
                return text
            }
        case .openai, .xai:
            if let choices = obj["choices"] as? [[String: Any]],
               let msg = choices.first?["message"] as? [String: Any],
               let text = msg["content"] as? String {
                return text
            }
        }
        throw LogError.server("AI provider returned no readable text.")
    }

    static func decodeJSON(_ raw: String, pageCount: Int) throws -> LabParseResult {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("```") {
            cleaned = cleaned.replacingOccurrences(of: #"^```[a-zA-Z]*\n?"#, with: "", options: .regularExpression)
            cleaned = cleaned.replacingOccurrences(of: #"\n?```$"#, with: "", options: .regularExpression)
        }
        guard let start = cleaned.firstIndex(of: "{"), let end = cleaned.lastIndex(of: "}") else {
            throw LogError.server("Could not read JSON from AI response.")
        }
        let slice = String(cleaned[start...end])
        guard let json = try JSONSerialization.jsonObject(with: Data(slice.utf8)) as? [String: Any] else {
            throw LogError.server("Could not parse lab readings from AI response.")
        }
        let labName = json["lab_name"] as? String
        let date = json["collected_on"] as? String
        let items = json["readings"] as? [[String: Any]] ?? []
        var rows: [LabDraftRow] = []
        for item in items {
            guard let name = item["name"] as? String, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let val: Double? = (item["value"] as? Double) ?? (item["value"] as? Int).map(Double.init) ?? (item["value"] as? String).flatMap(Double.init)
            guard let val, val.isFinite else { continue }
            let unit = item["unit"] as? String ?? ""
            let lo = (item["ref_low"] as? Double) ?? (item["ref_low"] as? Int).map(Double.init)
            let hi = (item["ref_high"] as? Double) ?? (item["ref_high"] as? Int).map(Double.init)
            let page = item["page"] as? Int
            let line = item["source_line"] as? String
            if LabCatalog.resolve(name).rejectedAsCategory { continue }
            rows.append(LabDraftRow(
                rawName: name,
                valueText: val.rounded() == val ? String(Int(val)) : String(val),
                rawUnit: unit,
                refLowText: lo.map { $0.rounded() == $0 ? String(Int($0)) : String($0) } ?? "",
                refHighText: hi.map { $0.rounded() == $0 ? String(Int($0)) : String($0) } ?? "",
                pageNumber: page,
                sourceLine: line
            ))
        }
        return LabParseResult(detectedLabName: labName, detectedDate: date, rows: rows, pageCount: max(1, pageCount))
    }
}
