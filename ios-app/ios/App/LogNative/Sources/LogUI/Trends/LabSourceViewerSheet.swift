import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import PDFKit
import LogCore

/// Opens the exact lab PDF page or photo a reading came from, with the extracted source line
/// and standardization trail pinned above it.
struct LabSourceViewerSheet: View {
    let reading: LabReading
    let document: LabSourceDocument?
    let fileURL: URL?

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                provenanceHeader
                Divider()
                contentBody
            }
            .background(LogColor.bg)
            .navigationTitle(document?.labName ?? document?.title ?? "Source")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private var provenanceHeader: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(reading.displayName)
                    .font(.headline)
                    .foregroundStyle(LogColor.ink)
                if let loinc = reading.loincCode {
                    Text("LOINC \(loinc)")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(LogColor.link)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(LogColor.accentSoft, in: Capsule())
                }
                Spacer(minLength: 4)
                Text("\(Fmt.num(reading.value, reading.digits)) \(reading.unit)")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(LogColor.ink)
            }
            HStack(spacing: 10) {
                Text(reading.collectedOn)
                    .font(.caption)
                    .foregroundStyle(LogColor.ink2)
                if let page = reading.pageNumber {
                    Text("Page \(page)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(LogColor.ink2)
                }
                if reading.convertedFromRaw {
                    Text("From \(Fmt.num(reading.rawValue, 2)) \(reading.rawUnit)")
                        .font(.caption)
                        .foregroundStyle(LogColor.link)
                }
            }
            if let rawLine = reading.sourceLine, !rawLine.isEmpty {
                Text(rawLine)
                    .font(.caption.monospaced())
                    .foregroundStyle(LogColor.ink)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(LogColor.surface2, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .textSelection(.enabled)
            }
        }
        .padding(.horizontal, LogMetric.gutter)
        .padding(.vertical, 12)
        .background(LogColor.surface)
    }

    @ViewBuilder
    private var contentBody: some View {
        if let fileURL, let document {
            switch document.mediaKind {
            case .pdf:
                LabPDFKitView(url: fileURL, targetPage: reading.pageNumber ?? 1)
                    .ignoresSafeArea(edges: .bottom)
            case .image:
                #if canImport(UIKit)
                if let uiImage = UIImage(contentsOfFile: fileURL.path) {
                    ScrollView([.horizontal, .vertical]) {
                        Image(uiImage: uiImage)
                            .resizable()
                            .scaledToFit()
                            .padding(LogMetric.gutter)
                    }
                } else {
                    missingSourceView
                }
                #elseif canImport(AppKit)
                if let nsImage = NSImage(contentsOfFile: fileURL.path) {
                    ScrollView([.horizontal, .vertical]) {
                        Image(nsImage: nsImage)
                            .resizable()
                            .scaledToFit()
                            .padding(LogMetric.gutter)
                    }
                } else {
                    missingSourceView
                }
                #endif
            case .manual:
                manualSourceView
            }
        } else if document?.mediaKind == .manual || document == nil {
            manualSourceView
        } else {
            missingSourceView
        }
    }

    private var manualSourceView: some View {
        ContentUnavailableView(
            "Manual entry",
            systemImage: "square.and.pencil",
            description: Text("This reading was entered manually without an attached PDF or photo.")
        )
    }

    private var missingSourceView: some View {
        ContentUnavailableView(
            "Original file unavailable",
            systemImage: "doc.text.magnifyingglass",
            description: Text("The extracted line and citation are saved above, but the original file is not stored on this device.")
        )
    }
}

#if canImport(UIKit)
private struct LabPDFKitView: UIViewRepresentable {
    let url: URL
    let targetPage: Int

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.backgroundColor = UIColor.systemGroupedBackground
        if let doc = PDFDocument(url: url) {
            view.document = doc
            let idx = max(0, min(doc.pageCount - 1, targetPage - 1))
            if let page = doc.page(at: idx) {
                view.go(to: page)
            }
        }
        return view
    }

    func updateUIView(_ uiView: PDFView, context: Context) {}
}
#elseif canImport(AppKit)
private struct LabPDFKitView: NSViewRepresentable {
    let url: URL
    let targetPage: Int

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.backgroundColor = NSColor.windowBackgroundColor
        if let doc = PDFDocument(url: url) {
            view.document = doc
            let idx = max(0, min(doc.pageCount - 1, targetPage - 1))
            if let page = doc.page(at: idx) {
                view.go(to: page)
            }
        }
        return view
    }

    func updateNSView(_ nsView: PDFView, context: Context) {}
}
#endif
