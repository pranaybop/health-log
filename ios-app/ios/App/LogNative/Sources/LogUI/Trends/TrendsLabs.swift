import SwiftUI
import Charts
import UniformTypeIdentifiers
import LogCore

/// Trends → Labs: longitudinal bloodwork & clinical biomarkers with offline LOINC/UCUM
/// standardization and direct source-page traceability back to each uploaded PDF or photo.
struct TrLabsSectionView: View {
    @Environment(LogStore.self) private var store
    @State private var labStore = LabStore.shared
    @State private var geneticsStore = GeneticsStore.shared
    @State private var selectedFilter: String = "all"
    @State private var searchText: String = ""
    @State private var importMode: LabImportMode?
    @State private var showPDFPicker = false
    @State private var pendingPickedFile: PickedDocumentFile?
    @State private var pdfPickerError: String?
    @State private var selectedSeries: LabSeries?
    @State private var viewingSource: LabReading?
    @State private var deletingDoc: LabSourceDocument?
    @State private var showGenetics = false
    @State private var showOpenBotShare = false

    private var scopeKey: String { LocalRecordScope.currentKey(from: store) }

    private var allSeries: [LabSeries] { labStore.allSeries }
    private var outOfRangeCount: Int { labStore.outOfRangeSeries.count }

    private var filteredSeries: [LabSeries] {
        let needle = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return allSeries.filter { s in
            if selectedFilter == "flagged", s.status != .high && s.status != .low { return false }
            if selectedFilter != "all", selectedFilter != "flagged", s.panel.rawValue != selectedFilter { return false }
            if needle.isEmpty { return true }
            if s.displayName.lowercased().contains(needle) { return true }
            if let loinc = s.loincCode, loinc.lowercased().contains(needle) { return true }
            return s.panel.rawValue.lowercased().contains(needle)
        }
    }

    private var filterChips: [(id: String, label: String)] {
        var chips: [(String, String)] = [("all", "All")]
        if outOfRangeCount > 0 { chips.append(("flagged", "Out of range (\(outOfRangeCount))")) }
        let present = Set(allSeries.map(\.panel))
        for panel in LabPanel.allCases where present.contains(panel) {
            chips.append((panel.rawValue, panel.rawValue))
        }
        return chips
    }

    var body: some View {
        VStack(alignment: .leading, spacing: LogMetric.stack) {
            #if os(macOS)
            if allSeries.isEmpty {
                MacTwoColumn(breakpoint: 860) {
                    summaryAndImportCard
                    if !labStore.documents.isEmpty { reportsLibraryCard }
                } trailing: {
                    geneticsCard
                }
            } else {
                MacTwoColumn(breakpoint: 860) {
                    summaryAndImportCard
                    if !labStore.documents.isEmpty { reportsLibraryCard }
                    geneticsCard
                } trailing: {
                    filterAndSearchBar
                    biomarkersCard
                }
            }
            #else
            summaryAndImportCard
            if !allSeries.isEmpty {
                filterAndSearchBar
                biomarkersCard
            }
            if !labStore.documents.isEmpty {
                reportsLibraryCard
            }
            geneticsCard
            #endif
        }
        .onAppear {
            labStore.load(scope: scopeKey)
            geneticsStore.load(scope: scopeKey)
        }
        .onChange(of: scopeKey) { _, next in
            labStore.load(scope: next)
            geneticsStore.load(scope: next)
        }
        .sheet(isPresented: $showGenetics) {
            TrendsGeneticsSheet(geneticsStore: geneticsStore)
                #if os(macOS)
                .macSheetSize(width: 560, height: 600)
                #endif
        }
        .sheet(isPresented: $showOpenBotShare) {
            LabOpenBotShareSheet(labStore: labStore)
                #if os(macOS)
                .macSheetSize(width: 540, height: 560)
                #endif
        }
        .sheet(isPresented: $showPDFPicker, onDismiss: {
            guard let file = pendingPickedFile else { return }
            pendingPickedFile = nil
            DispatchQueue.main.async {
                importMode = .pickedFile(file)
            }
        }) {
            DocumentPickerSheet(contentTypes: [.pdf, .commaSeparatedText, .plainText]) { result in
                switch result {
                case .success(let file):
                    pdfPickerError = nil
                    if showPDFPicker {
                        pendingPickedFile = file
                        showPDFPicker = false
                    } else {
                        importMode = .pickedFile(file)
                    }
                case .failure(let err):
                    pdfPickerError = "Could not read that file: \(err.localizedDescription)"
                    showPDFPicker = false
                case .none:
                    showPDFPicker = false
                }
            }
            .ignoresSafeArea()
        }
        .sheet(item: $importMode) { mode in
            LabImportSheet(initialMode: mode, labStore: labStore)
                #if os(macOS)
                .macSheetSize(width: 560, height: 620)
                #endif
        }
        .sheet(item: $selectedSeries) { series in
            LabSeriesDetailSheet(series: series, labStore: labStore)
                #if os(macOS)
                .macSheetSize(width: 600, height: 640)
                #endif
        }
        .sheet(item: $viewingSource) { reading in
            let doc = labStore.document(id: reading.documentId)
            LabSourceViewerSheet(reading: reading, document: doc, fileURL: doc.flatMap { labStore.sourceFileURL(for: $0) })
                #if os(macOS)
                .macSheetSize(width: 680, height: 720)
                #endif
        }
        .confirmationDialog(
            "Delete this lab report and its readings?",
            isPresented: Binding(get: { deletingDoc != nil }, set: { if !$0 { deletingDoc = nil } }),
            titleVisibility: .visible
        ) {
            if let doc = deletingDoc {
                Button("Delete report", role: .destructive) {
                    labStore.deleteDocument(id: doc.id)
                    deletingDoc = nil
                }
            }
        }
    }

