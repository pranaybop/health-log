import Foundation

// Conservative on-device genotype parser and CPIC drug-gene coverage engine modeled on
// Mirobody's genomics & pharmacogenomics design:
// - Streams 23andMe, AncestryDNA, MyHeritage/FTDNA CSV, and VCF files on-device
// - Retains only curated pharmacogenomic / wellness rsIDs (raw full genome is never kept)
// - Reports exact array site coverage (called / missing / no-call) without guessing clinical
//   diplotypes or recommending medication changes.

public enum GenotypeFileFormat: String, Codable, Sendable {
    case twentyThreeAndMe = "23andMe"
    case ancestryDNA = "AncestryDNA"
    case csvArray = "MyHeritage / FTDNA CSV"
    case vcf = "VCF"
    case unknown = "Text"
}

public struct GenotypeCall: Codable, Sendable, Hashable, Identifiable {
    public var id: String { rsid }
    public var rsid: String
    public var chromosome: String
    public var position: Int?
    /// Normalized allele pair (e.g. "AG", "TT") or "--" when no-call.
    public var genotype: String

    public var isNoCall: Bool {
        let g = genotype.trimmingCharacters(in: .whitespacesAndNewlines)
        return g.isEmpty || g == "--" || g == "00" || g == "./." || g == ".|." || g.contains("?")
    }

    public init(rsid: String, chromosome: String, position: Int? = nil, genotype: String) {
        self.rsid = rsid.lowercased()
        self.chromosome = chromosome
        self.position = position
        self.genotype = genotype
    }
}

public struct GeneticMarkerDef: Sendable, Hashable, Identifiable {
    public var id: String { rsid }
    public let rsid: String
    public let gene: String
    public let alleleLabel: String
    public let variantAllele: String
    public let summary: String
}

public struct CPICRule: Sendable, Hashable, Identifiable {
    public var id: String { "\(gene)::\(drugs.first ?? "")" }
    public let gene: String
    public let cpicLevel: String
    public let drugs: [String]
    public let requiredRsids: [String]
    public let summary: String
    public let guidelineURL: String
}

public struct CPICEvaluation: Sendable, Hashable, Identifiable {
    public var id: String { rule.id }
    public let rule: CPICRule
    public let calledSites: [GenotypeCall]
    public let noCallRsids: [String]
    public let missingRsids: [String]
    public let variantDetected: Bool

    public var coverageLabel: String {
        "\(calledSites.count)/\(rule.requiredRsids.count) defining site\(rule.requiredRsids.count == 1 ? "" : "s") called"
    }

    public var statusLabel: String {
        if calledSites.isEmpty { return "Not covered on upload" }
        if !missingRsids.isEmpty || !noCallRsids.isEmpty {
            return variantDetected ? "Partial coverage · variant seen" : "Partial coverage · undetermined"
        }
        return variantDetected ? "Variant allele present" : "No listed variant seen"
    }
}

public struct GenotypeImportSummary: Codable, Sendable, Equatable {
    public var filename: String
    public var format: GenotypeFileFormat
    public var importedOn: String
    public var totalRowsScanned: Int
    public var calls: [GenotypeCall]

    public init(filename: String, format: GenotypeFileFormat, importedOn: String = LogTime.today(), totalRowsScanned: Int, calls: [GenotypeCall]) {
        self.filename = filename
        self.format = format
        self.importedOn = importedOn
        self.totalRowsScanned = totalRowsScanned
        self.calls = calls
    }
}

public enum GeneticsCatalog {
    public static let safetyDisclaimer =
        "CPIC levels indicate an official gene-drug guideline exists. Consumer DNA arrays cannot establish allele phasing, copy number, or exclude untyped variants; missing or no-call sites never imply a normal metabolizer result. Never change or stop any medication without a clinician and clinical-grade testing."

