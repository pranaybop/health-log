import Foundation

// Deterministic, offline side-effect & symptom note parser modeled on Mirobody's ICPC-3
// journal coding with clause-level negation handling ("mild nausea, no headache" logs
// nausea and explicitly skips the negated headache).

public struct SymptomConcept: Sendable, Hashable, Identifiable {
    public let id: String
    public let icpc3Code: String
    public let displayName: String
    public let aliases: [String]

    public init(id: String, icpc3Code: String, displayName: String, aliases: [String]) {
        self.id = id
        self.icpc3Code = icpc3Code
        self.displayName = displayName
        self.aliases = aliases
    }
}

public struct ParsedSymptom: Sendable, Hashable, Identifiable {
    public var id: String { "\(icpc3Code)::\(negated ? "neg" : "pos")" }
    public let icpc3Code: String
    public let name: String
    public var severity: Int
    public let matchedPhrase: String
    public let negated: Bool

    public init(icpc3Code: String, name: String, severity: Int, matchedPhrase: String, negated: Bool) {
        self.icpc3Code = icpc3Code
        self.name = name
        self.severity = max(1, min(10, severity))
        self.matchedPhrase = matchedPhrase
        self.negated = negated
    }
}

public struct ParsedVitalHint: Sendable, Hashable, Identifiable {
    public var id: String { "\(kind)::\(summary)" }
    public let kind: String
    public let summary: String
}

public struct SymptomParseResult: Sendable, Equatable {
    public let active: [ParsedSymptom]
    public let negated: [ParsedSymptom]
    public let vitals: [ParsedVitalHint]

    public var isEmpty: Bool { active.isEmpty && negated.isEmpty && vitals.isEmpty }
}

