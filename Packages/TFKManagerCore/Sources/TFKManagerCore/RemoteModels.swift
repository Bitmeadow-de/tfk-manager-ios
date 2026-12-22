import CryptoKit
import Foundation

// MARK: - Dates & JSON

/// ISO-8601 UTC timestamps used by the remote API (`2026-12-17T10:00:00Z`, also offset forms).
public enum RemoteISO8601 {
    public static func date(from string: String) -> Date? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let date = plain.date(from: trimmed) { return date }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: trimmed)
    }

    public static func string(from date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter.string(from: date)
    }
}

public enum RemoteJSON {
    public static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { container in
            let single = try container.singleValueContainer()
            let raw = try single.decode(String.self)
            guard let date = RemoteISO8601.date(from: raw) else {
                throw DecodingError.dataCorruptedError(in: single, debugDescription: "Invalid ISO-8601 date: \(raw)")
            }
            return date
        }
        return decoder
    }

    public static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(RemoteISO8601.string(from: date))
        }
        return encoder
    }
}

// MARK: - Shared response flags

public struct RemoteResponseFlags: Equatable, Sendable {
    public let ok: Bool
    public let error: String?
    public let needsLogin: Bool
    public let username: String?
    public let stale: Bool
    public let uncertain: Bool

    public init(
        ok: Bool,
        error: String? = nil,
        needsLogin: Bool? = nil,
        username: String? = nil,
        stale: Bool? = nil,
        uncertain: Bool? = nil
    ) {
        self.ok = ok
        self.error = error
        self.needsLogin = needsLogin ?? false
        self.username = username
        self.stale = stale ?? false
        self.uncertain = uncertain ?? false
    }

    /// Server text for a missing prepared/live batch.
    public var isNoActiveBatch: Bool {
        error?.trimmingCharacters(in: .whitespacesAndNewlines) == "Kein Stapel aktiv."
    }
}

public protocol RemoteOperationResponse: Decodable, Sendable {
    var ok: Bool { get }
    var error: String? { get }
    var needsLogin: Bool? { get }
    var username: String? { get }
    var stale: Bool? { get }
    var uncertain: Bool? { get }
}

public extension RemoteOperationResponse {
    var flags: RemoteResponseFlags {
        RemoteResponseFlags(
            ok: ok,
            error: error,
            needsLogin: needsLogin,
            username: username,
            stale: stale,
            uncertain: uncertain
        )
    }
}

// MARK: - Meta & discovery

public struct RemoteMeta: Codable, Equatable, Sendable {
    public let ok: Bool
    public let product: String
    public let version: String
    public let instance: String
    public let remoteEnabled: Bool
    public let apiBase: String
    public let pairURL: String

    enum CodingKeys: String, CodingKey {
        case ok, product, version, instance
        case remoteEnabled = "remote_enabled"
        case apiBase = "api_base"
        case pairURL = "pair_url"
    }

    public init(
        ok: Bool,
        product: String,
        version: String,
        instance: String,
        remoteEnabled: Bool,
        apiBase: String,
        pairURL: String
    ) {
        self.ok = ok
        self.product = product
        self.version = version
        self.instance = instance
        self.remoteEnabled = remoteEnabled
        self.apiBase = apiBase
        self.pairURL = pairURL
    }
}

public enum RemoteMetaValidationError: Error, Equatable, Sendable {
    case notOk
    case wrongProduct
    case notHTTPS
    case crossOrigin
    case invalidURL
}

public struct ValidatedRemoteMeta: Equatable, Sendable {
    public static let expectedProduct = "iserv-tfk-manager"

    public let product: String
    public let version: String
    public let instance: URL
    public let instanceString: String
    public let apiBase: URL
    public let pairURL: URL
    public let remoteEnabled: Bool
}

extension RemoteMeta {
    /// Validates the contract fields and refuses URLs that are not HTTPS on the probed origin, so
    /// tokens can never be sent to a host other than the IServ instance the user entered.
    public func validated(probeOrigin: URL) throws -> ValidatedRemoteMeta {
        guard ok else { throw RemoteMetaValidationError.notOk }
        guard product == ValidatedRemoteMeta.expectedProduct else {
            throw RemoteMetaValidationError.wrongProduct
        }
        func parse(_ raw: String) throws -> URL {
            guard let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
                  let scheme = url.scheme?.lowercased(), scheme == "https",
                  let host = url.host, !host.isEmpty,
                  url.user == nil, url.password == nil,
                  url.query == nil, url.fragment == nil else {
                throw RemoteMetaValidationError.invalidURL
            }
            return url
        }
        func requireSecureSameOrigin(_ url: URL) throws {
            guard url.scheme?.lowercased() == "https" else {
                throw RemoteMetaValidationError.notHTTPS
            }
            guard RemoteOrigin.sameOrigin(url, probeOrigin) else {
                throw RemoteMetaValidationError.crossOrigin
            }
        }
        let instanceURL: URL
        let apiBaseURL: URL
        let pairURLValue: URL
        do {
            instanceURL = try parse(instance)
            apiBaseURL = try parse(apiBase)
            pairURLValue = try parse(pairURL)
        } catch let error as RemoteMetaValidationError {
            throw error
        }
        try requireSecureSameOrigin(instanceURL)
        try requireSecureSameOrigin(apiBaseURL)
        try requireSecureSameOrigin(pairURLValue)
        guard let instanceString = RemoteOrigin.canonicalOrigin(instanceURL) else {
            throw RemoteMetaValidationError.invalidURL
        }
        let instancePath = instanceURL.path
        guard instancePath.isEmpty || instancePath == "/" else {
            throw RemoteMetaValidationError.invalidURL
        }
        return ValidatedRemoteMeta(
            product: product,
            version: version,
            instance: instanceURL,
            instanceString: instanceString,
            apiBase: apiBaseURL,
            pairURL: pairURLValue,
            remoteEnabled: remoteEnabled
        )
    }
}

