import SwiftUI
import LogCore

/// Visual model for a peptide/GLP-1 vial graphic: compound color, fill ratio, and state.
struct VialVisualState: Equatable {
    enum Kind: Equatable { case active, sealed, empty }

    let compound: String
    let fill: Double // 0...1
    let kind: Kind

    static func color(for compound: String?) -> Color {
        switch (compound ?? "").lowercased() {
        case "tirzepatide": return LogColor.ringDrug       // sky cyan
        case "retatrutide": return LogColor.ringReadiness  // emerald
        case "semaglutide": return LogColor.ringSleep      // indigo
        case "tesamorelin": return LogColor.ringCalories   // amber
        default:
            switch Compounds.info(compound)?.family {
            case .glp1: return LogColor.s1                 // teal
            case .growth: return LogColor.s2               // orange
            case .recovery: return LogColor.s4             // magenta
            case .other: return LogColor.s3                // blue
            case nil: return LogColor.accent
            }
        }
    }

    static func make(vial: Vial) -> VialVisualState {
        let comp = vial.compound ?? "tirzepatide"
        let unopened = MLVialsCard.isUnopened(vial)
        if unopened {
            return VialVisualState(compound: comp, fill: 1.0, kind: .sealed)
        }
        let ratio = fillRatio(
            remainingMg: vial.remainingMg,
            totalMg: vial.totalMg,
            remainingUnits: vial.remainingUnits,
            totalUnits: vial.totalUnits
        )
        return VialVisualState(compound: comp, fill: ratio, kind: ratio <= 0.001 ? .empty : .active)
    }

    static func fillRatio(remainingMg: Double?, totalMg: Double?, remainingUnits: Double?, totalUnits: Double?) -> Double {
        if let rem = remainingMg, let tot = totalMg, tot > 0 {
            return max(0, min(1, rem / tot))
        }
        if let rem = remainingUnits, let tot = totalUnits, tot > 0 {
            return max(0, min(1, rem / tot))
        }
        if let rem = remainingMg { return rem > 0 ? 1 : 0 }
        if let rem = remainingUnits { return rem > 0 ? 1 : 0 }
        return 0
    }
}

/// Tactile glass peptide vial illustration: compound-colored flip-top cap, metallic crimp
/// collar, frosted glass body with specular reflection + graduation marks, glowing liquid
/// meniscus for active vials, and lyophilized powder puck for sealed stock.
struct VialGraphic: View {
    let state: VialVisualState
    var width: CGFloat = 46
    var height: CGFloat = 76

    private var accent: Color { VialVisualState.color(for: state.compound) }