    private var summaryAndImportCard: some View {
        LogCard("Lab records") {
            if allSeries.isEmpty {
                TrLead("Import a Quest, LabCorp or clinic PDF or photo. Different names and units merge automatically into one trend with source-page links.")
            } else {
                HStack(spacing: 12) {
                    statTile(value: "\(allSeries.count)", label: "Biomarkers", tone: .steady)
                    statTile(value: "\(outOfRangeCount)", label: "Out of range", tone: outOfRangeCount > 0 ? .watch : .good)
                    statTile(value: "\(labStore.documents.count)", label: "Reports", tone: .quiet)
                }
            }
            HStack(spacing: 8) {
                Button {
                    pdfPickerError = nil
                    showPDFPicker = true
                } label: {
                    Label("PDF", systemImage: "doc.badge.plus")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .tint(LogColor.accent)
                .accessibilityIdentifier("labs.import.pdf")

                Button { importMode = .photo } label: {
                    Label("Photo", systemImage: "camera")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .accessibilityIdentifier("labs.import.photo")

                Button { importMode = .manual } label: {
                    Label("Manual", systemImage: "plus")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .accessibilityIdentifier("labs.import.manual")
            }
            if !allSeries.isEmpty {
                Button { showOpenBotShare = true } label: {
                    Label("Prepare for OpenBot", systemImage: "sparkles.rectangle.stack")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .accessibilityIdentifier("labs.openbot.share")
            }
            if let pdfPickerError {
                Text(pdfPickerError)
                    .font(.footnote)
                    .foregroundStyle(LogColor.critInk)
            }
            Caption("Stored privately on this iPhone under your signed-in account. Offline LOINC codes and UCUM unit conversions keep trends consistent across labs.")
        }
        .id("labs-overview")
    }

    private func statTile(value: String, label: String, tone: TrTone) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.logNumber(22))
                .foregroundStyle(TrBadge.ink(tone))
            Text(label)
                .font(.caption)
                .foregroundStyle(LogColor.ink2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(LogColor.surface2, in: RoundedRectangle(cornerRadius: LogMetric.innerRadius, style: .continuous))
    }

    private var filterAndSearchBar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(LogColor.ink2)
                TextField("Search biomarker or LOINC code…", text: $searchText)
                    .font(.subheadline)
                    .textFieldStyle(.plain)
                    .autocorrectionDisabled()
                if !searchText.isEmpty {
                    Button { searchText = "" } label: {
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

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(filterChips, id: \.id) { chip in
                        let on = selectedFilter == chip.id
                        Button { selectedFilter = chip.id } label: {
                            Text(chip.label)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(on ? Color.white : LogColor.ink)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(on ? LogColor.accent : LogColor.surface, in: Capsule())
                                .overlay(
                                    Capsule().strokeBorder(on ? Color.clear : LogColor.cardBorder.opacity(0.65), lineWidth: 0.75)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var biomarkersCard: some View {
        LogCard("Biomarkers") {
            if filteredSeries.isEmpty {
                EmptyNote("No biomarkers match this filter.")
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(filteredSeries.enumerated()), id: \.element.id) { idx, series in
                        if idx > 0 {
                            Rectangle().fill(LogColor.hairline).frame(height: 1)
                        }
                        biomarkerRow(series)
                    }
                }
            }
        }
        .id("labs-biomarkers")
    }

    private func biomarkerRow(_ series: LabSeries) -> some View {
        Button { selectedSeries = series } label: {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(series.displayName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(LogColor.ink)
                            .lineLimit(1)
                        if let loinc = series.loincCode {
                            Text(loinc)
                                .font(.caption2.monospaced())
                                .foregroundStyle(LogColor.ink2)
                        }
                    }
                    if let latest = series.latest {
                        Text("\(latest.collectedOn) · \(labStore.citationLabel(for: latest))")
                            .font(.caption)
                            .foregroundStyle(LogColor.ink2)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 6)
                VStack(alignment: .trailing, spacing: 3) {
                    if let latest = series.latest {
                        Text("\(Fmt.num(latest.value, latest.digits)) \(latest.unit)")
                            .font(.subheadline.weight(.bold).monospacedDigit())
                            .foregroundStyle(LogColor.ink)
                    }
                    HStack(spacing: 6) {
                        if let delta = series.delta, let latest = series.latest {
                            Text(Fmt.signed(delta, latest.digits))
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .foregroundStyle(LogColor.ink2)
                        }
                        statusBadge(series.status)
                    }
                }
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(LogColor.ink2)
            }
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var reportsLibraryCard: some View {
        LogCard("Source reports") {
            VStack(spacing: 0) {
                ForEach(Array(labStore.documents.enumerated()), id: \.element.id) { idx, doc in
                    if idx > 0 {
                        Rectangle().fill(LogColor.hairline).frame(height: 1)
                    }
                    let count = labStore.readings.filter { $0.documentId == doc.id }.count
                    HStack(spacing: 10) {
                        Image(systemName: doc.mediaKind == .pdf ? "doc.richtext" : doc.mediaKind == .image ? "photo" : "list.bullet.rectangle")
                            .foregroundStyle(LogColor.accent)
                            .frame(width: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(doc.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(LogColor.ink)
                                .lineLimit(1)
                            Text("\(doc.labName ?? doc.filename) · \(doc.collectedOn) · \(count) reading\(count == 1 ? "" : "s")")
                                .font(.caption)
                                .foregroundStyle(LogColor.ink2)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        Button(role: .destructive) {
                            deletingDoc = doc
                        } label: {
                            Image(systemName: "trash")
                                .font(.footnote)
                                .foregroundStyle(LogColor.ink2)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Delete \(doc.title)")
                    }
                    .padding(.vertical, 10)
                }
            }
        }
        .id("labs-reports")
    }

    private var geneticsCard: some View {
        LogCard("Genetics & CPIC", accessory: {
            if let summary = geneticsStore.summary {
                TrBadge("\(summary.calls.count) markers", tone: .steady)
            }
        }) {
            if let summary = geneticsStore.summary {
                Text("\(summary.filename) · \(summary.format.rawValue)")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(LogColor.ink)
                Caption("Search drug-gene coverage (statins, PPIs, NSAIDs, caffeine) with exact array site counts.")
            } else {
                EmptyNote("Import a 23andMe, AncestryDNA, MyHeritage CSV, or VCF file to check CPIC drug-gene coverage on this iPhone.")
            }
            Button { showGenetics = true } label: {
                Label(geneticsStore.summary == nil ? "Open Genetics & CPIC" : "Search drugs & genes", systemImage: "helix")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .accessibilityIdentifier("labs.openGenetics")
        }
        .id("labs-genetics")
    }

    private func statusBadge(_ status: LabStatus) -> some View {
        let tone: TrTone
        switch status {
        case .normal: tone = .good
        case .high, .low: tone = .crit
        case .unknown: tone = .quiet
        }
        return TrBadge(status.label, tone: tone)
    }
}

/// Longitudinal biomarker detail view with Swift Charts trend, reference band, and tappable source-page links.
struct LabSeriesDetailSheet: View {
    let series: LabSeries
    let labStore: LabStore

    @Environment(\.dismiss) private var dismiss
    @State private var viewingSource: LabReading?

    private var currentSeries: LabSeries {
        labStore.allSeries.first { $0.id == series.id } ?? series
    }

    private var points: [(reading: LabReading, date: Date)] {
        currentSeries.readings.map { r in
            (r, LogTime.parse(r.collectedOn) ?? Date())
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: LogMetric.stack) {
                    headerCard
                    if points.count >= 2 {
                        trendChartCard
                    }
                    historyCard
                }
                .padding(.horizontal, LogMetric.gutter)
                .padding(.vertical, 12)
            }
            .background(LogColor.bg.ignoresSafeArea())
            .navigationTitle(currentSeries.displayName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(item: $viewingSource) { reading in
                let doc = labStore.document(id: reading.documentId)
                LabSourceViewerSheet(reading: reading, document: doc, fileURL: doc.flatMap { labStore.sourceFileURL(for: $0) })
            }
        }
    }

    private var headerCard: some View {
        LogCard {
            if let latest = currentSeries.latest {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(Fmt.num(latest.value, latest.digits)) \(latest.unit)")
                            .font(.logNumber(30))
                            .foregroundStyle(LogColor.ink)
                        Text("Collected \(latest.collectedOn)")
                            .font(.footnote)
                            .foregroundStyle(LogColor.ink2)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 6) {
                        TrBadge(latest.status.label, tone: latest.status == .normal ? .good : (latest.status == .unknown ? .quiet : .crit))
                        if let loinc = currentSeries.loincCode {
                            Text("LOINC \(loinc)")
                                .font(.caption2.monospaced())
                                .foregroundStyle(LogColor.ink2)
                        }
                    }
                }
                if let rangeText = formattedRange(latest) {
                    PropRow("Reference range", rangeText)
                }
                if let delta = currentSeries.delta {
                    PropRow("Change vs previous", "\(Fmt.signed(delta, latest.digits)) \(latest.unit)")
                }
            }
        }
    }

    private var trendChartCard: some View {
        let vals = points.map(\.reading.value)
        let lows = [vals.min(), currentSeries.refLow].compactMap { $0 }
        let highs = [vals.max(), currentSeries.refHigh].compactMap { $0 }
        let lo = (lows.min() ?? 0) * 0.9
        let hi = (highs.max() ?? 10) * 1.1
        return LogCard("History") {
            Chart {
                if let rLo = currentSeries.refLow, let rHi = currentSeries.refHigh {
                    RectangleMark(yStart: .value("Low", rLo), yEnd: .value("High", rHi))
                        .foregroundStyle(LogColor.good.opacity(0.12))
                } else if let rHi = currentSeries.refHigh {
                    RuleMark(y: .value("Upper limit", rHi))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                        .foregroundStyle(LogColor.good)
                } else if let rLo = currentSeries.refLow {
                    RuleMark(y: .value("Lower limit", rLo))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                        .foregroundStyle(LogColor.good)
                }
                ForEach(points, id: \.reading.id) { pt in
                    LineMark(
                        x: .value("Date", pt.date),
                        y: .value(currentSeries.unit, pt.reading.value)
                    )
                    .foregroundStyle(LogColor.accent)
                    .lineStyle(StrokeStyle(lineWidth: 2.5))

                    PointMark(
                        x: .value("Date", pt.date),
                        y: .value(currentSeries.unit, pt.reading.value)
                    )
                    .foregroundStyle(pt.reading.status == .normal || pt.reading.status == .unknown ? LogColor.accent : LogColor.crit)
                    .symbolSize(48)
                }
            }
            .chartYScale(domain: lo...max(lo + 1, hi))
            .frame(height: 190)
        }
    }

    private var historyCard: some View {
        LogCard("Readings & sources") {
            VStack(spacing: 0) {
                ForEach(Array(currentSeries.readings.reversed().enumerated()), id: \.element.id) { idx, reading in
                    if idx > 0 {
                        Rectangle().fill(LogColor.hairline).frame(height: 1)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline) {
                            Text("\(Fmt.num(reading.value, reading.digits)) \(reading.unit)")
                                .font(.headline.monospacedDigit())
                                .foregroundStyle(LogColor.ink)
                            Spacer()
                            Text(reading.collectedOn)
                                .font(.caption)
                                .foregroundStyle(LogColor.ink2)
                        }
                        if reading.convertedFromRaw {
                            Text("Standardized from \(Fmt.num(reading.rawValue, 2)) \(reading.rawUnit) (\(reading.rawName))")
                                .font(.caption)
                                .foregroundStyle(LogColor.link)
                        } else if reading.rawName != reading.displayName {
                            Text("Printed as “\(reading.rawName)”")
                                .font(.caption)
                                .foregroundStyle(LogColor.ink2)
                        }
                        HStack(spacing: 10) {
                            Button { viewingSource = reading } label: {
                                Label(labStore.citationLabel(for: reading), systemImage: "doc.text.magnifyingglass")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(LogColor.link)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(LogColor.accentSoft, in: Capsule())
                            }
                            .buttonStyle(.plain)
                            Spacer()
                            Button(role: .destructive) {
                                labStore.deleteReading(id: reading.id)
                            } label: {
                                Image(systemName: "trash")
                                    .font(.caption)
                                    .foregroundStyle(LogColor.ink2)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 10)
                }
            }
        }
    }

    private func formattedRange(_ r: LabReading) -> String? {
        switch (r.refLow, r.refHigh) {
        case let (lo?, hi?): return "\(Fmt.num(lo, r.digits)) – \(Fmt.num(hi, r.digits)) \(r.unit)"
        case let (nil, hi?): return "< \(Fmt.num(hi, r.digits)) \(r.unit)"
        case let (lo?, nil): return "> \(Fmt.num(lo, r.digits)) \(r.unit)"
        case (nil, nil): return nil
        }
    }
}
