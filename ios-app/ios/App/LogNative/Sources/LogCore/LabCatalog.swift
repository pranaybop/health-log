import Foundation

// Deterministic offline biomarker catalog and UCUM-style unit converter, inspired by
// Mirobody's LOINC + UCUM standardization layer. Every code, molar mass, and refusal rule
// is resolved locally with zero model calls so readings across labs merge cleanly.

public enum LabPanel: String, CaseIterable, Codable, Sendable, Identifiable {
    case lipids = "Lipids"
    case metabolic = "Metabolic"
    case liver = "Liver"
    case kidney = "Kidney"
    case bloodCount = "Blood Count"
    case thyroid = "Thyroid"
    case hormones = "Hormones"
    case vitaminsIron = "Vitamins & Iron"
    case inflammation = "Inflammation"
    case other = "Other"

    public var id: String { rawValue }
}

public struct LabAnalyte: Sendable, Hashable, Identifiable {
    public let id: String
    public let loinc: String
    public let name: String
    public let panel: LabPanel
    public let canonicalUnit: String
    public let refLow: Double?
    public let refHigh: Double?
    /// Molecular weight in g/mol for analytes with an exact or conventional mass <-> molar factor.
    /// Nil when mass <-> molar conversion is clinically invalid (for example Lp(a) or ferritin).
    public let molarMass: Double?
    /// Explanation shown when a user imports a molar/mass unit that cannot safely convert.
    public let molarRefusalNote: String?
    public let isMonovalentIon: Bool
    public let digits: Int
    public let aliases: [String]

    public init(
        id: String,
        loinc: String,
        name: String,
        panel: LabPanel,
        canonicalUnit: String,
        refLow: Double? = nil,
        refHigh: Double? = nil,
        molarMass: Double? = nil,
        molarRefusalNote: String? = nil,
        isMonovalentIon: Bool = false,
        digits: Int = 1,
        aliases: [String] = []
    ) {
        self.id = id
        self.loinc = loinc
        self.name = name
        self.panel = panel
        self.canonicalUnit = canonicalUnit
        self.refLow = refLow
        self.refHigh = refHigh
        self.molarMass = molarMass
        self.molarRefusalNote = molarRefusalNote
        self.isMonovalentIon = isMonovalentIon
        self.digits = digits
        self.aliases = aliases
    }
}

public struct LabResolution: Sendable, Equatable {
    public let analyte: LabAnalyte?
    public let rejectedAsCategory: Bool
    public let normalizedQuery: String

    public var resolved: Bool { analyte != nil }
}

public struct LabUnitResult: Sendable, Equatable {
    public let value: Double
    public let unit: String
    public let converted: Bool
    public let note: String?
}

public enum LabCatalog {
    /// Broad panel headers or categories that name a group of tests rather than one measurement.
    /// Leaving them unresolved prevents a header line from corrupting a single biomarker trend.
    private static let categoryTerms: Set<String> = [
        "lipid panel", "lipids", "blood lipids", "lipid profile", "cholesterol panel",
        "comprehensive metabolic panel", "basic metabolic panel", "metabolic panel", "cmp", "bmp",
        "complete blood count", "cbc", "cbc with differential", "cbc with diff", "hemogram",
        "hepatic function panel", "liver panel", "liver function", "liver function tests", "lft",
        "renal panel", "kidney panel", "renal function", "electrolyte panel", "electrolytes",
        "thyroid panel", "thyroid function", "iron panel", "iron studies", "hormone panel",
        "urinalysis", "ua", "cardiac panel", "inflammation panel", "vitamins", "blood count",
        "血脂", "肝功能", "肾功能", "血常规", "甲功"
    ]