public struct RemoteProbeTarget: Equatable, Sendable {
    public let packageURL: URL
    public let metaURL: URL
    public let originString: String
}

public enum RemoteAddressError: Error, Equatable, Sendable {
    case invalidAddress
    case httpsRequired
}

public enum RemoteProbeError: Error, Equatable, Sendable {
    case invalidAddress
    case httpsRequired
    case packageNotFound
    case wrongProduct
    case unexpectedResponse
    case network(timeout: Bool)
}

public struct RemoteProbeResult: Equatable, Sendable {
    public let target: RemoteProbeTarget
    public let meta: ValidatedRemoteMeta
}

// MARK: - PKCE & pairing

public struct RemotePKCE: Equatable, Sendable {
    public let verifier: String
    public let challenge: String
    public let state: String

    public init(verifier: String, challenge: String, state: String) {
        self.verifier = verifier
        self.challenge = challenge
        self.state = state
    }

    public static func generate() -> RemotePKCE {
        let verifier = generateCodeVerifier()
        return RemotePKCE(
            verifier: verifier,
            challenge: Self.challenge(for: verifier),
            state: generateState()
        )
    }

    public static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// RFC 7636: BASE64URL(SHA256(ASCII(code_verifier))) without padding.
    public static func challenge(for verifier: String) -> String {
        base64URL(Data(SHA256Digest.hash(Data(verifier.utf8))))
    }

    public static func generateCodeVerifier() -> String {
        base64URL(randomBytes(count: 32))
    }

    public static func generateState(byteCount: Int = 24) -> String {
        base64URL(randomBytes(count: max(byteCount, 16)))
    }

    private static func randomBytes(count: Int) -> Data {
        var rng = SystemRandomNumberGenerator()
        var bytes = [UInt8]()
        bytes.reserveCapacity(count)
        for _ in 0..<count {
            bytes.append(UInt8.random(in: 0...255, using: &rng))
        }
        return Data(bytes)
    }
}

/// Small SHA-256 wrapper so the package stays Foundation + CryptoKit on iOS and macOS.
private enum SHA256Digest {
    static func hash(_ data: Data) -> Data {
        Data(SHA256.hash(data: data))
    }
}

public enum PairingCallback: Equatable, Sendable {
    case code(String)
    /// `error=access_denied`: the user cancelled on the IServ confirmation page.
    case accessDenied
}

public enum PairingCallbackError: Error, Equatable, Sendable {
    case wrongScheme
    case wrongHost
    case stateMismatch
    case missingCode
    case rejected(String)
}

public enum RemotePairingCallback {
    public static let callbackScheme = "tfkmanager"
    public static let callbackHost = "pair"
    public static let redirectURI = "tfkmanager://pair"

    public static func parse(_ url: URL, expectedState: String) throws -> PairingCallback {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw PairingCallbackError.wrongScheme
        }
        guard components.scheme?.lowercased() == callbackScheme else {
            throw PairingCallbackError.wrongScheme
        }
        guard components.host?.lowercased() == callbackHost else {
            throw PairingCallbackError.wrongHost
        }
        let items = components.queryItems ?? []
        func value(_ name: String) -> String? {
            items.first(where: { $0.name == name })?.value
        }
        guard let state = value("state"), state == expectedState else {
            throw PairingCallbackError.stateMismatch
        }
        if let error = value("error"), !error.isEmpty {
            if error == "access_denied" { return .accessDenied }
            throw PairingCallbackError.rejected(error)
        }
        guard let code = value("code"), !code.isEmpty else {
            throw PairingCallbackError.missingCode
        }
        return .code(code)
    }
}

public enum RemotePairingRequest {
    /// Mirrors the server's device-name cleanup: tabs/newlines to spaces, control characters
    /// removed, trimmed, at most 80 characters, fallback `Gerät`.
    public static func sanitizedDeviceName(_ raw: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in raw.unicodeScalars {
            if scalar == "\n" || scalar == "\r" || scalar == "\t" {
                scalars.append(" ")
            } else if scalar.value < 0x20 || scalar.value == 0x7F {
                continue
            } else {
                scalars.append(scalar)
            }
        }
        let collapsed = String(scalars).trimmingCharacters(in: .whitespacesAndNewlines)
        let limited = String(collapsed.prefix(80)).trimmingCharacters(in: .whitespacesAndNewlines)
        return limited.isEmpty ? "Gerät" : limited
    }

    public static func url(
        pairURL: URL,
        state: String,
        challenge: String,
        deviceName: String
    ) -> URL? {
        guard var components = URLComponents(url: pairURL, resolvingAgainstBaseURL: false) else {
            return nil
        }
        components.queryItems = [
            URLQueryItem(name: "redirect_uri", value: RemotePairingCallback.redirectURI),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "device_name", value: sanitizedDeviceName(deviceName))
        ]
        return components.url
    }
}

// MARK: - Tokens & session

public struct RemoteErrorEnvelope: Codable, Equatable, Sendable {
    public let ok: Bool?
    public let code: String?
    public let error: String?

    public init(ok: Bool? = nil, code: String? = nil, error: String? = nil) {
        self.ok = ok
        self.code = code
        self.error = error
    }
}

public struct RemoteDeviceInfo: Codable, Equatable, Sendable {
    public let id: String
    public let deviceName: String?
    public let createdAt: Date?

    enum CodingKeys: String, CodingKey {
        case id
        case deviceName = "device_name"
        case createdAt = "created_at"
    }

    public var resolvedName: String {
        let trimmed = (deviceName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Gerät" : trimmed
    }
}

public struct RemoteUserInfo: Codable, Equatable, Sendable {
    public let iservUser: String