    public static let markers: [GeneticMarkerDef] = [
        GeneticMarkerDef(rsid: "rs4244285", gene: "CYP2C19", alleleLabel: "*2", variantAllele: "A", summary: "Loss-of-function splicing variant"),
        GeneticMarkerDef(rsid: "rs4986893", gene: "CYP2C19", alleleLabel: "*3", variantAllele: "A", summary: "Loss-of-function stop-gain variant"),
        GeneticMarkerDef(rsid: "rs12248560", gene: "CYP2C19", alleleLabel: "*17", variantAllele: "T", summary: "Increased transcription variant"),
        GeneticMarkerDef(rsid: "rs1799853", gene: "CYP2C9", alleleLabel: "*2", variantAllele: "T", summary: "Decreased-function CYP2C9 variant"),
        GeneticMarkerDef(rsid: "rs1057910", gene: "CYP2C9", alleleLabel: "*3", variantAllele: "C", summary: "Decreased-function CYP2C9 variant"),
        GeneticMarkerDef(rsid: "rs9923231", gene: "VKORC1", alleleLabel: "-1639G>A", variantAllele: "T", summary: "Promoter variant affecting warfarin sensitivity"),
        GeneticMarkerDef(rsid: "rs4149056", gene: "SLCO1B1", alleleLabel: "*5 (c.521T>C)", variantAllele: "C", summary: "Decreased hepatic statin transporter function"),
        GeneticMarkerDef(rsid: "rs2231142", gene: "ABCG2", alleleLabel: "c.421C>A", variantAllele: "T", summary: "Reduced efflux transporter activity (rosuvastatin, allopurinol)"),
        GeneticMarkerDef(rsid: "rs776746", gene: "CYP3A5", alleleLabel: "*3", variantAllele: "C", summary: "Common non-expresser splicing variant"),
        GeneticMarkerDef(rsid: "rs3918290", gene: "DPYD", alleleLabel: "*2A", variantAllele: "T", summary: "No-function fluoropyrimidine metabolism variant"),
        GeneticMarkerDef(rsid: "rs55886062", gene: "DPYD", alleleLabel: "*13", variantAllele: "C", summary: "No-function DPYD variant"),
        GeneticMarkerDef(rsid: "rs67376798", gene: "DPYD", alleleLabel: "c.2846A>T", variantAllele: "A", summary: "Decreased-function DPYD variant"),
        GeneticMarkerDef(rsid: "rs1142345", gene: "TPMT", alleleLabel: "*3C", variantAllele: "C", summary: "No-function thiopurine methyltransferase variant"),
        GeneticMarkerDef(rsid: "rs1800460", gene: "TPMT", alleleLabel: "*3B", variantAllele: "T", summary: "No-function TPMT variant"),
        GeneticMarkerDef(rsid: "rs1800462", gene: "TPMT", alleleLabel: "*2", variantAllele: "G", summary: "No-function TPMT variant"),
        GeneticMarkerDef(rsid: "rs762551", gene: "CYP1A2", alleleLabel: "*1F", variantAllele: "C", summary: "Caffeine metabolism rate marker (informational)"),
        GeneticMarkerDef(rsid: "rs1801133", gene: "MTHFR", alleleLabel: "C677T", variantAllele: "A", summary: "Thermolabile folate enzyme variant (informational)"),
        GeneticMarkerDef(rsid: "rs1801131", gene: "MTHFR", alleleLabel: "A1298C", variantAllele: "G", summary: "Secondary MTHFR folate variant (informational)"),
        GeneticMarkerDef(rsid: "rs4988235", gene: "MCM6/LCT", alleleLabel: "-13910C>T", variantAllele: "G", summary: "Adult lactase persistence marker (informational)"),
    ]

    public static let curatedRsidSet: Set<String> = Set(markers.map(\.rsid))

    public static let markersByRsid: [String: GeneticMarkerDef] = {
        Dictionary(uniqueKeysWithValues: markers.map { ($0.rsid, $0) })
    }()

