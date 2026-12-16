#if os(macOS)
import Foundation
import LogCore

public enum HungerWords {
    public static func strength(_ s: Int) -> String {
        switch s {
        case ...1: return "passing"
        case 2: return "mild"
        case 3: return "noticeable"
        case 4: return "strong"
        default: return "intense"
        }
    }
}

/// macOS stub for iOS Live Activities (Dynamic Island / Lock Screen).
public enum HungerActivity {
    public static var isOn: Bool {
        get { false }
        set {}
    }

    public static var available: Bool { false }

    public static func sync(_ d: Dashboard, now: Date = Date()) async {}
    public static func endAll() async {}
    public static func appendNow(strength: Int, now: Date = Date()) async {}
}
#endif
