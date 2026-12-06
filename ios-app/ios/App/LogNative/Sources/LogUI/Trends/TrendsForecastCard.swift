import SwiftUI
import LogCore

/// Tomorrow's ML forecast (sleep-crash risk & HRV) plus verified personal patterns.
struct TrForecastCard: View {
    let prediction: MLPrediction

    private var riskStyle: (label: String, fg: Color, bg: Color) {
        switch prediction.sleepCrashLevel?.lowercased() {
        case "high":
            return ("High risk", LogColor.critInk, LogColor.critSoft)
        case "moderate":
            return ("Moderate risk", LogColor.warnInk, LogColor.warnSoft)
        default:
            return ("Low risk", LogColor.goodInk, LogColor.goodSoft)
        }
    }

    var body: some View {
        LogCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    Text("TOMORROW'S FORECAST")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(LogColor.ink2)
                        .tracking(0.6)
                    Spacer()
                    Text(LogTime.shortDate(key: prediction.day))
                        .font(.caption)
                        .foregroundStyle(LogColor.ink2)
                }

                // Forecast tiles
                HStack(spacing: 10) {
                    if let prob = prediction.sleepCrashProb {
                        let pct = Int((prob * 100).rounded())
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Sleep < 5.5 h")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(LogColor.ink2)
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text("\(pct)%")
                                    .font(.title2.weight(.bold).monospacedDigit())
                                    .foregroundStyle(LogColor.ink)
                                Text(riskStyle.label)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(riskStyle.fg)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(riskStyle.bg, in: Capsule())
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(LogColor.surface2, in: RoundedRectangle(cornerRadius: LogMetric.innerRadius))
                    }

                    if let hrv = prediction.predictedHrvMs {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Next-day HRV")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(LogColor.ink2)
                            HStack(alignment: .firstTextBaseline, spacing: 4) {
                                Text("\(Int(hrv.rounded())) ms")
                                    .font(.title2.weight(.bold).monospacedDigit())
                                    .foregroundStyle(LogColor.ink)
                                if let base = prediction.hrvBaseline28d {
                                    let delta = Int((hrv - base).rounded())
                                    Text(delta >= 0 ? "+\(delta)" : "\(delta)")
                                        .font(.caption.weight(.semibold).monospacedDigit())
                                        .foregroundStyle(delta >= 0 ? LogColor.goodInk : LogColor.warnInk)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(LogColor.surface2, in: RoundedRectangle(cornerRadius: LogMetric.innerRadius))
                    }
                }

                // Today's key drivers
                if let drivers = prediction.drivers, !drivers.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Today's drivers")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(LogColor.ink2)
                        ForEach(drivers) { d in
                            HStack(alignment: .top, spacing: 8) {
                                Circle()
                                    .fill(d.direction == "positive" ? LogColor.good : LogColor.warn)
                                    .frame(width: 7, height: 7)
                                    .padding(.top, 5)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(d.label)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(LogColor.ink)
                                    Text(d.detail)
                                        .font(.caption)
                                        .foregroundStyle(LogColor.ink2)
                                }
                            }
                        }
                    }
                }

                // Verified personal patterns
                if let patterns = prediction.patterns, !patterns.isEmpty {
                    Divider().overlay(LogColor.hairline)
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Verified patterns in your data")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(LogColor.ink2)
                        ForEach(patterns) { p in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(p.summary)
                                    .font(.caption)
                                    .foregroundStyle(LogColor.ink)
                                Spacer(minLength: 6)
                                if let r = p.r {
                                    Text(String(format: "r=%.2f", r))
                                        .font(.caption2.weight(.semibold).monospacedDigit())
                                        .foregroundStyle(LogColor.ink2)
                                }
                            }
                        }
                    }
                }
            }
        }
        .id("trends-ml-forecast")
    }
}
