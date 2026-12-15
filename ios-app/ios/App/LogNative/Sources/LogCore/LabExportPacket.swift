import Foundation

/// Minimal, source-cited lab payload (`log.labs.v1`) explicitly prepared by the user to share
/// with OpenBot. Contains only standardized lab numbers, LOINC codes, dates, reference bounds,
/// and source report + page labels — never account credentials, patient identifiers, or raw PDFs.
public struct LabPacketReading: Codable, Sendable, Equatable {
    public var name: String
    public var loinc: String?
    public var panel: String
    public var day: String
    public var value: Double
    public var unit: String
    public var refLow: Double?
    public var refHigh: Double?
    public var status: String
    public var source: String
    public var page: Int?
}

public struct LabOpenBotPacket: Codable, Sendable, Equatable {
    public var format: String
    public var exportedOn: String
    public var readings: [LabPacketReading]

    public static let formatVersion = "log.labs.v1"

    public static func make(
        from snapshot: LabRecordSnapshot,
        outOfRangeOnly: Bool = false,
        exportedOn: String = LogTime.today()
    ) -> LabOpenBotPacket {
        let docsById = Dictionary(uniqueKeysWithValues: snapshot.documents.map { ($0.id, $0) })
        let filtered = snapshot.readings.filter { r in
            guard outOfRangeOnly else { return true }
            return r.status == .high || r.status == .low
        }
        let sorted = filtered.sorted { lhs, rhs in
            if lhs.collectedOn != rhs.collectedOn { return lhs.collectedOn < rhs.collectedOn }
            return lhs.displayName < rhs.displayName
        }
        let rows = sorted.map { r -> LabPacketReading in
            let doc = r.documentId.flatMap { docsById[$0] }
            let source = doc?.labName ?? doc?.title ?? "Manual entry"
            return LabPacketReading(
                name: r.displayName,
                loinc: r.loincCode,
                panel: r.panel.rawValue,
                day: r.collectedOn,
                value: r.value,
                unit: r.unit,
                refLow: r.refLow,
                refHigh: r.refHigh,
                status: r.status.rawValue,
                source: source,
                page: r.pageNumber
            )
        }
        return LabOpenBotPacket(format: formatVersion, exportedOn: exportedOn, readings: rows)
    }

    public func jsonString() -> String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? enc.encode(self), let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }
}