public enum SymptomParser {
    /// Everyday English symptom vocabulary mapped to ICPC-3 S-component codes.
    public static let concepts: [SymptomConcept] = [
        SymptomConcept(id: "nausea", icpc3Code: "DS09", displayName: "Nausea",
                       aliases: ["nausea", "nauseous", "queasy", "feeling queasy", "sick to my stomach"]),
        SymptomConcept(id: "vomiting", icpc3Code: "DS10", displayName: "Vomiting",
                       aliases: ["vomiting", "vomit", "threw up", "throwing up", "puking", "puked"]),
        SymptomConcept(id: "reflux", icpc3Code: "DS03", displayName: "Acid reflux",
                       aliases: ["acid reflux", "reflux", "heartburn", "gerd", "sour stomach"]),
        SymptomConcept(id: "constipation", icpc3Code: "DS12", displayName: "Constipation",
                       aliases: ["constipation", "constipated", "backed up"]),
        SymptomConcept(id: "diarrhea", icpc3Code: "DS11", displayName: "Diarrhea",
                       aliases: ["diarrhea", "loose stools", "loose stool", "the runs", "upset stomach"]),
        SymptomConcept(id: "bloating", icpc3Code: "DS08", displayName: "Bloating / Gas",
                       aliases: ["bloating", "bloated", "sulfur burps", "burping", "belching", "gassy", "gas"]),
        SymptomConcept(id: "indigestion", icpc3Code: "DS07", displayName: "Indigestion",
                       aliases: ["indigestion", "dyspepsia", "fullness", "too full"]),
        SymptomConcept(id: "stomach_pain", icpc3Code: "DS02", displayName: "Stomach ache",
                       aliases: ["stomach ache", "stomach pain", "stomachache", "epigastric pain"]),
        SymptomConcept(id: "abdominal_cramps", icpc3Code: "DS01", displayName: "Abdominal cramps",
                       aliases: ["stomach cramps", "abdominal cramps", "belly ache", "tummy ache", "cramping"]),
        SymptomConcept(id: "dry_mouth", icpc3Code: "DS20.00", displayName: "Dry mouth",
                       aliases: ["dry mouth", "mouth feels dry", "cotton mouth"]),
        SymptomConcept(id: "headache", icpc3Code: "NS01", displayName: "Headache",
                       aliases: ["headache", "headaches", "migraine", "head hurts", "pounding head"]),
        SymptomConcept(id: "dizziness", icpc3Code: "NS09", displayName: "Dizziness",
                       aliases: ["dizziness", "dizzy", "lightheaded", "light-headed", "light headed", "vertigo", "room spinning"]),
        SymptomConcept(id: "fatigue", icpc3Code: "AS04", displayName: "Fatigue",
                       aliases: ["fatigue", "fatigued", "tired", "exhausted", "exhaustion", "worn out", "no energy", "low energy", "sluggish", "lethargy", "lethargic"]),
        SymptomConcept(id: "fever", icpc3Code: "AS03", displayName: "Fever",
                       aliases: ["fever", "feverish", "high temperature", "running a temperature"]),
        SymptomConcept(id: "chills", icpc3Code: "AS02", displayName: "Chills",
                       aliases: ["chills", "shivering", "shivery", "cold chills"]),
        SymptomConcept(id: "sweating", icpc3Code: "AS10", displayName: "Sweating",
                       aliases: ["sweating", "sweaty", "night sweats", "cold sweats"]),
        SymptomConcept(id: "insomnia", icpc3Code: "PS06", displayName: "Trouble sleeping",
                       aliases: ["insomnia", "trouble sleeping", "can't sleep", "cant sleep", "waking up at night", "poor sleep", "sleeping badly"]),
        SymptomConcept(id: "brain_fog", icpc3Code: "PS17", displayName: "Brain fog",
                       aliases: ["brain fog", "foggy", "can't concentrate", "cant concentrate", "forgetful"]),
        SymptomConcept(id: "anxiety", icpc3Code: "PS01", displayName: "Anxiety",
                       aliases: ["anxiety", "anxious", "nervous", "on edge", "jitters", "jittery", "panicky"]),
        SymptomConcept(id: "irritability", icpc3Code: "PS04", displayName: "Irritability",
                       aliases: ["irritable", "irritability", "short fuse"]),
        SymptomConcept(id: "palpitations", icpc3Code: "KS02", displayName: "Heart palpitations",
                       aliases: ["palpitations", "heart racing", "heart pounding", "racing heart"]),
        SymptomConcept(id: "shortness_of_breath", icpc3Code: "RS02", displayName: "Shortness of breath",
                       aliases: ["shortness of breath", "short of breath", "breathless", "out of breath", "winded"]),
        SymptomConcept(id: "cough", icpc3Code: "RS07", displayName: "Cough",
                       aliases: ["cough", "coughing", "tickly cough", "chesty cough"]),
        SymptomConcept(id: "sore_throat", icpc3Code: "RS12.00", displayName: "Sore throat",
                       aliases: ["sore throat", "scratchy throat"]),
        SymptomConcept(id: "joint_pain", icpc3Code: "LS20", displayName: "Joint pain",
                       aliases: ["joint pain", "achy joints", "aching joints", "stiff joints"]),
        SymptomConcept(id: "back_pain", icpc3Code: "LS02", displayName: "Back pain",
                       aliases: ["back pain", "sore back", "lower back pain"]),
        SymptomConcept(id: "injection_site", icpc3Code: "SS01", displayName: "Injection site reaction",
                       aliases: ["injection site redness", "injection site pain", "injection site reaction", "injection site rash", "site redness", "site soreness", "site itching", "bruising at site", "skin rash", "rash", "itchy skin", "hives"]),
        SymptomConcept(id: "appetite_loss", icpc3Code: "TS03", displayName: "Appetite loss",
                       aliases: ["no appetite", "loss of appetite", "appetite loss", "off my food", "food aversion"]),
    ]

    private static let negationPatterns: [String] = [
        #"\bno\s+longer\b"#,
        #"\bfree\s+of\b"#,
        #"\bdidn'?t\s+have\b"#,
        #"\bdid\s+not\s+have\b"#,
        #"\bhaven'?t\s+had\b"#,
        #"\bhave\s+not\s+had\b"#,
        #"\bnever\s+had\b"#,
        #"\bwithout\b"#,
        #"\bdenies\b"#,
        #"\bdenied\b"#,
        #"\bzero\b"#,
        #"\bnone\b"#,
        #"\bresolved\b"#,
        #"\bnot\b"#,
        #"\bno\b"#,
    ]

