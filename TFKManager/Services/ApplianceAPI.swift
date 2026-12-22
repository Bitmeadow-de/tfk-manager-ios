import Foundation
import TFKManagerCore

struct ApplianceLeases: Sendable {
    let staticReservations: [Lease]
    let dynamicLeases: [Lease]

    var all: [Lease] { staticReservations + dynamicLeases }
}

enum ApplianceAPIError: LocalizedError, Equatable {
    case invalidResponse
    case httpStatus(Int)
    case loginRejected
    case missingOrigin
    case sessionExpired
    case certificateNeedsApproval(String)

    var errorDescription: String? {
        switch self {
        case .invalidResponse:
            "The appliance returned an unexpected response."
        case .httpStatus(let status):
            "The appliance returned HTTP \(status). Check the account permissions and the connection."
        case .loginRejected:
            "Sign-in was declined. Check the username and password."
        case .missingOrigin:
            "The appliance returned an invalid redirect."
        case .sessionExpired:
            "Session expired. Sign in again."
        case .certificateNeedsApproval(let fingerprint):
            "The appliance certificate is not trusted. SHA-256 fingerprint:\n\(fingerprint)"
        }
    }
}

/// Failed writes are separated: `rejected` means the appliance answered and did not change
/// anything, `uncertain` means the change may have been applied.
enum ApplianceWriteError: LocalizedError, Equatable {
    case rejected(String)
    case uncertain(String)

    var errorDescription: String? {
        switch self {
        case .rejected(let detail):
            "The appliance rejected the change. \(detail)"
        case .uncertain(let detail):
            "The write result is uncertain. Refresh the leases to verify. \(detail)"
        }
    }
}

/// Signed-in OPNsense session. Mirrors the desktop client: browser-like headers, a re-login once
/// when the GUI session expires, and certificate trust delegated to `TLSChallengeDelegate`.
final class ApplianceAPI: ApplianceBackend, @unchecked Sendable {
    let origin: URL
    let username: String

    /// Same browser User-Agent the desktop client uses against the appliance.
    private static let userAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    private let password: String
    private let delegate: TLSChallengeDelegate
    private let session: URLSession
    private let streamConfiguration: URLSessionConfiguration
    private let stateLock = NSLock()
    private var csrfToken: String?
    private var generation = 0
    private var routerNetworks = RouterNetworks.unconfirmed

    private init(
        origin: URL,
        username: String,
        password: String,
        delegate: TLSChallengeDelegate,
        session: URLSession,
        streamConfiguration: URLSessionConfiguration
    ) {
        self.origin = origin
        self.username = username
        self.password = password
        self.delegate = delegate
        self.session = session
        self.streamConfiguration = streamConfiguration
    }

    static func signIn(
        origin: URL,
        username: String,
        password: String,
        approvedFingerprint: String?
    ) async throws -> ApplianceAPI {
        let delegate = TLSChallengeDelegate(origin: origin, approvedFingerprint: approvedFingerprint)
        let configuration = URLSessionConfiguration.ephemeral
        // The shared cookie storage lets the separate firewall stream session reuse the
        // GUI login cookies. A fresh HTTPCookieStorage() here silently prevented URLSession
        // from sending the login page's cookies back at all, so sign-in was declined.
        configuration.httpCookieStorage = HTTPCookieStorage.shared
        configuration.httpShouldSetCookies = true
        configuration.httpCookieAcceptPolicy = .always
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 60
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        // Long-lived SSE connection: no short resource timeout, the stale watchdog closes it.
        let streamConfiguration = (configuration.copy() as? URLSessionConfiguration) ?? configuration
        streamConfiguration.timeoutIntervalForResource = 900
        let client = ApplianceAPI(
            origin: origin,
            username: username,
            password: password,
            delegate: delegate,
            session: session,
            streamConfiguration: streamConfiguration
        )
        try await client.authenticate()
        return client
    }