    var body: some View {
        let capH = height * 0.14
        let crimpH = height * 0.10
        let neckH = height * 0.08
        let bodyTop = capH + crimpH + neckH * 0.4

        ZStack(alignment: .top) {
            // 1. Glass body outline + subtle fill + liquid/powder interior
            ZStack {
                VialSilhouette()
                    .fill(
                        LinearGradient(
                            colors: [Color.white.opacity(0.08), Color.white.opacity(0.03)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )

                // Interior liquid or sealed lyophilized puck
                GeometryReader { geo in
                    let w = geo.size.width
                    let h = geo.size.height
                    let usableTop = bodyTop + 4
                    let usableBottom = h - 4
                    let usableH = max(4, usableBottom - usableTop)

                    switch state.kind {
                    case .active:
                        let fillH = max(6, usableH * CGFloat(max(0.04, min(1, state.fill))))
                        let liquidY = usableBottom - fillH
                        ZStack(alignment: .top) {
                            Rectangle()
                                .fill(
                                    LinearGradient(
                                        colors: [accent.opacity(0.88), accent.opacity(0.55)],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )
                            // Curved liquid meniscus highlight
                            Ellipse()
                                .fill(accent.opacity(0.98))
                                .overlay(Ellipse().fill(Color.white.opacity(0.28)).padding(1))
                                .frame(width: w * 0.92, height: max(4, width * 0.14))
                                .offset(y: -max(2, width * 0.07))
                        }
                        .frame(width: w, height: fillH + 4)
                        .offset(y: liquidY)
                    case .sealed:
                        // Lyophilized powder puck at bottom of sealed vial
                        let puckH = max(10, usableH * 0.24)
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [Color.white.opacity(0.85), Color.white.opacity(0.60)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(accent.opacity(0.12))
                            )
                            .frame(width: w * 0.78, height: puckH)
                            .position(x: w / 2, y: usableBottom - puckH / 2 - 2)
                    case .empty:
                        EmptyView()
                    }
                }
                .clipShape(VialSilhouette())

                // Graduation tick marks on right glass wall
                GeometryReader { geo in
                    let w = geo.size.width
                    let h = geo.size.height
                    let startY = bodyTop + 10
                    let span = max(8, h - startY - 12)
                    ForEach(0..<4, id: \.self) { i in
                        let y = startY + span * CGFloat(i) / 3.0
                        Capsule()
                            .fill(Color.white.opacity(0.28))
                            .frame(width: i % 2 == 0 ? w * 0.18 : w * 0.11, height: 1.2)
                            .position(x: w * 0.78, y: y)
                    }
                }
                .clipShape(VialSilhouette())

                // Left vertical glass specular highlight
                GeometryReader { geo in
                    let w = geo.size.width
                    let h = geo.size.height
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [Color.white.opacity(0.32), Color.white.opacity(0.04)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .frame(width: max(2.5, w * 0.10), height: h * 0.56)
                        .position(x: w * 0.22, y: bodyTop + h * 0.34)
                }
                .clipShape(VialSilhouette())

                // Glass rim stroke
                VialSilhouette()
                    .stroke(
                        state.kind == .empty ? LogColor.ink2.opacity(0.35) : Color.white.opacity(0.24),
                        lineWidth: 1.1
                    )
            }

            // 2. Metallic aluminum crimp collar
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color(white: 0.55),
                            Color(white: 0.82),
                            Color(white: 0.62),
                            Color(white: 0.42),
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .frame(width: width * 0.56, height: crimpH)
                .offset(y: capH * 0.82)

            // 3. Compound-colored flip-top cap (full cap when sealed, subtle accent ring when opened)
            if state.kind == .sealed {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [accent, accent.opacity(0.78)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.28), lineWidth: 0.75)
                    )
                    .frame(width: width * 0.64, height: capH)
            } else {
                // Opened vial shows the dark rubber stopper + thin compound-colored collar ring
                ZStack {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(Color(white: 0.25))
                        .frame(width: width * 0.42, height: capH * 0.72)
                        .offset(y: capH * 0.18)
                    Capsule()
                        .fill(accent)
                        .frame(width: width * 0.56, height: 3)
                        .offset(y: capH * 0.42)
                }
                .frame(height: capH)
            }
        }
        .frame(width: width, height: height)
        .animation(.snappy(duration: 0.3), value: state.fill)
        .animation(.snappy(duration: 0.3), value: state.kind)
        .accessibilityHidden(true)
    }
}

/// Custom silhouette of a standard peptide glass vial (narrow neck tapering to cylindrical body).
private struct VialSilhouette: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        let neckLeft = w * 0.26
        let neckRight = w * 0.74
        let neckTop = h * 0.16
        let neckBottom = h * 0.28
        let shoulderBottom = h * 0.37
        let bodyLeft = w * 0.08
        let bodyRight = w * 0.92
        let cornerR = min(w * 0.16, 10)

        var p = Path()
        p.move(to: CGPoint(x: neckLeft, y: neckTop))
        p.addLine(to: CGPoint(x: neckRight, y: neckTop))
        p.addLine(to: CGPoint(x: neckRight, y: neckBottom))
        p.addQuadCurve(
            to: CGPoint(x: bodyRight, y: shoulderBottom),
            control: CGPoint(x: bodyRight, y: neckBottom + 2)
        )
        p.addLine(to: CGPoint(x: bodyRight, y: h - cornerR))
        p.addQuadCurve(
            to: CGPoint(x: bodyRight - cornerR, y: h),
            control: CGPoint(x: bodyRight, y: h)
        )
        p.addLine(to: CGPoint(x: bodyLeft + cornerR, y: h))
        p.addQuadCurve(
            to: CGPoint(x: bodyLeft, y: h - cornerR),
            control: CGPoint(x: bodyLeft, y: h)
        )
        p.addLine(to: CGPoint(x: bodyLeft, y: shoulderBottom))
        p.addQuadCurve(
            to: CGPoint(x: neckLeft, y: neckBottom),
            control: CGPoint(x: bodyLeft, y: neckBottom + 2)
        )
        p.closeSubpath()
        return p
    }
}
