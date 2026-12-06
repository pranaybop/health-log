import SwiftUI
import LogCore

/// Adherence-neutral weekly calorie bank + pinned protein floor for GLP-1 appetite waves.
struct TodayWeeklyBankCard: View {
    let bank: AdaptiveCoach.WeeklyBank

    private var bankBadge: (text: String, fg: Color, bg: Color) {
        if bank.bankedKcal >= 150 {
            return ("+\(Int(bank.bankedKcal.rounded())) banked", LogColor.goodInk, LogColor.goodSoft)
        } else if bank.bankedKcal <= -150 {
            return ("Rebalancing", LogColor.accent, LogColor.accentSoft)
        } else {
            return ("On pace", LogColor.goodInk, LogColor.goodSoft)
        }
    }

    var body: some View {
        LogCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text("WEEKLY BANK")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(LogColor.ink2)
                        .tracking(0.6)
                    Spacer()
                    Text(bankBadge.text)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(bankBadge.fg)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(bankBadge.bg, in: Capsule())
                }

                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Rebalanced target")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(LogColor.ink2)
                        Text("\(TrendsCalc.num(bank.rebalancedDaily)) kcal")
                            .font(.title3.weight(.bold).monospacedDigit())
                            .foregroundStyle(LogColor.ink)
                        Text("\(TrendsCalc.num(bank.remainingWeek)) left · \(bank.daysLeft)d")
                            .font(.caption2)
                            .foregroundStyle(LogColor.ink2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(LogColor.surface2, in: RoundedRectangle(cornerRadius: LogMetric.innerRadius))

                    if let pf = bank.proteinFloor, pf > 0 {
                        let remP = max(0, pf - bank.todayProtein)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Protein floor")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(LogColor.ink2)
                            Text("\(Int(pf.rounded())) g")
                                .font(.title3.weight(.bold).monospacedDigit())
                                .foregroundStyle(LogColor.ink)
                            Text(remP > 0 ? "\(Int(remP.rounded())) g left · \(bank.proteinDaysHit)/\(max(1, bank.loggedDays))d hit" : "Hit today · \(bank.proteinDaysHit)/\(max(1, bank.loggedDays))d")
                                .font(.caption2)
                                .foregroundStyle(remP == 0 ? LogColor.goodInk : LogColor.ink2)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(LogColor.surface2, in: RoundedRectangle(cornerRadius: LogMetric.innerRadius))
                    }
                }

                Text(bank.cycleNote)
                    .font(.caption)
                    .foregroundStyle(LogColor.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
