import Foundation
import Observation

/// Account-scoped on-device store for curated pharmacogenomic and wellness genotype calls.
/// Raw genome exports are discarded after extracting the curated rsID panel.
@MainActor
@Observable
public final class GeneticsStore {
    public static let shared = GeneticsStore()

    public private(set) var summary: GenotypeImportSummary?
    public private(set) var activeScope: String = ""

    @ObservationIgnored private let baseDirectoryOverride: URL?

    public init(baseDirectory: URL? = nil) {
        self.baseDirectoryOverride = baseDirectory
    }

    public func load(scope: String) {
        guard scope != activeScope else { return }
        activeScope = scope
        if scope == "demo" {
            summary = Self.demoSummary()
            return
        }
        summary = Self.readSnapshot(scope: scope, baseDirectory: baseDirectoryOverride)
    }

    @discardableResult
    public func importText(_ text: String, filename: String) -> GenotypeImportSummary {
        let parsed = GeneticsParser.parse(text: text, filename: filename)
        summary = parsed
        persist()
        return parsed
    }

    public func deleteAll() {
        summary = nil
        guard activeScope != "demo", let url = fileURL(for: activeScope) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    private func fileURL(for scope: String) -> URL? {
        Self.resolvedURL(scope: scope, baseDirectory: baseDirectoryOverride)
    }

    private func persist() {
        guard activeScope != "demo", let summary, let url = fileURL(for: activeScope) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(summary) {
            try? data.write(to: url, options: [.atomic, .completeFileProtection])
        }
    }

    private nonisolated static func resolvedURL(scope: String, baseDirectory: URL?) -> URL? {
        guard !scope.isEmpty else { return nil }
        let base: URL?
        if let baseDirectory {
            base = baseDirectory
        } else {
            base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
                .appendingPathComponent("log", isDirectory: true)
        }
        return base?.appendingPathComponent("genetics", isDirectory: true)
            .appendingPathComponent(scope, isDirectory: true)
            .appendingPathComponent("panel.json")
    }

    public nonisolated static func readSnapshot(scope: String, baseDirectory: URL? = nil) -> GenotypeImportSummary? {
        if scope == "demo" { return demoSummary() }
        guard let url = resolvedURL(scope: scope, baseDirectory: baseDirectory),
              let data = try? Data(contentsOf: url),
              let snap = try? JSONDecoder().decode(GenotypeImportSummary.self, from: data) else {
            return nil
        }
        return snap
    }

    public nonisolated static func demoSummary() -> GenotypeImportSummary {
        GenotypeImportSummary(
            filename: "sample-1000g-23andme.txt",
            format: .twentyThreeAndMe,
            importedOn: "2026-09-18",
            totalRowsScanned: 610420,
            calls: [
                GenotypeCall(rsid: "rs4149056", chromosome: "12", position: 21331549, genotype: "TC"),
                GenotypeCall(rsid: "rs4244285", chromosome: "10", position: 96541616, genotype: "GA"),
                GenotypeCall(rsid: "rs4986893", chromosome: "10", position: 96540410, genotype: "GG"),
                GenotypeCall(rsid: "rs12248560", chromosome: "10", position: 96521657, genotype: "CC"),
                GenotypeCall(rsid: "rs1799853", chromosome: "10", position: 96702047, genotype: "CC"),
                GenotypeCall(rsid: "rs1057910", chromosome: "10", position: 96741053, genotype: "AA"),
                GenotypeCall(rsid: "rs762551", chromosome: "15", position: 75041917, genotype: "AA"),
                GenotypeCall(rsid: "rs1801133", chromosome: "1", position: 11856378, genotype: "AG"),
                GenotypeCall(rsid: "rs4988235", chromosome: "2", position: 136608646, genotype: "AG"),
            ]
        )
    }
}
