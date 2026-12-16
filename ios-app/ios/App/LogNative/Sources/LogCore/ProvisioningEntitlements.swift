import Foundation

/// Reads App Group and Keychain Access Group entitlements from the signed
/// `embedded.mobileprovision` bundled with the app or widget extension.
///
/// Sideloading tools (such as Feather, AltStore, SideStore, and Sideloadly) re-sign
/// the `.ipa` with the user's certificate and provisioning profile, which often rewrites
/// `com.apple.security.application-groups` with a team suffix or uses a wildcard profile
/// whose shared capability is `keychain-access-groups` (`<TeamID>.*`) with no App Group.
public struct ProvisioningEntitlements: Equatable, Sendable {
    public let appGroups: [String]
    public let keychainAccessGroups: [String]
    public let applicationIdentifier: String?
    public let teamIdentifier: String?

    public init(
        appGroups: [String] = [],
        keychainAccessGroups: [String] = [],
        applicationIdentifier: String? = nil,
        teamIdentifier: String? = nil
    ) {
        self.appGroups = appGroups
        self.keychainAccessGroups = keychainAccessGroups
        self.applicationIdentifier = applicationIdentifier
        self.teamIdentifier = teamIdentifier
    }

    /// Parses the embedded XML plist from a CMS-signed `embedded.mobileprovision` file.
    public static func parse(_ data: Data) -> ProvisioningEntitlements? {
        guard let startToken = "<plist".data(using: .utf8),
              let endToken = "</plist>".data(using: .utf8),
              let startRange = data.range(of: startToken),
              let endRange = data.range(of: endToken, in: startRange.lowerBound..<data.endIndex) else {
            return nil
        }

        let plistData = data.subdata(in: startRange.lowerBound..<endRange.upperBound)
        guard let root = try? PropertyListSerialization.propertyList(
            from: plistData,
            options: [],
            format: nil
        ) as? [String: Any],
              let entitlements = root["Entitlements"] as? [String: Any] else {
            return nil
        }

        let appGroups = (entitlements["com.apple.security.application-groups"] as? [String] ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let keychainGroups = (entitlements["keychain-access-groups"] as? [String] ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let appId = (entitlements["application-identifier"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let explicitTeam = (entitlements["com.apple.developer.team-identifier"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let derivedTeam = appId.flatMap { value -> String? in
            guard let dot = value.firstIndex(of: "."), dot > value.startIndex else { return nil }
            return String(value[..<dot])
        }
        let team = (explicitTeam?.isEmpty == false ? explicitTeam : nil) ?? derivedTeam

        return ProvisioningEntitlements(
            appGroups: appGroups,
            keychainAccessGroups: keychainGroups,
            applicationIdentifier: appId?.isEmpty == false ? appId : nil,
            teamIdentifier: team
        )
    }

    /// Loads `embedded.mobileprovision` from the given bundle, falling back to the
    /// enclosing `.app` bundle when called from an app extension (`.appex`).
    public static func load(from bundle: Bundle = .main) -> ProvisioningEntitlements? {
        if let url = bundle.url(forResource: "embedded", withExtension: "mobileprovision"),
           let data = try? Data(contentsOf: url),
           let parsed = parse(data) {
            return parsed
        }
        if bundle.bundleURL.pathExtension == "appex" {
            let parentProfile = bundle.bundleURL
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("embedded.mobileprovision")
            if let data = try? Data(contentsOf: parentProfile),
               let parsed = parse(data) {
                return parsed
            }
        }
        return nil
    }

    /// Ordered, deduplicated App Group IDs to try before falling back to `defaultGroup`.
    public func candidateAppGroups(
        defaultGroup: String = "group.com.pranaybop.log",
        infoPlistGroups: [String] = []
    ) -> [String] {
        var result: [String] = []
        func appendUnique(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !result.contains(trimmed) else { return }
            result.append(trimmed)
        }

        for group in appGroups {
            if group.hasSuffix(".*") {
                let prefix = String(group.dropLast(1))
                if defaultGroup.hasPrefix(prefix) {
                    appendUnique(defaultGroup)
                } else {
                    appendUnique("\(prefix)com.pranaybop.log")
                }
            } else {
                appendUnique(group)
            }
        }
        for group in infoPlistGroups {
            appendUnique(group)
        }
        appendUnique(defaultGroup)
        return result
    }

    /// Ordered, deduplicated Keychain access groups shared between the app and widget extension.
    /// Wildcard entries like `<TeamID>.*` expand to `<TeamID>.<suffix>` so both targets compute
    /// the exact same concrete `kSecAttrAccessGroup` string.
    public func candidateKeychainAccessGroups(suffix: String = "com.pranaybop.log.widget") -> [String] {
        var result: [String] = []
        func appendUnique(_ value: String) {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !trimmed.contains("*"), !result.contains(trimmed) else { return }
            result.append(trimmed)
        }

        for group in keychainAccessGroups {
            if group.hasSuffix(".*") {
                let prefix = String(group.dropLast(1))
                appendUnique("\(prefix)\(suffix)")
            } else if !group.hasSuffix(".LogWidgets") {
                appendUnique(group)
            }
        }
        if let team = teamIdentifier, !team.isEmpty {
            if applicationIdentifier?.hasSuffix(".*") == true || !keychainAccessGroups.isEmpty {
                appendUnique("\(team).\(suffix)")
            }
        }
        return result
    }
}
