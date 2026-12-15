import SwiftUI
import UniformTypeIdentifiers
import LogCore

/// On-device Genetics & CPIC pharmacogenomics explorer: import 23andMe, AncestryDNA,
/// MyHeritage/FTDNA CSV, or VCF files, search by drug/gene/rsID, and review exact array coverage.
struct TrendsGeneticsSheet: View {
    let geneticsStore: GeneticsStore

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var showImporter = false
    @State private var busy = false
    @State private var errorMessage: String?
    @State private var confirmDelete = false

    private var evaluations: [CPICEvaluation] {
        guard let summary = geneticsStore.summary else { return [] }
        return GeneticsEngine.evaluate(calls: summary.calls, query: query)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: LogMetric.stack) {
                    uploadStatusCard
                    if geneticsStore.summary != nil {
                        searchBar
                        safetyBanner
                        evaluationsList
                    }
                    if let errorMessage {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(LogColor.critInk)
                            .padding(.horizontal, 4)
                    }
                }
                .padding(.horizontal, LogMetric.gutter)
                .padding(.vertical, 12)
            }
            .background(LogColor.bg.ignoresSafeArea())
            .navigationTitle("Genetics & CPIC")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .fileImporter(
                isPresented: $showImporter,
                allowedContentTypes: [.plainText, .commaSeparatedText, .data],
                allowsMultipleSelection: false
            ) { result in
                handleImport(result)
            }
            .confirmationDialog("Delete all stored genetic markers for this account?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete genetic data", role: .destructive) {
                    geneticsStore.deleteAll()
                }
            }
        }
    }

    private var uploadStatusCard: some View {
        LogCard("Genotype panel") {
            if busy {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Scanning curated rsIDs on this iPhone…")
                        .font(.subheadline)
                        .foregroundStyle(LogColor.ink2)
                }
            } else if let summary = geneticsStore.summary {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(summary.filename)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(LogColor.ink)
                            .lineLimit(1)
                        Spacer()
                        TrBadge(summary.format.rawValue, tone: .steady)
                    }
                    Text("\(summary.calls.count) curated markers matched from \(Fmt.num(Double(summary.totalRowsScanned), 0)) rows · Imported \(summary.importedOn)")
                        .font(.caption)
                        .foregroundStyle(LogColor.ink2)
                    HStack(spacing: 10) {
                        Button { showImporter = true } label: {
                            Label("Replace file", systemImage: "arrow.triangle.2.circlepath")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)

                        Button(role: .destructive) { confirmDelete = true } label: {
                            Label("Delete data", systemImage: "trash")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding(.top, 4)
                }
            } else {
                TrLead("Import a 23andMe, AncestryDNA, MyHeritage CSV, or VCF export to check CPIC drug-gene coverage on this iPhone.")
                Button { showImporter = true } label: {
                    Label("Import DNA file", systemImage: "doc.badge.plus")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .tint(LogColor.accent)
                .accessibilityIdentifier("genetics.import")
                Caption("Privacy-first: your raw genome is scanned locally and discarded. Only \(GeneticsCatalog.markers.count) curated rsIDs are stored on this iPhone.")
            }
        }
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(LogColor.ink2)
            TextField("Search drug, gene, or rsID (e.g. statin, CYP2C19)…", text: $query)
                .font(.subheadline)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(LogColor.ink2)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(LogColor.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(LogColor.cardBorder.opacity(0.65), lineWidth: 0.75)
        )
    }

    private var safetyBanner: some View {
        TrWatchNote(title: "Informational coverage only", text: GeneticsCatalog.safetyDisclaimer)
    }

    private var evaluationsList: some View {
        VStack(alignment: .leading, spacing: 12) {
            if evaluations.isEmpty {
                LogCard {
                    EmptyNote("No curated drug or gene matched “\(query)”. Try statin, omeprazole, ibuprofen, caffeine, or CYP2C19.")
                }
            } else {
                ForEach(evaluations) { eval in
                    evaluationCard(eval)
                }
            }
        }
    }

    private func evaluationCard(_ eval: CPICEvaluation) -> some View {
        let tone: TrTone = eval.calledSites.isEmpty ? .quiet : (eval.variantDetected ? .watch : .good)
        return LogCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text(eval.rule.gene)
                        .font(.headline)
                        .foregroundStyle(LogColor.ink)
                    TrBadge(eval.rule.cpicLevel, tone: eval.rule.cpicLevel.hasPrefix("CPIC") ? .steady : .quiet)
                    Spacer()
                    TrBadge(eval.statusLabel, tone: tone)
                }
                Text("Related: \(eval.rule.drugs.prefix(6).joined(separator: ", "))")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(LogColor.ink2)
                Text(eval.rule.summary)
                    .font(.footnote)
                    .foregroundStyle(LogColor.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Text(eval.coverageLabel)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(LogColor.link)

                if !eval.calledSites.isEmpty {
                    VStack(spacing: 4) {
                        ForEach(eval.calledSites) { call in
                            let def = GeneticsCatalog.markersByRsid[call.rsid]
                            HStack {
                                Text("\(call.rsid) \(def.map { "(\($0.alleleLabel))" } ?? "")")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(LogColor.ink)
                                Spacer()
                                Text(call.genotype)
                                    .font(.caption.weight(.bold).monospaced())
                                    .foregroundStyle(LogColor.ink)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 2)
                                    .background(LogColor.surface2, in: Capsule())
                            }
                        }
                    }
                    .padding(.top, 2)
                }
                if !eval.missingRsids.isEmpty {
                    Text("Not on this array: \(eval.missingRsids.joined(separator: ", "))")
                        .font(.caption2)
                        .foregroundStyle(LogColor.ink2)
                }
                if !eval.noCallRsids.isEmpty {
                    Text("No-call on upload: \(eval.noCallRsids.joined(separator: ", "))")
                        .font(.caption2)
                        .foregroundStyle(LogColor.warnInk)
                }
            }
        }
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        errorMessage = nil
        switch result {
        case .failure(let err):
            errorMessage = err.localizedDescription
        case .success(let urls):
            guard let url = urls.first else { return }
            busy = true
            Task {
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                do {
                    let text = try String(contentsOf: url, encoding: .utf8)
                    let name = url.lastPathComponent
                    let parsed = geneticsStore.importText(text, filename: name)
                    if parsed.calls.isEmpty {
                        errorMessage = "Scanned \(parsed.totalRowsScanned) rows in \(name), but none matched the curated pharmacogenomics rsID panel."
                    }
                } catch {
                    errorMessage = "Could not read that file: \(error.localizedDescription)"
                }
                busy = false
            }
        }
    }
}