    enum CodingKeys: String, CodingKey {
        case iservUser = "iserv_user"
    }
}

public struct RemoteServerInfo: Codable, Equatable, Sendable {
    public let product: String?
    public let version: String?
    public let instance: String?
    public let apiBase: String?
    public let pairURL: String?

    enum CodingKeys: String, CodingKey {
        case product, version, instance
        case apiBase = "api_base"
        case pairURL = "pair_url"
    }
}

public struct RemoteTokenResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let tokenType: String?
    public let accessToken: String
    public let refreshToken: String
    public let expiresIn: Int?
    public let accessExpiresAt: Date?
    public let refreshExpiresAt: Date?
    public let device: RemoteDeviceInfo
    public let user: RemoteUserInfo
    public let server: RemoteServerInfo?

    enum CodingKeys: String, CodingKey {
        case ok
        case tokenType = "token_type"
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case expiresIn = "expires_in"
        case accessExpiresAt = "access_expires_at"
        case refreshExpiresAt = "refresh_expires_at"
        case device, user, server
    }
}

/// Non-secret token envelope kept as one Keychain item per IServ instance.
public struct RemoteStoredTokens: Codable, Equatable, Sendable {
    public var instance: String
    public var apiBase: String
    public var accessToken: String
    public var refreshToken: String
    public var deviceID: String
    public var deviceName: String
    public var iservUser: String
    public var accessExpiresAt: Date?
    public var refreshExpiresAt: Date?
    public var deviceCreatedAt: Date?
    public var serverVersion: String?
    public var pairURL: String?

    public init(
        instance: String,
        apiBase: String,
        accessToken: String,
        refreshToken: String,
        deviceID: String,
        deviceName: String,
        iservUser: String,
        accessExpiresAt: Date? = nil,
        refreshExpiresAt: Date? = nil,
        deviceCreatedAt: Date? = nil,
        serverVersion: String? = nil,
        pairURL: String? = nil
    ) {
        self.instance = instance
        self.apiBase = apiBase
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.iservUser = iservUser
        self.accessExpiresAt = accessExpiresAt
        self.refreshExpiresAt = refreshExpiresAt
        self.deviceCreatedAt = deviceCreatedAt
        self.serverVersion = serverVersion
        self.pairURL = pairURL
    }

    public init(tokenResponse: RemoteTokenResponse, instance: String, apiBase: String, pairURL: String? = nil) {
        self.init(
            instance: instance,
            apiBase: apiBase,
            accessToken: tokenResponse.accessToken,
            refreshToken: tokenResponse.refreshToken,
            deviceID: tokenResponse.device.id,
            deviceName: tokenResponse.device.resolvedName,
            iservUser: tokenResponse.user.iservUser,
            accessExpiresAt: tokenResponse.accessExpiresAt,
            refreshExpiresAt: tokenResponse.refreshExpiresAt,
            deviceCreatedAt: tokenResponse.device.createdAt,
            serverVersion: tokenResponse.server?.version,
            pairURL: pairURL
        )
    }
}

public struct RemoteVLAN: Codable, Equatable, Sendable {
    public let label: String
    public let iface: String
    public let aliases: [String]?
    /// False when this school's router has no such network; missing on older servers.
    public let available: Bool?

    public init(label: String, iface: String, aliases: [String] = [], available: Bool? = nil) {
        self.label = label
        self.iface = iface
        self.aliases = aliases
        self.available = available
    }

    public var aliasList: [String] { aliases ?? [] }
}

public struct RemoteSessionConfig: Codable, Equatable, Sendable {
    public let opnsenseURL: String
    public let vlans: [RemoteVLAN]

    enum CodingKeys: String, CodingKey {
        case opnsenseURL = "opnsense_url"
        case vlans
    }
}

public struct RemoteOpnsenseStatus: Codable, Equatable, Sendable {
    public let connected: Bool
    public let username: String?
    public let saved: Bool
    public let disconnected: Bool?

    public init(connected: Bool, username: String?, saved: Bool, disconnected: Bool? = false) {
        self.connected = connected
        self.username = username
        self.saved = saved
        self.disconnected = disconnected
    }
}

public struct RemoteSessionResponse: Codable, Equatable, Sendable, RemoteOperationResponse {
    public let ok: Bool
    public let version: String?
    public let iservUser: String?
    public let remoteEnabled: Bool?
    public let config: RemoteSessionConfig?
    public let opnsense: RemoteOpnsenseStatus?
    public let error: String?
    public let needsLogin: Bool?
    public let username: String?
    public let stale: Bool?
    public let uncertain: Bool?

    enum CodingKeys: String, CodingKey {
        case ok, version, config, opnsense, error, username, stale, uncertain
        case iservUser = "iserv_user"
        case remoteEnabled = "remote_enabled"
        case needsLogin = "needs_login"
    }

    public func replacing(config: RemoteSessionConfig) -> RemoteSessionResponse {
        RemoteSessionResponse(
            ok: ok, version: version, iservUser: iservUser, remoteEnabled: remoteEnabled,
            config: config, opnsense: opnsense, error: error, needsLogin: needsLogin,
            username: username, stale: stale, uncertain: uncertain
        )
    }
}

public struct RemoteOpnsenseResponse: Codable, Equatable, Sendable, RemoteOperationResponse {
    public let ok: Bool
    public let opnsense: RemoteOpnsenseStatus?
    public let needsLogin: Bool?
    public let username: String?
    public let error: String?
    public let stale: Bool?
    public let uncertain: Bool?

    enum CodingKeys: String, CodingKey {
        case ok, opnsense, username, error, stale, uncertain
        case needsLogin = "needs_login"
    }
}

/// Result of POST `opnsense/login` / `connect` / `disconnect` / `forget` is the same shape.
public typealias RemoteOpnsenseActionResponse = RemoteOpnsenseResponse

// MARK: - Leases, pools

public struct RemoteLeaseDTO: Codable, Equatable, Sendable {
    public let name: String
    public let ip: String
    public let mac: String

