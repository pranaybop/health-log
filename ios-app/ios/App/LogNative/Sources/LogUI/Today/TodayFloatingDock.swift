import SwiftUI
import LogCore

/// Floating bottom Bevel-style Ask pill + circular quick-log (+) button pinned above the tab bar.
struct TodayFloatingDock: View {
    let openAsk: () -> Void
    let logMeal: () -> Void
    let openCheckin: () -> Void
    let openLogTab: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(action: openAsk) {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(LogColor.ringDrug)
                    Text("Ask Log anything")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(LogColor.ink2)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .frame(height: 44)
                .modifier(FloatingGlassSurface(capsule: true))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Ask Log anything")

            Menu {
                Button { logMeal() } label: { Label("Log a meal", systemImage: "fork.knife") }
                Button { openCheckin() } label: { Label("Today’s check-in", systemImage: "checkmark.circle") }
                Button { openLogTab() } label: { Label("Weigh-in, dose or workout", systemImage: "plus.circle") }
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(LogColor.ink)
                    .frame(width: 44, height: 44)
                    .modifier(FloatingGlassSurface(capsule: false))
            }
            .accessibilityLabel("Quick log")
        }
        .padding(.horizontal, LogMetric.gutter)
        .padding(.top, 4)
        .padding(.bottom, 8)
    }
}

private struct FloatingGlassSurface: ViewModifier {
    let capsule: Bool

    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            if capsule {
                content.glassEffect(.regular.interactive(), in: .capsule)
            } else {
                content.glassEffect(.regular.interactive(), in: .circle)
            }
        } else {
            fallback(content)
        }
        #else
        fallback(content)
        #endif
    }

    @ViewBuilder private func fallback(_ content: Content) -> some View {
        if capsule {
            content
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(LogColor.cardBorder.opacity(0.8), lineWidth: 0.75))
        } else {
            content
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().strokeBorder(LogColor.cardBorder.opacity(0.8), lineWidth: 0.75))
        }
    }
}

/// Modal sheet wrapping AskSectionView so Today's floating Ask pill answers questions right in place.
struct TodayAskSheet: View {
    let dashboard: Dashboard
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                AskSectionView(dashboard: dashboard)
                    .padding(LogMetric.gutter)
            }
            .background(LogColor.bg.ignoresSafeArea())
            .navigationTitle("Ask Log")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.large])
    }
}
