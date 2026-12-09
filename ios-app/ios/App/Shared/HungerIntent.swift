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
        let result: [String: Any]
        do {
            result = try await LogStore.shared.write("food_thought", ["strength": s])
        } catch {
            return .result()
        }
        guard (result["ok"] as? Bool) != false else { return .result() }
        await HungerActivity.appendNow(strength: s)
        if (result["queued"] as? Bool) != true {
            // Fresh numbers for the tip (today's calories, last meal), not what the app last loaded.
            await LogStore.shared.refresh()
        }
        let d = await MainActor.run { LogStore.shared.dashboard }
        await CravingNudge.post(strength: s, dashboard: d)
        return .result()
    }
}