    /// Core adult clinical biomarkers with LOINC codes, canonical US reporting units,
    /// typical reference ranges, and IUPAC / clinical-convention molar masses.
    public static let analytes: [LabAnalyte] = [
        // Lipids
        LabAnalyte(id: "total_cholesterol", loinc: "2093-3", name: "Total Cholesterol", panel: .lipids,
                   canonicalUnit: "mg/dL", refLow: nil, refHigh: 200, molarMass: 386.65, digits: 0,
                   aliases: ["cholesterol", "cholesterol total", "total chol", "tc", "serum cholesterol", "chol total", "总胆固醇"]),
        LabAnalyte(id: "ldl_c", loinc: "13457-7", name: "LDL Cholesterol", panel: .lipids,
                   canonicalUnit: "mg/dL", refLow: nil, refHigh: 100, molarMass: 386.65, digits: 0,
                   aliases: ["ldl", "ldl c", "ldl chol", "ldl cholesterol calc", "ldl cholesterol calculated", "ldl cholesterol direct", "low density lipoprotein", "low density lipoprotein cholesterol", "低密度脂蛋白胆固醇"]),
        LabAnalyte(id: "hdl_c", loinc: "2085-9", name: "HDL Cholesterol", panel: .lipids,
                   canonicalUnit: "mg/dL", refLow: 40, refHigh: nil, molarMass: 386.65, digits: 0,
                   aliases: ["hdl", "hdl c", "hdl chol", "high density lipoprotein", "high density lipoprotein cholesterol", "高密度脂蛋白胆固醇"]),
        LabAnalyte(id: "triglycerides", loinc: "2571-8", name: "Triglycerides", panel: .lipids,
                   canonicalUnit: "mg/dL", refLow: nil, refHigh: 150, molarMass: 885.40, digits: 0,
                   aliases: ["triglyceride", "trig", "trigs", "tg", "甘油三酯"]),
        LabAnalyte(id: "non_hdl_c", loinc: "43396-1", name: "Non-HDL Cholesterol", panel: .lipids,
                   canonicalUnit: "mg/dL", refLow: nil, refHigh: 130, molarMass: 386.65, digits: 0,
                   aliases: ["non hdl", "non hdl c", "non hdl chol", "non-hdl cholesterol", "cholesterol non hdl"]),
        LabAnalyte(id: "vldl_c", loinc: "13458-5", name: "VLDL Cholesterol", panel: .lipids,
                   canonicalUnit: "mg/dL", refLow: 5, refHigh: 40, molarMass: 386.65, digits: 0,
                   aliases: ["vldl", "vldl c", "vldl cholesterol cal", "vldl cholesterol calculated"]),
        LabAnalyte(id: "apob", loinc: "1884-6", name: "Apolipoprotein B", panel: .lipids,
                   canonicalUnit: "mg/dL", refLow: nil, refHigh: 90, molarMass: nil,
                   molarRefusalNote: "ApoB is reported by mass; molar conversions are not standardized across assays.",
                   digits: 0, aliases: ["apo b", "apob", "apolipoprotein b 100", "apo b 100"]),
        LabAnalyte(id: "lpa", loinc: "10835-7", name: "Lipoprotein (a)", panel: .lipids,
                   canonicalUnit: "nmol/L", refLow: nil, refHigh: 75, molarMass: nil,
                   molarRefusalNote: "Lp(a) mass (mg/dL) and molar (nmol/L) values cannot be converted because apo(a) particle size varies by person.",
                   digits: 0, aliases: ["lp a", "lp(a)", "lpa", "lipoprotein a", "lipoprotein little a"]),

        // Metabolic
        LabAnalyte(id: "hba1c", loinc: "4548-4", name: "Hemoglobin A1c", panel: .metabolic,
                   canonicalUnit: "%", refLow: 4.0, refHigh: 5.6, molarMass: nil, digits: 1,
                   aliases: ["a1c", "hba1c", "hb a1c", "glycated hemoglobin", "glycosylated hemoglobin", "hemoglobin a1c", "糖化血红蛋白"]),
        LabAnalyte(id: "glucose", loinc: "2345-7", name: "Glucose", panel: .metabolic,
                   canonicalUnit: "mg/dL", refLow: 65, refHigh: 99, molarMass: 180.16, digits: 0,
                   aliases: ["fasting glucose", "blood glucose", "serum glucose", "plasma glucose", "fasting blood glucose", "fasting plasma glucose", "glucose fasting", "blood sugar", "空腹血糖", "血糖"]),
        LabAnalyte(id: "insulin", loinc: "20448-7", name: "Fasting Insulin", panel: .metabolic,
                   canonicalUnit: "uIU/mL", refLow: 2.0, refHigh: 19.6, molarMass: 5808.0, digits: 1,
                   aliases: ["insulin", "insulin fasting", "serum insulin", "空腹胰岛素"]),
        LabAnalyte(id: "uric_acid", loinc: "3084-1", name: "Uric Acid", panel: .metabolic,
                   canonicalUnit: "mg/dL", refLow: 3.5, refHigh: 7.2, molarMass: 168.11, digits: 1,
                   aliases: ["urate", "serum uric acid", "尿酸"]),
        LabAnalyte(id: "c_peptide", loinc: "1986-9", name: "C-Peptide", panel: .metabolic,
                   canonicalUnit: "ng/mL", refLow: 0.8, refHigh: 3.85, molarMass: 3020.3, digits: 2,
                   aliases: ["c peptide", "cpeptide"]),

        // Liver
        LabAnalyte(id: "alt", loinc: "1742-6", name: "ALT (SGPT)", panel: .liver,
                   canonicalUnit: "U/L", refLow: 7, refHigh: 46, digits: 0,
                   aliases: ["alt", "sgpt", "alanine aminotransferase", "alanine transaminase", "alt sgpt", "谷丙转氨酶"]),
        LabAnalyte(id: "ast", loinc: "1920-8", name: "AST (SGOT)", panel: .liver,
                   canonicalUnit: "U/L", refLow: 10, refHigh: 40, digits: 0,
                   aliases: ["ast", "sgot", "aspartate aminotransferase", "aspartate transaminase", "ast sgot", "谷草转氨酶"]),
        LabAnalyte(id: "alp", loinc: "6768-6", name: "Alkaline Phosphatase", panel: .liver,
                   canonicalUnit: "U/L", refLow: 36, refHigh: 130, digits: 0,
                   aliases: ["alp", "alk phos", "alkaline phos", "alkaline phosphatase"]),
        LabAnalyte(id: "ggt", loinc: "2324-2", name: "GGT", panel: .liver,
                   canonicalUnit: "U/L", refLow: 3, refHigh: 65, digits: 0,
                   aliases: ["gamma gt", "gamma glutamyl transferase", "gamma glutamyltransferase", "ggtp"]),
        LabAnalyte(id: "bilirubin_total", loinc: "1975-2", name: "Total Bilirubin", panel: .liver,
                   canonicalUnit: "mg/dL", refLow: 0.2, refHigh: 1.2, molarMass: 584.66, digits: 2,
                   aliases: ["bilirubin", "bilirubin total", "t bili", "tbili", "总胆红素"]),
        LabAnalyte(id: "albumin", loinc: "1751-7", name: "Albumin", panel: .liver,
                   canonicalUnit: "g/dL", refLow: 3.6, refHigh: 5.1, digits: 1,
                   aliases: ["serum albumin", "alb", "白蛋白"]),
        LabAnalyte(id: "total_protein", loinc: "2885-2", name: "Total Protein", panel: .liver,
                   canonicalUnit: "g/dL", refLow: 6.1, refHigh: 8.1, digits: 1,
                   aliases: ["protein total", "serum total protein", "tp"]),

        // Kidney & Electrolytes
        LabAnalyte(id: "creatinine", loinc: "2160-0", name: "Creatinine", panel: .kidney,
                   canonicalUnit: "mg/dL", refLow: 0.6, refHigh: 1.35, molarMass: 113.12, digits: 2,
                   aliases: ["serum creatinine", "creat", "cr", "肌酐"]),
        LabAnalyte(id: "egfr", loinc: "98979-8", name: "eGFR", panel: .kidney,
                   canonicalUnit: "mL/min/1.73m2", refLow: 60, refHigh: nil, digits: 0,
                   aliases: ["gfr", "egfr", "estimated gfr", "egfr non african american", "egfr ckd epi", "egfr cr"]),
        LabAnalyte(id: "bun", loinc: "3094-0", name: "BUN (Urea Nitrogen)", panel: .kidney,
                   canonicalUnit: "mg/dL", refLow: 7, refHigh: 25, molarMass: 28.02, digits: 0,
                   aliases: ["bun", "urea nitrogen", "blood urea nitrogen"]),
        LabAnalyte(id: "cystatin_c", loinc: "33863-2", name: "Cystatin C", panel: .kidney,
                   canonicalUnit: "mg/L", refLow: 0.53, refHigh: 0.95, digits: 2,
                   aliases: ["cystatin c", "cystatin"]),
        LabAnalyte(id: "sodium", loinc: "2951-2", name: "Sodium", panel: .kidney,
                   canonicalUnit: "mmol/L", refLow: 135, refHigh: 146, molarMass: 22.990, isMonovalentIon: true, digits: 0,
                   aliases: ["na", "serum sodium", "sodium na"]),
        LabAnalyte(id: "potassium", loinc: "2823-3", name: "Potassium", panel: .kidney,
                   canonicalUnit: "mmol/L", refLow: 3.5, refHigh: 5.3, molarMass: 39.098, isMonovalentIon: true, digits: 1,
                   aliases: ["k", "serum potassium", "potassium k"]),
        LabAnalyte(id: "chloride", loinc: "2075-0", name: "Chloride", panel: .kidney,
                   canonicalUnit: "mmol/L", refLow: 98, refHigh: 110, molarMass: 35.45, isMonovalentIon: true, digits: 0,
                   aliases: ["cl", "serum chloride", "chloride cl"]),
        LabAnalyte(id: "co2", loinc: "2028-9", name: "Carbon Dioxide (CO2)", panel: .kidney,
                   canonicalUnit: "mmol/L", refLow: 20, refHigh: 32, isMonovalentIon: true, digits: 0,
                   aliases: ["co2", "bicarbonate", "hco3", "carbon dioxide", "carbon dioxide total"]),
        LabAnalyte(id: "calcium", loinc: "17861-6", name: "Calcium", panel: .kidney,
                   canonicalUnit: "mg/dL", refLow: 8.6, refHigh: 10.3, molarMass: 40.08, digits: 1,
                   aliases: ["ca", "serum calcium", "calcium total"]),
        LabAnalyte(id: "magnesium", loinc: "19123-9", name: "Magnesium", panel: .kidney,
                   canonicalUnit: "mg/dL", refLow: 1.5, refHigh: 2.5, molarMass: 24.305, digits: 1,
                   aliases: ["mg", "serum magnesium", "magnesium serum"]),

        // Complete Blood Count
        LabAnalyte(id: "hemoglobin", loinc: "718-7", name: "Hemoglobin", panel: .bloodCount,
                   canonicalUnit: "g/dL", refLow: 13.2, refHigh: 17.1, molarMass: 16114.5, digits: 1,
                   aliases: ["hgb", "hb", "haemoglobin", "血红蛋白", "ヘモグロビン"]),
        LabAnalyte(id: "hematocrit", loinc: "4544-3", name: "Hematocrit", panel: .bloodCount,
                   canonicalUnit: "%", refLow: 38.5, refHigh: 50.0, digits: 1,
                   aliases: ["hct", "packed cell volume", "pcv"]),
        LabAnalyte(id: "wbc", loinc: "6690-2", name: "White Blood Cells", panel: .bloodCount,
                   canonicalUnit: "K/uL", refLow: 3.8, refHigh: 10.8, digits: 1,
                   aliases: ["wbc", "wbc count", "white blood cell count", "leukocytes", "leukocyte count", "白细胞"]),
        LabAnalyte(id: "rbc", loinc: "789-8", name: "Red Blood Cells", panel: .bloodCount,
                   canonicalUnit: "M/uL", refLow: 4.2, refHigh: 5.8, digits: 2,
                   aliases: ["rbc", "rbc count", "red blood cell count", "erythrocytes", "红细胞"]),
        LabAnalyte(id: "platelets", loinc: "777-3", name: "Platelets", panel: .bloodCount,
                   canonicalUnit: "K/uL", refLow: 140, refHigh: 400, digits: 0,
                   aliases: ["plt", "platelet count", "platelets count", "血小板"]),
        LabAnalyte(id: "mcv", loinc: "787-2", name: "MCV", panel: .bloodCount,
                   canonicalUnit: "fL", refLow: 80, refHigh: 100, digits: 1,
                   aliases: ["mean corpuscular volume"]),
        LabAnalyte(id: "mch", loinc: "785-6", name: "MCH", panel: .bloodCount,
                   canonicalUnit: "pg", refLow: 27, refHigh: 33, digits: 1,
                   aliases: ["mean corpuscular hemoglobin"]),
        LabAnalyte(id: "mchc", loinc: "786-4", name: "MCHC", panel: .bloodCount,
                   canonicalUnit: "g/dL", refLow: 32, refHigh: 36, digits: 1,
                   aliases: ["mean corpuscular hemoglobin concentration"]),
        LabAnalyte(id: "rdw", loinc: "788-0", name: "RDW", panel: .bloodCount,
                   canonicalUnit: "%", refLow: 11.0, refHigh: 15.0, digits: 1,
                   aliases: ["rdw cv", "red cell distribution width"]),

        // Thyroid
        LabAnalyte(id: "tsh", loinc: "3016-3", name: "TSH", panel: .thyroid,
                   canonicalUnit: "mIU/L", refLow: 0.40, refHigh: 4.50, digits: 2,
                   aliases: ["thyroid stimulating hormone", "tsh 3rd generation", "tsh w reflex to free t4", "tsh sensitive"]),
        LabAnalyte(id: "free_t4", loinc: "3024-7", name: "Free T4", panel: .thyroid,
                   canonicalUnit: "ng/dL", refLow: 0.8, refHigh: 1.8, molarMass: 776.87, digits: 2,
                   aliases: ["ft4", "t4 free", "free thyroxine", "thyroxine free"]),
        LabAnalyte(id: "free_t3", loinc: "3051-0", name: "Free T3", panel: .thyroid,
                   canonicalUnit: "pg/mL", refLow: 2.3, refHigh: 4.2, molarMass: 650.98, digits: 1,
                   aliases: ["ft3", "t3 free", "free triiodothyronine", "triiodothyronine free"]),

        // Hormones
        LabAnalyte(id: "testosterone_total", loinc: "2986-8", name: "Total Testosterone", panel: .hormones,
                   canonicalUnit: "ng/dL", refLow: 250, refHigh: 1100, molarMass: 288.43, digits: 0,
                   aliases: ["testosterone", "testosterone total", "testosterone serum", "total test", "testosterone lc ms"]),
        LabAnalyte(id: "testosterone_free", loinc: "2991-8", name: "Free Testosterone", panel: .hormones,
                   canonicalUnit: "pg/mL", refLow: 46, refHigh: 224, molarMass: 288.43, digits: 1,
                   aliases: ["free testosterone", "testosterone free", "free test"]),
        LabAnalyte(id: "estradiol", loinc: "2243-4", name: "Estradiol (E2)", panel: .hormones,
                   canonicalUnit: "pg/mL", refLow: 10, refHigh: 42, molarMass: 272.39, digits: 1,
                   aliases: ["estradiol", "e2", "estradiol ultrasensitive", "estradiol sensitive"]),
        LabAnalyte(id: "shbg", loinc: "13967-5", name: "SHBG", panel: .hormones,
                   canonicalUnit: "nmol/L", refLow: 10, refHigh: 50, digits: 1,
                   aliases: ["sex hormone binding globulin"]),
        LabAnalyte(id: "dhea_s", loinc: "2191-5", name: "DHEA-Sulfate", panel: .hormones,
                   canonicalUnit: "ug/dL", refLow: 100, refHigh: 450, molarMass: 368.49, digits: 0,
                   aliases: ["dhea s", "dhea sulfate", "dheas", "dehydroepiandrosterone sulfate"]),
        LabAnalyte(id: "cortisol", loinc: "2143-6", name: "Cortisol", panel: .hormones,
                   canonicalUnit: "ug/dL", refLow: 4.0, refHigh: 22.0, molarMass: 362.47, digits: 1,
                   aliases: ["cortisol am", "cortisol total", "serum cortisol", "morning cortisol"]),
        LabAnalyte(id: "igf1", loinc: "2484-4", name: "IGF-1", panel: .hormones,
                   canonicalUnit: "ng/mL", refLow: 83, refHigh: 233, molarMass: 7648.72, digits: 0,
                   aliases: ["igf 1", "igf1", "insulin like growth factor 1", "insulin like growth factor i", "somatomedin c"]),
        LabAnalyte(id: "psa", loinc: "2857-1", name: "PSA", panel: .hormones,
                   canonicalUnit: "ng/mL", refLow: nil, refHigh: 4.0, digits: 2,
                   aliases: ["psa total", "prostate specific antigen"]),

        // Vitamins & Iron
        LabAnalyte(id: "vitamin_d", loinc: "1989-3", name: "Vitamin D, 25-OH", panel: .vitaminsIron,
                   canonicalUnit: "ng/mL", refLow: 30, refHigh: 100, molarMass: 400.65, digits: 1,
                   aliases: ["vitamin d", "vit d", "25 oh vitamin d", "25 hydroxy vitamin d", "vitamin d 25 hydroxy", "vitamin d total", "vitamin d3", "calcidiol"]),
        LabAnalyte(id: "vitamin_b12", loinc: "2132-9", name: "Vitamin B12", panel: .vitaminsIron,
                   canonicalUnit: "pg/mL", refLow: 200, refHigh: 1100, molarMass: 1355.38, digits: 0,
                   aliases: ["b12", "vit b12", "cobalamin", "cobalamins", "cyanocobalamin"]),
        LabAnalyte(id: "folate", loinc: "2284-8", name: "Folate", panel: .vitaminsIron,
                   canonicalUnit: "ng/mL", refLow: 5.4, refHigh: nil, molarMass: 441.40, digits: 1,
                   aliases: ["folic acid", "serum folate", "folate serum"]),
        LabAnalyte(id: "ferritin", loinc: "2276-4", name: "Ferritin", panel: .vitaminsIron,
                   canonicalUnit: "ng/mL", refLow: 38, refHigh: 380, molarMass: nil,
                   molarRefusalNote: "Ferritin has no single molar mass because its iron load varies.",
                   digits: 0, aliases: ["serum ferritin", "铁蛋白"]),
        LabAnalyte(id: "iron", loinc: "2498-4", name: "Iron, Total", panel: .vitaminsIron,
                   canonicalUnit: "ug/dL", refLow: 50, refHigh: 180, molarMass: 55.845, digits: 0,
                   aliases: ["iron", "serum iron", "iron serum", "total iron"]),
        LabAnalyte(id: "tibc", loinc: "2500-7", name: "Iron Binding Capacity (TIBC)", panel: .vitaminsIron,
                   canonicalUnit: "ug/dL", refLow: 250, refHigh: 425, molarMass: 55.845, digits: 0,
                   aliases: ["tibc", "iron binding capacity", "total iron binding capacity"]),
        LabAnalyte(id: "transferrin_sat", loinc: "2502-3", name: "Transferrin Saturation", panel: .vitaminsIron,
                   canonicalUnit: "%", refLow: 15, refHigh: 50, digits: 0,
                   aliases: ["iron saturation", "% saturation", "percent saturation", "tsat"]),

        // Inflammation & Pancreatic
        LabAnalyte(id: "hs_crp", loinc: "30522-7", name: "hs-CRP", panel: .inflammation,
                   canonicalUnit: "mg/L", refLow: nil, refHigh: 3.0, digits: 2,
                   aliases: ["crp", "hscrp", "hs crp", "c reactive protein", "high sensitivity crp", "cardio crp", "c reactive protein cardiac"]),
        LabAnalyte(id: "homocysteine", loinc: "13965-9", name: "Homocysteine", panel: .inflammation,
                   canonicalUnit: "umol/L", refLow: nil, refHigh: 11.4, molarMass: 135.18, digits: 1,
                   aliases: ["homocysteine plasma", "serum homocysteine"]),
        LabAnalyte(id: "lipase", loinc: "3040-3", name: "Lipase", panel: .inflammation,
                   canonicalUnit: "U/L", refLow: 7, refHigh: 60, digits: 0,
                   aliases: ["serum lipase"]),
        LabAnalyte(id: "amylase", loinc: "1798-8", name: "Amylase", panel: .inflammation,
                   canonicalUnit: "U/L", refLow: 21, refHigh: 101, digits: 0,
                   aliases: ["serum amylase"]),
    ]

