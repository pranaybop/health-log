import SwiftUI
import LogCore

struct LogQuickActions: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let weigh: () -> Void
    let checkIn: () -> Void

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 8))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 8))
        layout {
            LogMealButton(compact: true)
            Button(action: weigh) {
                LogActionLabel(title: "Weigh in", icon: "scalemass")
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("quick.weigh")
            Button(action: checkIn) {
                LogActionLabel(title: "Check in", icon: "checkmark.circle")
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
    let icon: String

    var body: some View {
        VStack(spacing: 5) {
            Image(systemName: icon)
                .font(.body.weight(.medium))
                .foregroundStyle(LogColor.link)
                .accessibilityHidden(true)
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(LogColor.ink)
                .multilineTextAlignment(.center)
        }
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, minHeight: 52)
        .background(LogColor.surface, in: RoundedRectangle(cornerRadius: 14))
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
