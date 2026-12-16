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
    }

    static func removePassword(origin: URL, username: String) throws {
        try SecureStore.remove(passwordAccount(origin: origin, username: username))
    }

    static func approvedFingerprint(origin: URL) -> String? {
        guard let data = try? SecureStore.read(fingerprintAccount(origin: origin)) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func storeFingerprint(_ fingerprint: String, origin: URL) throws {
        try SecureStore.write(Data(fingerprint.utf8), account: fingerprintAccount(origin: origin))
    }

    private static func passwordAccount(origin: URL, username: String) -> String {
        "password|\(origin.absoluteString)|\(username)"
    }

    private static func fingerprintAccount(origin: URL) -> String {
        "fingerprint|\(origin.absoluteString)"
    }
}
