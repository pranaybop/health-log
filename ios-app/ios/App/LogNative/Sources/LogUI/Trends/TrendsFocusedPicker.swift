import SwiftUI
import LogCore

/// Focused Trends section picker: shows the 5 core tabs in the pill bar and tucks
/// secondary sections (`Training`, `Ask`, `Explore`) into a compact `More ▾` menu, so the
/// menu label never matches a section chip.
struct TrFocusedSectionPicker: View {
    var active: String
    var onPick: (String) -> Void

    private static let primaryIds: Set<String> = ["summary", "labs", "weight", "food", "meds", "body", "biology"]

    private var visibleSections: [TrSection] {
        TrSection.all.filter { Self.primaryIds.contains($0.id) || $0.id == active }
    }

    private var overflowSections: [TrSection] {
        TrSection.all.filter { !Self.primaryIds.contains($0.id) && $0.id != active }
    }

    var body: some View {
        ScrollViewReader { p in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(visibleSections) { s in
                        let on = s.id == active
                        Button { onPick(s.id) } label: {
                            Text(s.label)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(on ? Color.white : LogColor.ink)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(on ? LogColor.accent : LogColor.surface, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .id("chip-\(s.id)")
                        .accessibilityAddTraits(on ? [.isSelected] : [])
                    }
                    if !overflowSections.isEmpty {
                        Menu {
                            ForEach(overflowSections) { s in
                                Button(s.label) { onPick(s.id) }
                            }
                            Divider()
                            Button("Show all tabs") { LogPreferences.shared.focusedTrends = false }
                        } label: {
                            HStack(spacing: 4) {
                                Text("More")
                                Image(systemName: "chevron.down").font(.caption2.weight(.bold))
                            }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(LogColor.ink2)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(LogColor.surface, in: Capsule())
                        }
                        .accessibilityIdentifier("trends.moreMenu")
                    }
                }
                .padding(.vertical, 2)
            }
            .scrollClipDisabled()
            .onAppear { p.scrollTo("chip-\(active)", anchor: .center) }
            .onChange(of: active) { _, v in withAnimation { p.scrollTo("chip-\(v)", anchor: .center) } }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Trends sections")
    }
}
