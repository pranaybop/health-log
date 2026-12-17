import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import CoreTransferable
import UniformTypeIdentifiers
import LogCore

/// The prescriber CSV, made when it's shared.
struct TrCSVFile: Transferable {
    var name: String
    var dashboard: Dashboard

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .commaSeparatedText) { file in
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(file.name)
            try Data(Analytics.Trends.prescriberCSV(file.dashboard).utf8).write(to: url, options: [.atomic, .completeFileProtection])
            return SentTransferredFile(url)
        }
    }
}

/// The whole payload as JSON, made when it's shared.
struct TrJSONFile: Transferable {
    var name: String
    var dashboard: Dashboard

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .json) { file in
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(file.name)
            try Analytics.Trends.exportJSON(file.dashboard).write(to: url, options: [.atomic, .completeFileProtection])
            return SentTransferredFile(url)
        }
    }
}

struct ExportSettingsView: View {
    @Environment(LogStore.self) private var store

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: LogMetric.stack) {
                if let dashboard = store.dashboard {
                    let now = TodayDebug.now ?? Date()
                    let targets = TrendsCalc.targets(dashboard)
                    TrExportCard(dashboard: dashboard, today: LogTime.today(now), proteinTarget: targets.protein)
                } else {
                    LogCard("Prescriber export") {
                        EmptyNote("Sign in and refresh your log to export CSV, JSON, or PDF reports.")
                    }
                }
            }
            .padding(LogMetric.gutter)
        }
        .background(LogColor.bg.ignoresSafeArea())
        .navigationTitle("Export & reports")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct TrExportCard: View {
    var dashboard: Dashboard
    var today: String
    var proteinTarget: Double?

    var body: some View {
        let csvName = "log-prescriber-\(today).csv"
        let jsonName = "log-\(today).json"
        return LogCard("Prescriber export") {
            TrLead("Files stay on this phone. Save a print view as a PDF from the print sheet.")
            VStack(spacing: 10) {
                ShareLink(item: TrCSVFile(name: csvName, dashboard: dashboard), preview: SharePreview(csvName)) {
                    Label("Share CSV", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                ShareLink(item: TrJSONFile(name: jsonName, dashboard: dashboard), preview: SharePreview(jsonName)) {
                    Label("Share JSON", systemImage: "curlybraces").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                Button {
                    Self.printHTML(Analytics.Trends.prescriberHTML(dashboard, now: TodayDebug.now ?? Date()), job: "Log prescriber report")
                } label: {
                    Label("Print or save PDF", systemImage: "printer").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                Button {
                    Self.printHTML(Analytics.Trends.coachPackHTML(dashboard, now: TodayDebug.now ?? Date(), proteinTarget: proteinTarget), job: "Log 4-week coach pack")
                } label: {
                    Label("4-week coach pack", systemImage: "doc.text").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            .controlSize(.large)
            .tint(LogColor.accent)
            Caption("CSV has meals, weigh-ins, doses, check-ins, side effects and measurements. JSON has everything the app loaded.")
            Caption("The 4-week pack is a one-pager of recent weight, doses, protein hit rate, food thoughts and side effects, meant for a doctor.")
        }
    }

    /// The system print sheet for an HTML page (it can also save a PDF).
    @MainActor
    static func printHTML(_ html: String, job: String) {
        #if canImport(UIKit)
        let info = UIPrintInfo(dictionary: nil)
        info.outputType = .general
        info.jobName = job
        let controller = UIPrintInteractionController.shared
        controller.printInfo = info
        controller.printFormatter = UIMarkupTextPrintFormatter(markupText: html)
        controller.present(animated: true, completionHandler: nil)
        #elseif canImport(AppKit)
        let safeName = job.replacingOccurrences(of: " ", with: "-").lowercased()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(safeName).html")
        try? Data(html.utf8).write(to: url, options: .atomic)
        NSWorkspace.shared.open(url)
        #endif
    }
}
