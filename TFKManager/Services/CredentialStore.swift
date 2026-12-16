import Foundation

/// Last successful connection. Not secret, so it lives in the app's user defaults.
struct SavedProfile: Codable, Equatable, Sendable {
    var address: String
    var username: String
    var remembersPassword: Bool
}

enum ProfileStore {
    private static let key = "connection.profile"

    static func load() -> SavedProfile? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(SavedProfile.self, from: data)
    }

    static func save(_ profile: SavedProfile) {
        guard let data = try? JSONEncoder().encode(profile) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}

/// API credentials the OPNsense plugin exposes for fallback reads. Not the GUI login: the key and
/// secret are used with HTTP basic auth when a session read returns no usable data.
struct APIAccount: Codable, Equatable, Sendable {
    var username: String
    var key: String
    var secret: String

    var isUsable: Bool {
        !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !secret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

enum CredentialStore {
    /// Passwords are protected by the device owner's authentication. Certificate fingerprints are
    /// not secret and are read without a prompt so trust can be checked before signing in.
    static func password(origin: URL, username: String, prompt: String? = nil) throws -> String? {
        let account = passwordAccount(origin: origin, username: username)
        guard let data = try SecureStore.read(account, prompt: prompt) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func storePassword(_ password: String, origin: URL, username: String) throws {
        try SecureStore.write(
            Data(password.utf8),
            account: passwordAccount(origin: origin, username: username),
            requireUserPresence: true
        )
        UserDefaults.standard.set(true, forKey: passwordMarkerKey(origin: origin, username: username))
    }

    static func removePassword(origin: URL, username: String) throws {
        try SecureStore.remove(passwordAccount(origin: origin, username: username))
        UserDefaults.standard.set(false, forKey: passwordMarkerKey(origin: origin, username: username))
    }

    /// True when a password was saved for this appliance and user. The marker is not a secret, so
    /// the login screen can show the saved state without triggering a biometric prompt.
    static func hasStoredPassword(origin: URL, username: String) -> Bool {
        UserDefaults.standard.bool(forKey: passwordMarkerKey(origin: origin, username: username))
    }

    static func approvedFingerprint(origin: URL) -> String? {
        guard let data = try? SecureStore.read(fingerprintAccount(origin: origin)) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func storeFingerprint(_ fingerprint: String, origin: URL) throws {
        try SecureStore.write(Data(fingerprint.utf8), account: fingerprintAccount(origin: origin))
    }

    /// True when an API account was saved for this origin. The marker is not a secret, so screens
    /// can decide whether to offer loading without triggering a biometric prompt.
    static func hasStoredAPIAccount(origin: URL) -> Bool {
        UserDefaults.standard.bool(forKey: apiMarkerKey(origin: origin))
    }

    static func apiAccount(origin: URL, prompt: String? = nil) throws -> APIAccount? {
        guard let data = try SecureStore.read(apiAccountKey(origin: origin), prompt: prompt) else {
            return nil
        }
        return try? JSONDecoder().decode(APIAccount.self, from: data)
    }

    static func storeAPIAccount(_ account: APIAccount, origin: URL) throws {
        let data = try JSONEncoder().encode(account)
        try SecureStore.write(
            data,
            account: apiAccountKey(origin: origin),
            requireUserPresence: true
        )
        UserDefaults.standard.set(true, forKey: apiMarkerKey(origin: origin))
    }

    static func removeAPIAccount(origin: URL) throws {
        try SecureStore.remove(apiAccountKey(origin: origin))
        UserDefaults.standard.set(false, forKey: apiMarkerKey(origin: origin))
    }

    private static func passwordAccount(origin: URL, username: String) -> String {
        "password|\(origin.absoluteString)|\(username)"
    }

    private static func fingerprintAccount(origin: URL) -> String {
        "fingerprint|\(origin.absoluteString)"
    }

    private static func passwordMarkerKey(origin: URL, username: String) -> String {
        "passwordSaved|\(origin.absoluteString)|\(username)"
    }

    private static func apiAccountKey(origin: URL) -> String {
        "api|\(origin.absoluteString)"
    }

    private static func apiMarkerKey(origin: URL) -> String {
        "apiAccount.\(origin.absoluteString)"
    }
}
