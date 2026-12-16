import SwiftUI
import LogCore

/// Clean Bevel-style section header that sits directly above a card group.
struct TodaySectionHeader: View {
    let title: String

    init(_ title: String) { self.title = title }

    var body: some View {
        #if os(macOS)
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .tracking(0.6)
            .textCase(.uppercase)
            .foregroundStyle(LogColor.ink2)
            .padding(.horizontal, 2)
            .padding(.top, 4)
            .accessibilityAddTraits(.isHeader)
        #else
        Text(title)
            .font(.system(size: 18, weight: .bold))
            .foregroundStyle(LogColor.ink)
            .padding(.horizontal, 4)
            .padding(.top, 6)
            .accessibilityAddTraits(.isHeader)
        #endif
    }
}

/// Bevel-style horizontal segmented pill-tick meter (e.g. Readiness % or Drug level % of peak).
struct SegmentedMeterBar: View {
    let share: Double
    let color: Color
    let valueLabel: String
    var ticks: Int = 34

    var body: some View {
        let clamped = max(0, min(1, share))
        let lit = Int((clamped * Double(ticks)).rounded())
        HStack(spacing: 10) {
            HStack(spacing: 2.5) {
                ForEach(0..<ticks, id: \.self) { i in
                    Capsule()
                        .fill(i < lit ? color : LogColor.surface2)
                        .frame(maxWidth: .infinity, minHeight: 16, maxHeight: 16)
                }
            }
            Text(valueLabel)
                .font(.logNumber(15, weight: .bold))
                .foregroundStyle(LogColor.ink)
                .fixedSize()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityValue(valueLabel)
    }
}