    func loadLeases() async throws -> ApplianceLeases {
        // Sequential on purpose: a session expiry triggers one re-login without two parallel ones.
        let staticData = try await get("api/tfk/dhcp/static_leases")
        let dynamicData = try await get("api/tfk/dhcp/dynamic_leases")
        await learnNetworks(staticData: staticData, dynamicData: dynamicData)
        let networks = self.networks
        return ApplianceLeases(
            staticReservations: try LeaseParser.parseStatic(staticData, networks: networks),
            dynamicLeases: try LeaseParser.parseDynamic(dynamicData, networks: networks)
        )
    }

    // MARK: - Networks

    var networks: RouterNetworks {
        stateLock.lock()
        defer { stateLock.unlock() }
        return routerNetworks
    }

    func chooseNetworks(_ choice: [LeaseNetwork: String]?) {
        NetworkChoiceStore.save(choice, origin: origin)
        use(interfaces: networks.interfaces)
    }

    private func use(interfaces: [RouterInterface]) {
        let found = NetworkChoiceStore.load(origin: origin)
            .map { RouterNetworks.chosen($0, interfaces: interfaces) }
            ?? RouterNetworks.detect(interfaces)
        stateLock.lock()
        routerNetworks = found
        stateLock.unlock()
    }

    /// Match the networks to this router's interfaces. The lease API usually names them; only if
    /// some stay without a name are the interface list and the dynamic leases used as well.
    private func learnNetworks(staticData: Data, dynamicData: Data?) async {
        let known = networks.interfaces
        var list = RouterNetworks.interfaces(fromStatic: try? JSONSerialization.jsonObject(with: staticData))
        if list.isEmpty || list.contains(where: { $0.name.isEmpty }) {
            if known.isEmpty || known.contains(where: { $0.name.isEmpty }) {
                if let data = try? await get("api/interfaces/overview/interfacesInfo") {
                    let interfaces = RouterNetworks.interfaces(fromList: try? JSONSerialization.jsonObject(with: data))
                    list = RouterNetworks.merge(interfaces, leaseAPI: list)
                }
                if let dynamicData {
                    list = RouterNetworks.naming(
                        list,
                        byDynamicLeases: try? JSONSerialization.jsonObject(with: dynamicData)
                    )
                }
            }
            // What was found earlier stays known: names that only a lease showed, and interfaces
            // without reservations.
            list = list.map { interface in
                guard interface.name.isEmpty,
                      let old = known.first(where: { $0.iface == interface.iface }) else { return interface }
                var named = interface
                named.name = old.name
                return named
            }
            for old in known where !list.contains(where: {
                $0.iface == old.iface || (!old.name.isEmpty && $0.name == old.name)
            }) {
                list.append(old)
            }
        }
        use(interfaces: list)
    }

    /// The interface to write to, or why that is not possible.
    private func writableInterface(for network: String) throws -> String {
        let networks = self.networks
        guard networks.confirmed else {
            throw ApplianceWriteError.rejected(
                L10n.s("Die Netze wurden auf dem TFK Router nicht erkannt. Bitte zuerst unter „Aktuelle Leases“ die Zuordnung bestätigen.")
            )
        }
        guard let known = LeaseNetwork(rawValue: network), let iface = networks.ifaces[known] else {
            throw ApplianceWriteError.rejected(L10nF("{} wurde auf dem TFK Router nicht gefunden.", network))
        }
        return iface
    }

    /// Every interface the plugin reports, so a conversion review can spot reservations that
    /// belong to a network this app does not manage. Falls back to the stored API account with
    /// HTTP basic auth when the GUI session does not return usable data, like the desktop client.
    func loadReservationSnapshot() async throws -> ReservationSnapshot {
        do {
            let data = try await get("api/tfk/dhcp/static_leases")
            await learnNetworks(staticData: data, dynamicData: nil)
            return try LeaseParser.parseReservationSnapshot(data, networks: networks)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            let firstError = error
            let account: APIAccount?
            do {
                account = try CredentialStore.apiAccount(
                    origin: origin,
                    prompt: L10n.s("API-Zugang für den Reservierungsabgleich entsperren.")
                )
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                account = nil
            }
            guard let account, account.isUsable else { throw firstError }
            for path in ["api/tfk/dhcp/static_leases", "api/tfk/staticleases/get"] {
                if let data = try? await apiGet(path, account: account),
                   let snapshot = try? LeaseParser.parseReservationSnapshot(data, networks: networks) {
                    return snapshot
                }
            }
            throw firstError
        }
    }

