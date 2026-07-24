import Foundation
import Security

public enum CredentialsError: Error, Equatable {
    /// No `Claude Code-credentials` item — Claude Code was never signed in.
    case notFound
    /// The Keychain refused us. Unsigned builds, or the user declining the
    /// access prompt, land here.
    case accessDenied(OSStatus)
    /// Item found but not in the expected shape.
    case malformed
    /// Access token past its expiry. Refreshing requires Claude Code's OAuth
    /// client credentials, so the app cannot renew it itself — the fix is to
    /// run Claude Code, which refreshes the token in place.
    case expired(Date)
}

/// Reads the OAuth token Claude Code stores in the login Keychain.
///
/// Only the access token is used, and only to read usage. Nothing is written
/// back, and no token ever leaves the machine except as a bearer header to
/// Anthropic — the same request Claude Code itself makes.
public struct ClaudeCredentials: Sendable, Equatable {
    public static let keychainService = "Claude Code-credentials"

    public let accessToken: String
    public let expiresAt: Date
    public let subscriptionType: String?

    public func isExpired(now: Date = .now) -> Bool { expiresAt <= now }

    public init(accessToken: String, expiresAt: Date, subscriptionType: String?) {
        self.accessToken = accessToken
        self.expiresAt = expiresAt
        self.subscriptionType = subscriptionType
    }

    /// Loads and validates credentials from the Keychain.
    ///
    /// - Parameter allowInteraction: whether macOS may show its access prompt.
    ///   The app wants the prompt; a command-line tool must not, because the
    ///   prompt is a GUI dialog and a CLI waiting on one simply hangs — observed
    ///   blocking a diagnostic run for nine minutes.
    public static func load(now: Date = .now, allowInteraction: Bool = true) throws -> ClaudeCredentials {
        let credentials = try parse(rawKeychainData(allowInteraction: allowInteraction))
        guard !credentials.isExpired(now: now) else {
            throw CredentialsError.expired(credentials.expiresAt)
        }
        return credentials
    }

    static func rawKeychainData(allowInteraction: Bool = true) throws -> Data {
        if !allowInteraction { setUserInteraction(allowed: false) }
        defer { if !allowInteraction { setUserInteraction(allowed: true) } }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)

        switch status {
        case errSecSuccess:
            guard let data = item as? Data else { throw CredentialsError.malformed }
            return data
        case errSecItemNotFound:
            throw CredentialsError.notFound
        default:
            throw CredentialsError.accessDenied(status)
        }
    }

    /// Toggles the legacy keychain-ACL prompt.
    ///
    /// `SecKeychainSetUserInteractionAllowed` is deprecated, but it remains the
    /// only control for *ACL* prompts — `kSecUseAuthenticationUI` governs
    /// LocalAuthentication-protected items, which these are not. Marking this
    /// helper as equally deprecated confines the warning to one place rather
    /// than letting it leak into every build.
    @available(macOS, deprecated: 10.10)
    private static func setUserInteraction(allowed: Bool) {
        SecKeychainSetUserInteractionAllowed(allowed)
    }

    /// Separated from Keychain access so it can be tested against a fixture.
    static func parse(_ data: Data) throws -> ClaudeCredentials {
        guard
            let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let oauth = root["claudeAiOauth"] as? [String: Any],
            let token = oauth["accessToken"] as? String,
            let expiresAtMs = oauth["expiresAt"] as? Double
        else {
            throw CredentialsError.malformed
        }

        return ClaudeCredentials(
            accessToken: token,
            expiresAt: Date(timeIntervalSince1970: expiresAtMs / 1000),
            subscriptionType: oauth["subscriptionType"] as? String
        )
    }
}
