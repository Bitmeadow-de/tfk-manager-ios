import Foundation

public struct RemoteHTTPRequest: Equatable, Sendable {
    public let url: URL
    public let method: String
    public let headers: [String: String]
    public let body: Data?
    public let timeout: TimeInterval

    public init(url: URL, method: String, headers: [String: String] = [:], body: Data? = nil, timeout: TimeInterval = 30) {
        self.url = url
        self.method = method
        self.headers = headers
        self.body = body
        self.timeout = timeout
    }
}

public struct RemoteHTTPResponse: Equatable, Sendable {
    public let status: Int
    public let body: Data
    public let headers: [String: String]

    public init(status: Int, body: Data, headers: [String: String] = [:]) {
        self.status = status
        self.body = body
        self.headers = headers
    }
}

/// Injectable HTTP transport so client tests never touch a live server.
public protocol RemoteTransport: Sendable {
    func send(_ request: RemoteHTTPRequest) async throws -> RemoteHTTPResponse
}

public protocol RemoteTokenStore: Sendable {
    func load() throws -> RemoteStoredTokens?
    func save(_ tokens: RemoteStoredTokens) throws
    func clear() throws
}

public enum RemoteClientError: Error, Equatable, Sendable {
    case notPaired
    case tokenExpired
    case tokenInvalid
    case refreshInvalid
    /// Refresh response was lost (timeout, transport failure or cancellation): old tokens must be
    /// treated as rotated; clear and re-pair instead of retrying the old refresh token.
    case refreshFailed(timeout: Bool)
    case forbidden
    case remoteDisabled
    case accessCheckFailed
    case invalidRequest(message: String?)
    case notFound
    case methodNotAllowed
    case payloadTooLarge
    case serverError(message: String?)
    case httpError(status: Int, code: String?, message: String?)
    case network(timeout: Bool)
    /// A write request failed before a response arrived; never auto-retry, verify state instead.
    case writeTransportUncertain(timeout: Bool)
    case unexpectedResponse
    case tokenStoreFailure
    case pairing(code: String?, message: String?)
    case operationFailed(message: String?)
}

public enum RemoteSessionState: Equatable, Sendable {
    case unpaired
    case pairing
    case remoteDisabled
    case accessDenied
    case bootstrapping
    case opnsenseLoginRequired(username: String?)
    case ready
    case networkError(String)
}

