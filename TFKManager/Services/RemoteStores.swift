import Foundation
import TFKManagerCore

enum ConnectionMode: String, Codable, Sendable {
    case direct
    case remote
}

/// Non-secret remote connection profile. Tokens never live here; only the Keychain envelope does.
struct RemoteProfile: Codable, Equatable, Sendable {
    var iservAddress = ""
    var packageURL = ""
    var iservUser = ""
    var deviceName = ""
    var deviceID = ""
    var instance = ""
    var apiBase = ""
    var pairURL = ""
    var serverVersion = ""
}

enum RemoteProfileStore {
    private static let profileKey = "remote.profile.v1"
    private static let modeKey = "connection.mode.v1"

    static func loadMode() -> ConnectionMode {
        ConnectionMode(rawValue: UserDefaults.standard.string(forKey: modeKey) ?? "") ?? .direct
    }

    static func saveMode(_ mode: ConnectionMode) {
        UserDefaults.standard.set(mode.rawValue, forKey: modeKey)
    }

    static func loadProfile() -> RemoteProfile {
        guard let data = UserDefaults.standard.data(forKey: profileKey),
              let profile = try? JSONDecoder().decode(RemoteProfile.self, from: data) else {
            return RemoteProfile()
        }
        return profile
    }

    static func saveProfile(_ profile: RemoteProfile) {
        guard let data = try? JSONEncoder().encode(profile) else { return }
        UserDefaults.standard.set(data, forKey: profileKey)
    }
}

/// Live-batch marker kept across app launches so an interrupted run can be resumed or cancelled.
struct RemoteLiveBatchFlag: Codable, Equatable, Sendable, Identifiable {
    var total: Int
    var label: String
    var startedAt: Date

    var id: String { "\(startedAt.timeIntervalSince1970)-\(total)-\(label)" }
}

enum RemoteLiveBatchStore {
    static func load(instance: String) -> RemoteLiveBatchFlag? {
        guard !instance.isEmpty, let data = UserDefaults.standard.data(forKey: key(instance)) else {
            return nil
        }
        return try? RemoteJSON.decoder().decode(RemoteLiveBatchFlag.self, from: data)
    }

    static func save(_ flag: RemoteLiveBatchFlag, instance: String) {
        guard !instance.isEmpty, let data = try? RemoteJSON.encoder().encode(flag) else { return }
        UserDefaults.standard.set(data, forKey: key(instance))
    }

    static func clear(instance: String) {
        guard !instance.isEmpty else { return }
        UserDefaults.standard.removeObject(forKey: key(instance))
    }

    private static func key(_ instance: String) -> String {
        "remote.liveBatch.v1.\(instance)"
    }
}

/// Tokens are keyed by IServ instance and stored as one non-biometric Keychain envelope.
struct KeychainRemoteTokenStore: RemoteTokenStore, Sendable {
    let instance: String

    private var account: String { "remote.tokens|\(instance)" }

    func load() throws -> RemoteStoredTokens? {
        guard let data = try SecureStore.readToken(account) else { return nil }
        return try? RemoteJSON.decoder().decode(RemoteStoredTokens.self, from: data)
    }

    func save(_ tokens: RemoteStoredTokens) throws {
        let data = try RemoteJSON.encoder().encode(tokens)
        try SecureStore.writeToken(data, account: account)
    }

    func clear() throws {
        try SecureStore.remove(account)
    }
}