    public init(name: String, ip: String, mac: String) {
        self.name = name
        self.ip = ip
        self.mac = mac
    }

    enum CodingKeys: String, CodingKey {
        case name, ip, mac, hostname
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let primary = try container.decodeIfPresent(String.self, forKey: .name)
        let fallback = try container.decodeIfPresent(String.self, forKey: .hostname)
        self.name = (primary ?? fallback ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        self.ip = try container.decode(String.self, forKey: .ip)
        self.mac = try container.decode(String.self, forKey: .mac)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encode(ip, forKey: .ip)
        try container.encode(mac, forKey: .mac)
    }
}

public struct RemoteSnapshotDTO: Codable, Equatable, Sendable {
    public let managed: [[RemoteLeaseDTO]]
    public let other: [RemoteLeaseDTO]

    public init(managed: [[RemoteLeaseDTO]] = [], other: [RemoteLeaseDTO] = []) {
        self.managed = managed
        self.other = other
    }
}

public struct RemoteDynamicLeaseDTO: Codable, Equatable, Sendable {
    public let iface: String
    public let ip: String
    public let mac: String
    public let name: String?
    public let start: String?
    public let end: String?
    public let status: String?
    public let online: Bool?

    public init(
        iface: String,
        ip: String,
        mac: String,
        name: String? = nil,
        start: String? = nil,
        end: String? = nil,
        status: String? = nil,
        online: Bool? = nil
    ) {
        self.iface = iface
        self.ip = ip
        self.mac = mac
        self.name = name
        self.start = start
        self.end = end
        self.status = status
        self.online = online
    }

    enum CodingKeys: String, CodingKey {
        case iface, ip, mac, name, start, end, status, online
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        iface = try container.decode(String.self, forKey: .iface)
        ip = try container.decode(String.self, forKey: .ip)
        mac = try container.decode(String.self, forKey: .mac)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        start = try container.decodeIfPresent(String.self, forKey: .start)
        end = try container.decodeIfPresent(String.self, forKey: .end)
        status = try container.decodeIfPresent(String.self, forKey: .status)
        // Tolerate true/false, 0/1 or "1"/"true".
        if let bool = try? container.decodeIfPresent(Bool.self, forKey: .online) {
            online = bool
        } else if let int = try? container.decodeIfPresent(Int.self, forKey: .online) {
            online = int != 0
        } else if let string = try? container.decodeIfPresent(String.self, forKey: .online) {
            online = ["1", "true", "yes", "on"].contains(string.lowercased())
        } else {
            online = nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(iface, forKey: .iface)
        try container.encode(ip, forKey: .ip)
        try container.encode(mac, forKey: .mac)
        try container.encodeIfPresent(name, forKey: .name)
        try container.encodeIfPresent(start, forKey: .start)
        try container.encodeIfPresent(end, forKey: .end)
        try container.encodeIfPresent(status, forKey: .status)
        try container.encodeIfPresent(online, forKey: .online)
    }
}

public struct RemotePoolUsage: Codable, Equatable, Sendable {
    public let used: UInt64?
    public let capacity: UInt64?
    public let statics: UInt64?
    public let dynamic: UInt64?
    public let clashes: UInt64?
    public let percent: UInt64?
    public let level: String?

    public var networkUsage: NetworkUsage? {
        guard let used, let capacity else { return nil }
        return NetworkUsage(
            capacity: capacity,
            used: used,
            statics: statics ?? 0,
            dynamic: dynamic ?? 0,
            clashes: clashes ?? 0,
            levelOverride: NetworkUsage.Level(serverLevel: level)
        )
    }
}

public struct RemotePoolItem: Codable, Equatable, Sendable {
    public let index: Int?
    public let label: String?
    public let iface: String?
    public let start: String?
    public let end: String?
    public let peak: UInt64?
    public let peakAt: String?
    public let usage: RemotePoolUsage?

    enum CodingKeys: String, CodingKey {
        case index, label, iface, start, end, peak, usage
        case peakAt = "peak_at"
    }
}

public struct RemotePools: Codable, Equatable, Sendable {
    public let since: String?
    public let message: String?
    public let items: [RemotePoolItem]

    public init(since: String? = nil, message: String? = nil, items: [RemotePoolItem] = []) {
        self.since = since
        self.message = message
        self.items = items
    }
}

public struct RemoteLeasesRefreshResponse: Codable, Equatable, Sendable, RemoteOperationResponse {
    public let ok: Bool
    public let snapshot: RemoteSnapshotDTO?
    public let dynamic: [RemoteDynamicLeaseDTO]?
    public let pools: RemotePools?
    /// Networks as recognised during this refresh; missing on older servers.
    public let config: RemoteSessionConfig?
    public let error: String?
    public let needsLogin: Bool?
    public let username: String?
    public let stale: Bool?
    public let uncertain: Bool?

    enum CodingKeys: String, CodingKey {
        case ok, snapshot, dynamic, pools, config, error, username, stale, uncertain
        case needsLogin = "needs_login"
    }
}

public struct RemoteRange: Codable, Equatable, Sendable {
    public let start: String
    public let end: String

    public init(start: String, end: String) {
        self.start = start
        self.end = end
    }
}

public struct RemotePoolsSaveResponse: Codable, Equatable, Sendable, RemoteOperationResponse {
    public let ok: Bool
    public let pools: RemotePools?
    public let error: String?
    public let needsLogin: Bool?
    public let username: String?
    public let stale: Bool?
    public let uncertain: Bool?
    public let services: [RemoteServiceDTO]?

    enum CodingKeys: String, CodingKey {
        case ok, pools, error, username, stale, uncertain, services
        case needsLogin = "needs_login"
    }
}

public struct RemotePoolsDetectResponse: Codable, Equatable, Sendable, RemoteOperationResponse {
    public let ok: Bool
    public let start: String?
    public let end: String?
    public let error: String?
    public let needsLogin: Bool?
    public let username: String?
    public let stale: Bool?
    public let uncertain: Bool?

