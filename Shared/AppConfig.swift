// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import KeePassCore

/// Identifiers shared between the app and the AutoFill extension.
/// They are injected into Info.plist from build settings (see project.yml).
enum AppConfig {
    /// The App Group of the app and its extension. Tools that sign the .ipa with someone's own Apple account
    /// (AltStore, Sideloadly…) give it another name, usually this one with the team ID added, so if the built-in
    /// one can't be used, the one this copy was signed with is.
    static let appGroupID: String = {
        let builtIn = Bundle.main.object(forInfoDictionaryKey: "KCAppGroupIdentifier") as? String
            ?? "group.com.example.savekey"
        if canUse(appGroup: builtIn) { return builtIn }
        let signed = SigningProfile.appGroups.sorted().filter(canUse(appGroup:))
        return signed.first { $0.hasPrefix(builtIn) } ?? signed.first ?? builtIn
    }()

    /// False in the free project, which has no App Group.
    private static func canUse(appGroup id: String) -> Bool {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id) != nil
    }

    /// Full keychain access group including the team prefix, e.g. "ABCDE12345.com.example.savekey.shared".
    /// The .ipa is built before anyone's team is known and leaves it empty: there the App Group, which iOS also
    /// accepts as a keychain access group, shares the Face ID keys with the extension.
    static let keychainAccessGroup: String? = {
        if let g = Bundle.main.object(forInfoDictionaryKey: "KCKeychainAccessGroup") as? String,
           !g.isEmpty, !g.hasPrefix("$(") { return g }
        return canUse(appGroup: appGroupID) ? appGroupID : nil
    }()

    /// Whether iOS lets this copy of SaveKey fill in passwords and hand entries to other apps. Apple gives that
    /// permission to paid developer accounts only, so an .ipa signed with a free one doesn't have it.
    static var isSignedForAutoFill: Bool { SigningProfile.allowsAutoFill }

    static var sharedDefaults: UserDefaults {
        UserDefaults(suiteName: appGroupID) ?? .standard
    }

    static var appVersion: String {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let b = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "\(v) (\(b))"
    }

    /// Shown in Settings › License. SaveKey is licensed under the GNU AGPL, version 3 or later.
    static let copyrightNotice = "© 2026 the SaveKey contributors"
    static let licenseURL = URL(string: "https://www.gnu.org/licenses/agpl-3.0.html")!
    static let sourceCodeURL = URL(string: "https://github.com/Solo-in-Code/SaveKey-for-Iphone")!
    static let privacyPolicyURL = URL(string: "https://github.com/Solo-in-Code/SaveKey-for-Iphone/blob/main/PRIVACY.md")!
}

/// What the provisioning profile inside the app allows. Copies from the App Store and in the simulator have none.
private enum SigningProfile {
    static let appGroups = entitlements?["com.apple.security.application-groups"] as? [String] ?? []

    static let allowsAutoFill: Bool = {
        guard let entitlements else { return true }
        return entitlements["com.apple.developer.authentication-services.autofill-credential-provider"] as? Bool == true
    }()

    /// The profile is a property list inside a signed container.
    private static var entitlements: [String: Any]? {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url),
              let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.upperBound..<data.endIndex),
              let profile = try? PropertyListSerialization.propertyList(
                from: data.subdata(in: start.lowerBound..<end.upperBound), format: nil) as? [String: Any]
        else { return nil }
        return profile["Entitlements"] as? [String: Any]
    }
}

extension KDBXError {
    var isWrongCredentials: Bool { self == .invalidCredentials }
}