    public static let cpicRules: [CPICRule] = [
        CPICRule(
            gene: "SLCO1B1",
            cpicLevel: "CPIC A",
            drugs: ["simvastatin", "atorvastatin", "rosuvastatin", "pravastatin", "lovastatin", "statins", "statin"],
            requiredRsids: ["rs4149056"],
            summary: "Statin-associated musculoskeletal symptom risk depends on SLCO1B1 transporter function.",
            guidelineURL: "https://cpicpgx.org/guidelines/cpic-guideline-for-statins/"
        ),
        CPICRule(
            gene: "ABCG2",
            cpicLevel: "CPIC A",
            drugs: ["rosuvastatin", "allopurinol"],
            requiredRsids: ["rs2231142"],
            summary: "ABCG2 c.421C>A affects rosuvastatin exposure and allopurinol response.",
            guidelineURL: "https://cpicpgx.org/guidelines/cpic-guideline-for-statins/"
        ),
        CPICRule(
            gene: "CYP2C19",
            cpicLevel: "CPIC A",
            drugs: ["clopidogrel", "omeprazole", "pantoprazole", "lansoprazole", "escitalopram", "sertraline", "citalopram", "voriconazole"],
            requiredRsids: ["rs4244285", "rs4986893", "rs12248560"],
            summary: "CYP2C19 governs activation of clopidogrel and clearance of PPIs and several SSRIs.",
            guidelineURL: "https://cpicpgx.org/guidelines/cpic-guideline-for-clopidogrel-and-cyp2c19/"
        ),
        CPICRule(
            gene: "CYP2C9",
            cpicLevel: "CPIC A",
            drugs: ["ibuprofen", "celecoxib", "meloxicam", "flurbiprofen", "piroxicam", "warfarin", "phenytoin"],
            requiredRsids: ["rs1799853", "rs1057910"],
            summary: "CYP2C9 affects NSAID clearance and warfarin dosing sensitivity.",
            guidelineURL: "https://cpicpgx.org/guidelines/cpic-guideline-for-nsaids-based-on-cyp2c9-genotype/"
        ),
        CPICRule(
            gene: "VKORC1",
            cpicLevel: "CPIC A",
            drugs: ["warfarin"],
            requiredRsids: ["rs9923231"],
            summary: "VKORC1 promoter genotype strongly influences warfarin target sensitivity.",
            guidelineURL: "https://cpicpgx.org/guidelines/guideline-for-warfarin-and-cyp2c9-and-vkorc1/"
        ),
        CPICRule(
            gene: "CYP3A5",
            cpicLevel: "CPIC A",
            drugs: ["tacrolimus"],
            requiredRsids: ["rs776746"],
            summary: "CYP3A5 expresser status alters tacrolimus starting dose requirements.",
            guidelineURL: "https://cpicpgx.org/guidelines/guideline-for-tacrolimus-and-cyp3a5/"
        ),
        CPICRule(
            gene: "DPYD",
            cpicLevel: "CPIC A",
            drugs: ["fluorouracil", "capecitabine", "5-fu"],
            requiredRsids: ["rs3918290", "rs55886062", "rs67376798"],
            summary: "DPYD deficiency increases severe toxicity risk with fluoropyrimidine chemotherapy.",
            guidelineURL: "https://cpicpgx.org/guidelines/guideline-for-fluoropyrimidines-and-dpyd/"
        ),
        CPICRule(
            gene: "TPMT",
            cpicLevel: "CPIC A",
            drugs: ["azathioprine", "mercaptopurine", "thioguanine"],
            requiredRsids: ["rs1142345", "rs1800460", "rs1800462"],
            summary: "TPMT activity guides thiopurine dosing to reduce myelosuppression risk.",
            guidelineURL: "https://cpicpgx.org/guidelines/guideline-for-thiopurines-and-tpmt/"
        ),
        CPICRule(
            gene: "CYP1A2",
            cpicLevel: "Info",
            drugs: ["caffeine", "coffee"],
            requiredRsids: ["rs762551"],
            summary: "Informational trait marker associated with caffeine metabolism rate (not a CPIC prescribing guideline).",
            guidelineURL: "https://cpicpgx.org/"
        ),
        CPICRule(
            gene: "MTHFR",
            cpicLevel: "Info",
            drugs: ["folate", "methylfolate", "folic acid"],
            requiredRsids: ["rs1801133", "rs1801131"],
            summary: "Informational folate-pathway markers (CPIC does not publish a prescribing guideline for MTHFR).",
            guidelineURL: "https://cpicpgx.org/"
        ),
        CPICRule(
            gene: "MCM6/LCT",
            cpicLevel: "Info",
            drugs: ["lactose", "dairy"],
            requiredRsids: ["rs4988235"],
            summary: "Informational adult lactase persistence marker.",
            guidelineURL: "https://cpicpgx.org/"
        ),
    ]
}