    enum CodingKeys: String, CodingKey {
        case ok, start, end, error, username, stale, uncertain
        case needsLogin = "needs_login"
    }
}

public struct RemoteUsageCSVResponse: Codable, Equatable, Sendable, RemoteOperationResponse {
    public let ok: Bool
    public let csv: String?
    public let error: String?
    public let needsLogin: Bool?
    public let username: String?
    public let stale: Bool?
    public let uncertain: Bool?

    enum CodingKeys: String, CodingKey {
        case ok, csv, error, username, stale, uncertain
        case needsLogin = "needs_login"
    }
}

// MARK: - Inventory & batch

public struct RemoteInventorySourcePayload: Codable, Equatable, Sendable {
    public let network: Int
    /// `csv` or `iserv`.
    public let source: String
    public let text: String?
    public let textB64: String?
    public let label: String?
    /// The interface the network number stands for; the server refuses a mismatch.
    public var iface: String?

    enum CodingKeys: String, CodingKey {
        case network, source, text, label, iface
        case textB64 = "text_b64"
    }

    public init(
        network: Int,
        source: String,
        text: String? = nil,
        textB64: String? = nil,
        label: String? = nil
    ) {
        self.network = network
        self.source = source
        self.text = text
        self.textB64 = textB64
        self.label = label
    }

    public static func csvText(_ text: String, network: Int, label: String? = nil) -> Self {
        RemoteInventorySourcePayload(network: network, source: "csv", text: text, label: label)
    }

    /// Raw file bytes stay base64 so the server decodes UTF-8 or Windows-1252 itself.
    public static func csvData(_ data: Data, network: Int, label: String? = nil) -> Self {
        RemoteInventorySourcePayload(
            network: network,
            source: "csv",
            textB64: data.base64EncodedString(),
            label: label
        )
    }

    public static func iserv(network: Int) -> Self {
        RemoteInventorySourcePayload(network: network, source: "iserv")
    }

    public var isValid: Bool {
        switch source {
        case "iserv": text == nil && textB64 == nil
        case "csv": text != nil || textB64 != nil
        default: false
        }
    }
}

public struct RemoteInventoryIncoming: Codable, Equatable, Sendable {
    public let source: String?
    public let label: String?
    public let count: Int?
    public let filtered: Int?
}

public struct RemoteInventoryExisting: Codable, Equatable, Sendable {
    public let label: String?
    public let count: Int?
}

public struct RemoteInventoryEntry: Codable, Equatable, Sendable, Identifiable {
    public let lease: RemoteLeaseDTO
    public let status: String
    public let statusLabel: String?
    public let matches: [RemoteLeaseDTO]?

    enum CodingKeys: String, CodingKey {
        case lease, status, matches
        case statusLabel = "status_label"
    }

    public var id: String { "\(status)|\(lease.mac)|\(lease.ip)|\(lease.name)" }

    public var knownStatus: InventoryStatus? {
        InventoryStatus(rawValue: status)
    }
}

public struct RemoteInventorySummary: Codable, Equatable, Sendable {
    public let status: String
    public let label: String?
    public let count: Int
}

public struct RemoteInventoryCompareResponse: Codable, Equatable, Sendable, RemoteOperationResponse {
    public let ok: Bool
    public let network: Int?
    public let label: String?
    public let incoming: RemoteInventoryIncoming?
    public let existing: RemoteInventoryExisting?
    public let entries: [RemoteInventoryEntry]?
    public let summary: [RemoteInventorySummary]?
    public let ignored: [String]?
    public let error: String?
    public let needsLogin: Bool?
    public let username: String?
    public let stale: Bool?
    public let uncertain: Bool?

    enum CodingKeys: String, CodingKey {
        case ok, network, label, incoming, existing, entries, summary, ignored, error, username, stale, uncertain
        case needsLogin = "needs_login"
    }
}

public struct RemoteBatchChoice: Codable, Equatable, Sendable, Identifiable {
    public let id: Int
    public let verb: String
    public let verbLabel: String?
    public let lease: RemoteLeaseDTO?
    public let old: RemoteLeaseDTO?
    public let blockers: [RemoteLeaseDTO]?
    public let selected: Bool?
    public let blocked: Bool?
    public let description: String?

    enum CodingKeys: String, CodingKey {
        case id, verb, lease, old, blockers, selected, blocked, description
        case verbLabel = "verb_label"
    }

    public var knownVerb: BulkVerb? {
        BulkVerb(rawValue: verb)
    }

    public var resolvedLease: RemoteLeaseDTO {
        lease ?? RemoteLeaseDTO(name: "", ip: "", mac: "")
    }

    public var resolvedBlockers: [RemoteLeaseDTO] { blockers ?? [] }
}

public struct RemoteBatchPrepareResponse: Codable, Equatable, Sendable, RemoteOperationResponse {
    public let ok: Bool
    public let network: Int?
    public let label: String?
    public let ignored: [String]?
    public let choices: [RemoteBatchChoice]?
    public let adds: Int?
    public let updates: Int?
    public let deletes: Int?
    public let error: String?
    public let needsLogin: Bool?
    public let username: String?
    public let stale: Bool?
    public let uncertain: Bool?

    enum CodingKeys: String, CodingKey {
        case ok, network, label, ignored, choices, adds, updates, deletes, error, username, stale, uncertain
        case needsLogin = "needs_login"
    }
}

public struct RemoteBatchApplyResponse: Codable, Equatable, Sendable, RemoteOperationResponse {
    public let ok: Bool
    public let dryRun: Bool?
    public let total: Int?
    public let lines: [String]?
    public let error: String?
    public let needsLogin: Bool?
    public let username: String?
    public let stale: Bool?
    public let uncertain: Bool?

