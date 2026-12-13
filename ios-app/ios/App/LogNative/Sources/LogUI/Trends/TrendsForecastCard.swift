import SwiftUI
import LogCore

/// Sleep and recovery forecast for a specific calendar day, plus verified personal patterns.
struct TrForecastCard: View {
    let prediction: MLPrediction?

    var body: some View {
        TimelineView(.everyMinute) { context in
            card(today: LogTime.today(TodayDebug.now ?? context.date))
        }
        .id("trends-ml-forecast")
    }

    private var targetDay: String? {
        guard let day = prediction?.day, day.count == 10, LogTime.shift(day, 0) == day else { return nil }
        // The stored prediction day is the last day used as input.
        return LogTime.shift(day, 1)
    }

    @ViewBuilder private func card(today: String) -> some View {
        let day = targetDay
        let expired = day.map { $0 < today } ?? false
        let current = day == today || day == LogTime.shift(today, 1)
        let probability = prediction?.sleepCrashProb.flatMap { (0...1).contains($0) ? $0 : nil }
        let hrv = prediction?.predictedHrvMs.flatMap { Int(exactly: $0.rounded()) }

        if (!current || (probability == nil && hrv == nil)) && prediction?.patterns?.isEmpty != false {
            Label(expired ? "Sleep forecast expired" : "No current sleep forecast", systemImage: "moon.zzz")
                .font(.footnote)
                .foregroundStyle(LogColor.ink2)
                .padding(.horizontal, 4)
        } else {
            forecastContent(day: day, current: current, expired: expired, probability: probability, hrv: hrv)
        }
    }

    private func forecastContent(day: String?, current: Bool, expired: Bool, probability: Double?, hrv: Int?) -> some View {
        LogCard("Sleep and recovery forecast") {
            VStack(alignment: .leading, spacing: 12) {
                if let day, expired || current {
                    Text(LogTime.longDate(LogTime.noon(day)))
                        .font(.caption)
                        .foregroundStyle(LogColor.ink2)
                }

                if current, let prediction, probability != nil || hrv != nil {
                    HStack(spacing: 10) {
                        if let probability {
                            riskTile(probability, level: prediction.sleepCrashLevel)
                        }
                        if let hrv {
                            hrvTile(hrv, baseline: prediction.hrvBaseline28d)
                        }
                    }
                    if let drivers = prediction.drivers, !drivers.isEmpty {
                        driversView(drivers)
                    }
                } else {
                    Text(expired ? "This forecast has expired." : "No current forecast available.")
                        .font(.subheadline)
                        .foregroundStyle(LogColor.ink2)
                }

                if let patterns = prediction?.patterns, !patterns.isEmpty {
                    Divider().overlay(LogColor.hairline)
                    patternsView(patterns)
                }
            }
        }
    }

    private func riskStyle(_ level: String?) -> (label: String, fg: Color, bg: Color)? {
        switch level?.lowercased() {
        case "high": ("High risk", LogColor.critInk, LogColor.critSoft)
        case "moderate": ("Moderate risk", LogColor.warnInk, LogColor.warnSoft)
        case "low": ("Low risk", LogColor.goodInk, LogColor.goodSoft)
        default: nil
        }
    }

    private func riskTile(_ probability: Double, level: String?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Sleep < 5.5 h")
                .font(.caption.weight(.medium))
                .foregroundStyle(LogColor.ink2)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("\(Int((probability * 100).rounded()))%")
                    .font(.title2.weight(.bold).monospacedDigit())
                    .foregroundStyle(LogColor.ink)
                if let risk = riskStyle(level) {
                    Text(risk.label)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(risk.fg)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(risk.bg, in: Capsule())
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(LogColor.surface2, in: RoundedRectangle(cornerRadius: LogMetric.innerRadius))
    }

    private func hrvTile(_ hrv: Int, baseline: Double?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Predicted HRV")
                .font(.caption.weight(.medium))
                .foregroundStyle(LogColor.ink2)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text("\(hrv) ms")
                    .font(.title2.weight(.bold).monospacedDigit())
                    .foregroundStyle(LogColor.ink)
                if let baseline, let delta = Int(exactly: (Double(hrv) - baseline).rounded()) {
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

    private func driversView(_ drivers: [MLDriver]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Factors in this forecast")
                .font(.caption.weight(.semibold))
                .foregroundStyle(LogColor.ink2)
            ForEach(drivers) { driver in
                HStack(alignment: .top, spacing: 8) {
                    Circle()
                        .fill(driver.direction == "positive" ? LogColor.good : LogColor.warn)
                        .frame(width: 7, height: 7)
                        .padding(.top, 5)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(driver.label)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(LogColor.ink)
                        Text(driver.detail)
                            .font(.caption)
                            .foregroundStyle(LogColor.ink2)
                    }
                }
            }
        }
    }

    private func patternsView(_ patterns: [MLPattern]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Verified patterns in your data")
                .font(.caption.weight(.semibold))
                .foregroundStyle(LogColor.ink2)
            ForEach(patterns) { pattern in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(pattern.summary)
                        .font(.caption)
                        .foregroundStyle(LogColor.ink)
                    Spacer(minLength: 6)
                    if let r = pattern.r {
                        Text(String(format: "r=%.2f", r))
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(LogColor.ink2)
                    }
                }
            }
        }
    }
}