    /// Reads the API credentials the plugin stores for this firewall account.
    func discoverAPIAccount() async throws -> APIAccount {
        let data = try await get("api/tfk/dhcp/apiuserinformation")
        let json = try? JSONSerialization.jsonObject(with: data)
        guard let json, let account = Self.findAPIAccount(in: json) else {
            throw ApplianceAPIError.invalidResponse
        }
        return account
    }

    private func apiGet(_ path: String, account: APIAccount) async throws -> Data {
        var request = URLRequest(url: url(path))
        request.httpMethod = "GET"
        let credentials = Data("\(account.key):\(account.secret)".utf8).base64EncodedString()
        request.setValue("Basic \(credentials)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await send(request)
        guard (200..<300).contains(response.statusCode) else {
            throw ApplianceAPIError.httpStatus(response.statusCode)
        }
        return data
    }

    private static func findAPIAccount(in value: Any) -> APIAccount? {
        if let object = value as? [String: Any] {
            let key = field(object, ["apikey", "api_key", "key", "token"])
            let secret = field(object, ["apisecret", "api_secret", "secret"])
            if !key.isEmpty && !secret.isEmpty {
                return APIAccount(
                    username: field(object, [
                        "username", "apiusername", "api_username", "apikeyname", "user", "name"
                    ]),
                    key: key,
                    secret: secret
                )
            }
            for child in object.values {
                if let found = findAPIAccount(in: child) { return found }
            }
        } else if let array = value as? [Any] {
            for child in array {
                if let found = findAPIAccount(in: child) { return found }
            }
        }
        return nil
    }

    private static func field(_ object: [String: Any], _ aliases: [String]) -> String {
        for alias in aliases {
            if let match = object.first(where: { $0.key.caseInsensitiveCompare(alias) == .orderedSame }),
               let string = match.value as? String {
                let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
        }
        return ""
    }

    /// Writes one reservation, sent at most once. If the reply is lost or the session expired
    /// meanwhile, the change may or may not have been applied, so it is reported as uncertain and
    /// never repeated.
    func applyReservation(_ change: ReservationChange) async throws {
        let iface = try writableInterface(for: change.network)
        let seen = currentGeneration()
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await send(writeRequest(change, iface: iface))
        } catch let error as ApplianceAPIError {
            throw error
        } catch {
            throw ApplianceWriteError.uncertain(error.localizedDescription)
        }
        if Self.looksExpired(response) {
            // Sign in again so the following reads work; the write itself is not resent.
            try? await refresh(ifUnchangedSince: seen)
            throw ApplianceWriteError.uncertain(L10n.s("Die Sitzung ist während des Schreibens abgelaufen."))
        }

        let outcome = Self.writeOutcome(data)
        let lowercased = outcome.result.lowercased()
        let accepted = ["ok", "success", "saved", "done"].contains(lowercased)
            || (change.path == "add_static_lease" && lowercased == "added")
            || (change.path == "del_static_lease" && lowercased == "deleted")
            || (change.path == "update_static_lease" && lowercased == "updated")
        if (200..<300).contains(response.statusCode) && accepted {
            return
        }
        let detail = "HTTP \(response.statusCode) · \(outcome.result) \(outcome.message)"
            .trimmingCharacters(in: .whitespaces)
        if ["failed", "validation_failed", "find_lease_failed", "error"].contains(lowercased) {
            throw ApplianceWriteError.rejected(detail)
        }
        throw ApplianceWriteError.uncertain(detail)
    }

    /// Opens the live firewall log stream and forwards events until the stream ends, the task
    /// is cancelled or the watchdog closes it. An expired session re-authenticates once.
    func streamFirewallEvents(
        onConnected: @escaping @Sendable () async -> Void,
        onEvent: @escaping @Sendable (FirewallEvent) async -> Void
    ) async throws {
        let seen = currentGeneration()
        do {
            try await openFirewallStream(onConnected: onConnected, onEvent: onEvent)
        } catch FirewallStreamError.expired {
            try await refresh(ifUnchangedSince: seen)
            try await openFirewallStream(onConnected: onConnected, onEvent: onEvent)
        }
    }

    private func openFirewallStream(
        onConnected: @escaping @Sendable () async -> Void,
        onEvent: @escaping @Sendable (FirewallEvent) async -> Void
    ) async throws {
        let client = FirewallStreamClient(configuration: streamConfiguration, trustDelegate: delegate)
        do {
            for try await message in client.open(request: streamRequest()) {
                switch message {
                case .connected:
                    await onConnected()
                case .event(let event):
                    await onEvent(event)
                }
            }
        } catch {
            if let fingerprint = delegate.unapprovedFingerprint {
                throw ApplianceAPIError.certificateNeedsApproval(fingerprint)
            }
            throw error
        }
        throw FirewallStreamError.closed
    }

    private func streamRequest() -> URLRequest {
        var request = URLRequest(url: url("api/diagnostics/firewall/streamLog"))
        request.httpMethod = "GET"
        request.setValue("text/event-stream, application/json, */*", forHTTPHeaderField: "Accept")
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        request.setValue(origin.absoluteString, forHTTPHeaderField: "Origin")
        request.setValue(url("ui/diagnostics/firewall/log").absoluteString, forHTTPHeaderField: "Referer")
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        if let csrf = currentCSRF() {
            request.setValue(csrf, forHTTPHeaderField: "X-CSRFToken")
        }
        return request
    }

    /// Dashboard widget data: readable by ordinary GUI accounts, unlike core/firmware/status.
    func loadSystemInformation() async throws -> Data {
        try await get("api/diagnostics/system/systemInformation")
    }

    /// Uptime and last config change, also from the dashboard widget.
    func loadSystemTime() async throws -> Data {
        try await get("api/diagnostics/system/systemTime")
    }

    /// Core services and their state.
    func loadServices() async throws -> [ApplianceService] {
        let data = try await get("api/core/service/search")
        return try ServiceParser.parse(data)
    }

    /// Starts, restarts or stops one service. Sent at most once: a lost reply is reported as
    /// uncertain so the caller refreshes the list instead of repeating the action.
    func serviceAction(_ action: ServiceAction, id: String) async throws {
        guard ServiceParser.isValidID(id) else {
            throw ApplianceWriteError.rejected("Invalid service id.")
        }
        let request = serviceRequest(action, id: id)
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await send(request)
        } catch let error as ApplianceAPIError {
            throw error
        } catch {
            throw ApplianceWriteError.uncertain(error.localizedDescription)
        }
        if Self.looksExpired(response) {
            throw ApplianceWriteError.uncertain(L10n.s("Die Sitzung ist während der Aktion abgelaufen."))
        }
        guard (200..<300).contains(response.statusCode) else {
            let reply = String(data: data, encoding: .utf8) ?? ""
            throw ApplianceWriteError.rejected("HTTP \(response.statusCode) \(reply.prefix(200))")
        }
    }