    enum CodingKeys: String, CodingKey {
        case ok, total, lines, error, username, stale, uncertain
        case dryRun = "dry_run"
        case needsLogin = "needs_login"
    }
}

public struct RemoteBatchRunRequest: Codable, Equatable, Sendable {
    public static let defaultMaxSteps = 10
    public static let defaultTimeBudgetMs = 12000
    public static let maxStepsRange = 1...50
    public static let timeBudgetRange = 2000...30000

    public let maxSteps: Int
    public let timeBudgetMs: Int

    enum CodingKeys: String, CodingKey {
        case maxSteps = "max_steps"
        case timeBudgetMs = "time_budget_ms"
    }

    public init(maxSteps: Int = RemoteBatchRunRequest.defaultMaxSteps, timeBudgetMs: Int = RemoteBatchRunRequest.defaultTimeBudgetMs) {
        self.maxSteps = min(max(maxSteps, Self.maxStepsRange.lowerBound), Self.maxStepsRange.upperBound)
        self.timeBudgetMs = min(max(timeBudgetMs, Self.timeBudgetRange.lowerBound), Self.timeBudgetRange.upperBound)
    }

    public static let standard = RemoteBatchRunRequest()
}

public struct RemoteBatchCounts: Codable, Equatable, Sendable {
    public let ok: Int?
    public let rejected: Int?
    public let skipped: Int?
    public let uncertain: Int?
}

public struct RemoteBatchProgress: Codable, Equatable, Sendable {
    public let doneSteps: Int?
    public let total: Int?

    enum CodingKeys: String, CodingKey {
        case doneSteps = "done_steps"
        case total
    }
}

public struct RemoteBatchRunResponse: Codable, Equatable, Sendable, RemoteOperationResponse {
    public let ok: Bool
    public let done: Bool?
    public let halted: Bool?
    public let uncertain: Bool?
    public let needsLogin: Bool?
    public let username: String?
    public let reason: String?
    public let error: String?
    public let lines: [String]?
    public let total: Int?
    public let processed: Int?
    public let counts: RemoteBatchCounts?
    public let progress: RemoteBatchProgress?
    public let stale: Bool?

    enum CodingKeys: String, CodingKey {
        case ok, done, halted, uncertain, username, reason, error, lines, total, processed, counts, progress, stale
        case needsLogin = "needs_login"
    }
}

public struct RemoteBatchCancelResponse: Codable, Equatable, Sendable, RemoteOperationResponse {
    public let ok: Bool
    public let lines: [String]?
    public let error: String?
    public let needsLogin: Bool?
    public let username: String?
    public let stale: Bool?
    public let uncertain: Bool?

    enum CodingKeys: String, CodingKey {
        case ok, lines, error, username, stale, uncertain
        case needsLogin = "needs_login"
    }
}

public enum RemoteBatchHaltReason: String, Equatable, Sendable {
    case uncertain
    case needsLogin = "needs_login"
    case transport
    case deviceRevoked = "device_revoked"
    case remoteDisabled = "remote_disabled"
}

public enum RemoteBatchLoopDecision: Equatable, Sendable {
    case continueRunning
    case completed
    case halted(
        reason: RemoteBatchHaltReason?,
        rawReason: String?,
        error: String?,
        uncertain: Bool,
        needsLogin: Bool,
        username: String?
    )
    case notActive
    case failed(String?)
}

public struct RemoteBatchRunAccumulator: Equatable, Sendable {
    public private(set) var lines: [String] = []
    public private(set) var total: Int = 0
    public private(set) var doneSteps: Int = 0
    public private(set) var processed: Int = 0
    public private(set) var counts: RemoteBatchCounts?

    public init() {}

    /// Appends server report lines verbatim and decides whether the chunk loop continues.
    public mutating func apply(_ response: RemoteBatchRunResponse) -> RemoteBatchLoopDecision {
        if let newLines = response.lines {
            lines.append(contentsOf: newLines)
        }
        if let value = response.total {
            total = value
        }
        if let progress = response.progress {
            if let done = progress.doneSteps { doneSteps = done }
            if let progressTotal = progress.total { total = progressTotal }
        }
        if let value = response.processed { processed = value }
        if let value = response.counts { counts = value }

        guard response.ok else {
            let message = response.error?.trimmingCharacters(in: .whitespacesAndNewlines)
            if message == "Kein Stapel aktiv." { return .notActive }
            return .failed(response.error)
        }
        if response.halted == true {
            let raw = response.reason
            return .halted(
                reason: raw.flatMap(RemoteBatchHaltReason.init(rawValue:)),
                rawReason: raw,
                error: response.error,
                uncertain: response.uncertain ?? false,
                needsLogin: response.needsLogin ?? false,
                username: response.username
            )
        }
        if response.done == true { return .completed }
        return .continueRunning
    }
}

// MARK: - Lease move

public struct RemoteLeaseMoveRequest: Codable, Equatable, Sendable {
    public let network: Int
    public let name: String
    public let ip: String
    public let mac: String
    public let updateIP: Bool
    public let updateMAC: Bool
    public let action: String?
    public let original: RemoteLeaseDTO?
    /// The interface the network number stands for; the server refuses a mismatch.
    public var iface: String?

    enum CodingKeys: String, CodingKey {
        case network, name, ip, mac, iface
        case updateIP = "update_ip"
        case updateMAC = "update_mac"
        case action, original
    }

