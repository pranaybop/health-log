import SwiftUI
import LocalAuthentication
import LogCore

extension Notification.Name {
    static let logAIConfigChanged = Notification.Name("logAIConfigChanged")
}

/// Account: who's signed in, linking the original passcode log, how meals are logged (the Log
/// bot or in the app with your own AI key), Face ID, and signing out.
struct AccountSheet: View {
    @Environment(LogStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var showSignIn = false
    @State private var passcode = ""
    @State private var linkMessage: String?
    @State private var linking = false
    @State private var provider: MealAIProvider = .openai
    @State private var model = ""
    @State private var key = ""
    @State private var aiSaved = false
    @State private var hasAIKey = false
    @State private var mealModeError: String?
    @State private var dayStartChoice: Int?
    @State private var dayStartError: String?
    @AppStorage(WatchSharing.key) private var watchScope = ""
    @State private var faceID = AppLock.enabled
    @State private var lockLabel = "Require Face ID"
    @State private var confirmSignOut = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Signed in") {
                    if let email = store.accountEmail {
                        LabeledContent("Account", value: email)
                    } else {
                        LabeledContent("Account", value: "Passcode only")
                        Button("Sign in with Google or email") { showSignIn = true }
                    }
                    if store.hasAccount && store.isOwner {
                        Text("This account holds your original log. The passcode still works as a backup.")
                            .font(.footnote).foregroundStyle(LogColor.ink2)
                    }
                }

                Section {
                    NavigationLink {
                        ScrollView {
                            LogSettingsPanel().padding(.horizontal, LogMetric.gutter).padding(.vertical)
                        }
                        .background(LogColor.bg.ignoresSafeArea())
                        .navigationTitle("Settings")
                        .navigationBarTitleDisplayMode(.inline)
                    } label: {
                        Label("Layout, reminders & data sources", systemImage: "slider.horizontal.3")
                    }
                    .accessibilityIdentifier("account.settings")
                }

                if store.hasAccount && !store.isOwner {
                    Section {
                        SecureField("Passcode", text: $passcode)
                        Button(linking ? "Linking…" : "Link the original log") { link() }
                            .disabled(linking || passcode.isEmpty)
                        if let linkMessage { Text(linkMessage).font(.footnote).foregroundStyle(LogColor.ink2) }
                    } header: {
                        Text("Have the original log's passcode?")
                    } footer: {
                        Text("Moves the passcode log into this account, once. Only for a fresh account.")
                    }
                }

                Section {
                    Picker("Log a meal with", selection: Binding(get: { store.mealLoggingMode }, set: setMealMode)) {
                        if store.isOwner { Text("The Log bot").tag("bot") }
                        Text("This app").tag("app")
                        Text("MyFitnessPal").tag("mfp")
                    }
                    if let mealModeError {
                        Text(mealModeError).font(.footnote).foregroundStyle(LogColor.critInk)
                    }
                    Picker("AI", selection: $provider) {
                        ForEach(MealAIProvider.allCases) { Text($0.name).tag($0) }
                    }
                    TextField("Model (\(provider.defaultModel))", text: $model)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("API key (\(provider.keyHint))", text: $key)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    HStack {
                        Button(aiSaved ? "Saved" : "Save key") { saveAI() }.disabled(key.trimmingCharacters(in: .whitespaces).isEmpty)
                        Spacer()
                        if hasAIKey {
                            Button("Remove", role: .destructive) {
                                MealAIConfig.clear()
                                key = ""
                                aiSaved = false
                                hasAIKey = false
                                NotificationCenter.default.post(name: .logAIConfigChanged, object: nil)
                            }
                        }
                    }
                } header: {
                    Text("AI: meal logging and Ask")
                } footer: {
                    Text("Your key stays in this iPhone's Keychain and goes straight to the AI company when you estimate a meal or ask about your data on Trends › Ask. It's never sent to the log.")
                }

                Section {
                    Picker("Day ends at", selection: Binding(get: { dayStartChoice ?? savedDayStart }, set: setDayStart)) {
                        ForEach(0...6, id: \.self) { Text(DayStartLabel.text($0)).tag($0) }
                    }
                    if let dayStartError {
                        Text(dayStartError).font(.footnote).foregroundStyle(LogColor.critInk)
                    }
                } header: {
                    Text("Food day")
                } footer: {
                    Text(DayStartLabel.footer(dayStartChoice ?? savedDayStart))
                }

                if let scope = store.diaryScope, !store.isDemo {
                    Section {
                        Toggle(isOn: Binding(get: { watchScope == scope }, set: { enabled in
                            guard store.diaryScope == scope else { return }
                            watchScope = enabled ? scope : ""
                            NotificationCenter.default.post(name: WatchSharing.changed, object: nil)
                        })) {
                            Label("Apple Watch", systemImage: "applewatch")
                        }
                        .tint(LogColor.accent)
                        .accessibilityIdentifier("account.watchSharing")
                    } footer: {
                        Text("Share today's progress and latest weight with your paired watch. Confirm water and weight entries on your wrist. Keep this iPhone nearby and unlocked.")
                    }
                }

                Section {
                    Toggle(lockLabel, isOn: $faceID)
                        .tint(LogColor.accent)
                        .onChange(of: faceID) { _, on in AppLock.enabled = on }
                } footer: {
                    Text("Asks for \(lockLabel.replacingOccurrences(of: "Require ", with: "")) when you come back to Log after a minute away.")
                }

