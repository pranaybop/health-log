import SwiftUI
import LogCore

struct LogQuickActions: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let weigh: () -> Void
    let checkIn: () -> Void

    var body: some View {
        let layout = typeSize >= .xxLarge
            ? AnyLayout(VStackLayout(spacing: 8))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 8))
        layout {
            LogMealButton()
            Button(action: weigh) {
                LogActionLabel(title: "Weigh in")
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("quick.weigh")
            Button(action: checkIn) {
                LogActionLabel(title: "Check in")
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("quick.checkin")
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Quick actions")
    }
}

struct LogActionLabel: View {
    let title: String
    var primary = false

    var body: some View {
        HStack(spacing: 4) {
            if primary {
                Image(systemName: "plus").font(.caption.bold()).accessibilityHidden(true)
            }
            Text(title).font(.subheadline.weight(.semibold))
                .multilineTextAlignment(.center)
        }
        .foregroundStyle(primary ? Color.white : LogColor.link)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, minHeight: 44)
        .background(primary ? LogColor.accent : LogColor.surface, in: RoundedRectangle(cornerRadius: 12))
        .contentShape(Rectangle())
    }
}

struct QuickWeighInSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                MLWeighInCard()
                    .padding(LogMetric.gutter)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(LogColor.bg.ignoresSafeArea())
            .navigationTitle("Weigh in")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            }
            .modifier(MLKeyboardDoneOverlay())
        }
        .presentationDetents([.large])
    }
}