    public init(
        network: Int,
        name: String,
        ip: String,
        mac: String,
        updateIP: Bool = true,
        updateMAC: Bool = true,
        action: String? = nil,
        original: RemoteLeaseDTO? = nil
    ) {
        self.network = network
        self.name = name
        self.ip = ip
        self.mac = mac
        self.updateIP = updateIP
        self.updateMAC = updateMAC
        self.action = action
        self.original = original
    }
}

public struct RemoteMovePlan: Codable, Equatable, Sendable {
    public let ok: Bool?
    public let description: String?
    public let error: String?
}

public struct RemoteMoveReport: Codable, Equatable, Sendable {
    public let ip: RemoteLeaseDTO?
    public let name: RemoteLeaseDTO?
    public let mac: RemoteLeaseDTO?
    public let exists: RemoteLeaseDTO?
    public let freeIP: String?
    public let freeName: String?
    public let target: RemoteLeaseDTO?
    public let targetOnNetwork: Bool?
    public let leaseValid: Bool?
    public let leaseError: String?
    public let add: RemoteMovePlan?
    public let update: RemoteMovePlan?

    enum CodingKeys: String, CodingKey {
        case ip, name, mac, exists, target, add, update
        case freeIP = "free_ip"
        case freeName = "free_name"
        case targetOnNetwork = "target_on_network"
        case leaseValid = "lease_valid"
        case leaseError = "lease_error"
    }
}

public struct RemoteMoveReviewResponse: Codable, Equatable, Sendable, RemoteOperationResponse {
    public let ok: Bool
    public let report: RemoteMoveReport?
    public let error: String?
    public let needsLogin: Bool?
    public let username: String?
    public let stale: Bool?
    public let uncertain: Bool?

    enum CodingKeys: String, CodingKey {
        case ok, report, error, username, stale, uncertain
        case needsLogin = "needs_login"
    }
}

public struct RemoteMoveApplyResponse: Codable, Equatable, Sendable, RemoteOperationResponse {
    public let ok: Bool
    public let description: String?
    public let error: String?
    public let needsLogin: Bool?
    public let username: String?
    public let stale: Bool?
    public let uncertain: Bool?

    enum CodingKeys: String, CodingKey {
        case ok, description, error, username, stale, uncertain
        case needsLogin = "needs_login"
    }
}

// MARK: - Firewall poll, services

public struct RemoteFirewallEventDTO: Codable, Equatable, Sendable {
    public let cells: [String]?
    public let action: String?
    public let endpoints: [String]?

    public init(cells: [String]? = nil, action: String? = nil, endpoints: [String]? = nil) {
        self.cells = cells
        self.action = action
        self.endpoints = endpoints
    }
}

public struct RemoteFirewallPollResponse: Codable, Equatable, Sendable, RemoteOperationResponse {
    public let ok: Bool
    public let events: [RemoteFirewallEventDTO]?
    public let error: String?
    public let needsLogin: Bool?
    public let username: String?
    public let stale: Bool?
    public let uncertain: Bool?

    enum CodingKeys: String, CodingKey {
        case ok, events, error, username, stale, uncertain
        case needsLogin = "needs_login"
    }
}

public struct RemoteServiceDTO: Codable, Equatable, Sendable {
    public let id: String
    public let name: String?
    public let description: String?
    public let running: Bool?
    public let locked: Bool?
    public let canStop: Bool?

    enum CodingKeys: String, CodingKey {
        case id, name, description, running, locked
        case canStop = "can_stop"
    }

    public var service: ApplianceService {
        ApplianceService(
            id: id,
            name: name ?? "",
            description: description ?? "",
            running: running ?? false,
            locked: locked ?? false,
            canStop: canStop ?? ((!(locked ?? false)) && !ApplianceService.noStop.contains(name ?? ""))
        )
    }
}

public struct RemoteServicesResponse: Codable, Equatable, Sendable, RemoteOperationResponse {
    public let ok: Bool
    public let services: [RemoteServiceDTO]?
    public let message: String?
    public let error: String?
    public let needsLogin: Bool?
    public let username: String?
    public let stale: Bool?
    public let uncertain: Bool?

    enum CodingKeys: String, CodingKey {
        case ok, services, message, error, username, stale, uncertain
        case needsLogin = "needs_login"
    }
}

// MARK: - Syslog

public struct RemoteSyslogProbeResponse: Codable, Equatable, Sendable, RemoteOperationResponse {
    public let ok: Bool
    public let log: String?
    public let access: String?
    public let reason: String?
    public let error: String?
    public let needsLogin: Bool?
    public let username: String?
    public let stale: Bool?
    public let uncertain: Bool?

    enum CodingKeys: String, CodingKey {
        case ok, log, access, reason, error, username, stale, uncertain
        case needsLogin = "needs_login"
    }
}

public struct RemoteSyslogReadRequest: Codable, Equatable, Sendable {
    public let log: String
    public let page: Int
    public let count: Int
    public let severity: String
    public let search: String

