import Foundation
import CryptoKit
import Observation

/// Account-scoped directory key so local records (labs, genetics) never leak between signed-in
/// accounts or mix with demo mode.
public enum LocalRecordScope {
    public static func key(isDemo: Bool, accountEmail: String?, isOwner: Bool) -> String {
        if isDemo { return "demo" }
        if let email = accountEmail?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !email.isEmpty {
            let digest = SHA256.hash(data: Data(email.utf8))
            let hex = digest.prefix(12).map { String(format: "%02x", $0) }.joined()
            return "acct-\(hex)"
        }
        return isOwner ? "owner" : "guest"
    }

    @MainActor
    public static func currentKey(from store: LogStore) -> String {
        key(isDemo: store.isDemo, accountEmail: store.accountEmail, isOwner: store.isOwner)
    }
}

public enum LabMediaKind: String, Codable, Sendable {
    case pdf
    case image
    case manual
}

public struct LabSourceDocument: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var title: String
    public var filename: String
    public var labName: String?
    public var collectedOn: String
    public var pageCount: Int
    public var mediaKind: LabMediaKind
    /// Relative path under the account's `labs/sources/` directory, nil for manual entries.
    public var relativeFilePath: String?
    public var importedAt: String

    public init(
        id: String = UUID().uuidString,
        title: String,
        filename: String,
        labName: String? = nil,
        collectedOn: String,
        pageCount: Int = 1,
        mediaKind: LabMediaKind,
        relativeFilePath: String? = nil,
        importedAt: String = LogTime.today()
    ) {
        self.id = id
        self.title = title
        self.filename = filename
        self.labName = labName
        self.collectedOn = collectedOn
        self.pageCount = max(1, pageCount)
        self.mediaKind = mediaKind
        self.relativeFilePath = relativeFilePath
        self.importedAt = importedAt
    }
}

public enum LabStatus: String, Codable, Sendable {
    case low
    case normal
    case high
    case unknown

    public var label: String {
        switch self {
        case .low: return "Low"
        case .normal: return "In range"
        case .high: return "High"
        case .unknown: return "No range"
        }
    }
}

