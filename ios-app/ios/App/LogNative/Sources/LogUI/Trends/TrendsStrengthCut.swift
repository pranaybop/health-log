// Ported from openNutrition by Duarte Santos (https://github.com/DuarteSantos8/openNutrition):
// the StrengthCard in src/app/(app)/checkin/page.tsx and its English text in src/i18n/en.ts.
// openNutrition, Copyright (C) 2026 Duarte Santos, is licensed under the GNU AGPL v3.0 or later.
// This file is a work based on it and is under the same licence.

import SwiftUI
import LogCore

/// Hevy lifts next to the diet: is strength holding on this cut? Only lifts trained in both windows.
struct StrengthOnCutView: View {
    let s: StrengthOnCut

    static let title = "Strength on this diet"
    static let how = "Estimated one-rep max from Hevy, last 2 weeks against the 3 before."

    /// Losing weight over the same 5 weeks (openNutrition uses the planned pace; we use the trend).
    static func cutting(_ s: StrengthOnCut) -> Bool { (s.weightChange ?? 0) <= -0.005 }

    static func line(_ s: StrengthOnCut) -> String {
        let cut = cutting(s)
        switch s.verdict {
        case .slipping:
            return cut
                ? "Your lifts are slipping on this cut. A slower pace usually protects strength, and the scale still moves."
                : "Your lifts are down, but the diet is not cutting hard. Sleep, stress or a tough block?"
        case .climbing:
            return "Your lifts are going up. Whatever is on your plate, it works."
        case .holding:
            return cut ? "Strength is holding while the weight comes off. That is exactly the goal." : "Strength is holding steady."
        }
    }

    static func row(_ l: StrengthOnCut.LiftChange) -> String {
        "Best estimate \(Fmt.num(l.before, 0)) lb → \(Fmt.num(l.recent, 0)) lb"
    }

    /// +1.2% · −3.9% · ±0.0%
    static func pct(_ l: StrengthOnCut.LiftChange) -> String {
        "\(l.pct > 0 ? "+" : l.pct < 0 ? "−" : "±")\(Fmt.num(abs(l.pct), 1))%"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(Self.title).font(.subheadline.weight(.semibold)).foregroundStyle(LogColor.ink)
            ForEach(s.lifts) { l in
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(l.title).font(.subheadline).foregroundStyle(LogColor.ink)
                        Text(Self.row(l)).font(.footnote).foregroundStyle(LogColor.ink2)
                    }
                    Spacer(minLength: 8)
                    Text(Self.pct(l))
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(l.pct <= -1 ? LogColor.critInk : l.pct >= 1 ? LogColor.goodInk : LogColor.ink2)
                }
                .accessibilityElement(children: .combine)
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: s.verdict == .slipping ? "info.circle" : "dumbbell")
                    .foregroundStyle(s.verdict == .slipping ? LogColor.warnInk : LogColor.ink2)
                    .accessibilityHidden(true)
                Text(Self.line(s))
                    .font(.subheadline).foregroundStyle(LogColor.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Caption(Self.how)
        }
        .padding(.vertical, 2)
    }
}
