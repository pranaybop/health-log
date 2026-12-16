import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import UniformTypeIdentifiers
import LogCore

/// Privacy-first opt-in sheet for sharing selected standardized lab readings with OpenBot.
/// Nothing is sent automatically; copying expires from the clipboard after five minutes.
struct LabOpenBotShareSheet: View {
    let labStore: LabStore

    @Environment(\.dismiss) private var dismiss
    @State private var outOfRangeOnly = false
    @State private var copied = false

    private var packet: LabOpenBotPacket {
        let snap = LabRecordSnapshot(documents: labStore.documents, readings: labStore.readings)
        return LabOpenBotPacket.make(from: snap, outOfRangeOnly: outOfRangeOnly)
    }

    private var jsonText: String { packet.jsonString() }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: LogMetric.stack) {
                    LogCard("Prepare labs for OpenBot") {
                        TrLead("Review the exact standardized readings before sharing. Every value keeps its LOINC code and source page citation; no raw PDFs or account info are included.")
                        Toggle("Only out-of-range readings", isOn: $outOfRangeOnly)
                            .tint(LogColor.accent)
                        HStack(spacing: 10) {
                            Button {
                                copyExpiring()
                            } label: {
                                Label(copied ? "Copied (expires in 5m)" : "Copy for OpenBot", systemImage: copied ? "checkmark" : "doc.on.doc")
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 4)
                            }
                            .buttonStyle(.borderedProminent)
                            .buttonBorderShape(.capsule)
                            .tint(LogColor.accent)
                            .disabled(packet.readings.isEmpty)
                            .accessibilityIdentifier("labs.openbot.copy")

                            ShareLink(item: jsonText, preview: SharePreview("Log labs (\(packet.readings.count) readings)")) {
                                Label("Share", systemImage: "square.and.arrow.up")
                                    .font(.subheadline.weight(.semibold))
                                    .padding(.vertical, 4)
                            }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                            .disabled(packet.readings.isEmpty)
                        }
                        Caption("Nothing leaves your phone until you paste or share it into a chat. Clipboard copies expire automatically after five minutes.")
                    }

                    LogCard("Preview (\(packet.readings.count) reading\(packet.readings.count == 1 ? "" : "s"))") {
                        if packet.readings.isEmpty {
                            EmptyNote(outOfRangeOnly ? "No out-of-range lab readings to share." : "Import or add a lab reading first.")
                        } else {
                            Text(jsonText)
                                .font(.caption.monospaced())
                                .foregroundStyle(LogColor.ink)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(10)
                                .background(LogColor.surface2, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                    }
                }
                .padding(.horizontal, LogMetric.gutter)
                .padding(.vertical, 12)
            }
            .background(LogColor.bg.ignoresSafeArea())
            .navigationTitle("Prepare for OpenBot")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func copyExpiring() {
        #if canImport(UIKit)
        let item: [String: Any] = [UTType.utf8PlainText.identifier: jsonText]
        let expiry = Date().addingTimeInterval(300)
        UIPasteboard.general.setItems([item], options: [.expirationDate: expiry])
        #elseif canImport(AppKit)
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(jsonText, forType: .string)
        let count = pb.changeCount
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 300_000_000_000)
            if NSPasteboard.general.changeCount == count {
                NSPasteboard.general.clearContents()
            }
        }
        #endif
        copied = true
    }
}
