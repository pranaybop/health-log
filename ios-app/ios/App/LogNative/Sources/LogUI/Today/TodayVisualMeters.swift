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

/// Bevel-style 3-column dotted macro matrices (Protein, Carbs, Fat) with gram totals.
struct MacroDotRow: View {
    let proteinG: Double
    let carbsG: Double
    let fatG: Double
    var proteinTarget: Double?

    var body: some View {
        let totalG = max(1, proteinG + carbsG + fatG)
        let proFill = proteinTarget.map { $0 > 0 ? min(1, proteinG / $0) : 0 } ?? min(1, proteinG / totalG)
        let carbFill = min(1, carbsG / max(totalG, 150))
        let fatFill = min(1, fatG / max(totalG, 70))

        HStack(spacing: 12) {
            MacroDotColumn(label: "Protein", grams: proteinG, fill: proFill, color: LogColor.macroProtein)
            MacroDotColumn(label: "Carbs", grams: carbsG, fill: carbFill, color: LogColor.macroCarbs)
            MacroDotColumn(label: "Fat", grams: fatG, fill: fatFill, color: LogColor.macroFat)
        }
        .padding(.vertical, 4)
    }
}

private struct MacroDotColumn: View {
    let label: String
    let grams: Double
    let fill: Double
    let color: Color

    private let cols = 7
    private let rows = 3

    var body: some View {
        let total = cols * rows
        let lit = grams > 0 ? max(1, Int((max(0, min(1, fill)) * Double(total)).rounded())) : 0
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text("\(Fmt.num(grams, 0)) g")
                    .font(.logNumber(14, weight: .bold))
                    .foregroundStyle(LogColor.ink)
                Spacer(minLength: 0)
            }
            VStack(spacing: 3.5) {
                ForEach(0..<rows, id: \.self) { row in
                    HStack(spacing: 3.5) {
                        ForEach(0..<cols, id: \.self) { col in
                            let index = (rows - 1 - row) * cols + col
                            Circle()
                                .fill(index < lit ? color : LogColor.surface2)
                                .frame(width: 7, height: 7)
                        }
                    }
                }
            }
            Text(label)
                .font(.caption.weight(.medium))
                .foregroundStyle(LogColor.ink2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(LogColor.surface2.opacity(0.45), in: RoundedRectangle(cornerRadius: LogMetric.innerRadius, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue("\(Fmt.num(grams, 0)) grams")
    }
}
