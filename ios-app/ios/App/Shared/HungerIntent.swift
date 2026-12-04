import Foundation
import AppIntents
import LogCore
import LogActivity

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
        // Quiet on failure: record throws before it touches the activity or the tip.
        _ = try? await FoodThoughtLog.record(strength: s, credential: credential)
        return .result()
    }
}

/// The Live Activity buttons and the Siri shortcut. The activity and the tip run only after the write succeeds.
enum FoodThoughtLog {
    static func record(strength: Int, credential: LogCredential) async throws {
        _ = try await LogAPI.write("food_thought", payload: ["strength": strength], credential: credential)
        await HungerActivity.appendNow(strength: strength)
        // Fresh numbers for the tip (today's calories, last meal), not what the app last loaded.
        await LogStore.shared.refresh()
        let d = await MainActor.run { LogStore.shared.dashboard }
        await CravingNudge.post(strength: strength, dashboard: d)
    }
}
