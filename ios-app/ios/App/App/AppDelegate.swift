import UIKit
import AppIntents
import LogActivity
import LogCore
import LogHealth
import LogUI
import LogWhoop

@UIApplicationMain
class AppDelegate: UIResponder, UIApplicationDelegate {

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-uiTest") {
            UIView.setAnimationsEnabled(false)
            UserDefaults.standard.removeObject(forKey: ReminderSettings.storageKey)
            UserDefaults.standard.removeObject(forKey: "log.photoPrompt.seen")
            HealthSyncStatus.resetSaved()
            WhoopClient.resetSaved()
        }
        #endif
        // Apple Health & WHOOP catch-up in the background (BGAppRefreshTask). Has to be registered before launch ends.
        NativeHealthSync.registerBackgroundTasks()
        WhoopClient.registerBackgroundTasks()
        ReminderScheduler.shared.install()
        WatchBridge.shared.activate()
        // Old builds downloaded on-device models (gigabytes); remove them, off the main thread.
        DispatchQueue.global(qos: .utility).async { StorageCleanup.run() }
        return true
    }

    func application(_ application: UIApplication,
                     configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let config = UISceneConfiguration(name: "Default Configuration",
                                          sessionRole: connectingSceneSession.role)
        config.delegateClass = SceneDelegate.self
        return config
    }
}

// MARK: - Siri and Shortcuts

/// "Log my weight in Log": a weigh-in without opening the app.
struct LogWeightIntent: AppIntent {
    static var title: LocalizedStringResource = "Log a weigh-in"
    static var description = IntentDescription("Adds a weigh-in to your log.")

    @Parameter(title: "Weight (lb)")
    var pounds: Double

    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard (50...600).contains(pounds) else { return .result(dialog: "That weight looks off. Say it in pounds.") }
        let r: [String: Any]
        do {
            r = try await LogStore.shared.write("weigh_in", ["weight_lb": pounds])
        } catch LogError.unauthorized {
            return .result(dialog: "Open Log and sign in first.")
        }
        if (r["ok"] as? Bool) == false { return .result(dialog: "Log didn't take that weight.") }
        if (r["queued"] as? Bool) == true {
            return .result(dialog: "Saved \(Fmt.num(pounds, 1)) pounds offline. It will sync when you're back online.")
        }
        return .result(dialog: "Logged \(Fmt.num(pounds, 1)) pounds.")
    }
}

/// "I'm thinking about food": a food thought (hunger signal), like Today's buttons.
struct LogHungerIntent: AppIntent {
    static var title: LocalizedStringResource = "Log a food thought"
    static var description = IntentDescription("Notes a hunger signal: passing, strong or a craving.")

    @Parameter(title: "How strong", default: .passing)
    var strength: HungerStrength

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let r: [String: Any]
        do {
            r = try await LogStore.shared.write("food_thought", ["strength": strength.rawValue])
        } catch LogError.unauthorized {
            return .result(dialog: "Open Log and sign in first.")
        }
        if (r["ok"] as? Bool) == false { return .result(dialog: "Log didn't save that food thought.") }
        await HungerActivity.appendNow(strength: strength.rawValue)
        if (r["queued"] as? Bool) != true {
            // Fresh numbers for the tip (today's calories, last meal), not what the app last loaded.
            await LogStore.shared.refresh()
        }
        let d = await MainActor.run { LogStore.shared.dashboard }
        await CravingNudge.post(strength: strength.rawValue, dashboard: d)
        return .result(dialog: (r["queued"] as? Bool) == true ? "Saved offline." : "Noted.")
    }
}

enum HungerStrength: Int, AppEnum {
    case passing = 1, strong = 2, craving = 3
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Strength"
    static var caseDisplayRepresentations: [HungerStrength: DisplayRepresentation] = [
        .passing: "Passing", .strong: "Strong", .craving: "Craving",
    ]
}

struct LogShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: LogWeightIntent(), phrases: ["Log my weight in \(.applicationName)", "Add a weigh-in to \(.applicationName)"],
                    shortTitle: "Log weight", systemImageName: "scalemass")
        AppShortcut(intent: LogHungerIntent(), phrases: ["Log hunger in \(.applicationName)", "I'm thinking about food in \(.applicationName)"],
                    shortTitle: "Food thought", systemImageName: "fork.knife")
    }
}
