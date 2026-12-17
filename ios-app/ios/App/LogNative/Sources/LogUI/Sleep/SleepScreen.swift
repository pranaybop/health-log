import SwiftUI
import LogCore
import LogWhoop

/// Sleep & Overnight Recovery detail view combining Apple Watch and WHOOP data
/// with research-backed sleep scoring (AASM, NSF, Nedeltcheva 2010, Sleep Regularity).
/// Opened from Today's Sleep summary or Trends → Body instead of occupying a dedicated tab.
struct SleepDetailContent: View {
    var day: String? = nil
    @Environment(LogStore.self) private var store
    @State private var showResearchNotes = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let now = TodayDebug.now ?? Date()
        VStack(alignment: .leading, spacing: LogMetric.stack) {
            if let d = store.dashboard {
                let r = SleepCalc.report(d, now: now, viewing: day)
                #if os(macOS)
                MacTwoColumn(breakpoint: 840) {
                    heroCard(r)
                    if isCurrent { metabolicCard(r) }
                    sevenNightCard(r)
                } trailing: {
                    researchGrid(r)
                    if let readiness = r.readiness {
                        overnightVitalsCard(readiness)
                    }
                }
                #else
                heroCard(r)
                researchGrid(r)
                if isCurrent { metabolicCard(r) }
                if let readiness = r.readiness {
                    overnightVitalsCard(readiness)
                }
                sevenNightCard(r)
                #endif
            } else {
                LogCard { EmptyNote(store.errorMessage ?? "Loading sleep data…") }
            }
        }
    }

    private var isCurrent: Bool {
        day == nil || day == LogTime.today(TodayDebug.now ?? Date())
    }

    // MARK: - 1. Hero Score & Stages

    private func heroCard(_ r: SleepCalc.Report) -> some View {
        LogCard {
            HStack(alignment: .center, spacing: 16) {
                scoreRing(score: r.score)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(r.band)
                            .font(.headline)
                            .foregroundStyle(LogColor.ink)
                        if let src = r.source {
                            sourcePill(src)
                        }
                    }
                    if let h = r.hours {
                        Text("\(Fmt.num(h, 1)) h asleep")
                            .font(.title2.weight(.bold))
                            .monospacedDigit()
                            .foregroundStyle(LogColor.ink)
                    }
                    Text("Target \(Fmt.num(r.needHours, 1)) h · \(LogTime.shortDate(key: r.nightKey))")
                        .font(.footnote)
                        .foregroundStyle(LogColor.ink2)
                    if isCurrent { liveWhoopBadge }
                }
                Spacer(minLength: 0)
            }

            if let stages = r.stages {
                if r.restorativePct != nil {
                    stagesBar(stages)
                } else {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(r.source == "WHOOP" ? "Watch stages · Separate source" : "Sleep stages · Incomplete")
                            .font(.subheadline.weight(.medium))
                        Text("Deep \(stageMinutes(stages.deep)) · REM \(stageMinutes(stages.rem)) · Core \(stageMinutes(stages.core))")
                        Text("Stages are excluded from this score.")
                    }
                    .font(.caption)
                    .foregroundStyle(LogColor.ink2)
                    .accessibilityIdentifier("sleep.partialStages")
                }
            }
        }
        .accessibilityIdentifier("sleep.hero")
    }

    @ViewBuilder
    private var liveWhoopBadge: some View {
        let client = WhoopClient.shared
        if client.isActive || client.summary.batteryPercent != nil {
            HStack(spacing: 6) {
                if client.isLive, let hr = client.latestReading?.heartRate {
                    Label("\(hr) bpm", systemImage: "heart.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(LogColor.goodInk)
                }
                if let bat = client.summary.batteryPercent {
                    Label(
                        client.summary.isCharging ? "\(bat)% ⚡" : "\(bat)%",
                        systemImage: client.summary.isCharging ? "battery.100.bolt" : "battery.75"
                    )
                    .font(.caption.weight(.medium))
                    .foregroundStyle(client.summary.isCharging ? LogColor.goodInk : LogColor.ink2)
                }
                if let pack = client.summary.packBatteryPercent {
                    Text("Pack \(pack)%")
                        .font(.caption)
                        .foregroundStyle(LogColor.ink2)
                }
            }
            .monospacedDigit()
            .padding(.top, 2)
        }
    }

    private func scoreRing(score: Int?) -> some View {
        let fraction = Double(score ?? 0) / 100.0
        let tint: Color = {
            guard let s = score else { return LogColor.ink2 }
            if s >= 80 { return LogColor.good }
            if s >= 65 { return LogColor.accent }
            return LogColor.warn
        }()
        return ZStack {
            Circle()
                .stroke(LogColor.surface2, lineWidth: 9)
            Circle()
                .trim(from: 0, to: max(0.02, fraction))
                .stroke(tint, style: StrokeStyle(lineWidth: 9, lineCap: .round))
                .rotationEffect(.degrees(-90))
            VStack(spacing: 0) {
                Text(score.map { "\($0)" } ?? "—")
                    .font(.system(size: 26, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(LogColor.ink)
                Text("score")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(LogColor.ink2)
            }
        }
        .frame(width: 82, height: 82)
    }

    private func stageMinutes(_ value: Double?) -> String {
        guard let value, value >= 0 else { return "missing" }
        return "\(Fmt.num(value))m"
    }

    private func stagesBar(_ s: SleepStages) -> some View {
        let total = max(1, s.total)
        let deep = s.deep ?? 0
        let rem = s.rem ?? 0
        let core = s.core ?? 0
        let awake = s.awake ?? 0
        return VStack(alignment: .leading, spacing: 6) {
            GeometryReader { g in
                HStack(spacing: 2) {
                    if deep > 0 { RoundedRectangle(cornerRadius: 3).fill(LogColor.s3).frame(width: g.size.width * deep / total) }
                    if rem > 0 { RoundedRectangle(cornerRadius: 3).fill(LogColor.s4).frame(width: g.size.width * rem / total) }
                    if core > 0 { RoundedRectangle(cornerRadius: 3).fill(LogColor.s1).frame(width: g.size.width * core / total) }
                    if awake > 0 { RoundedRectangle(cornerRadius: 3).fill(LogColor.axis).frame(width: g.size.width * awake / total) }
                }
            }
            .frame(height: 10)
            HStack(spacing: 12) {
                stageLegend("Deep", min: deep, color: LogColor.s3)
                stageLegend("REM", min: rem, color: LogColor.s4)
                stageLegend("Core", min: core, color: LogColor.s1)
                if awake > 0 { stageLegend("Awake", min: awake, color: LogColor.axis) }
            }
        }
        .padding(.top, 4)
    }

    private func stageLegend(_ label: String, min: Double, color: Color) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text("\(label) \(Int(min.rounded()))m")
                .font(.caption2)
                .monospacedDigit()
                .foregroundStyle(LogColor.ink2)
        }
    }

    // MARK: - 2. Research Metrics 2x2 Grid

    private func researchGrid(_ r: SleepCalc.Report) -> some View {
        LogCard("Sleep metrics") {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: typeSize.isAccessibilitySize ? 1 : 2), spacing: 10) {
                metricTile(
                    title: "7-day sleep debt",
                    value: r.hasDebtData ? "\(Fmt.num(r.debt7dHours, 1)) h" : "—",
                    sub: r.debtBand,
                    good: r.hasDebtData && r.debt7dHours < 2.0
                )
                metricTile(
                    title: "Efficiency",
                    value: r.efficiencyPct.map { "\(Int($0.rounded()))%" } ?? "—",
                    sub: "Target ≥ 85%",
                    good: (r.efficiencyPct ?? 0) >= 85
                )
                metricTile(
                    title: "Restorative (Deep+REM)",
                    value: r.restorativePct.map { "\(Int($0.rounded()))%" } ?? "—",
                    sub: r.restorativePct == nil ? "Needs matching stage data" : "Target 35–45%",
                    good: (r.restorativePct ?? 0) >= 35
                )
                metricTile(
                    title: "7-night regularity",
                    value: r.consistencyScore.map { "\($0)/100" } ?? "—",
                    sub: "Duration stability",
                    good: (r.consistencyScore ?? 0) >= 80
                )
            }

            DisclosureGroup("Research basis", isExpanded: $showResearchNotes) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("• Sleep Need (7.5 h + strain bump): AASM/CDC 7–9 h adult consensus.")
                    Text("• Efficiency (≥ 85%) & Restorative Deep+REM (35–45%): National Sleep Foundation guidelines (Ohayon et al., 2017).")
                    Text("• Regularity: Phillips et al. (2017) & Windred et al. (2024) link stable sleep timing/duration to lower metabolic risk.")
                    Text("• Weight-loss cue: Nedeltcheva et al. (Ann. Intern. Med., 2010) showed <6 h sleep during a deficit increases lean-mass loss & hunger.")
                }
                .font(.caption)
                .foregroundStyle(LogColor.ink2)
                .padding(.top, 4)
            }
            .font(.footnote.weight(.medium))
            .foregroundStyle(LogColor.ink2)
        }
        .accessibilityIdentifier("sleep.metrics")
    }

    private func metricTile(title: String, value: String, sub: String, good: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption)
                .foregroundStyle(LogColor.ink2)
            Text(value)
                .font(.title3.weight(.bold))
                .monospacedDigit()
                .foregroundStyle(LogColor.ink)
            Text(sub)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(value == "—" ? LogColor.ink2 : (good ? LogColor.goodInk : LogColor.warnInk))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(LogColor.surface2, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: - 3. Weight-Loss & Metabolic Cue

    private func metabolicCard(_ r: SleepCalc.Report) -> some View {
        LogCard("Weight-loss impact") {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: r.metabolicIsWarning ? "exclamationmark.triangle.fill" : "checkmark.seal.fill")
                    .foregroundStyle(r.metabolicIsWarning ? LogColor.warnInk : LogColor.goodInk)
                Text(r.metabolicCue)
                    .font(.subheadline)
                    .foregroundStyle(LogColor.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityIdentifier("sleep.metabolic")
    }

    // MARK: - 4. Overnight Recovery Vitals (Watch + WHOOP)

    private func overnightVitalsCard(_ readiness: Readiness.Day) -> some View {
        let vitals = readiness.parts.filter { ["hrv", "rhr", "resp", "temp", "spo2"].contains($0.id) }
        return Group {
            if !vitals.isEmpty {
                LogCard("Overnight vitals") {
                    VStack(spacing: 0) {
                        ForEach(Array(vitals.enumerated()), id: \.element.id) { idx, p in
                            if idx > 0 { Rectangle().fill(LogColor.hairline).frame(height: 1) }
                            HStack {
                                Text(p.label)
                                    .font(.subheadline)
                                    .foregroundStyle(LogColor.ink)
                                if let src = p.source {
                                    sourcePill(src)
                                }
                                Spacer()
                                Text(formattedPart(p))
                                    .font(.subheadline.weight(.semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(LogColor.ink)
                            }
                            .padding(.vertical, 8)
                        }
                    }
                }
                .accessibilityIdentifier("sleep.vitals")
            }
        }
    }

    // MARK: - 5. 7-Night Trend

    private func sevenNightCard(_ r: SleepCalc.Report) -> some View {
        let maxH = max(9.5, r.last7Nights.compactMap(\.hours).max() ?? 8.5)
        return LogCard("Last 7 nights") {
            HStack(alignment: .bottom, spacing: 8) {
                ForEach(r.last7Nights) { n in
                    VStack(spacing: 4) {
                        Text(n.hours.map { Fmt.num($0, 1) } ?? "—")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(LogColor.ink2)
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(barColor(hours: n.hours, need: n.needHours))
                            .frame(height: max(4, CGFloat((n.hours ?? 0) / maxH) * 72))
                        Text(shortWeekday(n.day))
                            .font(.caption2)
                            .foregroundStyle(LogColor.ink2)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(height: 108, alignment: .bottom)
        }
        .accessibilityIdentifier("sleep.week")
    }

    private func barColor(hours: Double?, need: Double) -> Color {
        guard let h = hours else { return LogColor.surface2 }
        if h >= need - 0.5 { return LogColor.good }
        if h >= 6.0 { return LogColor.accent }
        return LogColor.warn
    }

    private func shortWeekday(_ key: String) -> String {
        String(LogTime.weekdayDate(LogTime.noon(key)).prefix(3))
    }

    private func formattedPart(_ p: Readiness.Part) -> String {
        switch p.id {
        case "temp": return "\(Fmt.num(p.value, 1)) °F"
        case "resp": return "\(Fmt.num(p.value, 1)) /min"
        case "spo2": return "\(Fmt.num(p.value, 0))%"
        default: return "\(Fmt.num(p.value, 0)) \(p.unit)"
        }
    }

    private func sourcePill(_ src: String) -> some View {
        Text(src)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(src == "Watch" ? LogColor.ink2 : LogColor.accent)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                (src == "Watch" ? LogColor.surface2 : LogColor.accent.opacity(0.12)),
                in: Capsule()
            )
    }
}

/// Pushed Sleep detail page (used from Trends → Body).
struct SleepDetailPage: View {
    var body: some View {
        ScrollView {
            SleepDetailContent()
                .padding(LogMetric.gutter)
        }
        .background(LogColor.bg.ignoresSafeArea())
        .navigationTitle("Sleep & recovery")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Modal Sleep detail sheet (opened from Today's Sleep summary).
struct SleepDetailSheet: View {
    let day: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                SleepDetailContent(day: day)
                    .padding(LogMetric.gutter)
            }
            .background(LogColor.bg.ignoresSafeArea())
            .navigationTitle("Sleep & recovery")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.large])
    }
}