    private static let severityWords: [(pattern: String, score: Int)] = [
        (#"\b(?:slight|tiny|minimal|trace|barely)\b"#, 2),
        (#"\b(?:mild|light|minor|low|little)\b"#, 3),
        (#"\b(?:moderate|medium|noticeable)\b"#, 5),
        (#"\b(?:strong|bad|heavy|significant|rough)\b"#, 7),
        (#"\b(?:severe|intense|terrible|awful|extreme|horrible|brutal)\b"#, 9),
    ]

    /// Parses a free-text note into active coded symptoms, negated (skipped) symptoms, and vital hints.
    public static func parse(_ rawText: String, defaultSeverity: Int = 5) -> SymptomParseResult {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return SymptomParseResult(active: [], negated: [], vitals: [])
        }

        let vitals = extractVitals(from: trimmed)
        let clauses = splitIntoClauses(trimmed)

        var activeByCode: [String: ParsedSymptom] = [:]
        var negatedByCode: [String: ParsedSymptom] = [:]
        var activeOrder: [String] = []
        var negatedOrder: [String] = []

        // Sort aliases longest-first so "stomach cramps" beats "cramps" and "no appetite" matches cleanly.
        let aliasPairs: [(alias: String, concept: SymptomConcept)] = concepts
            .flatMap { c in c.aliases.map { ($0.lowercased(), c) } }
            .sorted { $0.alias.count > $1.alias.count }

        for clause in clauses {
            let lower = clause.lowercased()
            var occupied: [Range<String.Index>] = []

            struct Hit {
                let concept: SymptomConcept
                let phrase: String
                let range: Range<String.Index>
            }

            var hits: [Hit] = []
            for pair in aliasPairs {
                guard let regex = try? NSRegularExpression(pattern: #"(?<![a-z0-9])"# + NSRegularExpression.escapedPattern(for: pair.alias) + #"(?![a-z0-9])"#) else {
                    continue
                }
                let ns = lower as NSString
                for match in regex.matches(in: lower, range: NSRange(location: 0, length: ns.length)) {
                    guard let r = Range(match.range, in: lower) else { continue }
                    if occupied.contains(where: { $0.overlaps(r) }) { continue }
                    occupied.append(r)
                    hits.append(Hit(concept: pair.concept, phrase: String(lower[r]), range: r))
                }
            }

            hits.sort { $0.range.lowerBound < $1.range.lowerBound }
            let clauseSeverity = detectSeverity(in: lower, fallback: defaultSeverity)

            for hit in hits {
                // "no appetite" is itself a positive symptom concept, not negated appetite.
                let isInherentNoPhrase = hit.phrase.hasPrefix("no ")
                let negated = !isInherentNoPhrase && isNegated(hitRange: hit.range, in: lower)
                let localSeverity = detectLocalSeverity(near: hit.range, in: lower) ?? clauseSeverity
                let parsed = ParsedSymptom(
                    icpc3Code: hit.concept.icpc3Code,
                    name: hit.concept.displayName,
                    severity: localSeverity,
                    matchedPhrase: hit.phrase,
                    negated: negated
                )
                if negated {
                    if activeByCode[parsed.icpc3Code] == nil && negatedByCode[parsed.icpc3Code] == nil {
                        negatedByCode[parsed.icpc3Code] = parsed
                        negatedOrder.append(parsed.icpc3Code)
                    }
                } else {
                    // An explicit positive mention overrides an earlier negation in another clause.
                    negatedByCode.removeValue(forKey: parsed.icpc3Code)
                    negatedOrder.removeAll { $0 == parsed.icpc3Code }
                    if activeByCode[parsed.icpc3Code] == nil {
                        activeByCode[parsed.icpc3Code] = parsed
                        activeOrder.append(parsed.icpc3Code)
                    }
                }
            }
        }

        return SymptomParseResult(
            active: activeOrder.compactMap { activeByCode[$0] },
            negated: negatedOrder.compactMap { negatedByCode[$0] },
            vitals: vitals
        )
    }

    /// Splits text on sentence boundaries, semicolons, contrast conjunctions ("but", "however"),
    /// and commas that introduce a new clause, while keeping coordinated negation lists like
    /// "no fever or headache" together.
    private static func splitIntoClauses(_ text: String) -> [String] {
        let marked = text
            .replacingOccurrences(of: #"\b(?:but|however|though|although|yet|except)\b"#, with: " | ", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"[.;\n]+"#, with: " | ", options: .regularExpression)
            .replacingOccurrences(of: #",\s*"#, with: " | ", options: .regularExpression)
        return marked
            .components(separatedBy: "|")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func isNegated(hitRange: Range<String.Index>, in clause: String) -> Bool {
        let prefix = String(clause[clause.startIndex..<hitRange.lowerBound])
        // Look back up to ~48 characters inside the same clause so "no headache or dizziness" negates both.
        let window = prefix.count > 48 ? String(prefix.suffix(48)) : prefix
        for pat in negationPatterns {
            if window.range(of: pat, options: .regularExpression) != nil {
                return true
            }
        }
        // Post-negation in the same clause ("headache resolved", "nausea is gone").
        let suffix = String(clause[hitRange.upperBound..<clause.endIndex])
        let after = suffix.count > 24 ? String(suffix.prefix(24)) : suffix
        if after.range(of: #"^\s*(?:is\s+|has\s+)?(?:gone|resolved|cleared|stopped)\b"#, options: .regularExpression) != nil {
            return true
        }
        return false
    }

    private static func detectSeverity(in text: String, fallback: Int) -> Int {
        if let explicit = extractNumericSeverity(in: text) { return explicit }
        for item in severityWords {
            if text.range(of: item.pattern, options: .regularExpression) != nil {
                return item.score
            }
        }
        return max(1, min(10, fallback))
    }

    private static func detectLocalSeverity(near range: Range<String.Index>, in clause: String) -> Int? {
        let beforeStart = clause.index(range.lowerBound, offsetBy: -24, limitedBy: clause.startIndex) ?? clause.startIndex
        let afterEnd = clause.index(range.upperBound, offsetBy: 20, limitedBy: clause.endIndex) ?? clause.endIndex
        let local = String(clause[beforeStart..<afterEnd])
        if let explicit = extractNumericSeverity(in: local) { return explicit }
        for item in severityWords {
            if local.range(of: item.pattern, options: .regularExpression) != nil {
                return item.score
            }
        }
        return nil
    }

    private static func extractNumericSeverity(in text: String) -> Int? {
        let patterns = [
            #"\b(10|[1-9])\s*/\s*10\b"#,
            #"\b(?:severity|rated?|level)\s*[:=]?\s*(10|[1-9])\b"#,
        ]
        for pat in patterns {
            guard let regex = try? NSRegularExpression(pattern: pat, options: [.caseInsensitive]) else { continue }
            let ns = text as NSString
            if let m = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
               m.numberOfRanges >= 2,
               let num = Int(ns.substring(with: m.range(at: 1))),
               (1...10).contains(num) {
                return num
            }
        }
        return nil
    }

    private static func extractVitals(from text: String) -> [ParsedVitalHint] {
        var out: [ParsedVitalHint] = []
        let ns = text as NSString
        let full = NSRange(location: 0, length: ns.length)

        if let bpRegex = try? NSRegularExpression(pattern: #"\b(?:bp|blood pressure)\s*[:=]?\s*(\d{2,3})\s*/\s*(\d{2,3})\b"#, options: [.caseInsensitive]),
           let m = bpRegex.firstMatch(in: text, range: full), m.numberOfRanges >= 3 {
            let sys = ns.substring(with: m.range(at: 1))
            let dia = ns.substring(with: m.range(at: 2))
            out.append(ParsedVitalHint(kind: "Blood pressure", summary: "\(sys)/\(dia) mmHg"))
        }

        if let tempRegex = try? NSRegularExpression(pattern: #"\b(?:temp|temperature)\s*[:=]?\s*(\d{2,3}(?:\.\d)?)\s*°?\s*([fc])?\b"#, options: [.caseInsensitive]),
           let m = tempRegex.firstMatch(in: text, range: full), m.numberOfRanges >= 2 {
            let val = ns.substring(with: m.range(at: 1))
            let unit = (m.range(at: 2).location != NSNotFound ? ns.substring(with: m.range(at: 2)).uppercased() : "F")
            out.append(ParsedVitalHint(kind: "Temperature", summary: "\(val) °\(unit)"))
        }
        return out
    }
}