public enum GeneticsParser {
    /// Parses a consumer genotype export (23andMe, AncestryDNA, MyHeritage/FTDNA CSV) or VCF,
    /// keeping only curated panel rsIDs so full raw genomes stay off disk.
    public static func parse(text: String, filename: String, targetRsids: Set<String> = GeneticsCatalog.curatedRsidSet) -> GenotypeImportSummary {
        var format: GenotypeFileFormat = .unknown
        var totalRows = 0
        var callsByRsid: [String: GenotypeCall] = [:]

        text.enumerateLines { rawLine, _ in
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { return }
            if line.hasPrefix("##fileformat=VCF") || line.hasPrefix("#CHROM") {
                format = .vcf
                return
            }
            if line.hasPrefix("#") {
                let lower = line.lowercased()
                if lower.contains("23andme") { format = .twentyThreeAndMe }
                else if lower.contains("ancestrydna") { format = .ancestryDNA }
                return
            }
            let lower = line.lowercased()
            if lower.hasPrefix("rsid") || lower.hasPrefix("\"rsid\"") {
                if lower.contains("allele1") && lower.contains("allele2") { format = .ancestryDNA }
                else if line.contains(",") { format = .csvArray }
                else { format = .twentyThreeAndMe }
                return
            }

            if format == .vcf {
                totalRows += 1
                if let call = parseVCFLine(line, targetRsids: targetRsids) {
                    callsByRsid[call.rsid] = call
                }
                return
            }

            if line.contains(",") && !line.contains("\t") {
                if format == .unknown { format = .csvArray }
                totalRows += 1
                if let call = parseCSVLine(line, targetRsids: targetRsids) {
                    callsByRsid[call.rsid] = call
                }
                return
            }

            // Tab- or whitespace-separated (23andMe 4 columns or AncestryDNA 5 columns).
            let cols = line.split(whereSeparator: { $0 == "\t" || $0 == " " }).map(String.init)
            guard cols.count >= 4 else { return }
            totalRows += 1
            let rsid = cols[0].lowercased()
            guard targetRsids.contains(rsid) else { return }
            let chrom = cols[1]
            let pos = Int(cols[2])
            let gt: String
            if cols.count >= 5 {
                if format == .unknown { format = .ancestryDNA }
                gt = normalizeGenotype(cols[3] + cols[4])
            } else {
                if format == .unknown { format = .twentyThreeAndMe }
                gt = normalizeGenotype(cols[3])
            }
            callsByRsid[rsid] = GenotypeCall(rsid: rsid, chromosome: chrom, position: pos, genotype: gt)
        }

        let ordered = GeneticsCatalog.markers.compactMap { callsByRsid[$0.rsid] }
        return GenotypeImportSummary(
            filename: filename,
            format: format,
            importedOn: LogTime.today(),
            totalRowsScanned: totalRows,
            calls: ordered
        )
    }