                Section {
                    Button(store.hasAccount ? "Sign out" : "Lock", role: .destructive) { confirmSignOut = true }
                } footer: {
                    Text("Signing out removes your log from this iPhone. It stays safe in your account.")
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Account")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { MLKeyboard.dismiss() }
                }
            }
            .onChange(of: provider) { _, _ in aiSaved = false }
            .onChange(of: model) { _, _ in aiSaved = false }
            .onChange(of: key) { _, _ in aiSaved = false }
            .sensoryFeedback(.success, trigger: aiSaved)
            .confirmationDialog("Sign out of Log on this iPhone?", isPresented: $confirmSignOut, titleVisibility: .visible) {
                Button("Sign out", role: .destructive) {
                    dismiss()
                    Task { await store.signOut() }
                }
            }
            .sheet(isPresented: $showSignIn) {
                LockScreen(allowPasscode: false, showsClose: true).environment(store)
            }
            .onChange(of: store.accountEmail) { _, email in if email != nil { showSignIn = false } }
            .onChange(of: provider) { _, _ in aiSaved = false }
            .onChange(of: model) { _, _ in aiSaved = false }
            .onChange(of: key) { _, _ in aiSaved = false }
            .onAppear {
                lockLabel = AppLock.label
                if let c = MealAIConfig.load() {
                    provider = c.provider
                    model = c.model
                    key = c.apiKey
                    hasAIKey = true
                } else {
                    hasAIKey = false
                }
            }
        }
    }

    private func link() {
        linking = true
        linkMessage = nil
        Task {
            defer { linking = false }
            do {
                try await store.linkPasscodeLog(passcode)
                passcode = ""
                linkMessage = "Linked. Your original log is in this account now."
            } catch {
                linkMessage = (error as? LogError)?.message ?? "Couldn’t link the log."
            }
        }
    }

    private func saveAI() {
        let m = model.trimmingCharacters(in: .whitespaces)
        MealAIConfig(provider: provider, model: m.isEmpty ? provider.defaultModel : m,
                     apiKey: key.trimmingCharacters(in: .whitespacesAndNewlines)).save()
        hasAIKey = true
        aiSaved = true
        NotificationCenter.default.post(name: .logAIConfigChanged, object: nil)
    }

    private var savedDayStart: Int { LogTime.clampDayStart(store.dashboard?.profile?.settings?.dayStartHour) }

    private func setDayStart(_ hour: Int) {
        dayStartError = nil
        dayStartChoice = hour
        Task {
            do {
                _ = try await store.write("account_setup", ["settings": ["day_start_hour": hour]])
            } catch {
                dayStartChoice = nil
                dayStartError = (error as? LogError)?.message ?? "Couldn’t change when your day ends."
            }
        }
    }

    private func setMealMode(_ mode: String) {
        mealModeError = nil
        Task {
            do {
                _ = try await store.write("account_setup", ["settings": ["meal_logging": mode]])
            } catch {
                mealModeError = (error as? LogError)?.message ?? "Couldn’t update meal logging mode."
            }
        }
    }
}

/// Face ID (or the passcode) when coming back to the app. Off unless turned on in Account.
public enum AppLock {
    private static let key = "log.appLock.on"

    public static var enabled: Bool {
        get { UserDefaults.standard.bool(forKey: key) }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    static var label: String {
        let c = LAContext()
        _ = c.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        switch c.biometryType {
        case .faceID: return "Require Face ID"
        case .touchID: return "Require Touch ID"
        case .opticID: return "Require Optic ID"
        default: return "Require the iPhone passcode"
        }
    }

    /// Ask the owner of the phone. True when they passed (or when the device has no passcode set).
    @MainActor
    public static func unlock() async -> Bool {
        let c = LAContext()
        var error: NSError?
        guard c.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            if let error, error.domain == LAErrorDomain,
               LAError.Code(rawValue: error.code) == .passcodeNotSet {
                return true
            }
            return false
        }
        return (try? await c.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Unlock your log")) ?? false
    }
}

/// Covers the app until Face ID passes.
public struct AppLockCover: View {
    let onUnlock: () -> Void
    @State private var failed = false
    @State private var unlocking = false
    @State private var confirmSignOut = false

    public init(onUnlock: @escaping () -> Void) { self.onUnlock = onUnlock }

    public var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "lock.fill").font(.system(size: 34, weight: .semibold)).foregroundStyle(LogColor.accent)
            Text("Log is locked").font(.title2.weight(.bold))
            Button(failed ? "Try again" : "Unlock") { Task { await attempt() } }
                .buttonStyle(.borderedProminent).tint(LogColor.accent)
                .disabled(unlocking)
            if failed {
                Button("Sign out", role: .destructive) { confirmSignOut = true }
                    .font(.subheadline)
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(LogColor.bg.ignoresSafeArea())
        .task { await attempt() }
        .confirmationDialog("Sign out of Log on this iPhone?", isPresented: $confirmSignOut, titleVisibility: .visible) {
            Button("Sign out", role: .destructive) {
                Task {
                    AppLock.enabled = false
                    await LogStore.shared.signOut()
                    onUnlock()
                }
            }
        }
    }

    private func attempt() async {
        guard !unlocking else { return }
        unlocking = true
        defer { unlocking = false }
        if await AppLock.unlock() { onUnlock() } else { failed = true }
    }
}

/// Words for the "Day ends at" choice in Account.
enum DayStartLabel {
    static func text(_ hour: Int) -> String { hour == 0 ? "Midnight" : "\(hour) AM" }

    static func footer(_ hour: Int) -> String {
        guard hour > 0 else {
            return "Meals count for the day they were eaten. Up late? Pick a later time so a snack after midnight still counts for that night."
        }
        return "Meals before \(hour) AM count for the day before, so a late snack lands on the night you ate it. Weights, shots and sleep keep calendar days."
    }
}
