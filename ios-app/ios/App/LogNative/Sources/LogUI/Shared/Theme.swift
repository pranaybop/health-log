import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import LogCore

public enum LogColor {
    static func dyn(_ light: UInt32, _ dark: UInt32) -> Color {
        #if canImport(UIKit)
        Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light) })
        #elseif canImport(AppKit)
        Color(NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(hex: dark) : NSColor(hex: light) })
        #endif
    }
    // Log 2.1: iOS grouped neutrals (near-black in dark mode), white or graphite cards, one blue
    // accent. On macOS, use softer graphite dark canvas so the content pane blends naturally
    // with the translucent native sidebar.
    #if os(macOS)
    public static let bg = dyn(0xF5F5F7, 0x161619)
    public static let surface = dyn(0xFFFFFF, 0x202025)
    public static let surface2 = dyn(0xEFEFF4, 0x2A2A31)
    public static let cardBorder = dyn(0xDCDCE2, 0x33333C)
    public static let ink = dyn(0x111114, 0xF5F5F7)
    public static let ink2 = dyn(0x636368, 0x9898A0)
    public static let hairline = dyn(0xE4E4EA, 0x2E2E36)
    public static let grid = dyn(0xECECF2, 0x2B2B32)
    #else
    public static let bg = dyn(0xF2F2F7, 0x000000)
    public static let surface = dyn(0xFFFFFF, 0x18181B)
    public static let surface2 = dyn(0xF2F2F7, 0x242428)
    public static let cardBorder = dyn(0xE5E5EA, 0x2A2A2E)
    public static let ink = dyn(0x111114, 0xF5F5F7)
    public static let ink2 = dyn(0x6C6C70, 0x98989F)
    public static let hairline = dyn(0xE5E5EA, 0x303036)
    public static let grid = dyn(0xEFEFF4, 0x2C2C2E)
    #endif
    public static let axis = dyn(0xC7C7CC, 0x48484A)
    /// Hero ring semantic accents (Calories, Readiness, Sleep, Drug level).
    public static let ringCalories = dyn(0xE07016, 0xF59E0B)
    public static let ringReadiness = dyn(0x1F9A4A, 0x34D399)
    public static let ringSleep = dyn(0x5B5BD6, 0x818CF8)
    public static let ringDrug = dyn(0x0284C7, 0x38BDF8)
    /// Macro dot-matrix accents (Protein, Carbs, Fat).
    public static let macroProtein = dyn(0x2563EB, 0x60A5FA)
    public static let macroCarbs = dyn(0xD97706, 0xFBBF24)
    public static let macroFat = dyn(0xDC2626, 0xF87171)
    /// Fills (buttons, selected pills) carry white text; `link` is the darker blue for small text on white.
    public static let accent = dyn(0x007AFF, 0x0A84FF)
    public static let link = dyn(0x0066D6, 0x4DA3FF)
    public static let accentSoft = dyn(0xE6F0FF, 0x0B2545)
    /// The inverted "next dose" card (near-black in light, raised graphite in dark).
    public static let hero = dyn(0x1C1C1E, 0x2C2C2E)
    public static let heroInk2 = dyn(0xAEAEB2, 0xAEAEB2)
    // Chart series (validated for color-blind separation, light and dark).
    public static let s1 = dyn(0x119A80, 0x2DB596)
    public static let s2 = dyn(0xD56A1F, 0xE57A30)
    public static let s3 = dyn(0x2F6FE0, 0x5B8DF0)
    public static let s4 = dyn(0xB8479A, 0xD062B4)
    public static let good = dyn(0x1F9A4A, 0x2FB862)
    public static let goodInk = dyn(0x1F6B3F, 0x5ACB7E)
    public static let goodSoft = dyn(0xE6F2EC, 0x12291C)
    public static let warn = dyn(0xE0A21A, 0xE0A21A)
    public static let warnInk = dyn(0x7A4F00, 0xF0BE4A)
    public static let warnSoft = dyn(0xFBEFD6, 0x2E2410)
    public static let crit = dyn(0xD13D3D, 0xD13D3D)
    public static let critInk = dyn(0xB42318, 0xF07167)
    public static let critSoft = dyn(0xFBE5E5, 0x331617)
}

#if canImport(UIKit)
extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}
#elseif canImport(AppKit)
extension NSColor {
    convenience init(hex: UInt32) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}
#endif

public enum LogMetric {
    #if os(macOS)
    public static let gutter: CGFloat = 20
    public static let cardPad: CGFloat = 16
    public static let cardRadius: CGFloat = 14
    public static let innerRadius: CGFloat = 10
    public static let stack: CGFloat = 14
    #else
    public static let gutter: CGFloat = 16
    public static let cardPad: CGFloat = 18
    public static let cardRadius: CGFloat = 22
    public static let innerRadius: CGFloat = 14
    public static let stack: CGFloat = 14
    #endif
}

extension Font {
    public static func logNumber(_ size: CGFloat, weight: Font.Weight = .bold) -> Font {
        .system(size: size, weight: weight, design: .rounded).monospacedDigit()
    }
    /// Card titles.
    #if os(macOS)
    public static let logCardTitle = Font.system(size: 15, weight: .semibold)
    #else
    public static let logCardTitle = Font.title3.weight(.bold)
    #endif
}

public enum Fmt {
    /// 2,200 · 257.2 · "—" for nil
    public static func num(_ v: Double?, _ digits: Int = 0) -> String {
        LogFormat.num(v, digits)
    }
    /// +1.2 · −0.4 (true minus sign) · 0.0
    public static func signed(_ v: Double?, _ digits: Int = 1) -> String {
        LogFormat.signed(v, digits)
    }
    /// mg without a pointless ".0": 3 → "3", 2.5 → "2.5"
    public static func mg(_ v: Double?) -> String {
        guard let v else { return "—" }
        return v.rounded() == v ? num(v, 0) : num(v, 1)
    }
}