    private static let byId: [String: LabAnalyte] = {
        Dictionary(uniqueKeysWithValues: analytes.map { ($0.id, $0) })
    }()

    private static let aliasLookup: [String: LabAnalyte] = {
        var map: [String: LabAnalyte] = [:]
        for analyte in analytes {
            map[normalizeName(analyte.name)] = analyte
            map[normalizeName(analyte.loinc)] = analyte
            for alias in analyte.aliases {
                map[normalizeName(alias)] = analyte
            }
        }
        return map
    }()

    public static func analyte(id: String) -> LabAnalyte? { byId[id] }

    public static func normalizeName(_ raw: String) -> String {
        let folded = raw
            .folding(options: [.diacriticInsensitive, .widthInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "[^\\p{L}\\p{N}%]+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return folded
    }

    /// Deterministically resolves a raw lab test name to one LOINC-coded analyte, or nil.
    /// Broad panel categories stay unresolved by design.
    public static func resolve(_ rawName: String) -> LabResolution {
        let norm = normalizeName(rawName)
        guard !norm.isEmpty else {
            return LabResolution(analyte: nil, rejectedAsCategory: false, normalizedQuery: "")
        }
        if categoryTerms.contains(norm) {
            return LabResolution(analyte: nil, rejectedAsCategory: true, normalizedQuery: norm)
        }
        if let exact = aliasLookup[norm] {
            return LabResolution(analyte: exact, rejectedAsCategory: false, normalizedQuery: norm)
        }
        // Try stripping common specimen/method suffixes and prefixes ("Serum", "Plasma", "Calc", "Direct", "Total").
        var stripped = norm
        let noise = ["serum", "plasma", "blood", "whole blood", "fasting", "calculated", "calc", "quantitative", "quant", "automated", "direct", "lc ms ms", "lc ms", "immunoassay"]
        for word in noise {
            stripped = stripped.replacingOccurrences(of: "\\b\(word)\\b", with: " ", options: .regularExpression)
        }
        stripped = stripped.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if categoryTerms.contains(stripped) {
            return LabResolution(analyte: nil, rejectedAsCategory: true, normalizedQuery: stripped)
        }
        if !stripped.isEmpty, let match = aliasLookup[stripped] {
            return LabResolution(analyte: match, rejectedAsCategory: false, normalizedQuery: stripped)
        }
        return LabResolution(analyte: nil, rejectedAsCategory: false, normalizedQuery: norm)
    }

    // MARK: - UCUM-style unit normalization and analyte-aware conversion

    public static func normalizeUnit(_ raw: String) -> String {
        let trimmed = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "µ", with: "u")
            .replacingOccurrences(of: "μ", with: "u")
            .replacingOccurrences(of: " ", with: "")
        let lower = trimmed.lowercased()
        switch lower {
        case "mg/dl", "mg/100ml": return "mg/dL"
        case "g/dl", "gm/dl": return "g/dL"
        case "g/l", "gm/l": return "g/L"
        case "mg/l": return "mg/L"
        case "ug/dl", "mcg/dl": return "ug/dL"
        case "ug/l", "mcg/l": return "ug/L"
        case "ng/ml": return "ng/mL"
        case "ng/dl": return "ng/dL"
        case "ng/l": return "ng/L"
        case "pg/ml": return "pg/mL"
        case "pg/dl": return "pg/dL"
        case "mmol/l": return "mmol/L"
        case "umol/l", "mcmol/l": return "umol/L"
        case "nmol/l": return "nmol/L"
        case "pmol/l": return "pmol/L"
        case "mmol/mol": return "mmol/mol"
        case "meq/l": return "mEq/L"
        case "u/l", "iu/l": return "U/L"
        case "miu/l", "mu/l", "uiu/ml", "mciu/ml", "uiu/ml.": return "mIU/L"
        case "k/ul", "10^3/ul", "10*3/ul", "x10e3/ul", "thousand/ul", "thous/mcl", "10e3/ul", "10^9/l", "x10e9/l": return "K/uL"
        case "m/ul", "10^6/ul", "10*6/ul", "x10e6/ul", "mill/ul", "million/ul", "10e6/ul", "10^12/l", "x10e12/l": return "M/uL"
        case "ml/min/1.73m2", "ml/min/1.73m^2", "ml/min/1.73", "ml/min": return "mL/min/1.73m2"
        case "fl": return "fL"
        case "pg": return "pg"
        case "%", "percent": return "%"
        default: return trimmed
        }
    }

    private enum UnitKind {
        case massPerLiter(gramsFactor: Double)       // value * gramsFactor = g/L
        case molarPerLiter(molesFactor: Double)      // value * molesFactor = mol/L
        case equivalentPerLiter                      // mEq/L
        case ifccHbA1c                               // mmol/mol
        case percent                                 // %
        case other
    }

    private static func classify(_ canonicalUnit: String) -> UnitKind {
        switch canonicalUnit {
        case "g/L": return .massPerLiter(gramsFactor: 1.0)
        case "g/dL": return .massPerLiter(gramsFactor: 10.0)
        case "mg/L": return .massPerLiter(gramsFactor: 1e-3)
        case "mg/dL": return .massPerLiter(gramsFactor: 1e-2)
        case "ug/L", "ng/mL": return .massPerLiter(gramsFactor: 1e-6)
        case "ug/dL": return .massPerLiter(gramsFactor: 1e-5)
        case "ng/dL": return .massPerLiter(gramsFactor: 1e-8)
        case "ng/L", "pg/mL": return .massPerLiter(gramsFactor: 1e-9)
        case "pg/dL": return .massPerLiter(gramsFactor: 1e-11)
        case "mmol/L": return .molarPerLiter(molesFactor: 1e-3)
        case "umol/L": return .molarPerLiter(molesFactor: 1e-6)
        case "nmol/L": return .molarPerLiter(molesFactor: 1e-9)
        case "pmol/L": return .molarPerLiter(molesFactor: 1e-12)
        case "mEq/L": return .equivalentPerLiter
        case "mmol/mol": return .ifccHbA1c
        case "%": return .percent
        default: return .other
        }
    }

    /// Converts a raw value/unit into the analyte's canonical unit when clinically valid.
    /// Refuses unsafe conversions (such as Lp(a) mass <-> molar) and preserves the raw reading.
    public static func standardize(value: Double, rawUnit: String, analyte: LabAnalyte?) -> LabUnitResult {
        let normIn = normalizeUnit(rawUnit)
        guard let analyte else {
            return LabUnitResult(value: value, unit: normIn, converted: false, note: nil)
        }
        let target = analyte.canonicalUnit
        if normIn.isEmpty {
            return LabUnitResult(value: value, unit: target, converted: false, note: nil)
        }
        // Insulin uses uIU/mL == mIU/L numerically (1 uIU/mL = 1 mIU/L).
        if analyte.id == "insulin" && (normIn == "mIU/L" || normIn == "uIU/mL") {
            return LabUnitResult(value: value, unit: target, converted: false, note: nil)
        }
        // Insulin pmol/L -> uIU/mL (WHO standard: 1 uIU/mL = 6.945 pmol/L).
        if analyte.id == "insulin" && normIn == "pmol/L" {
            let converted = roundDigits(value / 6.945, digits: analyte.digits)
            return LabUnitResult(value: converted, unit: target, converted: true, note: "Converted from \(rawUnit)")
        }
        if normIn == target {
            return LabUnitResult(value: value, unit: target, converted: false, note: nil)
        }

        // HbA1c IFCC mmol/mol <-> NGSP %
        if analyte.id == "hba1c" && normIn == "mmol/mol" && target == "%" {
            let pct = roundDigits((value / 10.929) + 2.15, digits: analyte.digits)
            return LabUnitResult(value: pct, unit: "%", converted: true, note: "Converted from IFCC \(rawUnit)")
        }

        // Monovalent ions: 1 mEq/L == 1 mmol/L
        if analyte.isMonovalentIon && normIn == "mEq/L" && target == "mmol/L" {
            return LabUnitResult(value: roundDigits(value, digits: analyte.digits), unit: "mmol/L", converted: true, note: "1 mEq/L = 1 mmol/L")
        }

        let inKind = classify(normIn)
        let outKind = classify(target)

        switch (inKind, outKind) {
        case (.massPerLiter(let fromG), .massPerLiter(let toG)):
            let gramsPerL = value * fromG
            let outVal = roundDigits(gramsPerL / toG, digits: analyte.digits)
            return LabUnitResult(value: outVal, unit: target, converted: true, note: "Converted from \(normIn)")

        case (.molarPerLiter(let fromM), .molarPerLiter(let toM)):
            let molPerL = value * fromM
            let outVal = roundDigits(molPerL / toM, digits: analyte.digits)
            return LabUnitResult(value: outVal, unit: target, converted: true, note: "Converted from \(normIn)")

        case (.molarPerLiter(let fromM), .massPerLiter(let toG)):
            guard let mm = analyte.molarMass else {
                return LabUnitResult(value: value, unit: normIn, converted: false, note: analyte.molarRefusalNote ?? "Cannot convert \(normIn) to \(target) without a fixed molar mass.")
            }
            let gramsPerL = (value * fromM) * mm
            let outVal = roundDigits(gramsPerL / toG, digits: analyte.digits)
            return LabUnitResult(value: outVal, unit: target, converted: true, note: "Converted from \(normIn)")

        case (.massPerLiter(let fromG), .molarPerLiter(let toM)):
            guard let mm = analyte.molarMass else {
                return LabUnitResult(value: value, unit: normIn, converted: false, note: analyte.molarRefusalNote ?? "Cannot convert \(normIn) to \(target) without a fixed molar mass.")
            }
            let molPerL = (value * fromG) / mm
            let outVal = roundDigits(molPerL / toM, digits: analyte.digits)
            return LabUnitResult(value: outVal, unit: target, converted: true, note: "Converted from \(normIn)")

        default:
            return LabUnitResult(value: value, unit: normIn, converted: false, note: "Kept original unit \(normIn) (expected \(target)).")
        }
    }

    private static func roundDigits(_ v: Double, digits: Int) -> Double {
        let p = pow(10.0, Double(max(0, min(4, digits))))
        return (v * p).rounded() / p
    }
}