    private func serviceRequest(_ action: ServiceAction, id: String) -> URLRequest {
        var request = apiRequest("api/core/service/\(action.rawValue)/\(id)")
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("{}".utf8)
        return request
    }

    /// Reads one page of a core log. The retry after an expired session is safe: reading a log
    /// changes nothing.
    func loadLog(
        _ log: String,
        page: Int,
        count: Int,
        severity: String,
        search: String
    ) async throws -> (entries: [LogEntry], total: UInt64?) {
        guard SystemLogCatalog.isValidName(log) else {
            throw SystemLogError.invalidLogName
        }
        let body = SystemLogCatalog.requestBody(
            log: log,
            page: page,
            count: count,
            severity: severity,
            search: search
        )
        let seen = currentGeneration()
        var (data, response) = try await send(logRequest(log, body: body))
        if Self.looksExpired(response) {
            try await refresh(ifUnchangedSince: seen)
            (data, response) = try await send(logRequest(log, body: body))
            if Self.looksExpired(response) {
                throw ApplianceAPIError.sessionExpired
            }
        }
        guard (200..<300).contains(response.statusCode) else {
            throw ApplianceAPIError.httpStatus(response.statusCode)
        }
        return try SystemLogParser.parse(data)
    }

    private func logRequest(_ log: String, body: Data) -> URLRequest {
        var request = apiRequest("api/diagnostics/log/core/\(log)")
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        return request
    }

