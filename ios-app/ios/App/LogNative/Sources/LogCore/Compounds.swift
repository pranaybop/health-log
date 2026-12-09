import Foundation

/// The compounds Log accepts. Keep `all` in sync with `public.log_compounds()` and the
/// `compound` enum in the log-write edge function.
public enum Compounds {
    public enum Family: String, CaseIterable, Sendable {
        case glp1 = "GLP-1 & weight"
        case growth = "Growth hormone"
        case recovery = "Recovery & repair"
        case other = "Longevity & other"
    }

    public struct Info: Hashable, Sendable, Identifiable {
        public let key: String
        public let label: String
        public let family: Family
        /// Common vial sizes in mg, smallest first (used for one-tap strength chips).
        public let sizes: [Double]
        public var id: String { key }
    }

    public static let all: [Info] = [
        Info(key: "tirzepatide", label: "Tirzepatide", family: .glp1, sizes: [5, 10, 15, 20, 30, 40, 60]),
        Info(key: "retatrutide", label: "Retatrutide", family: .glp1, sizes: [5, 10, 12, 15, 20, 24, 30]),
        Info(key: "semaglutide", label: "Semaglutide", family: .glp1, sizes: [2, 3, 5, 10, 15, 20]),
        Info(key: "cagrilintide", label: "Cagrilintide", family: .glp1, sizes: [5, 10]),
        Info(key: "mazdutide", label: "Mazdutide", family: .glp1, sizes: [5, 10]),
        Info(key: "survodutide", label: "Survodutide", family: .glp1, sizes: [5, 10]),
        Info(key: "tesamorelin", label: "Tesamorelin", family: .growth, sizes: [2, 5, 10, 20]),
        Info(key: "ipamorelin", label: "Ipamorelin", family: .growth, sizes: [2, 5, 10]),
        Info(key: "cjc-1295", label: "CJC-1295", family: .growth, sizes: [2, 5, 10]),
        Info(key: "sermorelin", label: "Sermorelin", family: .growth, sizes: [2, 5, 9, 15]),
        Info(key: "bpc-157", label: "BPC-157", family: .recovery, sizes: [5, 10, 20]),
        Info(key: "tb-500", label: "TB-500", family: .recovery, sizes: [2, 5, 10]),
        Info(key: "ghk-cu", label: "GHK-Cu", family: .recovery, sizes: [50, 100]),
        Info(key: "mots-c", label: "MOTS-c", family: .other, sizes: [5, 10, 40]),
        Info(key: "nad", label: "NAD+", family: .other, sizes: [100, 500, 1000]),
        Info(key: "aod-9604", label: "AOD-9604", family: .other, sizes: [2, 5, 10]),
        Info(key: "pt-141", label: "PT-141", family: .other, sizes: [10]),
        Info(key: "selank", label: "Selank", family: .other, sizes: [5, 10]),
        Info(key: "semax", label: "Semax", family: .other, sizes: [5, 10, 30]),
        Info(key: "kisspeptin", label: "Kisspeptin", family: .other, sizes: [5, 10]),
    ]

    private static let byKey: [String: Info] = Dictionary(uniqueKeysWithValues: all.map { ($0.key, $0) })

    public static func info(_ key: String?) -> Info? {
        guard let k = key?.lowercased(), !k.isEmpty else { return nil }
        return byKey[k]
    }

    public static func isKnown(_ key: String?) -> Bool { info(key) != nil }

    /// Display name: "BPC-157", "NAD+", or a capitalized fallback for an older value.
    public static func label(_ key: String?) -> String {
        if let i = info(key) { return i.label }
        guard let s = key, let first = s.first else { return "" }
        return first.uppercased() + String(s.dropFirst())
    }

    public static func inFamily(_ family: Family) -> [Info] { all.filter { $0.family == family } }
}
