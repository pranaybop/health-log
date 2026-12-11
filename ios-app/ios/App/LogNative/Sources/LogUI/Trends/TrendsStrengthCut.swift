import SwiftUI
import LogCore

/// "Strength is holding on this cut." with each main lift's estimated max, last 2 weeks vs the
/// 3 weeks before, next to the weight change over the same stretch.
struct StrengthOnCutView: View {
    let s: StrengthOnCut

    static func cutting(_ s: StrengthOnCut) -> Bool { (s.weightChange ?? 0) <= -0.005 }

    static func headline(_ s: StrengthOnCut) -> String {
        switch s.verdict {
        case .holding: return cutting(s) ? "Strength is holding on this cut." : "Strength is holding."
        case .climbing: return cutting(s) ? "Strength is climbing, even on a cut." : "Strength is climbing."
        case .slipping: return "Strength is slipping."
        }
    }

    static func detail(_ s: StrengthOnCut) -> String {
        let pct = Fmt.num(abs(s.change) * 100, 0)
        let lifts = s.lifts.count == 1 ? "Your top lift is" : "Your top lifts are"
        var text = pct == Fmt.num(0, 0)
            ? "\(lifts) level with the 3 weeks before"
            : "\(lifts) \(s.change > 0 ? "up" : "down") \(pct)%\(s.lifts.count == 1 ? "" : " on average") vs the 3 weeks before"
        if let w = s.weightChange, abs(w) >= 0.005 {
            text += ", while your weight is \(w < 0 ? "down" : "up") \(Fmt.num(abs(w) * 100, 1))% over 5 weeks"
        }
        text += "."
        if s.verdict == .slipping {
            text += " Hitting your protein target and keeping the weights heavy usually helps."
        }
        return text
    }

    static func row(_ l: StrengthOnCut.LiftChange) -> String {
        "\(Fmt.num(l.before, 0)) → \(Fmt.num(l.recent, 0)) lb (\(Fmt.signed(l.change * 100, 0))%)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(Self.headline(s))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(s.verdict == .slipping ? LogColor.ink : LogColor.goodInk)
            Text(Self.detail(s))
                .font(.subheadline).foregroundStyle(LogColor.ink)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(s.lifts) { l in
                HStack(alignment: .firstTextBaseline) {
                    Text(l.title).foregroundStyle(LogColor.ink2)
                    Spacer(minLength: 8)
                    Text(Self.row(l)).monospacedDigit()
                }
                .font(.footnote)
                .accessibilityElement(children: .combine)
            }
            Caption("Estimated 1-rep max (weight × (1 + reps ÷ 30)) from your best working set of 1 to 12 reps. Last 2 weeks vs the 3 weeks before.")
        }
        .padding(.vertical, 2)
    }
}