/// Bearer-token remote executor client. Requests are no-cookie JSON over the validated HTTPS
/// `api_base`; refreshes are single-flight and rotated tokens are persisted atomically as one
/// Keychain envelope before the original request is retried exactly once.
public actor RemoteClient {
    public let instance: String
    public let apiBase: URL
    private let transport: any RemoteTransport
    private let tokenStore: any RemoteTokenStore
    private var refreshTask: Task<RemoteStoredTokens, Error>?

    public init(
        instance: String,
        apiBase: URL,
        transport: any RemoteTransport,
        tokenStore: any RemoteTokenStore
    ) {
        self.instance = instance
        self.apiBase = apiBase
        self.transport = transport
        self.tokenStore = tokenStore
    }

    // MARK: - Token storage helpers

    public func storedTokens() throws -> RemoteStoredTokens? {
        do {
            return try tokenStore.load()
        } catch {
            throw RemoteClientError.tokenStoreFailure
        }
    }

    public func clearTokens() throws {
        do {
            try tokenStore.clear()
        } catch {
            throw RemoteClientError.tokenStoreFailure
        }
    }

    // MARK: - Pairing exchange

    private struct DeviceTokenRequest: Encodable {
        let code: String
        let codeVerifier: String

        enum CodingKeys: String, CodingKey {
            case code
            case codeVerifier = "code_verifier"
        }
    }

    private static func validatedServer(_ server: RemoteServerInfo?, apiBase: URL) throws -> RemoteServerInfo? {
        guard let server else { return nil }
        if let instance = server.instance {
            guard let url = RemoteOrigin.validatedSameOriginURL(instance, base: apiBase),
                  url.path.isEmpty || url.path == "/" else {
                throw RemoteClientError.unexpectedResponse
            }
        }
        if let api = server.apiBase,
           RemoteOrigin.validatedSameOriginURL(api, base: apiBase) == nil {
            throw RemoteClientError.unexpectedResponse
        }
        if let pair = server.pairURL,
           RemoteOrigin.validatedSameOriginURL(pair, base: apiBase) == nil {
            throw RemoteClientError.unexpectedResponse
        }
        return server
    }

    private static func validatedPairURL(_ raw: String?, apiBase: URL) -> String? {
        RemoteOrigin.validatedSameOriginURL(raw, base: apiBase)?.absoluteString
    }

    public func pairDevice(code: String, codeVerifier: String) async throws -> RemoteStoredTokens {
        let body: Data
        do {
            body = try RemoteJSON.encoder().encode(DeviceTokenRequest(code: code, codeVerifier: codeVerifier))
        } catch {
            throw RemoteClientError.unexpectedResponse
        }
        let request = RemoteHTTPRequest(
            url: endpoint("device/token"),
            method: "POST",
            headers: Self.jsonHeaders,
            body: body,
            timeout: 30
        )
        let response: RemoteHTTPResponse
        do {
            response = try await transport.send(request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError {
            throw RemoteClientError.network(timeout: error.code == .timedOut)
        } catch {
            throw RemoteClientError.network(timeout: false)
        }
        guard (200..<300).contains(response.status) else {
            let envelope = try? RemoteJSON.decoder().decode(RemoteErrorEnvelope.self, from: response.body)
            let code = envelope?.code
            let message = envelope?.error
            if response.status == 403 && code == "remote_disabled" {
                throw RemoteClientError.remoteDisabled
            }
            if response.status == 401 || response.status == 400 {
                throw RemoteClientError.pairing(code: code, message: message)
            }
            if response.status == 500 {
                throw RemoteClientError.serverError(message: message)
            }
            throw RemoteClientError.httpError(status: response.status, code: code, message: message)
        }
        let tokenResponse: RemoteTokenResponse
        do {
            tokenResponse = try RemoteJSON.decoder().decode(RemoteTokenResponse.self, from: response.body)
        } catch {
            throw RemoteClientError.unexpectedResponse
        }
        guard tokenResponse.ok, !tokenResponse.accessToken.isEmpty, !tokenResponse.refreshToken.isEmpty else {
            throw RemoteClientError.unexpectedResponse
        }
        let server: RemoteServerInfo?
        do {
            server = try Self.validatedServer(tokenResponse.server, apiBase: apiBase)
        } catch {
            throw RemoteClientError.unexpectedResponse
        }
        let stored = RemoteStoredTokens(
            tokenResponse: tokenResponse,
            instance: instance,
            apiBase: apiBase.absoluteString,
            pairURL: Self.validatedPairURL(server?.pairURL, apiBase: apiBase)
        )
        do {
            try tokenStore.save(stored)
        } catch {
            try? tokenStore.clear()
            throw RemoteClientError.tokenStoreFailure
        }
        return stored
    }

    // MARK: - Refresh (single-flight)

    private struct RefreshRequest: Encodable {
        let refreshToken: String

        enum CodingKeys: String, CodingKey {
            case refreshToken = "refresh_token"
        }
    }

    /// Called after a `401 token_expired`. If another caller already rotated the pair, the new
    /// tokens are returned without a second refresh request.
    private func refreshOnce(failedAccessToken: String?) async throws -> RemoteStoredTokens {
        let current: RemoteStoredTokens
        do {
            guard let stored = try tokenStore.load() else { throw RemoteClientError.notPaired }
            current = stored
        } catch let error as RemoteClientError {
            throw error
        } catch {
            throw RemoteClientError.tokenStoreFailure
        }
        if let failedAccessToken, current.accessToken != failedAccessToken {
            return current
        }
        if let refreshTask {
            return try await refreshTask.value
        }
        let task = Task<RemoteStoredTokens, Error> {
            try await self.performRefresh(current: current)
        }
        refreshTask = task
        defer { refreshTask = nil }
        return try await task.value
    }

    private func performRefresh(current: RemoteStoredTokens) async throws -> RemoteStoredTokens {
        let body: Data
        do {
            body = try RemoteJSON.encoder().encode(RefreshRequest(refreshToken: current.refreshToken))
        } catch {
            throw RemoteClientError.unexpectedResponse
        }
        let request = RemoteHTTPRequest(
            url: endpoint("device/refresh"),
            method: "POST",
            headers: Self.jsonHeaders,
            body: body,
            timeout: 30
        )
        let response: RemoteHTTPResponse
        do {
            response = try await transport.send(request)
        } catch let error as URLError {
            // A lost refresh response may already have rotated the pair server-side.
            try? tokenStore.clear()
            throw RemoteClientError.refreshFailed(timeout: error.code == .timedOut)
        } catch {
            try? tokenStore.clear()
            throw RemoteClientError.refreshFailed(timeout: false)
        }
        if (200..<300).contains(response.status) {
            let tokenResponse: RemoteTokenResponse
            do {
                tokenResponse = try RemoteJSON.decoder().decode(RemoteTokenResponse.self, from: response.body)
            } catch {
                // A 2xx refresh rotated the old pair; an undecodable reply still requires re-pairing.
                try? tokenStore.clear()
                throw RemoteClientError.refreshFailed(timeout: false)
            }
            guard tokenResponse.ok, !tokenResponse.accessToken.isEmpty, !tokenResponse.refreshToken.isEmpty else {
                try? tokenStore.clear()
                throw RemoteClientError.refreshFailed(timeout: false)
            }
            let server: RemoteServerInfo?
            do {
                server = try Self.validatedServer(tokenResponse.server, apiBase: apiBase)
            } catch {
                try? tokenStore.clear()
                throw RemoteClientError.refreshFailed(timeout: false)
            }
            guard RemoteOrigin.validatedSameOriginURL(current.apiBase, base: apiBase) != nil else {
                try? tokenStore.clear()
                throw RemoteClientError.refreshFailed(timeout: false)
            }
            let responsePairURL = Self.validatedPairURL(server?.pairURL, apiBase: apiBase)
            let retainedPairURL = Self.validatedPairURL(current.pairURL, apiBase: apiBase)
            let stored = RemoteStoredTokens(
                tokenResponse: tokenResponse,
                instance: instance,
                apiBase: current.apiBase,
                pairURL: responsePairURL ?? retainedPairURL
            )
            do {
                try tokenStore.save(stored)
            } catch {
                try? tokenStore.clear()
                throw RemoteClientError.tokenStoreFailure
            }
            return stored
        }
        let envelope = try? RemoteJSON.decoder().decode(RemoteErrorEnvelope.self, from: response.body)
        let code = envelope?.code
        let message = envelope?.error
        switch response.status {
        case 401:
            try? tokenStore.clear()
            throw RemoteClientError.refreshInvalid
        case 403:
            if code == "forbidden" { throw RemoteClientError.forbidden }
            if code == "remote_disabled" { throw RemoteClientError.remoteDisabled }
            throw RemoteClientError.httpError(status: 403, code: code, message: message)
        case 503 where code == "access_check_failed":
            throw RemoteClientError.accessCheckFailed
        case 500:
            throw RemoteClientError.serverError(message: message)
        case 400:
            throw RemoteClientError.invalidRequest(message: message)
        case 413:
            throw RemoteClientError.payloadTooLarge
        case 405:
            throw RemoteClientError.methodNotAllowed
        default:
            throw RemoteClientError.httpError(status: response.status, code: code, message: message)
        }
    }

    // MARK: - Authorized requests

    private static let jsonHeaders = [
        "Content-Type": "application/json",
        "Accept": "application/json"
    ]

    private func endpoint(_ path: String) -> URL {
        let trimmed = path.hasPrefix("/") ? String(path.dropFirst()) : path
        var base = apiBase.absoluteString
        while base.hasSuffix("/") { base.removeLast() }
        return URL(string: base + "/" + trimmed) ?? apiBase.appendingPathComponent(trimmed)
    }

    private func request(path: String, body: Data, accessToken: String?, timeout: TimeInterval) -> RemoteHTTPRequest {
        var headers = Self.jsonHeaders
        if let accessToken {
            headers["Authorization"] = "Bearer \(accessToken)"
        }
        return RemoteHTTPRequest(
            url: endpoint(path),
            method: "POST",
            headers: headers,
            body: body,
            timeout: timeout
        )
    }

    private func sendTransport(_ request: RemoteHTTPRequest, isWrite: Bool) async throws -> RemoteHTTPResponse {
        do {
            return try await transport.send(request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError {
            if error.code == .cancelled && Task.isCancelled {
                throw CancellationError()
            }
            let timeout = error.code == .timedOut
            throw isWrite
                ? RemoteClientError.writeTransportUncertain(timeout: timeout)
                : RemoteClientError.network(timeout: timeout)
        } catch {
            throw isWrite
                ? RemoteClientError.writeTransportUncertain(timeout: false)
                : RemoteClientError.network(timeout: false)
        }
    }

    private func mapHTTPError(status: Int, body: Data) -> RemoteClientError {
        let envelope = try? RemoteJSON.decoder().decode(RemoteErrorEnvelope.self, from: body)
        let code = envelope?.code
        let message = envelope?.error
        switch status {
        case 401:
            switch code {
            case "token_expired": return .tokenExpired
            case "token_invalid": return .tokenInvalid
            case "refresh_invalid": return .refreshInvalid
            default: return .httpError(status: status, code: code, message: message)
            }
        case 403:
            if code == "forbidden" { return .forbidden }
            if code == "remote_disabled" { return .remoteDisabled }
            return .httpError(status: status, code: code, message: message)
        case 503:
            if code == "access_check_failed" { return .accessCheckFailed }
            return .httpError(status: status, code: code, message: message)
        case 400:
            return .invalidRequest(message: message)
        case 404:
            return .notFound
        case 405:
            return .methodNotAllowed
        case 413:
            return .payloadTooLarge
        case 500:
            return .serverError(message: message)
        default:
            return .httpError(status: status, code: code, message: message)
        }
    }

    private func decodeSuccess<T: Decodable>(_ type: T.Type, data: Data) throws -> T {
        do {
            return try RemoteJSON.decoder().decode(T.self, from: data)
        } catch {
            throw RemoteClientError.unexpectedResponse
        }
    }

    public func post<T: Decodable>(
        _ path: String,
        as type: T.Type,
        isWrite: Bool,
        timeout: TimeInterval = 30
    ) async throws -> T {
        try await performAuthorized(
            path: path,
            body: Data("{}".utf8),
            as: T.self,
            isWrite: isWrite,
            timeout: timeout
        )
    }

    public func post<B: Encodable, T: Decodable>(
        _ path: String,
        body: B,
        as type: T.Type,
        isWrite: Bool,
        timeout: TimeInterval = 30
    ) async throws -> T {
        let data: Data
        do {
            data = try RemoteJSON.encoder().encode(body)
        } catch {
            throw RemoteClientError.unexpectedResponse
        }
        return try await performAuthorized(
            path: path,
            body: data,
            as: T.self,
            isWrite: isWrite,
            timeout: timeout
        )
    }

    private func performAuthorized<T: Decodable>(
        path: String,
        body: Data,
        as type: T.Type,
        isWrite: Bool,
        timeout: TimeInterval
    ) async throws -> T {
        let tokens: RemoteStoredTokens
        do {
            guard let stored = try tokenStore.load() else { throw RemoteClientError.notPaired }
            tokens = stored
        } catch let error as RemoteClientError {
            throw error
        } catch {
            throw RemoteClientError.tokenStoreFailure
        }

        let firstResponse = try await sendTransport(
            request(path: path, body: body, accessToken: tokens.accessToken, timeout: timeout),
            isWrite: isWrite
        )
        if (200..<300).contains(firstResponse.status) {
            return try decodeSuccess(T.self, data: firstResponse.body)
        }
        let firstError = mapHTTPError(status: firstResponse.status, body: firstResponse.body)
        if firstError == .tokenExpired {
            let refreshed = try await refreshOnce(failedAccessToken: tokens.accessToken)
            let retryResponse = try await sendTransport(
                request(path: path, body: body, accessToken: refreshed.accessToken, timeout: timeout),
                isWrite: isWrite
            )
            if (200..<300).contains(retryResponse.status) {
                return try decodeSuccess(T.self, data: retryResponse.body)
            }
            let retryError = mapHTTPError(status: retryResponse.status, body: retryResponse.body)
            if retryError == .tokenExpired {
                try? tokenStore.clear()
                throw RemoteClientError.tokenInvalid
            }
            if retryError == .tokenInvalid || retryError == .refreshInvalid {
                try? tokenStore.clear()
            }
            throw retryError
        }
        if firstError == .tokenInvalid || firstError == .refreshInvalid {
            try? tokenStore.clear()
        }
        throw firstError
    }

    // MARK: - Device revoke

    public struct RevokeResponse: Codable, Equatable, Sendable {
        public let ok: Bool
        public let revoked: Bool?
        public let error: String?
    }

    /// Revokes this device. `401 token_invalid` (or an already rotated refresh token) means the
    /// device is gone server-side, so it is treated as locally revoked too.
    public func revokeDevice() async throws -> Bool {
        do {
            let response: RevokeResponse = try await post(
                "device/revoke",
                as: RevokeResponse.self,
                isWrite: true
            )
            if response.ok || response.revoked == true {
                try? tokenStore.clear()
                return true
            }
            return false
        } catch RemoteClientError.tokenInvalid, RemoteClientError.refreshInvalid {
            try? tokenStore.clear()
            return true
        }
    }

    // MARK: - Session & OPNsense

    public func session() async throws -> RemoteSessionResponse {
        try await post("session", as: RemoteSessionResponse.self, isWrite: false)
    }

    private struct ConnectRequest: Encodable {
        let force: Bool?
    }

    public func connectOpnsense(force: Bool = false) async throws -> RemoteOpnsenseResponse {
        try await post(
            "opnsense/connect",
            body: ConnectRequest(force: force ? true : nil),
            as: RemoteOpnsenseResponse.self,
            isWrite: true,
            timeout: 45
        )
    }

    private struct OpnsenseLoginRequest: Encodable {
        let username: String
        let password: String
    }

    public func loginOpnsense(username: String, password: String) async throws -> RemoteOpnsenseResponse {
        try await post(
            "opnsense/login",
            body: OpnsenseLoginRequest(username: username, password: password),
            as: RemoteOpnsenseResponse.self,
            isWrite: true,
            timeout: 45
        )
    }

    public func disconnectOpnsense() async throws -> RemoteOpnsenseResponse {
        try await post("opnsense/disconnect", as: RemoteOpnsenseResponse.self, isWrite: true)
    }

    public func forgetOpnsense() async throws -> RemoteOpnsenseResponse {
        try await post("opnsense/forget", as: RemoteOpnsenseResponse.self, isWrite: true)
    }

    // MARK: - Leases & pools

    public func refreshLeases() async throws -> RemoteLeasesRefreshResponse {
        try await post("leases/refresh", as: RemoteLeasesRefreshResponse.self, isWrite: false, timeout: 60)
    }

    private struct SavePoolsRequest: Encodable {
        let ranges: [RemoteRange]
    }

    public func savePools(ranges: [RemoteRange]) async throws -> RemotePoolsSaveResponse {
        try await post(
            "pools/save",
            body: SavePoolsRequest(ranges: ranges),
            as: RemotePoolsSaveResponse.self,
            isWrite: true
        )
    }

    private struct DetectPoolRequest: Encodable {
        let iface: String
    }

    public func detectPool(iface: String) async throws -> RemotePoolsDetectResponse {
        try await post(
            "pools/detect",
            body: DetectPoolRequest(iface: iface),
            as: RemotePoolsDetectResponse.self,
            isWrite: false
        )
    }

    public func usageCSV() async throws -> RemoteUsageCSVResponse {
        try await post("pools/usage_csv", as: RemoteUsageCSVResponse.self, isWrite: false)
    }

    // MARK: - Inventory & batch

    public func compareInventory(_ payload: RemoteInventorySourcePayload) async throws -> RemoteInventoryCompareResponse {
        try await post(
            "inventory/compare",
            body: payload,
            as: RemoteInventoryCompareResponse.self,
            isWrite: false,
            timeout: 60
        )
    }

    public func prepareBatch(_ payload: RemoteInventorySourcePayload) async throws -> RemoteBatchPrepareResponse {
        try await post(
            "batch/prepare",
            body: payload,
            as: RemoteBatchPrepareResponse.self,
            isWrite: true,
            timeout: 60
        )
    }

    private struct BatchApplyRequest: Encodable {
        let selected: [Int]
        let dryRun: Bool

        enum CodingKeys: String, CodingKey {
            case selected
            case dryRun = "dry_run"
        }
    }

    public func applyBatch(selected: [Int], dryRun: Bool) async throws -> RemoteBatchApplyResponse {
        try await post(
            "batch/apply",
            body: BatchApplyRequest(selected: selected, dryRun: dryRun),
            as: RemoteBatchApplyResponse.self,
            isWrite: true,
            timeout: 60
        )
    }

    public func runBatch(_ batchRequest: RemoteBatchRunRequest = .standard) async throws -> RemoteBatchRunResponse {
        try await post(
            "batch/run",
            body: batchRequest,
            as: RemoteBatchRunResponse.self,
            isWrite: true,
            timeout: 90
        )
    }

    public func cancelBatch() async throws -> RemoteBatchCancelResponse {
        try await post("batch/cancel", as: RemoteBatchCancelResponse.self, isWrite: true)
    }

    // MARK: - Lease move

    public func reviewMove(_ move: RemoteLeaseMoveRequest) async throws -> RemoteMoveReviewResponse {
        try await post(
            "leases/move/review",
            body: move,
            as: RemoteMoveReviewResponse.self,
            isWrite: false
        )
    }

    public func applyMove(_ move: RemoteLeaseMoveRequest, action: String) async throws -> RemoteMoveApplyResponse {
        var request = RemoteLeaseMoveRequest(
            network: move.network,
            name: move.name,
            ip: move.ip,
            mac: move.mac,
            updateIP: move.updateIP,
            updateMAC: move.updateMAC,
            action: action,
            original: move.original
        )
        request.iface = move.iface
        return try await post(
            "leases/move/apply",
            body: request,
            as: RemoteMoveApplyResponse.self,
            isWrite: true,
            timeout: 60
        )
    }

    // MARK: - Firewall poll, services

    public func firewallPoll() async throws -> RemoteFirewallPollResponse {
        try await post("firewall/poll", as: RemoteFirewallPollResponse.self, isWrite: false, timeout: 20)
    }

    public func listServices() async throws -> RemoteServicesResponse {
        try await post("services/list", as: RemoteServicesResponse.self, isWrite: false)
    }

    private struct ServiceActionRequest: Encodable {
        let action: String
        let id: String
    }

    public func serviceAction(action: String, id: String) async throws -> RemoteServicesResponse {
        try await post(
            "services/action",
            body: ServiceActionRequest(action: action, id: id),
            as: RemoteServicesResponse.self,
            isWrite: true,
            timeout: 60
        )
    }

    // MARK: - Syslog

    private struct SyslogProbeRequest: Encodable {
        let log: String
    }

    public func probeLog(log: String) async throws -> RemoteSyslogProbeResponse {
        try await post(
            "syslog/probe",
            body: SyslogProbeRequest(log: log),
            as: RemoteSyslogProbeResponse.self,
            isWrite: false
        )
    }

    public func readLog(_ request: RemoteSyslogReadRequest) async throws -> RemoteSyslogReadResponse {
        try await post(
            "syslog/read",
            body: request,
            as: RemoteSyslogReadResponse.self,
            isWrite: false
        )
    }

    // MARK: - Updates, activity, history

    public func loadUpdates() async throws -> RemoteUpdatesLoadResponse {
        try await post("updates/load", as: RemoteUpdatesLoadResponse.self, isWrite: false, timeout: 60)
    }

    public func analyzeActivity(_ request: RemoteActivityRequest) async throws -> RemoteActivityAnalysisResponse {
        try await post(
            "activity/analyze",
            body: request,
            as: RemoteActivityAnalysisResponse.self,
            isWrite: false,
            timeout: 60
        )
    }

    public func listHistory() async throws -> RemoteHistoryListResponse {
        try await post("history/list", as: RemoteHistoryListResponse.self, isWrite: false)
    }
}