public struct LabReading: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var documentId: String?
    public var pageNumber: Int?
    public var sourceLine: String?
    public var rawName: String
    public var canonicalId: String?
    public var loincCode: String?
    public var displayName: String
    public var panel: LabPanel
    public var rawValue: Double
    public var rawUnit: String
    public var value: Double
    public var unit: String
    public var convertedFromRaw: Bool
    public var unitNote: String?
    public var refLow: Double?
    public var refHigh: Double?
    public var collectedOn: String
    public var notes: String?

    public init(
        id: String = UUID().uuidString,
        documentId: String? = nil,
        pageNumber: Int? = nil,
        sourceLine: String? = nil,
        rawName: String,
        canonicalId: String? = nil,
        loincCode: String? = nil,
        displayName: String,
        panel: LabPanel,
        rawValue: Double,
        rawUnit: String,
        value: Double,
        unit: String,
        convertedFromRaw: Bool = false,
        unitNote: String? = nil,
        refLow: Double? = nil,
        refHigh: Double? = nil,
        collectedOn: String,
        notes: String? = nil
    ) {
        self.id = id
        self.documentId = documentId
        self.pageNumber = pageNumber
        self.sourceLine = sourceLine
        self.rawName = rawName
        self.canonicalId = canonicalId
        self.loincCode = loincCode
        self.displayName = displayName
        self.panel = panel
        self.rawValue = rawValue
        self.rawUnit = rawUnit
        self.value = value
        self.unit = unit
        self.convertedFromRaw = convertedFromRaw
        self.unitNote = unitNote
        self.refLow = refLow
        self.refHigh = refHigh
        self.collectedOn = collectedOn
        self.notes = notes
    }

    /// Creates a standardized reading from a raw report row using the offline LOINC + UCUM catalog.
    public static func standardized(
        rawName: String,
        rawValue: Double,
        rawUnit: String,
        collectedOn: String,
        refLow: Double? = nil,
        refHigh: Double? = nil,
        documentId: String? = nil,
        pageNumber: Int? = nil,
        sourceLine: String? = nil,
        notes: String? = nil
    ) -> LabReading {
        let resolution = LabCatalog.resolve(rawName)
        let analyte = resolution.analyte
        let converted = LabCatalog.standardize(value: rawValue, rawUnit: rawUnit, analyte: analyte)

        // Convert printed reference range bounds too when the value itself was converted.
        let stdRefLow: Double?
        let stdRefHigh: Double?
        if converted.converted, let analyte {
            stdRefLow = refLow.map { LabCatalog.standardize(value: $0, rawUnit: rawUnit, analyte: analyte).value } ?? analyte.refLow
            stdRefHigh = refHigh.map { LabCatalog.standardize(value: $0, rawUnit: rawUnit, analyte: analyte).value } ?? analyte.refHigh
        } else {
            let unitMatchesCanonical = analyte == nil || converted.unit == analyte?.canonicalUnit
            stdRefLow = refLow ?? (unitMatchesCanonical ? analyte?.refLow : nil)
            stdRefHigh = refHigh ?? (unitMatchesCanonical ? analyte?.refHigh : nil)
        }

        return LabReading(
            documentId: documentId,
            pageNumber: pageNumber,
            sourceLine: sourceLine,
            rawName: rawName.trimmingCharacters(in: .whitespacesAndNewlines),
            canonicalId: analyte?.id,
            loincCode: analyte?.loinc,
            displayName: analyte?.name ?? rawName.trimmingCharacters(in: .whitespacesAndNewlines),
            panel: analyte?.panel ?? .other,
            rawValue: rawValue,
            rawUnit: rawUnit.trimmingCharacters(in: .whitespacesAndNewlines),
            value: converted.value,
            unit: converted.unit,
            convertedFromRaw: converted.converted,
            unitNote: converted.note,
            refLow: stdRefLow,
            refHigh: stdRefHigh,
            collectedOn: collectedOn,
            notes: notes
        )
    }

    public var status: LabStatus {
        guard refLow != nil || refHigh != nil else { return .unknown }
        if let low = refLow, value < low { return .low }
        if let high = refHigh, value > high { return .high }
        return .normal
    }

    /// Grouping key so readings across different labs and spellings merge into one trend.
    public var seriesKey: String {
        if let canonicalId, !canonicalId.isEmpty {
            // Keep Lp(a) mg/dL and nmol/L separate when a conversion was safely refused.
            if let analyte = LabCatalog.analyte(id: canonicalId), analyte.canonicalUnit != unit, !unit.isEmpty {
                return "\(canonicalId)::\(unit.lowercased())"
            }
            return canonicalId
        }
        return "raw::\(LabCatalog.normalizeName(rawName))"
    }

    public var digits: Int {
        if let canonicalId, let analyte = LabCatalog.analyte(id: canonicalId) {
            return analyte.digits
        }
        return value.rounded() == value ? 0 : 1
    }
}

public struct LabSeries: Sendable, Hashable, Identifiable {
    public let id: String
    public let displayName: String
    public let loincCode: String?
    public let panel: LabPanel
    public let unit: String
    public let readings: [LabReading]

    public var latest: LabReading? { readings.last }
    public var previous: LabReading? { readings.count >= 2 ? readings[readings.count - 2] : nil }
    public var status: LabStatus { latest?.status ?? .unknown }

    public var delta: Double? {
        guard let latest, let previous, latest.unit == previous.unit else { return nil }
        return latest.value - previous.value
    }

    public var refLow: Double? { latest?.refLow }
    public var refHigh: Double? { latest?.refHigh }
}

public struct LabRecordSnapshot: Codable, Sendable {
    public var version: Int = 1
    public var documents: [LabSourceDocument]
    public var readings: [LabReading]

    public init(documents: [LabSourceDocument] = [], readings: [LabReading] = []) {
        self.documents = documents
        self.readings = readings
    }
}

/// Account-scoped on-device store for lab reports, standardized readings, and original source files.
@MainActor
@Observable
public final class LabStore {
    public static let shared = LabStore()

