import Foundation
import AppIntents
import LogCore
import LogActivity

func logFoodThought(_ strength: Int, _ credential: LogCredential) async throws {
    let r = try await LogAPI.write("food_thought", payload: ["strength": strength], credential: credential)
    if (r["ok"] as? Bool) == false { throw LogError.server("Log didn't take that.") }
    await HungerActivity.appendNow(strength: strength)
    await LogStore.shared.refresh()
    await CravingNudge.post(strength: strength, dashboard: await LogStore.shared.dashboard)
}

/// The hunger Live Activity's buttons: log a food thought (the same food_thought write as
/// Today's "Thinking about food?" buttons). Compiled into both the app and the LogWidgets
/// extension so the system can find it; as a LiveActivityIntent it always runs in the app's
/// process, signed in from the Keychain (session or passcode).
struct LogFoodThoughtIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Log a food thought"
    static var isDiscoverable: Bool = false

    @Parameter(title: "Strength")
    var strength: Int

    init() { strength = 1 }
    init(strength: Int) { self.strength = strength }

    func perform() async throws -> some IntentResult {
        let s = max(1, min(3, strength))
        guard let credential = await LogCredentials.shared.current() else { return .result() }
        try await logFoodThought(s, credential)
        return .result()
    }
}