    private static func parseCSVLine(_ line: String, targetRsids: Set<String>) -> GenotypeCall? {
        let cols = line.split(separator: ",").map {
            $0.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\"")))
        }
        guard cols.count >= 4 else { return nil }
        let rsid = cols[0].lowercased()
        guard targetRsids.contains(rsid) else { return nil }
        return GenotypeCall(rsid: rsid, chromosome: cols[1], position: Int(cols[2]), genotype: normalizeGenotype(cols[3]))
    }

    private static func parseVCFLine(_ line: String, targetRsids: Set<String>) -> GenotypeCall? {
        let cols = line.split(separator: "\t").map(String.init)
        guard cols.count >= 10 else { return nil }
        let ids = cols[2].lowercased().split(separator: ";").map(String.init)
        guard let rsid = ids.first(where: { targetRsids.contains($0) }) else { return nil }
        let ref = cols[3].uppercased()
        let alts = cols[4].uppercased().split(separator: ",").map(String.init)
        let alleles = [ref] + alts
        let formatFields = cols[8].split(separator: ":").map(String.init)
        let sampleFields = cols[9].split(separator: ":").map(String.init)
        guard let gtIdx = formatFields.firstIndex(of: "GT"), gtIdx < sampleFields.count else { return nil }
        let gtToken = sampleFields[gtIdx]
        if gtToken.contains(".") {
            return GenotypeCall(rsid: rsid, chromosome: cols[0], position: Int(cols[1]), genotype: "--")
        }
        let indices = gtToken.split(whereSeparator: { $0 == "/" || $0 == "|" }).compactMap { Int($0) }
        guard !indices.isEmpty else { return nil }
        let bases = indices.compactMap { idx -> String? in
            idx >= 0 && idx < alleles.count ? alleles[idx] : nil
        }
        guard bases.count == indices.count else { return nil }
        return GenotypeCall(rsid: rsid, chromosome: cols[0], position: Int(cols[1]), genotype: normalizeGenotype(bases.joined()))
    }

    private static func normalizeGenotype(_ raw: String) -> String {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            .replacingOccurrences(of: "/", with: "")
            .replacingOccurrences(of: "|", with: "")
        if cleaned.isEmpty || cleaned == "--" || cleaned == "00" || cleaned == "NN" { return "--" }
        return cleaned
    }
}

public enum GeneticsEngine {
    /// Evaluates CPIC drug-gene guidelines against the user's called markers, filtered by optional
    /// drug name, gene symbol, or rsID query.
    public static func evaluate(calls: [GenotypeCall], query: String = "") -> [CPICEvaluation] {
        let byRsid = Dictionary(uniqueKeysWithValues: calls.map { ($0.rsid.lowercased(), $0) })
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        let matchingRules = GeneticsCatalog.cpicRules.filter { rule in
            guard !needle.isEmpty else { return true }
            if rule.gene.lowercased().contains(needle) { return true }
            if rule.drugs.contains(where: { $0.lowercased().contains(needle) || needle.contains($0.lowercased()) }) { return true }
            if rule.requiredRsids.contains(where: { $0.lowercased().contains(needle) }) { return true }
            return false
        }

        return matchingRules.map { rule in
            var called: [GenotypeCall] = []
            var noCalls: [String] = []
            var missing: [String] = []
            var sawVariant = false

            for rsid in rule.requiredRsids {
                if let c = byRsid[rsid] {
                    if c.isNoCall {
                        noCalls.append(rsid)
                    } else {
                        called.append(c)
                        if let def = GeneticsCatalog.markersByRsid[rsid],
                           c.genotype.uppercased().contains(def.variantAllele.uppercased()) {
                            sawVariant = true
                        }
                    }
                } else {
                    missing.append(rsid)
                }
            }

            return CPICEvaluation(
                rule: rule,
                calledSites: called,
                noCallRsids: noCalls,
                missingRsids: missing,
                variantDetected: sawVariant
            )
        }
    }
}
