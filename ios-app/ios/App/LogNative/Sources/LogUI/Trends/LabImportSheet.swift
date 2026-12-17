import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import PDFKit
import PhotosUI
import Vision
import UniformTypeIdentifiers
import LogCore

struct PickedDocumentFile: Sendable, Equatable, Identifiable {
    let id = UUID()
    let filename: String
    let fileExtension: String
    let data: Data
}

/// Native iOS document picker backed by `UIDocumentPickerViewController(..., asCopy: true)`.
/// Copying into the app sandbox avoids iCloud/Files security-scoped read errors and SwiftUI
/// `.fileImporter` presentation glitches when used inside sheets.
struct DocumentPickerSheet: UIViewControllerRepresentable {
    let contentTypes: [UTType]
    let onComplete: (Result<PickedDocumentFile, Error>?) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onComplete: onComplete)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: contentTypes, asCopy: true)
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onComplete: (Result<PickedDocumentFile, Error>?) -> Void

        init(onComplete: @escaping (Result<PickedDocumentFile, Error>?) -> Void) {
            self.onComplete = onComplete
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard let url = urls.first else {
                onComplete(nil)
                return
            }
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try Data(contentsOf: url)
                let picked = PickedDocumentFile(
                    filename: url.lastPathComponent,
                    fileExtension: url.pathExtension.lowercased(),
                    data: data
                )
                onComplete(.success(picked))
            } catch {
                onComplete(.failure(error))
            }
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onComplete(nil)
        }
    }
}

enum LabImportMode: Identifiable, Equatable {
    case pdf
    case pickedFile(PickedDocumentFile)
    case photo
    case manual

    var id: String {
        switch self {
        case .pdf: return "pdf"
        case .pickedFile(let file): return "picked-\(file.id.uuidString)"
        case .photo: return "photo"
        case .manual: return "manual"
        }
    }
}

/// Imports a lab PDF (PDFKit text extraction), photo (on-device Vision OCR), or manual reading,
/// lets the user review every LOINC/UCUM standardized row, and saves locally under the active account.
struct LabImportSheet: View {
    let initialMode: LabImportMode
    let labStore: LabStore

    @Environment(\.dismiss) private var dismiss
    @State private var showFileImporter = false
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var busy = false
    @State private var aiBusy = false
    @State private var statusMessage: String?
    @State private var errorMessage: String?

    @State private var reportTitle = ""
    @State private var labName = ""
    @State private var collectedOn = LogTime.today()
    @State private var filename = "Manual entry"
    @State private var mediaKind: LabMediaKind = .manual
    @State private var sourceData: Data?
    @State private var sourceExtension: String?
    @State private var extractedPages: [LabPageText] = []
    @State private var draftRows: [LabDraftRow] = []
    @State private var hasPickedSource = false

    // Manual single-row quick add fields
    @State private var manualName = ""
    @State private var manualValue = ""
    @State private var manualUnit = "mg/dL"
    @State private var manualRefLow = ""
    @State private var manualRefHigh = ""