    public private(set) var documents: [LabSourceDocument] = []
    public private(set) var readings: [LabReading] = []
    public private(set) var activeScope: String = ""

    @ObservationIgnored private let baseDirectoryOverride: URL?

    public init(baseDirectory: URL? = nil) {
        self.baseDirectoryOverride = baseDirectory
    }

    public func load(scope: String) {
        guard scope != activeScope else { return }
        activeScope = scope
        if scope == "demo" {
            let demo = Self.demoSnapshot()
            documents = demo.documents
            readings = demo.readings
            return
        }
        guard let fileURL = snapshotURL(for: scope),
              let data = try? Data(contentsOf: fileURL),
              let snap = try? JSONDecoder().decode(LabRecordSnapshot.self, from: data) else {
            documents = []
            readings = []
            return
        }
        documents = snap.documents
        readings = snap.readings
    }

    public func reload(for store: LogStore) {
        load(scope: LocalRecordScope.currentKey(from: store))
    }

    /// Saves an imported document (optional PDF/image bytes) and its standardized readings.
    @discardableResult
    public func importReport(
        title: String,
        filename: String,
        labName: String?,
        collectedOn: String,
        pageCount: Int,
        mediaKind: LabMediaKind,
        sourceData: Data?,
        fileExtension: String?,
        readings newReadings: [LabReading]
    ) -> LabSourceDocument {
        let docId = UUID().uuidString
        var relativePath: String? = nil
        if let sourceData, let ext = fileExtension, !ext.isEmpty, activeScope != "demo",
           let dir = sourcesDirectory(for: activeScope) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let name = "\(docId).\(ext.lowercased())"
            let dest = dir.appendingPathComponent(name)
            if (try? sourceData.write(to: dest, options: [.atomic, .completeFileProtection])) != nil {
                relativePath = name
            }
        }
        let doc = LabSourceDocument(
            id: docId,
            title: title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? filename : title,
            filename: filename,
            labName: labName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true ? nil : labName,
            collectedOn: collectedOn,
            pageCount: pageCount,
            mediaKind: mediaKind,
            relativeFilePath: relativePath,
            importedAt: LogTime.today()
        )
        let attached = newReadings.map { r -> LabReading in
            var copy = r
            copy.documentId = docId
            return copy
        }
        documents.insert(doc, at: 0)
        readings.append(contentsOf: attached)
        persist()
        return doc
    }

    public func addManualReading(_ reading: LabReading) {
        readings.append(reading)
        persist()
    }

    public func deleteReading(id: String) {
        readings.removeAll { $0.id == id }
        persist()
    }

    public func deleteDocument(id: String) {
        if let doc = documents.first(where: { $0.id == id }), let url = sourceFileURL(for: doc) {
            try? FileManager.default.removeItem(at: url)
        }
        documents.removeAll { $0.id == id }
        readings.removeAll { $0.documentId == id }
        persist()
    }

    public func document(id: String?) -> LabSourceDocument? {
        guard let id else { return nil }
        return documents.first { $0.id == id }
    }

    public func sourceFileURL(for document: LabSourceDocument) -> URL? {
        guard let rel = document.relativeFilePath, let dir = sourcesDirectory(for: activeScope) else { return nil }
        let url = dir.appendingPathComponent(rel)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    public var allSeries: [LabSeries] {
        Self.groupSeries(readings)
    }

    public var outOfRangeSeries: [LabSeries] {
        allSeries.filter { $0.status == .high || $0.status == .low }
    }

    public nonisolated static func groupSeries(_ list: [LabReading]) -> [LabSeries] {
        let grouped = Dictionary(grouping: list, by: \.seriesKey)
        return grouped.compactMap { key, rows in
            let sorted = rows.sorted {
                if $0.collectedOn != $1.collectedOn { return $0.collectedOn < $1.collectedOn }
                return $0.id < $1.id
            }
            guard let last = sorted.last else { return nil }
            return LabSeries(
                id: key,
                displayName: last.displayName,
                loincCode: last.loincCode,
                panel: last.panel,
                unit: last.unit,
                readings: sorted
            )
        }
        .sorted { lhs, rhs in
            let lAlert = lhs.status == .high || lhs.status == .low
            let rAlert = rhs.status == .high || rhs.status == .low
            if lAlert != rAlert { return lAlert }
            if lhs.panel.rawValue != rhs.panel.rawValue { return lhs.panel.rawValue < rhs.panel.rawValue }
            return lhs.displayName < rhs.displayName
        }
    }

    public func citationLabel(for reading: LabReading) -> String {
        let doc = document(id: reading.documentId)
        let source = doc?.labName ?? doc?.title ?? "Manual entry"
        if let page = reading.pageNumber {
            return "\(source) · p. \(page)"
        }
        return source
    }

    // MARK: - Persistence

    private func rootDirectory(for scope: String) -> URL? {
        guard !scope.isEmpty else { return nil }
        let base: URL
        if let override = baseDirectoryOverride {
            base = override
        } else if let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            base = appSupport.appendingPathComponent("log", isDirectory: true)
        } else {
            return nil
        }
        return base.appendingPathComponent("labs", isDirectory: true).appendingPathComponent(scope, isDirectory: true)
    }

    private func snapshotURL(for scope: String) -> URL? {
        rootDirectory(for: scope)?.appendingPathComponent("records.json")
    }

    private func sourcesDirectory(for scope: String) -> URL? {
        rootDirectory(for: scope)?.appendingPathComponent("sources", isDirectory: true)
    }

    private func persist() {
        guard activeScope != "demo", let url = snapshotURL(for: activeScope) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let snap = LabRecordSnapshot(documents: documents, readings: readings)
        if let data = try? JSONEncoder().encode(snap) {
            try? data.write(to: url, options: [.atomic, .completeFileProtection])
        }
    }

    // MARK: - Non-main-actor snapshot reader for AskTools

    /// Reads the current snapshot synchronously for a given scope so AskTools can answer lab
    /// questions with exact LOINC codes, units, reference ranges, and source-page citations.
    public nonisolated static func readSnapshot(scope: String, baseDirectory: URL? = nil) -> LabRecordSnapshot {
        if scope == "demo" { return demoSnapshot() }
        guard !scope.isEmpty else { return LabRecordSnapshot() }
        let base: URL?
        if let baseDirectory {
            base = baseDirectory
        } else {
            base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
                .appendingPathComponent("log", isDirectory: true)
        }
        guard let url = base?.appendingPathComponent("labs", isDirectory: true)
            .appendingPathComponent(scope, isDirectory: true)
            .appendingPathComponent("records.json"),
              let data = try? Data(contentsOf: url),
              let snap = try? JSONDecoder().decode(LabRecordSnapshot.self, from: data) else {
            return LabRecordSnapshot()
        }
        return snap
    }

    // MARK: - Synthetic demo dataset (only used in -demo mode)

    public nonisolated static func demoSnapshot() -> LabRecordSnapshot {
        let doc1 = LabSourceDocument(
            id: "demo-lab-1",
            title: "Comprehensive Annual Panel",
            filename: "Quest-2026-03-14.pdf",
            labName: "Quest Diagnostics",
            collectedOn: "2026-03-14",
            pageCount: 3,
            mediaKind: .pdf
        )
        let doc2 = LabSourceDocument(
            id: "demo-lab-2",
            title: "Follow-up Lipid & Metabolic Panel",
            filename: "LabCorp-2026-09-18.pdf",
            labName: "LabCorp",
            collectedOn: "2026-09-18",
            pageCount: 2,
            mediaKind: .pdf
        )
        let rows: [LabReading] = [
            // March 2026 (note LDL given in mmol/L to demonstrate deterministic unit conversion!)
            LabReading.standardized(rawName: "LDL Cholesterol", rawValue: 3.16, rawUnit: "mmol/L", collectedOn: "2026-03-14", documentId: doc1.id, pageNumber: 1, sourceLine: "LDL Cholesterol  3.16 mmol/L  (<2.59)  H"),
            LabReading.standardized(rawName: "HDL Cholesterol", rawValue: 48, rawUnit: "mg/dL", collectedOn: "2026-03-14", documentId: doc1.id, pageNumber: 1, sourceLine: "HDL Cholesterol  48 mg/dL  (>40)"),
            LabReading.standardized(rawName: "Triglycerides", rawValue: 138, rawUnit: "mg/dL", collectedOn: "2026-03-14", documentId: doc1.id, pageNumber: 1, sourceLine: "Triglycerides  138 mg/dL  (<150)"),
            LabReading.standardized(rawName: "Apolipoprotein B", rawValue: 96, rawUnit: "mg/dL", collectedOn: "2026-03-14", documentId: doc1.id, pageNumber: 1, sourceLine: "Apolipoprotein B  96 mg/dL  (<90)  H"),
            LabReading.standardized(rawName: "HbA1c", rawValue: 5.7, rawUnit: "%", collectedOn: "2026-03-14", documentId: doc1.id, pageNumber: 2, sourceLine: "HbA1c  5.7 %  (4.0-5.6)  H"),
            LabReading.standardized(rawName: "Fasting Glucose", rawValue: 96, rawUnit: "mg/dL", collectedOn: "2026-03-14", documentId: doc1.id, pageNumber: 2, sourceLine: "Fasting Glucose  96 mg/dL  (65-99)"),
            LabReading.standardized(rawName: "ALT (SGPT)", rawValue: 34, rawUnit: "U/L", collectedOn: "2026-03-14", documentId: doc1.id, pageNumber: 2, sourceLine: "ALT (SGPT)  34 U/L  (7-46)"),
            LabReading.standardized(rawName: "Vitamin D, 25-OH", rawValue: 26.5, rawUnit: "ng/mL", collectedOn: "2026-03-14", documentId: doc1.id, pageNumber: 3, sourceLine: "Vitamin D, 25-OH  26.5 ng/mL  (30-100)  L"),
            // September 2026 follow-up
            LabReading.standardized(rawName: "LDL-C", rawValue: 92, rawUnit: "mg/dL", collectedOn: "2026-09-18", documentId: doc2.id, pageNumber: 1, sourceLine: "LDL-C  92 mg/dL  (0-99)"),
            LabReading.standardized(rawName: "HDL-C", rawValue: 54, rawUnit: "mg/dL", collectedOn: "2026-09-18", documentId: doc2.id, pageNumber: 1, sourceLine: "HDL-C  54 mg/dL  (>40)"),
            LabReading.standardized(rawName: "Triglycerides", rawValue: 88, rawUnit: "mg/dL", collectedOn: "2026-09-18", documentId: doc2.id, pageNumber: 1, sourceLine: "Triglycerides  88 mg/dL  (0-149)"),
            LabReading.standardized(rawName: "ApoB", rawValue: 78, rawUnit: "mg/dL", collectedOn: "2026-09-18", documentId: doc2.id, pageNumber: 1, sourceLine: "ApoB  78 mg/dL  (<90)"),
            LabReading.standardized(rawName: "Hemoglobin A1c", rawValue: 5.2, rawUnit: "%", collectedOn: "2026-09-18", documentId: doc2.id, pageNumber: 2, sourceLine: "Hemoglobin A1c  5.2 %  (4.0-5.6)"),
            LabReading.standardized(rawName: "Glucose", rawValue: 86, rawUnit: "mg/dL", collectedOn: "2026-09-18", documentId: doc2.id, pageNumber: 2, sourceLine: "Glucose  86 mg/dL  (65-99)"),
            LabReading.standardized(rawName: "ALT", rawValue: 22, rawUnit: "U/L", collectedOn: "2026-09-18", documentId: doc2.id, pageNumber: 2, sourceLine: "ALT  22 U/L  (7-46)"),
            LabReading.standardized(rawName: "25-OH Vitamin D", rawValue: 44.0, rawUnit: "ng/mL", collectedOn: "2026-09-18", documentId: doc2.id, pageNumber: 2, sourceLine: "25-OH Vitamin D  44.0 ng/mL  (30-100)"),
        ]
        return LabRecordSnapshot(documents: [doc2, doc1], readings: rows)
    }
}
