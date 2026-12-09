import SwiftUI
import LogCore
import LogHealth

/// Bevel-style Biological Age hero card: dark ambient glow, constellation dot cluster,
/// curved semi-circular tick dial (±5 yr range), glowing indicator dot, and tap-to-inspect
/// biomarker breakdown + chronological age picker.
struct TodayBiologicalAge: View {
    let m: TodayModel
    @Environment(LogStore.self) private var store
    @AppStorage("log.bioAge.manualAge") private var manualAge: Double = 0
    @State private var showDetail = false

    private var healthAge: Double? {
        NativeHealthSync.shared.chronologicalAge(now: m.now)
    }

    private var effectiveChronoAge: Double? {
        if manualAge >= 18 && manualAge <= 100 { return manualAge }
        if let h = healthAge { return h }
        if store.isDemo { return 28.0 }
        return nil
    }

    var body: some View {
        let model = BiologicalAgeCalc.compute(m.d, through: m.key, chronologicalAge: effectiveChronoAge)
        Button { showDetail = true } label: {
            card(model)
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $showDetail) {
            BiologicalAgeDetailSheet(
                model: model,
                healthAge: healthAge,
                manualAge: $manualAge
            )
        }
    }

    private func card(_ model: BiologicalAgeModel) -> some View {
        ZStack(alignment: .topTrailing) {
            // Subtle ambient radial glow matching Bevel's Biology card
            RadialGradient(
                colors: [
                    glowColor(model).opacity(0.16),
                    LogColor.surface.opacity(0.0),
                ],
                center: UnitPoint(x: 0.5, y: 0.48),
                startRadius: 12,
                endRadius: 190
            )

            VStack(spacing: 6) {
                Text("Biological Age")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(LogColor.ink)
                Text("As of \(LogTime.shortDate(key: model.asOfDay))")
                    .font(.subheadline)
                    .foregroundStyle(LogColor.ink2)

                BiologicalAgeDial(model: model, accent: glowColor(model))
                    .frame(height: 176)
                    .padding(.top, 4)

                if let bio = model.biologicalAge, let chrono = model.chronologicalAge {
                    let diff = bio - chrono
                    VStack(spacing: 4) {
                        Text(Fmt.num(bio, 1))
                            .font(.logNumber(28, weight: .bold))
                            .foregroundStyle(LogColor.ink)
                        Text(paceCaption(diff))
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(diff <= -0.1 ? LogColor.goodInk : diff >= 0.5 ? LogColor.warnInk : LogColor.ink2)
                    }
                    .padding(.top, -10)
                } else {
                    VStack(spacing: 6) {
                        Text("\(Fmt.signed(model.deltaYears, 1)) yrs")
                            .font(.logNumber(24, weight: .bold))
                            .foregroundStyle(LogColor.ink)
                        Text("Tap to set age · \(model.factors.count) biomarkers active")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(LogColor.link)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(LogColor.accentSoft, in: Capsule())
                    }
                    .padding(.top, -10)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, LogMetric.cardPad)
            .padding(.top, 20)
            .padding(.bottom, 18)

            // Top-right ellipsis circle matching Bevel
            ZStack {
                Circle()
                    .fill(LogColor.surface2.opacity(0.85))
                    .overlay(Circle().strokeBorder(LogColor.cardBorder.opacity(0.6), lineWidth: 0.75))
                Image(systemName: "ellipsis")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(LogColor.ink2)
            }
            .frame(width: 30, height: 30)
            .padding(14)
        }
        .background(LogColor.surface, in: RoundedRectangle(cornerRadius: LogMetric.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: LogMetric.cardRadius, style: .continuous)
                .strokeBorder(LogColor.cardBorder.opacity(0.65), lineWidth: 0.75)
        )
        .clipShape(RoundedRectangle(cornerRadius: LogMetric.cardRadius, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens Biological Age breakdown and age settings")
    }

    private func glowColor(_ model: BiologicalAgeModel) -> Color {
        if model.deltaYears <= -0.3 { return LogColor.ringReadiness }
        if model.deltaYears >= 1.0 { return LogColor.ringCalories }
        return LogColor.ringDrug
    }

    private func paceCaption(_ diff: Double) -> String {
        if abs(diff) < 0.15 { return "Right at your chronological age" }
        let amt = Fmt.num(abs(diff), 1)
        return diff < 0 ? "\(amt) years younger than your age" : "\(amt) years older than your age"
    }
}

struct BiologicalAgeModel: Equatable {
    struct Factor: Identifiable, Equatable {
        let id: String
        let label: String
        let reading: String
        let deltaYears: Double
    }

    let asOfDay: String
    let chronologicalAge: Double?
    let biologicalAge: Double?
    let deltaYears: Double
    let arcMin: Double
    let arcMax: Double
    let arcPosition: Double // 0.0 (left/younger) ... 1.0 (right/older)
    let factors: [Factor]
}

enum BiologicalAgeCalc {
    static let arcHalfSpan: Double = 5.0

    static func compute(_ d: Dashboard, through cutoff: String, chronologicalAge: Double?) -> BiologicalAgeModel {
        let cutStart = LogTime.shift(cutoff, -30)
        let recent = d.dailyHealth.filter { $0.day >= cutStart && $0.day <= cutoff }
        let refAge = chronologicalAge ?? 30.0

        var factors: [BiologicalAgeModel.Factor] = []

        // 1. Resting HR (30d avg; 60 bpm reference)
        if let rhr = mean(recent.compactMap(\.restingHr)) {
            let delta = clamp((rhr - 60.0) * 0.18, -2.5, 3.0)
            factors.append(.init(id: "rhr", label: "Resting HR", reading: "\(Fmt.num(rhr, 1)) bpm", deltaYears: delta))
        }

        // 2. HRV (30d avg; age-adjusted baseline)
        if let hrv = mean(recent.compactMap(\.hrvMs)) {
            let expected = max(35.0, 75.0 - 0.65 * refAge)
            let delta = clamp((expected - hrv) * 0.06, -2.5, 2.5)
            factors.append(.init(id: "hrv", label: "HRV", reading: "\(Fmt.num(hrv, 1)) ms", deltaYears: delta))
        }

        // 3. VO2 Max (90d avg; age-adjusted baseline)
        let vo2Cut = LogTime.shift(cutoff, -90)
        let vo2Rows = d.dailyHealth.filter { $0.day >= vo2Cut && $0.day <= cutoff }.compactMap(\.vo2max)
        if let vo2 = mean(vo2Rows) {
            let expected = max(28.0, 52.0 - 0.30 * refAge)
            let delta = clamp((expected - vo2) * 0.22, -3.5, 3.5)
            factors.append(.init(id: "vo2max", label: "VO₂ Max", reading: Fmt.num(vo2, 1), deltaYears: delta))
        }

        // 4. Sleep (30d avg; 7.5 h optimal)
        if let sleep = mean(recent.compactMap(\.sleepHours)) {
            let delta = clamp((7.5 - sleep) * 0.65, -1.0, 2.0)
            factors.append(.init(id: "sleep", label: "Sleep", reading: "\(Fmt.num(sleep, 1)) h", deltaYears: delta))
        }

        // 5. Body Fat % (latest up to cutoff; 18% baseline)
        let bf = d.measurements
            .compactMap { m -> (String, Double)? in
                guard m.metric == "body_fat_pct", let v = m.value, let dt = m.measuredDate else { return nil }
                let day = LogTime.dayKey(dt)
                return day <= cutoff ? (day, v) : nil
            }
            .sorted { $0.0 < $1.0 }
            .last?.1
        if let bf {
            let delta = clamp((bf - 18.0) * 0.14, -1.5, 2.5)
            factors.append(.init(id: "body_fat", label: "Body Fat", reading: "\(Fmt.num(bf, 1))%", deltaYears: delta))
        }

        // 6. Daily Steps (30d avg; 8,000 steps baseline)
        if let steps = mean(recent.compactMap(\.steps)) {
            let delta = clamp((8000.0 - steps) / 4000.0 * 0.8, -1.5, 1.5)
            factors.append(.init(id: "steps", label: "Daily Steps", reading: Fmt.num(steps, 0), deltaYears: delta))
        }

        let rawDelta = factors.reduce(0.0) { $0 + $1.deltaYears }
        let totalDelta = clamp(rawDelta, -8.0, 8.0)

        let bioAge: Double? = chronologicalAge.map { max(18.0, $0 + totalDelta) }
        let center = chronologicalAge ?? 0.0
        let arcMin = center - arcHalfSpan
        let arcMax = center + arcHalfSpan
        let shownValue = bioAge ?? totalDelta
        let arcPos = clamp((shownValue - arcMin) / (arcMax - arcMin), 0.02, 0.98)

        let latestDay = recent.last?.day ?? cutoff
        return BiologicalAgeModel(
            asOfDay: latestDay,
            chronologicalAge: chronologicalAge,
            biologicalAge: bioAge,
            deltaYears: totalDelta,
            arcMin: arcMin,
            arcMax: arcMax,
            arcPosition: arcPos,
            factors: factors
        )
    }

    private static func mean(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        return values.reduce(0, +) / Double(values.count)
    }

    private static func clamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double {
        max(lo, min(hi, v))
    }
}

/// Bevel-inspired constellation cluster + curved bottom tick gauge.
private struct BiologicalAgeDial: View {
    let model: BiologicalAgeModel
    let accent: Color

    // Deterministic star-cluster offsets (normalized -1...1)
    private static let dots: [(CGFloat, CGFloat, CGFloat, Double)] = {
        var pts: [(CGFloat, CGFloat, CGFloat, Double)] = []
        for i in 0..<46 {
            let fi = Double(i)
            let angle = fi * 2.399963229728653 // golden angle
            let r = sqrt((fi + 0.5) / 46.0)
            let x = CGFloat(cos(angle) * r)
            let y = CGFloat(sin(angle) * r * 0.72)
            let size: CGFloat = (i % 5 == 0) ? 4.5 : (i % 2 == 0 ? 3.2 : 2.2)
            let opacity = 0.25 + 0.6 * (1.0 - r * 0.6)
            pts.append((x, y, size, opacity))
        }
        return pts
    }()

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let cx = w / 2
            let arcRadius = min(w * 0.44, h * 0.82)
            let arcCenterY = h * 0.22
            // Arc spans from 150 deg (bottom-left) counter-clockwise through 90 deg (bottom) to 30 deg (bottom-right)
            let startDeg = 148.0
            let endDeg = 32.0
            let tickCount = 41

            ZStack {
                // Constellation cluster in the upper center
                ForEach(Array(Self.dots.enumerated()), id: \.offset) { idx, d in
                    Circle()
                        .fill(idx % 6 == 0 ? accent.opacity(d.3) : LogColor.ink.opacity(d.3 * 0.75))
                        .frame(width: d.2, height: d.2)
                        .position(x: cx + d.0 * 54, y: h * 0.34 + d.1 * 32)
                }

                // Curved tick marks along bottom arc
                Canvas { ctx, _ in
                    for i in 0..<tickCount {
                        let t = Double(i) / Double(tickCount - 1)
                        let deg = startDeg + (endDeg - startDeg) * t
                        let rad = deg * .pi / 180
                        let isMajor = i % 10 == 0
                        let inner = arcRadius - (isMajor ? 10 : 6)
                        let outer = arcRadius
                        let p1 = CGPoint(x: cx + cos(rad) * inner, y: arcCenterY + sin(rad) * inner)
                        let p2 = CGPoint(x: cx + cos(rad) * outer, y: arcCenterY + sin(rad) * outer)
                        var path = Path()
                        path.move(to: p1)
                        path.addLine(to: p2)
                        let nearMarker = abs(t - model.arcPosition) < 0.08
                        let tickColor = nearMarker ? accent : LogColor.ink2.opacity(isMajor ? 0.55 : 0.28)
                        ctx.stroke(path, with: .color(tickColor), lineWidth: isMajor ? 1.8 : 1.2)
                    }
                }

                // Glowing indicator dot on the arc
                let markerDeg = startDeg + (endDeg - startDeg) * model.arcPosition
                let markerRad = markerDeg * .pi / 180
                let mx = cx + cos(markerRad) * (arcRadius - 3)
                let my = arcCenterY + sin(markerRad) * (arcRadius - 3)
                Circle()
                    .fill(accent.opacity(0.32))
                    .frame(width: 20, height: 20)
                    .position(x: mx, y: my)
                Circle()
                    .fill(Color.white)
                    .frame(width: 10, height: 10)
                    .overlay(Circle().strokeBorder(accent, lineWidth: 1.5))
                    .position(x: mx, y: my)

                // Left & right range labels (e.g. 23.0 ... 33.0 or -5.0 ... +5.0)
                let leftLabel = model.chronologicalAge != nil ? Fmt.num(model.arcMin, 1) : Fmt.signed(model.arcMin, 1)
                let rightLabel = model.chronologicalAge != nil ? Fmt.num(model.arcMax, 1) : Fmt.signed(model.arcMax, 1)
                Text(leftLabel)
                    .font(.caption2.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(LogColor.ink2)
                    .position(x: cx + cos((startDeg + 4) * .pi / 180) * (arcRadius + 16),
                              y: arcCenterY + sin((startDeg + 4) * .pi / 180) * (arcRadius + 14))
                Text(rightLabel)
                    .font(.caption2.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(LogColor.ink2)
                    .position(x: cx + cos((endDeg - 4) * .pi / 180) * (arcRadius + 16),
                              y: arcCenterY + sin((endDeg - 4) * .pi / 180) * (arcRadius + 14))
            }
        }
        .accessibilityHidden(true)
    }
}

private struct BiologicalAgeDetailSheet: View {
    let model: BiologicalAgeModel
    let healthAge: Double?
    @Binding var manualAge: Double
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: LogMetric.stack) {
                    LogCard("How it’s estimated") {
                        Text("Biological Age compares your 30-day Apple Health and body-composition baselines against age-adjusted norms. Lower resting heart rate, higher HRV and VO₂ Max, solid sleep, and lower body fat pull it younger.")
                            .font(.subheadline)
                            .foregroundStyle(LogColor.ink2)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    LogCard("Chronological age") {
                        if let healthAge, manualAge < 18 {
                            PropRow("From Apple Health", "\(Fmt.num(healthAge, 1)) years")
                        }
                        HStack {
                            Text(manualAge >= 18 ? "Custom age: \(Int(manualAge)) years" : "Set age manually")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(LogColor.ink)
                            Spacer()
                            Stepper("", value: Binding(
                                get: { manualAge >= 18 ? manualAge : (healthAge?.rounded() ?? 28) },
                                set: { manualAge = $0 }
                            ), in: 18...95, step: 1)
                            .labelsHidden()
                        }
                        if manualAge >= 18 && healthAge != nil {
                            Button("Use Apple Health age instead") { manualAge = 0 }
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(LogColor.link)
                        }
                    }

                    if !model.factors.isEmpty {
                        LogCard("Biomarker breakdown") {
                            VStack(spacing: 0) {
                                ForEach(Array(model.factors.enumerated()), id: \.element.id) { idx, f in
                                    if idx > 0 { Rectangle().fill(LogColor.hairline).frame(height: 1) }
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(f.label).font(.subheadline.weight(.semibold)).foregroundStyle(LogColor.ink)
                                            Text(f.reading).font(.caption).foregroundStyle(LogColor.ink2)
                                        }
                                        Spacer()
                                        Text("\(Fmt.signed(f.deltaYears, 1)) yr")
                                            .font(.logNumber(15, weight: .bold))
                                            .foregroundStyle(f.deltaYears < -0.05 ? LogColor.goodInk : f.deltaYears > 0.05 ? LogColor.warnInk : LogColor.ink2)
                                    }
                                    .padding(.vertical, 8)
                                }
                            }
                        }
                    }
                }
                .padding(LogMetric.gutter)
            }
            .background(LogColor.bg.ignoresSafeArea())
            .navigationTitle("Biological Age")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