    public init(log: String, page: Int, count: Int, severity: String, search: String) {
        self.log = log
        self.page = max(page, 1)
        self.count = count
        self.severity = severity == "any" ? "" : severity
        // filter/firewall time out on whole-file appliance search: only loaded rows are searched.
        self.search = SystemLogCatalog.scansAll(log)
            ? ""
            : search.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public struct RemoteCellsRow: Codable, Equatable, Sendable {
    public let cells: [String]
}

public struct RemoteSyslogReadResponse: Codable, Equatable, Sendable, RemoteOperationResponse {
    public let ok: Bool
    public let rows: [RemoteCellsRow]?
    public let total: Int?
    public let page: Int?
    public let count: Int?
    public let hasNext: Bool?
    public let pageCount: Int?
    public let error: String?
    public let needsLogin: Bool?
    public let username: String?
    public let stale: Bool?
    public let uncertain: Bool?

    enum CodingKeys: String, CodingKey {
        case ok, rows, total, page, count, error, username, stale, uncertain
        case hasNext = "has_next"
        case pageCount = "page_count"
        case needsLogin = "needs_login"
    }
}

// MARK: - Updates

public struct RemoteLabeledValue: Codable, Equatable, Sendable {
    public let label: String
    public let value: String
}

public struct RemoteUpdatesLoadResponse: Codable, Equatable, Sendable, RemoteOperationResponse {
    public let ok: Bool
    public let product: [RemoteLabeledValue]?
    public let changes: [RemoteCellsRow]?
    public let config: [RemoteCellsRow]?
    public let errors: [String]?
    public let error: String?
    public let needsLogin: Bool?
    public let username: String?
    public let stale: Bool?
    public let uncertain: Bool?

    enum CodingKeys: String, CodingKey {
        case ok, product, changes, config, errors, error, username, stale, uncertain
        case needsLogin = "needs_login"
    }
}

// MARK: - Activity

public struct RemoteActivityEvent: Codable, Equatable, Sendable {
    public let action: String
    public let endpoints: [String]
    public let time: String

    public init(action: String, endpoints: [String], time: String) {
        self.action = action
        self.endpoints = endpoints
        self.time = time
    }

    public init(event: FirewallEvent) {
        self.action = event.action
        self.endpoints = [event.sourceAddress, event.destinationAddress]
        self.time = event.timestamp
    }
}

public struct RemoteActivityRequest: Codable, Equatable, Sendable {
    public let snapshot: RemoteSnapshotDTO
    public let dynamic: [RemoteDynamicLeaseDTO]
    public let events: [RemoteActivityEvent]

    public init(snapshot: RemoteSnapshotDTO, dynamic: [RemoteDynamicLeaseDTO], events: [RemoteActivityEvent]) {
        self.snapshot = snapshot
        self.dynamic = dynamic
        self.events = events
    }

    /// Builds the analyze payload from the currently loaded leases and polled firewall events.
    /// `dynamicInterfaceLabels` maps app network labels back to the server's configured VLAN
    /// labels/ifaces so `activity/analyze` assigns dynamic leases to the right segment.
    public static func make(
        networks: [String],
        statics: [Lease],
        dynamics: [Lease],
        events: [FirewallEvent],
        dynamicInterfaceLabels: [String: String] = [:]
    ) -> RemoteActivityRequest {
        let managed = networks.map { network in
            statics
                .filter { $0.network == network }
                .map { RemoteLeaseDTO(name: $0.hostname, ip: $0.ip, mac: $0.mac) }
        }
        let known = Set(networks)
        let other = statics
            .filter { !known.contains($0.network) }
            .map { RemoteLeaseDTO(name: $0.hostname, ip: $0.ip, mac: $0.mac) }
        let dynamic = dynamics.map { lease in
            RemoteDynamicLeaseDTO(
                iface: dynamicInterfaceLabels[lease.network] ?? lease.network,
                ip: lease.ip,
                mac: lease.mac,
                name: lease.hostname,
                start: nil,
                end: nil,
                status: lease.status.isEmpty ? nil : lease.status,
                online: lease.isOnline
            )
        }
        return RemoteActivityRequest(
            snapshot: RemoteSnapshotDTO(managed: managed, other: other),
            dynamic: dynamic,
            events: events.map(RemoteActivityEvent.init(event:))
        )
    }
}

public struct RemoteActivityDestination: Codable, Equatable, Sendable {
    public let ip: String?
    public let count: Int?
}

public struct RemoteActivitySegment: Codable, Equatable, Sendable {
    public let label: String?
    public let active: Int?
    public let known: Int?
    public let blocks: Int?
    public let avgRisk: Int?

    enum CodingKeys: String, CodingKey {
        case label, active, known, blocks
        case avgRisk = "avg_risk"
    }
}

public struct RemoteActivityDevice: Codable, Equatable, Sendable, Identifiable {
    public let ip: String?
    public let name: String?
    public let segmentLabel: String?
    public let mac: String?
    public let confidence: String?
    public let risk: Int?
    public let pass: Int?
    public let block: Int?
    public let last: String?
    public let destinations: [RemoteActivityDestination]?

    enum CodingKeys: String, CodingKey {
        case ip, name, mac, confidence, risk, pass, block, last, destinations
        case segmentLabel = "segment_label"
    }

    public var id: String { "\(ip ?? "")|\(mac ?? "")|\(name ?? "")" }
}

public struct RemoteActivityUnknown: Codable, Equatable, Sendable, Identifiable {
    public let ip: String?
    public let pass: Int?
    public let block: Int?

    public var id: String { ip ?? "" }
}

public struct RemoteActivityAnalysisResponse: Codable, Equatable, Sendable, RemoteOperationResponse {
    public let ok: Bool
    public let inactiveStatic: Int?
    public let unknownWarning: String?
    public let segments: [RemoteActivitySegment]?
    public let devices: [RemoteActivityDevice]?
    public let unknown: [RemoteActivityUnknown]?
    public let error: String?
    public let needsLogin: Bool?
    public let username: String?
    public let stale: Bool?
    public let uncertain: Bool?

    enum CodingKeys: String, CodingKey {
        case ok, segments, devices, unknown, error, username, stale, uncertain
        case inactiveStatic = "inactive_static"
        case unknownWarning = "unknown_warning"
        case needsLogin = "needs_login"
    }
}

// MARK: - History & revoke

public struct RemoteHistoryEntry: Codable, Equatable, Sendable, Identifiable {
    public let timestamp: Date
    public let user: String
    public let text: String

    public var id: String { "\(timestamp.timeIntervalSince1970)|\(user)|\(text)" }

    public var lines: [String] {
        text.components(separatedBy: "\n")
    }
}

public struct RemoteHistoryListResponse: Codable, Equatable, Sendable, RemoteOperationResponse {
    public let ok: Bool
    public let entries: [RemoteHistoryEntry]?
    public let error: String?
    public let needsLogin: Bool?
    public let username: String?
    public let stale: Bool?
    public let uncertain: Bool?

    enum CodingKeys: String, CodingKey {
        case ok, entries, error, username, stale, uncertain
        case needsLogin = "needs_login"
    }
}

public struct RemoteRevokeResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let revoked: Bool?
    public let error: String?
}