    private var aiConfig: MealAIConfig? { MealAIConfig.load() }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: LogMetric.stack) {
                    if initialMode == .manual {
                        manualEntryCard
                    } else {
                        sourcePickerCard
                        if !draftRows.isEmpty || hasPickedSource {
                            reportMetaCard
                            extractedRowsCard
                        }
                    }
                    if let errorMessage {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(LogColor.critInk)
                            .padding(.horizontal, 4)
                    }
                    if let statusMessage {
                        Text(statusMessage)
                            .font(.footnote)
                            .foregroundStyle(LogColor.ink2)
                            .padding(.horizontal, 4)
                    }
                }
                .padding(.horizontal, LogMetric.gutter)
                .padding(.vertical, 12)
            }
            .background(LogColor.bg.ignoresSafeArea())
            .navigationTitle(titleText)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                }
                if initialMode != .manual {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Save") { saveImportedReport() }
                            .fontWeight(.semibold)
                            .disabled(busy || selectedValidCount == 0)
                    }
                }
            }
            .sheet(isPresented: $showFileImporter) {
                DocumentPickerSheet(contentTypes: [.pdf, .commaSeparatedText, .plainText]) { result in
                    showFileImporter = false
                    if let result { handlePickedDocument(result) }
                }
                .ignoresSafeArea()
            }
            .onChange(of: selectedPhoto) { _, item in
                guard let item else { return }
                Task { await handlePhotoImport(item) }
            }
            .task {
                if case .pickedFile(let file) = initialMode, !hasPickedSource {
                    await processPickedDocument(file)
                }
            }
        }
    }

    private var titleText: String {
        switch initialMode {
        case .pdf, .pickedFile: return "Import lab PDF"
        case .photo: return "Import lab photo"
        case .manual: return "Add lab reading"
        }
    }

    private var selectedValidCount: Int {
        draftRows.filter { $0.include && $0.standardizedPreview(collectedOn: collectedOn) != nil }.count
    }

    // MARK: - Source picker

    private var sourcePickerCard: some View {
        LogCard("Source document") {
            if busy {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Reading lab values on this iPhone…")
                        .font(.subheadline)
                        .foregroundStyle(LogColor.ink2)
                }
            } else {
                HStack(spacing: 10) {
                    Button { showFileImporter = true } label: {
                        Label("Choose PDF or CSV", systemImage: "doc.badge.plus")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(LogColor.accent)

                    PhotosPicker(selection: $selectedPhoto, matching: .images) {
                        Label("Choose photo", systemImage: "photo.on.rectangle")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                if !extractedPages.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(LogColor.good)
                        Text("\(filename) · \(extractedPages.count) page\(extractedPages.count == 1 ? "" : "s")")
                            .font(.footnote)
                            .foregroundStyle(LogColor.ink2)
                    }
                }
                if let cfg = aiConfig, !extractedPages.isEmpty {
                    Button {
                        Task { await runAIEnhancement(config: cfg) }
                    } label: {
                        HStack(spacing: 6) {
                            if aiBusy { ProgressView().controlSize(.small) }
                            Label("Enhance extraction with \(cfg.provider.name)", systemImage: "sparkles")
                                .font(.subheadline.weight(.medium))
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(aiBusy)
                }
                Caption("PDF text, photo OCR, and LOINC/UCUM unit standardization run offline on this iPhone. Nothing leaves the phone unless you tap Enhance with your own AI key.")
            }
        }
    }

    // MARK: - Metadata

    private var reportMetaCard: some View {
        LogCard("Report details") {
            VStack(alignment: .leading, spacing: 12) {
                MLInput(label: "Report title", text: $reportTitle, placeholder: "Annual panel")
                MLInput(label: "Lab name", text: $labName, placeholder: "Quest Diagnostics, LabCorp…")
                MLInput(label: "Collection date (YYYY-MM-DD)", text: $collectedOn, placeholder: "2026-12-15")
            }
        }
    }

    // MARK: - Extracted rows review

    private var extractedRowsCard: some View {
        LogCard("Extracted readings (\(selectedValidCount))", accessory: {
            Button {
                draftRows.append(LabDraftRow(rawName: "", valueText: "", rawUnit: "mg/dL", pageNumber: 1))
            } label: {
                Label("Add row", systemImage: "plus")
                    .font(.footnote.weight(.semibold))
            }
        }) {
            if draftRows.isEmpty {
                EmptyNote("No tabular readings were detected automatically. Tap Add row, or use Enhance with AI for complex layouts.")
            } else {
                VStack(spacing: 12) {
                    ForEach($draftRows) { $row in
                        draftRowEditor(row: $row)
                    }
                }
            }
        }
    }

    private func draftRowEditor(row: Binding<LabDraftRow>) -> some View {
        let preview = row.wrappedValue.standardizedPreview(collectedOn: collectedOn)
        let res = row.wrappedValue.resolution
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Toggle("", isOn: row.include)
                    .labelsHidden()
                    .tint(LogColor.accent)
                TextField("Test name", text: row.rawName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(LogColor.ink)
                if let page = row.wrappedValue.pageNumber {
                    Text("p.\(page)")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(LogColor.ink2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(LogColor.surface2, in: Capsule())
                }
                Button(role: .destructive) {
                    let id = row.wrappedValue.id
                    draftRows.removeAll { $0.id == id }
                } label: {
                    Image(systemName: "trash").font(.caption)
                }
            }
            HStack(spacing: 8) {
                TextField("Value", text: row.valueText)
                    .keyboardType(.decimalPad)
                    .font(.subheadline)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(LogColor.surface2, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                TextField("Unit", text: row.rawUnit)
                    .font(.subheadline)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(LogColor.surface2, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            if let analyte = res.analyte, let preview {
                HStack(spacing: 6) {
                    Text("\(analyte.name) · LOINC \(analyte.loinc)")
                        .font(.caption)
                        .foregroundStyle(LogColor.goodInk)
                    if preview.convertedFromRaw {
                        Text("→ \(Fmt.num(preview.value, preview.digits)) \(preview.unit)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(LogColor.link)
                    }
                }
                if let note = preview.unitNote, !preview.convertedFromRaw {
                    Text(note)
                        .font(.caption2)
                        .foregroundStyle(LogColor.warnInk)
                }
            } else if res.rejectedAsCategory {
                Text("Broad panel header — will stay unmapped.")
                    .font(.caption)
                    .foregroundStyle(LogColor.warnInk)
            } else if !row.wrappedValue.rawName.isEmpty {
                Text("Unmapped test — saved with its original name and unit.")
                    .font(.caption)
                    .foregroundStyle(LogColor.ink2)
            }
            Divider()
        }
    }

    // MARK: - Manual entry card

    private var manualEntryCard: some View {
        let preview = LabDraftRow(
            rawName: manualName,
            valueText: manualValue,
            rawUnit: manualUnit,
            refLowText: manualRefLow,
            refHighText: manualRefHigh
        ).standardizedPreview(collectedOn: collectedOn)
        return LogCard("Manual lab entry") {
            VStack(alignment: .leading, spacing: 14) {
                MLInput(label: "Biomarker name", text: $manualName, placeholder: "LDL, HbA1c, ApoB, Vitamin D…")
                HStack(spacing: 10) {
                    MLInput(label: "Value", text: $manualValue, placeholder: "92", keyboard: .decimalPad)
                    MLInput(label: "Unit", text: $manualUnit, placeholder: "mg/dL, mmol/L, %")
                }
                HStack(spacing: 10) {
                    MLInput(label: "Ref low (optional)", text: $manualRefLow, placeholder: "Auto", keyboard: .decimalPad)
                    MLInput(label: "Ref high (optional)", text: $manualRefHigh, placeholder: "Auto", keyboard: .decimalPad)
                }
                MLInput(label: "Date collected (YYYY-MM-DD)", text: $collectedOn, placeholder: LogTime.today())
                if let preview {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(preview.displayName)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(LogColor.ink)
                            if let loinc = preview.loincCode {
                                Text("LOINC \(loinc)")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(LogColor.link)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(LogColor.accentSoft, in: Capsule())
                            }
                        }
                        Text("Stored as \(Fmt.num(preview.value, preview.digits)) \(preview.unit) · \(preview.status.label)")
                            .font(.footnote)
                            .foregroundStyle(LogColor.ink2)
                        if let note = preview.unitNote {
                            Text(note)
                                .font(.caption)
                                .foregroundStyle(preview.convertedFromRaw ? LogColor.link : LogColor.warnInk)
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(LogColor.surface2, in: RoundedRectangle(cornerRadius: LogMetric.innerRadius, style: .continuous))
                }
                Button {
                    saveManualReading()
                } label: {
                    Text("Save reading")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .tint(LogColor.accent)
                .disabled(preview == nil)
            }
        }
    }

    // MARK: - Actions

    private func handlePickedDocument(_ result: Result<PickedDocumentFile, Error>) {
        errorMessage = nil
        statusMessage = nil
        switch result {
        case .failure(let err):
            errorMessage = "Could not read that file: \(err.localizedDescription)"
        case .success(let file):
            Task { await processPickedDocument(file) }
        }
    }

    private func processPickedDocument(_ file: PickedDocumentFile) async {
        errorMessage = nil
        statusMessage = nil
        busy = true
        defer { busy = false }

        let isPDF = file.fileExtension == "pdf" || file.data.starts(with: Data("%PDF".utf8))
        var pages: [LabPageText] = []
        if isPDF, let pdf = PDFDocument(data: file.data) {
            for idx in 0..<pdf.pageCount {
                let page = pdf.page(at: idx)
                var text = page?.string ?? ""
                // Fall back to on-device Vision OCR for scanned/image-only PDF pages.
                if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   let page,
                   let cgImage = renderPDFPage(page) {
                    text = (try? await recognizeText(in: cgImage)) ?? ""
                }
                pages.append(LabPageText(pageNumber: idx + 1, text: text))
            }
            mediaKind = .pdf
            sourceData = file.data
            sourceExtension = "pdf"
        } else {
            let text = String(data: file.data, encoding: .utf8) ?? String(decoding: file.data, as: UTF8.self)
            pages = [LabPageText(pageNumber: 1, text: text)]
            mediaKind = .manual
            sourceData = nil
            sourceExtension = nil
        }
        applyParsedPages(pages, filename: file.filename)
    }

    private func renderPDFPage(_ page: PDFPage) -> CGImage? {
        let bounds = page.bounds(for: .mediaBox)
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        let scale: CGFloat = 2.0
        let targetSize = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        let renderer = UIGraphicsImageRenderer(size: targetSize)
        let image = renderer.image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: targetSize))
            ctx.cgContext.translateBy(x: 0, y: targetSize.height)
            ctx.cgContext.scaleBy(x: scale, y: -scale)
            page.draw(with: .mediaBox, to: ctx.cgContext)
        }
        return image.cgImage
    }

    private func handlePhotoImport(_ item: PhotosPickerItem) async {
        errorMessage = nil
        statusMessage = nil
        busy = true
        defer { busy = false }
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else {
                errorMessage = "Could not load that image."
                return
            }
            #if canImport(UIKit)
            guard let image = UIImage(data: data),
                  let cgImage = image.cgImage else {
                errorMessage = "Could not load that image."
                return
            }
            let text = try await recognizeText(in: cgImage)
            let jpeg = image.jpegData(compressionQuality: 0.85) ?? data
            #elseif canImport(AppKit)
            guard let image = NSImage(data: data),
                  let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                errorMessage = "Could not load that image."
                return
            }
            let text = try await recognizeText(in: cgImage)
            let rep = NSBitmapImageRep(cgImage: cgImage)
            let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.85]) ?? data
            #endif
            mediaKind = .image
            sourceData = jpeg
            sourceExtension = "jpg"
            applyParsedPages([LabPageText(pageNumber: 1, text: text)], filename: "Lab photo \(LogTime.today()).jpg")
        } catch {
            errorMessage = "Could not read text from the photo: \(error.localizedDescription)"
        }
    }

    private func applyParsedPages(_ pages: [LabPageText], filename name: String) {
        extractedPages = pages
        filename = name
        hasPickedSource = true
        let parsed = LabParser.parse(pages: pages)
        if reportTitle.isEmpty {
            reportTitle = name.replacingOccurrences(of: ".pdf", with: "", options: .caseInsensitive)
                .replacingOccurrences(of: ".jpg", with: "", options: .caseInsensitive)
        }
        if let lab = parsed.detectedLabName { labName = lab }
        if let date = parsed.detectedDate { collectedOn = date }
        draftRows = parsed.rows
        statusMessage = parsed.rows.isEmpty
            ? "Loaded \(pages.count) page\(pages.count == 1 ? "" : "s"), but no tabular readings matched automatically."
            : "Found \(parsed.rows.count) reading\(parsed.rows.count == 1 ? "" : "s") across \(pages.count) page\(pages.count == 1 ? "" : "s"). Review before saving."
    }

    private func runAIEnhancement(config: MealAIConfig) async {
        aiBusy = true
        errorMessage = nil
        defer { aiBusy = false }
        do {
            let parsed = try await LabAIExtractor.extract(config: config, pages: extractedPages)
            if let lab = parsed.detectedLabName, !lab.isEmpty { labName = lab }
            if let date = parsed.detectedDate, LogTime.parse(date) != nil { collectedOn = date }
            draftRows = parsed.rows
            statusMessage = "AI extracted \(parsed.rows.count) reading\(parsed.rows.count == 1 ? "" : "s"). Standardized offline with LOINC and UCUM."
        } catch let e as LogError {
            errorMessage = e.message
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func saveImportedReport() {
        let day = LogTime.parse(collectedOn) != nil ? collectedOn : LogTime.today()
        let readings = draftRows.compactMap { row -> LabReading? in
            guard row.include else { return nil }
            return row.standardizedPreview(collectedOn: day)
        }
        guard !readings.isEmpty else {
            errorMessage = "Select at least one valid reading to save."
            return
        }
        labStore.importReport(
            title: reportTitle.isEmpty ? filename : reportTitle,
            filename: filename,
            labName: labName.isEmpty ? nil : labName,
            collectedOn: day,
            pageCount: max(1, extractedPages.count),
            mediaKind: mediaKind,
            sourceData: sourceData,
            fileExtension: sourceExtension,
            readings: readings
        )
        dismiss()
    }

    private func saveManualReading() {
        let day = LogTime.parse(collectedOn) != nil ? collectedOn : LogTime.today()
        let row = LabDraftRow(
            rawName: manualName,
            valueText: manualValue,
            rawUnit: manualUnit,
            refLowText: manualRefLow,
            refHighText: manualRefHigh
        )
        guard let reading = row.standardizedPreview(collectedOn: day) else {
            errorMessage = "Enter a biomarker name and numeric value."
            return
        }
        labStore.addManualReading(reading)
        dismiss()
    }

    private func recognizeText(in cgImage: CGImage) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            let request = VNRecognizeTextRequest { req, err in
                if let err {
                    continuation.resume(throwing: err)
                    return
                }
                let observations = req.results as? [VNRecognizedTextObservation] ?? []
                let lines = observations.compactMap { $0.topCandidates(1).first?.string }
                continuation.resume(returning: lines.joined(separator: "\n"))
            }
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            do {
                try handler.perform([request])
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }
}
