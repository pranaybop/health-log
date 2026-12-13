import SwiftUI
import LogCore

/// Nothing leaves Log unless the user chooses Copy or Share on this screen.
struct LogReportSharing: View {
    let report: DiaryReport
    @Environment(\.openURL) private var openURL
    @Environment(LogStore.self) private var store
    @State private var copied = false
    @State private var openFailed = false

    var body: some View {
        List {
            Section {
                Text("Only the daily readings listed here are included. No names, meal descriptions, account details, notes or previous comparison period.")
                LabeledContent("Dates", value: "\(report.days.first ?? "") – \(report.days.last ?? "")")
                LabeledContent("Days with values", value: "\(report.data.count)")
                ForEach(report.series) { item in
                    LabeledContent(item.metric.title, value: item.metric.unit)
                }
            } header: { Text("Review first") }
            if let text = report.agentJSON(), !report.data.isEmpty {
                Section {
                    DisclosureGroup("Preview shared data") {
                        Text(text).font(.caption.monospaced()).textSelection(.enabled)
                    }
                    Button {
                        UIPasteboard.general.setItems([["public.utf8-plain-text": text]], options: [
                            .localOnly: true, .expirationDate: Date().addingTimeInterval(300)
                        ])
                        copied = true
                    } label: {
                        Label(copied ? "Copied for five minutes" : "Copy for OpenBot", systemImage: "doc.on.doc")
                    }
                    .accessibilityIdentifier("report.copy")
                    if store.isOwner && !store.isDemo, let link = LogBot.url {
                        Button {
                            openURL(link) { success in openFailed = !success }
                        } label: { Label("Open Log in OpenBot", systemImage: "arrow.up.forward.app") }
                    }
                    if openFailed { Text(LogBot.unavailableMessage).foregroundStyle(LogColor.critInk) }
                    ShareLink(item: text) { Label("Share selected readings", systemImage: "square.and.arrow.up") }
                } footer: {
                    Text("Paste the report in the chat you choose and ask for a summary or comparison. Opening OpenBot sends nothing. A copy sent to a chat stays there.")
                }
            } else {
                Text("There are no recorded values to share for these dates.").foregroundStyle(.secondary)
            }
        }
        .navigationTitle("OpenBot report")
        .navigationBarTitleDisplayMode(.inline)
    }
}