    private func writeRequest(_ change: ReservationChange, iface: String) -> URLRequest {
        var body = change.body
        body["if"] = iface
        var request = apiRequest("api/tfk/dhcp/\(change.path)")
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return request
    }

    private static func writeOutcome(_ data: Data) -> (result: String, message: String) {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return ("", "")
        }
        let result = (object["result"] as? String) ?? (object["status"] as? String) ?? ""
        let message = (object["message"] as? String) ?? ""
        return (result, message)
    }

    /// Signs in with the remembered credentials. Callers retry a read once after this.
    private func authenticate() async throws {
        let login = try await page(at: origin)
        var form = Self.hiddenFields(in: login)
        form["usernamefld"] = username
        form["passwordfld"] = password
        form["login"] = "1"

        var request = URLRequest(url: origin)
        request.httpMethod = "POST"
        request.setValue(origin.absoluteString, forHTTPHeaderField: "Origin")
        request.setValue(origin.appendingPathComponent("/").absoluteString, forHTTPHeaderField: "Referer")
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.httpBody = Data(FormURLEncoding.encode(form).utf8)
        let (responseData, _) = try await send(request)
        let responseHTML = String(data: responseData, encoding: .utf8) ?? ""

        let dashboard = try await page(at: url("ui/core/dashboard"))
        guard !Self.looksLikeLoginPage(dashboard) else {
            throw ApplianceAPIError.loginRejected
        }
        record(csrf: Self.csrfToken(in: dashboard)
            ?? Self.csrfToken(in: responseHTML)
            ?? Self.csrfToken(in: login))
    }

    private func get(_ path: String) async throws -> Data {
        let seen = currentGeneration()
        var (data, response) = try await send(apiRequest(path))
        if Self.looksExpired(response) {
            try await refresh(ifUnchangedSince: seen)
            (data, response) = try await send(apiRequest(path))
            if Self.looksExpired(response) {
                throw ApplianceAPIError.sessionExpired
            }
        }
        guard (200..<300).contains(response.statusCode) else {
            throw ApplianceAPIError.httpStatus(response.statusCode)
        }
        return data
    }

    private func refresh(ifUnchangedSince generation: Int) async throws {
        guard isCurrent(generation) else { return }
        try await authenticate()
    }

    private func isCurrent(_ generation: Int) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return self.generation == generation
    }

    private func page(at url: URL) async throws -> String {
        var request = URLRequest(url: url)
        request.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
        let (data, response) = try await send(request)
        guard (200..<300).contains(response.statusCode) else {
            throw ApplianceAPIError.httpStatus(response.statusCode)
        }
        guard let html = String(data: data, encoding: .utf8) else {
            throw ApplianceAPIError.invalidResponse
        }
        return html
    }

    private func apiRequest(_ path: String) -> URLRequest {
        var request = URLRequest(url: url(path))
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        request.setValue(origin.absoluteString, forHTTPHeaderField: "Origin")
        request.setValue(url("ui/core/dashboard").absoluteString, forHTTPHeaderField: "Referer")
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        if let csrf = currentCSRF() {
            request.setValue(csrf, forHTTPHeaderField: "X-CSRFToken")
        }
        return request
    }

    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw ApplianceAPIError.invalidResponse
            }
            return (data, http)
        } catch {
            if let fingerprint = delegate.unapprovedFingerprint {
                throw ApplianceAPIError.certificateNeedsApproval(fingerprint)
            }
            throw error
        }
    }

    private func currentCSRF() -> String? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return csrfToken
    }

    private func currentGeneration() -> Int {
        stateLock.lock()
        defer { stateLock.unlock() }
        return generation
    }

    private func record(csrf: String?) {
        stateLock.lock()
        csrfToken = csrf
        generation += 1
        stateLock.unlock()
    }

    private func url(_ path: String) -> URL {
        URL(string: path, relativeTo: origin.appendingPathComponent("/"))!.absoluteURL
    }

    /// Without redirects followed, an expired GUI session answers with a login redirect or page.
    private static func looksExpired(_ response: HTTPURLResponse) -> Bool {
        if (300..<400).contains(response.statusCode) { return true }
        if response.statusCode == 401 || response.statusCode == 403 { return true }
        let contentType = response.value(forHTTPHeaderField: "Content-Type") ?? ""
        return contentType.contains("text/html")
    }

    private static func looksLikeLoginPage(_ html: String) -> Bool {
        let pattern = #"(?is)<input\b[^>]*\b(?:name|id)\s*=\s*["']usernamefld["']"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return html.lowercased().contains("name=\"usernamefld\"")
        }
        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        return regex.firstMatch(in: html, range: range) != nil
    }

    private static func hiddenFields(in html: String) -> [String: String] {
        let inputPattern = #"(?is)<input\b[^>]*>"#
        let attributePattern = #"(?is)([a-zA-Z_:][-a-zA-Z0-9_:.]*)\s*=\s*(["'])(.*?)\2"#
        guard let inputRegex = try? NSRegularExpression(pattern: inputPattern),
              let attributeRegex = try? NSRegularExpression(pattern: attributePattern) else { return [:] }
        var fields: [String: String] = [:]
        let fullRange = NSRange(html.startIndex..<html.endIndex, in: html)
        for match in inputRegex.matches(in: html, range: fullRange) {
            guard let range = Range(match.range, in: html) else { continue }
            let tag = String(html[range])
            let tagRange = NSRange(tag.startIndex..<tag.endIndex, in: tag)
            var attributes: [String: String] = [:]
            for attribute in attributeRegex.matches(in: tag, range: tagRange) {
                guard let nameRange = Range(attribute.range(at: 1), in: tag),
                      let valueRange = Range(attribute.range(at: 3), in: tag) else { continue }
                attributes[String(tag[nameRange]).lowercased()] = decodeHTMLEntities(String(tag[valueRange]))
            }
            guard attributes["type"]?.lowercased() == "hidden", let name = attributes["name"] else { continue }
            fields[name] = attributes["value"] ?? ""
        }
        return fields
    }

    /// The dashboard's X-CSRFToken, else a hidden input named like a CSRF field; like the desktop
    /// client, the login form's randomly named hidden input is the last resort.
    private static func csrfToken(in html: String) -> String? {
        let scriptPattern = #"(?i)X-CSRFToken"\s*,\s*"([^"]+)""#
        if let regex = try? NSRegularExpression(pattern: scriptPattern),
           let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..<html.endIndex, in: html)),
           let range = Range(match.range(at: 1), in: html) {
            return String(html[range])
        }
        let hidden = hiddenFields(in: html)
        return hidden.first(where: { $0.key.lowercased().contains("csrf") })?.value
            ?? hidden.values.first
    }


    private static func decodeHTMLEntities(_ value: String) -> String {
        value.replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
    }
}
