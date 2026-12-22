import Foundation
import Testing
@testable import TFKManagerCore

private actor MockTransport: RemoteTransport {
    private var recorded: [RemoteHTTPRequest] = []
    private let handler: @Sendable (RemoteHTTPRequest) async throws -> RemoteHTTPResponse

    init(handler: @escaping @Sendable (RemoteHTTPRequest) async throws -> RemoteHTTPResponse) {
        self.handler = handler
    }

    func send(_ request: RemoteHTTPRequest) async throws -> RemoteHTTPResponse {
        recorded.append(request)
        return try await handler(request)
    }

    func requests() -> [RemoteHTTPRequest] { recorded }
}

private final class InMemoryTokenStore: RemoteTokenStore, @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: RemoteStoredTokens?
    private var saveCountValue = 0
    private var clearCountValue = 0

    init(tokens: RemoteStoredTokens? = nil) {
        self.tokens = tokens
    }

    func load() throws -> RemoteStoredTokens? {
        lock.lock(); defer { lock.unlock() }
        return tokens
    }

    func save(_ tokens: RemoteStoredTokens) throws {
        lock.lock(); defer { lock.unlock() }
        self.tokens = tokens
        saveCountValue += 1
    }

    func clear() throws {
        lock.lock(); defer { lock.unlock() }
        tokens = nil
        clearCountValue += 1
    }

    var current: RemoteStoredTokens? {
        lock.lock(); defer { lock.unlock() }
        return tokens
    }

    var saveCount: Int {
        lock.lock(); defer { lock.unlock() }
        return saveCountValue
    }

    var clearCount: Int {
        lock.lock(); defer { lock.unlock() }
        return clearCountValue
    }
}

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func increment() {
        lock.lock(); value += 1; lock.unlock()
    }
    var count: Int {
        lock.lock(); defer { lock.unlock() }
        return value
    }
}

private func data(_ object: [String: Any]) -> Data {
    try! JSONSerialization.data(withJSONObject: object)
}

private func json(_ string: String) -> Data {
    Data(string.utf8)
}

private let apiBase = URL(string: "https://iserv.schule.de/tfk-manager/remote-api/v1")!
private let instance = "https://iserv.schule.de"

private func tokenJSON(
    access: String,
    refresh: String,
    deviceID: String = "0123456789abcdef01234567",
    iservUser: String = "muster"
) -> Data {
    data([
        "ok": true,
        "token_type": "Bearer",
        "access_token": access,
        "refresh_token": refresh,
        "expires_in": 604800,
        "access_expires_at": "2026-12-24T10:00:00Z",
        "refresh_expires_at": "2027-03-17T10:00:00Z",
        "device": [
            "id": deviceID,
            "device_name": "iPad Testgerät",
            "created_at": "2026-12-17T10:00:00Z"
        ],
        "user": ["iserv_user": iservUser],
        "server": [
            "product": "iserv-tfk-manager",
            "version": "1.1.0",
            "instance": "https://iserv.schule.de",
            "api_base": "https://iserv.schule.de/tfk-manager/remote-api/v1",
            "pair_url": "https://iserv.schule.de/tfk-manager/remote/pair"
        ]
    ])
}

private func storedTokens(access: String = "oldAccess", refresh: String = "oldRefresh") -> RemoteStoredTokens {
    RemoteStoredTokens(
        instance: instance,
        apiBase: apiBase.absoluteString,
        accessToken: access,
        refreshToken: refresh,
        deviceID: "0123456789abcdef01234567",
        deviceName: "iPad Testgerät",
        iservUser: "muster"
    )
}

private func statusResponse(_ status: Int, code: String? = nil, error: String? = nil) -> RemoteHTTPResponse {
    var object: [String: Any] = ["ok": false]
    if let code { object["code"] = code }
    if let error { object["error"] = error }
    return RemoteHTTPResponse(status: status, body: data(object))
}

// MARK: - PKCE & pairing

struct RemotePKCETests {
    @Test func rfc7636VectorAndGeneratedFormat() {
        let verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
        #expect(RemotePKCE.challenge(for: verifier) == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        let generated = RemotePKCE.generate()
        #expect(generated.verifier.count == 43)
        #expect(generated.challenge.count == 43)
        #expect(generated.state.count >= 22)
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        #expect(generated.verifier.unicodeScalars.allSatisfy { allowed.contains($0) })
        #expect(generated.challenge.unicodeScalars.allSatisfy { allowed.contains($0) })
        #expect(generated.state.unicodeScalars.allSatisfy { allowed.contains($0) })
        // 24 random bytes → 32 base64url characters.
        #expect(RemotePKCE.generateState(byteCount: 24).count == 32)
        #expect(RemotePKCE.generateState(byteCount: 1).count >= 22)
    }

    @Test func pairingRequestEncodesQueryItems() throws {
        let pairURL = URL(string: "https://iserv.schule.de/tfk-manager/remote/pair")!
        let url = try #require(RemotePairingRequest.url(
            pairURL: pairURL,
            state: "state-123",
            challenge: "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM",
            deviceName: "iPad Müller & Co / 1"
        ))
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        let items = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(items["redirect_uri"] == "tfkmanager://pair")
        #expect(items["state"] == "state-123")
        #expect(items["code_challenge"] == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        #expect(items["code_challenge_method"] == "S256")
        #expect(items["device_name"] == "iPad Müller & Co / 1")
        #expect(url.absoluteString.contains("M%C3%BCller"))
        #expect(url.absoluteString.contains("%20"))
        #expect(url.absoluteString.contains("&"))
        #expect(RemotePairingRequest.sanitizedDeviceName("  A\nB\tC  ") == "A B C")
        #expect(RemotePairingRequest.sanitizedDeviceName(String(repeating: "x", count: 120)).count == 80)
        #expect(RemotePairingRequest.sanitizedDeviceName(" \n\t ") == "Gerät")
    }

    @Test func callbackParsing() throws {
        let expected = "state-abc"
        let valid = URL(string: "tfkmanager://pair?code=code-123&state=state-abc")!
        #expect(try RemotePairingCallback.parse(valid, expectedState: expected) == .code("code-123"))

        let denied = URL(string: "tfkmanager://pair?error=access_denied&state=state-abc")!
        #expect(try RemotePairingCallback.parse(denied, expectedState: expected) == .accessDenied)

        let mismatch = URL(string: "tfkmanager://pair?code=code-123&state=other")!
        #expect(throws: PairingCallbackError.stateMismatch) {
            try RemotePairingCallback.parse(mismatch, expectedState: expected)
        }

        let wrongHost = URL(string: "tfkmanager://other?code=code-123&state=state-abc")!
        #expect(throws: PairingCallbackError.wrongHost) {
            try RemotePairingCallback.parse(wrongHost, expectedState: expected)
        }

        let wrongScheme = URL(string: "https://pair?code=code-123&state=state-abc")!
        #expect(throws: PairingCallbackError.wrongScheme) {
            try RemotePairingCallback.parse(wrongScheme, expectedState: expected)
        }

        let missingCode = URL(string: "tfkmanager://pair?state=state-abc")!
        #expect(throws: PairingCallbackError.missingCode) {
            try RemotePairingCallback.parse(missingCode, expectedState: expected)
        }

        let rejected = URL(string: "tfkmanager://pair?error=server_error&state=state-abc")!
        #expect(throws: PairingCallbackError.rejected("server_error")) {
            try RemotePairingCallback.parse(rejected, expectedState: expected)
        }
    }
}

// MARK: - Discovery & meta validation

struct RemoteDiscoveryTests {
    @Test func redirectsStayOnOriginalHTTPSOrigin() throws {
        let original = URL(string: "https://iserv.schule.de/tfk-manager/remote-api/v1/session")!
        #expect(RemoteOrigin.allowsRedirect(from: original, to: URL(string: "https://iserv.schule.de/tfk-manager/remote-api/v1/device/refresh")!))
        #expect(!RemoteOrigin.allowsRedirect(from: original, to: URL(string: "https://evil.example/tfk-manager/remote-api/v1/session")!))
        #expect(!RemoteOrigin.allowsRedirect(from: original, to: URL(string: "http://iserv.schule.de/tfk-manager/remote-api/v1/session")!))
        #expect(!RemoteOrigin.allowsRedirect(from: original, to: URL(string: "https://iserv.schule.de:8443/tfk-manager/remote-api/v1/session")!))
        #expect(RemoteOrigin.validatedSameOriginURL("https://iserv.schule.de/tfk-manager/remote/pair", base: apiBase) != nil)
        #expect(RemoteOrigin.validatedSameOriginURL("https://iserv.schule.de/tfk-manager/remote/pair?x=1", base: apiBase) == nil)
        #expect(RemoteOrigin.validatedSameOriginURL("https://user:pass@iserv.schule.de/tfk-manager/remote/pair", base: apiBase) == nil)
        #expect(RemoteOrigin.validatedSameOriginURL("http://iserv.schule.de/tfk-manager/remote/pair", base: apiBase) == nil)
    }

    @Test func normalisesOriginAndPackageURLWithoutPort81() throws {
        let origin = try RemoteProbe.normalize("https://iserv.schule.de")
        #expect(origin.metaURL.absoluteString == "https://iserv.schule.de/tfk-manager/remote-api/v1/meta")
        #expect(origin.packageURL.absoluteString == "https://iserv.schule.de/tfk-manager")
        #expect(!origin.metaURL.absoluteString.contains(":81"))

        let package = try RemoteProbe.normalize("https://iserv.schule.de/tfk-manager/")
        #expect(package.metaURL.absoluteString == origin.metaURL.absoluteString)

        let withPort = try RemoteProbe.normalize("https://iserv.example:8443")
        #expect(withPort.metaURL.absoluteString == "https://iserv.example:8443/tfk-manager/remote-api/v1/meta")

        let apiBaseInput = try RemoteProbe.normalize("https://iserv.schule.de/tfk-manager/remote-api/v1")
        #expect(apiBaseInput.metaURL.absoluteString == "https://iserv.schule.de/tfk-manager/remote-api/v1/meta")

        #expect(throws: RemoteAddressError.httpsRequired) {
            try RemoteProbe.normalize("http://iserv.schule.de")
        }
        #expect(throws: RemoteAddressError.invalidAddress) {
            try RemoteProbe.normalize("not a url")
        }
    }

    @Test func metaValidationRejectsWrongProductInsecureAndCrossOriginURLs() throws {
        let origin = try RemoteProbe.normalize("https://iserv.schule.de").packageURL
        let good = RemoteMeta(
            ok: true,
            product: "iserv-tfk-manager",
            version: "1.1.0",
            instance: "https://iserv.schule.de",
            remoteEnabled: true,
            apiBase: "https://iserv.schule.de/tfk-manager/remote-api/v1",
            pairURL: "https://iserv.schule.de/tfk-manager/remote/pair"
        )
        let validated = try good.validated(probeOrigin: origin)
        #expect(validated.apiBase.absoluteString == good.apiBase)
        #expect(validated.instanceString == "https://iserv.schule.de")
        #expect(validated.remoteEnabled)

        let disabled = RemoteMeta(
            ok: true, product: "iserv-tfk-manager", version: "1.1.0",
            instance: "https://iserv.schule.de", remoteEnabled: false,
            apiBase: "https://iserv.schule.de/tfk-manager/remote-api/v1",
            pairURL: "https://iserv.schule.de/tfk-manager/remote/pair"
        )
        #expect(!(try disabled.validated(probeOrigin: origin)).remoteEnabled)

        let wrongProduct = RemoteMeta(
            ok: true, product: "other", version: "1.0",
            instance: "https://iserv.schule.de", remoteEnabled: true,
            apiBase: "https://iserv.schule.de/tfk-manager/remote-api/v1",
            pairURL: "https://iserv.schule.de/tfk-manager/remote/pair"
        )
        #expect(throws: RemoteMetaValidationError.wrongProduct) {
            try wrongProduct.validated(probeOrigin: origin)
        }

        let crossOrigin = RemoteMeta(
            ok: true, product: "iserv-tfk-manager", version: "1.1.0",
            instance: "https://evil.example", remoteEnabled: true,
            apiBase: "https://evil.example/tfk-manager/remote-api/v1",
            pairURL: "https://iserv.schule.de/tfk-manager/remote/pair"
        )
        #expect(throws: RemoteMetaValidationError.crossOrigin) {
            try crossOrigin.validated(probeOrigin: origin)
        }

        let insecure = RemoteMeta(
            ok: true, product: "iserv-tfk-manager", version: "1.1.0",
            instance: "http://iserv.schule.de", remoteEnabled: true,
            apiBase: "http://iserv.schule.de/tfk-manager/remote-api/v1",
            pairURL: "https://iserv.schule.de/tfk-manager/remote/pair"
        )
        #expect(throws: RemoteMetaValidationError.invalidURL) {
            try insecure.validated(probeOrigin: origin)
        }
    }

    @Test func probeHandlesFoundDisabledMissingAndWrongProduct() async throws {
        let found = MockTransport { request in
            #expect(request.method == "GET")
            #expect(request.url.absoluteString == "https://iserv.schule.de/tfk-manager/remote-api/v1/meta")
            return RemoteHTTPResponse(status: 200, body: data([
                "ok": true,
                "product": "iserv-tfk-manager",
                "version": "1.1.0",
                "instance": "https://iserv.schule.de",
                "remote_enabled": false,
                "api_base": "https://iserv.schule.de/tfk-manager/remote-api/v1",
                "pair_url": "https://iserv.schule.de/tfk-manager/remote/pair"
            ]))
        }
        let result = try await RemoteDiscoveryProbeHelper.probe("https://iserv.schule.de", transport: found)
        #expect(result.meta.version == "1.1.0")
        #expect(result.meta.remoteEnabled == false)
        #expect(result.target.originString == "https://iserv.schule.de")

        let missing = MockTransport { _ in statusResponse(404, code: "not_found") }
        await #expect(throws: RemoteProbeError.packageNotFound) {
            try await RemoteProbe.probe(address: "https://iserv.schule.de", transport: missing)
        }

        let wrong = MockTransport { _ in
            RemoteHTTPResponse(status: 200, body: data([
                "ok": true, "product": "something-else", "version": "1", "instance": "https://iserv.schule.de",
                "remote_enabled": true, "api_base": "https://iserv.schule.de/x",
                "pair_url": "https://iserv.schule.de/p"
            ]))
        }
        await #expect(throws: RemoteProbeError.wrongProduct) {
            try await RemoteProbe.probe(address: "https://iserv.schule.de", transport: wrong)
        }

        let html = MockTransport { _ in RemoteHTTPResponse(status: 200, body: Data("<html>".utf8)) }
        await #expect(throws: RemoteProbeError.unexpectedResponse) {
            try await RemoteProbe.probe(address: "https://iserv.schule.de", transport: html)
        }
    }
}

/// Tiny alias so the probe test can call the public API while keeping the helper name clear.
private enum RemoteDiscoveryProbeHelper {
    static func probe(_ address: String, transport: any RemoteTransport) async throws -> RemoteProbeResult {
        try await RemoteProbe.probe(address: address, transport: transport)
    }
}

// MARK: - Decoding

struct RemoteDecodingTests {
    @Test func isoDatesAndUnknownKeysAreTolerated() throws {
        let history = try RemoteJSON.decoder().decode(
            RemoteHistoryEntry.self,
            from: json(#"{"timestamp":"2026-12-17T10:00:00Z","user":"muster","text":"OK · x","extra":{"nested":1}}"#)
        )
        #expect(history.timestamp == RemoteISO8601.date(from: "2026-12-17T10:00:00Z"))
        #expect(history.user == "muster")
        #expect(history.lines == ["OK · x"])

        let offset = try RemoteJSON.decoder().decode(
            RemoteHistoryEntry.self,
            from: json(#"{"timestamp":"2026-12-17T11:00:00+01:00","user":"m","text":"a\nb","unknown":true}"#)
        )
        #expect(offset.timestamp == RemoteISO8601.date(from: "2026-12-17T10:00:00Z"))
        #expect(offset.lines == ["a", "b"])

        let token = try RemoteJSON.decoder().decode(RemoteTokenResponse.self, from: tokenJSON(access: "a", refresh: "r"))
        #expect(token.ok)
        #expect(token.accessExpiresAt == RemoteISO8601.date(from: "2026-12-24T10:00:00Z"))
        #expect(token.device.resolvedName == "iPad Testgerät")
        #expect(token.server?.version == "1.1.0")

        let session = try RemoteJSON.decoder().decode(
            RemoteSessionResponse.self,
            from: json(#"""
            {"ok":true,"version":"1.1.0","iserv_user":"muster","remote_enabled":true,
             "config":{"opnsense_url":"https://firewall:81","vlans":[{"label":"Grünes Netz","iface":"lan","aliases":["lan","Gruen"]}]},
             "opnsense":{"connected":false,"username":null,"saved":true,"disconnected":false},"future":42}
            """#)
        )
        #expect(session.config?.vlans.count == 1)
        #expect(session.opnsense?.saved == true)
        #expect(session.opnsense?.username == nil)
    }

    @Test func errorEnvelopeAndHTTP200Flags() throws {
        let envelope = try RemoteJSON.decoder().decode(
            RemoteErrorEnvelope.self,
            from: json(#"{"ok":false,"code":"token_expired","error":"Zugriffstoken ist abgelaufen."}"#)
        )
        #expect(envelope.ok == false)
        #expect(envelope.code == "token_expired")
        #expect(envelope.error == "Zugriffstoken ist abgelaufen.")

        let login = try RemoteJSON.decoder().decode(
            RemoteOpnsenseResponse.self,
            from: json(#"{"ok":false,"needs_login":true,"username":"admin","error":"OPNsense-Anmeldung fehlgeschlagen."}"#)
        )
        #expect(login.ok == false)
        #expect(login.flags.needsLogin)
        #expect(login.flags.username == "admin")
        #expect(login.flags.error == "OPNsense-Anmeldung fehlgeschlagen.")

        let stale = try RemoteJSON.decoder().decode(
            RemoteBatchApplyResponse.self,
            from: json(#"{"ok":false,"stale":true,"error":"Lease geändert: pc-1"}"#)
        )
        #expect(stale.flags.stale)
        #expect(!stale.flags.uncertain)

        let noActive = try RemoteJSON.decoder().decode(
            RemoteBatchRunResponse.self,
            from: json(#"{"ok":false,"error":"Kein Stapel aktiv."}"#)
        )
        #expect(noActive.flags.isNoActiveBatch)

        let uncertain = try RemoteJSON.decoder().decode(
            RemoteLeasesRefreshResponse.self,
            from: json(#"{"ok":false,"uncertain":true,"error":"Unklar"}"#)
        )
        #expect(uncertain.flags.uncertain)
        #expect(!uncertain.flags.ok)
    }

    @Test func batchRunStructuredFieldsAndLoopDecisions() throws {
        let request = RemoteBatchRunRequest()
        #expect(request.maxSteps == 10)
        #expect(request.timeBudgetMs == 12000)
        let encoded = try RemoteJSON.encoder().encode(RemoteBatchRunRequest(maxSteps: 99, timeBudgetMs: 10))
        let object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(object["max_steps"] as? Int == 50)
        #expect(object["time_budget_ms"] as? Int == 2000)
        #expect(RemoteBatchRunRequest(maxSteps: 0, timeBudgetMs: 99999).maxSteps == 1)
        #expect(RemoteBatchRunRequest(maxSteps: 0, timeBudgetMs: 99999).timeBudgetMs == 30000)

        var accumulator = RemoteBatchRunAccumulator()
        let first = try RemoteJSON.decoder().decode(RemoteBatchRunResponse.self, from: json(#"""
        {"ok":true,"done":false,"halted":false,"uncertain":false,"needs_login":false,"username":null,"reason":null,"error":null,
         "lines":["OK · Hinzufügen pc-1 · 10.6.1.5 · AA:BB:CC:DD:EE:FF"],"total":3,"processed":1,
         "counts":{"ok":1,"rejected":0,"skipped":0,"uncertain":0},"progress":{"done_steps":1,"total":3}}
        """#))
        #expect(accumulator.apply(first) == .continueRunning)
        #expect(accumulator.lines == ["OK · Hinzufügen pc-1 · 10.6.1.5 · AA:BB:CC:DD:EE:FF"])
        #expect(accumulator.total == 3)
        #expect(accumulator.doneSteps == 1)
        #expect(accumulator.counts?.ok == 1)

        let final = try RemoteJSON.decoder().decode(RemoteBatchRunResponse.self, from: json(#"""
        {"ok":true,"done":true,"halted":false,"uncertain":false,"needs_login":false,"username":null,"reason":null,"error":null,
         "lines":["Abgelehnt · x: y"],"total":3,"processed":2,
         "counts":{"ok":1,"rejected":1,"skipped":0,"uncertain":0},"progress":{"done_steps":3,"total":3}}
        """#))
        #expect(accumulator.apply(final) == .completed)
        #expect(accumulator.lines.count == 2)
        #expect(accumulator.doneSteps == 3)

        let expectedReasons: [(String, RemoteBatchHaltReason)] = [
            ("uncertain", .uncertain), ("needs_login", .needsLogin), ("transport", .transport),
            ("device_revoked", .deviceRevoked), ("remote_disabled", .remoteDisabled)
        ]
        for (raw, expected) in expectedReasons {
            let response = try RemoteJSON.decoder().decode(
                RemoteBatchRunResponse.self,
                from: json(#"{"ok":true,"done":true,"halted":true,"reason":"\#(raw)","error":"Halt \#(raw)","lines":["Abgebrochen"],"total":2,"processed":0,"counts":{"ok":0,"rejected":0,"skipped":0,"uncertain":0},"progress":{"done_steps":2,"total":2}}"#)
            )
            var acc = RemoteBatchRunAccumulator()
            guard case .halted(let reason, let rawReason, let error, _, _, _) = acc.apply(response) else {
                Issue.record("Expected halted for \(raw)")
                continue
            }
            #expect(reason == expected)
            #expect(rawReason == raw)
            #expect(error == "Halt \(raw)")
            #expect(acc.lines == ["Abgebrochen"])
        }

        let unknownHalt = try RemoteJSON.decoder().decode(
            RemoteBatchRunResponse.self,
            from: json(#"{"ok":true,"done":true,"halted":true,"reason":"weird","error":"X"}"#)
        )
        var unknownAcc = RemoteBatchRunAccumulator()
        guard case .halted(let unknownReason, let rawReason, _, _, _, _) = unknownAcc.apply(unknownHalt) else {
            Issue.record("Expected halted")
            return
        }
        #expect(unknownReason == nil)
        #expect(rawReason == "weird")

        let notActive = try RemoteJSON.decoder().decode(
            RemoteBatchRunResponse.self,
            from: json(#"{"ok":false,"error":"Kein Stapel aktiv."}"#)
        )
        var notActiveAcc = RemoteBatchRunAccumulator()
        #expect(notActiveAcc.apply(notActive) == .notActive)
        let failed = try RemoteJSON.decoder().decode(
            RemoteBatchRunResponse.self,
            from: json(#"{"ok":false,"error":"Etwas anderes"}"#)
        )
        var failedAcc = RemoteBatchRunAccumulator()
        #expect(failedAcc.apply(failed) == .failed("Etwas anderes"))
    }
}

// MARK: - Client behaviour

struct RemoteClientTests {
    private func client(_ transport: MockTransport, store: InMemoryTokenStore) -> RemoteClient {
        RemoteClient(instance: instance, apiBase: apiBase, transport: transport, tokenStore: store)
    }

    @Test func tokenExpiredRefreshesOnceRotatesAndRetriesOriginal() async throws {
        let store = InMemoryTokenStore(tokens: storedTokens())
        let transport = MockTransport { request in
            let path = request.url.path
            let auth = request.headers["Authorization"]
            if path.hasSuffix("/session") {
                if auth == "Bearer oldAccess" {
                    return statusResponse(401, code: "token_expired", error: "abgelaufen")
                }
                if auth == "Bearer newAccess" {
                    return RemoteHTTPResponse(status: 200, body: data([
                        "ok": true, "version": "1.1.0", "iserv_user": "muster", "remote_enabled": true,
                        "config": ["opnsense_url": "https://firewall:81", "vlans": []],
                        "opnsense": ["connected": true, "username": "admin", "saved": true, "disconnected": false]
                    ]))
                }
                return statusResponse(401, code: "token_invalid")
            }
            if path.hasSuffix("/device/refresh") {
                #expect(auth == nil)
                let body = try #require(JSONSerialization.jsonObject(with: request.body ?? Data()) as? [String: Any])
                #expect(body["refresh_token"] as? String == "oldRefresh")
                return RemoteHTTPResponse(status: 200, body: tokenJSON(access: "newAccess", refresh: "newRefresh"))
            }
            return statusResponse(404, code: "not_found")
        }
        let response = try await client(transport, store: store).session()
        #expect(response.ok)
        let requests = await transport.requests()
        #expect(requests.count == 3)
        #expect(requests[0].url.path.hasSuffix("/session"))
        #expect(requests[1].url.path.hasSuffix("/device/refresh"))
        #expect(requests[2].url.path.hasSuffix("/session"))
        #expect(requests[2].headers["Authorization"] == "Bearer newAccess")
        #expect(store.saveCount == 1)
        #expect(store.current?.accessToken == "newAccess")
        #expect(store.current?.refreshToken == "newRefresh")
        #expect(store.current?.deviceID == "0123456789abcdef01234567")
    }

    @Test func singleFlightRefreshWhenTwoCallersNeedOne() async throws {
        let store = InMemoryTokenStore(tokens: storedTokens())
        let refreshCount = LockedCounter()
        let transport = MockTransport { request in
            let path = request.url.path
            let auth = request.headers["Authorization"]
            if path.hasSuffix("/device/refresh") {
                refreshCount.increment()
                try await Task.sleep(for: .milliseconds(80))
                return RemoteHTTPResponse(status: 200, body: tokenJSON(access: "newAccess", refresh: "newRefresh"))
            }
            if path.hasSuffix("/leases/refresh") {
                if auth == "Bearer newAccess" {
                    return RemoteHTTPResponse(status: 200, body: data(["ok": true, "snapshot": ["managed": [], "other": []], "dynamic": [], "pools": ["items": []]]))
                }
                return statusResponse(401, code: "token_expired", error: "abgelaufen")
            }
            return statusResponse(404, code: "not_found")
        }
        let remote = client(transport, store: store)
        async let first = remote.refreshLeases()
        async let second = remote.refreshLeases()
        let results = try await [first, second]
        #expect(results.allSatisfy { $0.ok })
        #expect(refreshCount.count == 1)
        #expect(store.saveCount == 1)
        let requests = await transport.requests()
        #expect(requests.count == 5) // 2 initial 401s + 1 refresh + 2 retries
    }

    @Test func tokenInvalidAndRefreshInvalidClearTokens() async throws {
        let store = InMemoryTokenStore(tokens: storedTokens())
        let transport = MockTransport { request in
            if request.url.path.hasSuffix("/device/refresh") {
                return statusResponse(401, code: "refresh_invalid", error: "abgelaufen")
            }
            return statusResponse(401, code: "token_invalid", error: "ungültig")
        }
        let remote = client(transport, store: store)
        await #expect(throws: RemoteClientError.tokenInvalid) {
            _ = try await remote.session()
        }
        #expect(store.current == nil)
        var requests = await transport.requests()
        #expect(requests.count == 1)

        let refreshStore = InMemoryTokenStore(tokens: storedTokens())
        let refreshTransport = MockTransport { request in
            if request.url.path.hasSuffix("/device/refresh") {
                return statusResponse(401, code: "refresh_invalid", error: "abgelaufen")
            }
            return statusResponse(401, code: "token_expired", error: "abgelaufen")
        }
        let refreshRemote = client(refreshTransport, store: refreshStore)
        await #expect(throws: RemoteClientError.refreshInvalid) {
            _ = try await refreshRemote.session()
        }
        #expect(refreshStore.current == nil)
        requests = await refreshTransport.requests()
        #expect(requests.count == 2)
    }

    @Test func forbiddenRemoteDisabledAndAccessCheckDoNotLoopOrRefresh() async throws {
        let cases: [(RemoteHTTPResponse, RemoteClientError)] = [
            (statusResponse(403, code: "forbidden", error: "Kein Zugriff"), .forbidden),
            (statusResponse(403, code: "remote_disabled", error: "aus"), .remoteDisabled),
            (statusResponse(503, code: "access_check_failed", error: "später"), .accessCheckFailed)
        ]
        for (response, expected) in cases {
            let store = InMemoryTokenStore(tokens: storedTokens())
            let transport = MockTransport { _ in response }
            let remote = client(transport, store: store)
            await #expect(throws: expected) {
                _ = try await remote.session()
            }
            let requests = await transport.requests()
            #expect(requests.count == 1)
            #expect(store.current?.accessToken == "oldAccess")
        }
    }

    @Test func writesAreNeverAutoRetriedOnTimeoutOrServerError() async throws {
        let store = InMemoryTokenStore(tokens: storedTokens())
        let timeoutTransport = MockTransport { _ in throw URLError(.timedOut) }
        let remote = client(timeoutTransport, store: store)
        await #expect(throws: RemoteClientError.writeTransportUncertain(timeout: true)) {
            _ = try await remote.serviceAction(action: "restart", id: "cron")
        }
        #expect(await timeoutTransport.requests().count == 1)
        #expect(store.current?.accessToken == "oldAccess")

        let serverTransport = MockTransport { _ in statusResponse(500, code: "internal_error", error: "boom") }
        let remoteServer = client(serverTransport, store: store)
        await #expect(throws: RemoteClientError.serverError(message: "boom")) {
            _ = try await remoteServer.runBatch()
        }
        #expect(await serverTransport.requests().count == 1)

        let readTransport = MockTransport { _ in statusResponse(500, code: "internal_error", error: "boom") }
        let remoteRead = client(readTransport, store: store)
        await #expect(throws: RemoteClientError.serverError(message: "boom")) {
            _ = try await remoteRead.session()
        }
        #expect(await readTransport.requests().count == 1)

        let readTimeout = MockTransport { _ in throw URLError(.timedOut) }
        let remoteReadTimeout = client(readTimeout, store: store)
        await #expect(throws: RemoteClientError.network(timeout: true)) {
            _ = try await remoteReadTimeout.session()
        }
        #expect(await readTimeout.requests().count == 1)
    }

    @Test func refreshTimeoutClearsTokensAndRequiresRepair() async throws {
        let store = InMemoryTokenStore(tokens: storedTokens())
        let transport = MockTransport { request in
            if request.url.path.hasSuffix("/device/refresh") {
                throw URLError(.timedOut)
            }
            return statusResponse(401, code: "token_expired", error: "abgelaufen")
        }
        let remote = client(transport, store: store)
        await #expect(throws: RemoteClientError.refreshFailed(timeout: true)) {
            _ = try await remote.session()
        }
        #expect(store.current == nil)
        #expect(await transport.requests().count == 2)
    }

    @Test func pairDeviceRejectsCrossOriginServerURLs() async throws {
        for (field, value) in [
            ("pair_url", "https://evil.example/tfk-manager/remote/pair"),
            ("api_base", "http://iserv.schule.de/tfk-manager/remote-api/v1"),
            ("instance", "https://iserv.schule.de/tfk-manager")
        ] {
            var object = try #require(JSONSerialization.jsonObject(with: tokenJSON(access: "a", refresh: "r")) as? [String: Any])
            var server = try #require(object["server"] as? [String: Any])
            server[field] = value
            object["server"] = server
            let body = try JSONSerialization.data(withJSONObject: object)
            let store = InMemoryTokenStore()
            let transport = MockTransport { _ in RemoteHTTPResponse(status: 200, body: body) }
            await #expect(throws: RemoteClientError.unexpectedResponse) {
                _ = try await client(transport, store: store).pairDevice(code: "code", codeVerifier: "verifier")
            }
            #expect(store.current == nil)
        }
    }

    @Test func refreshRejectsCrossOriginServerAndDropsPoisonedPairURL() async throws {
        let store = InMemoryTokenStore(tokens: storedTokens())
        let transport = MockTransport { request in
            if request.url.path.hasSuffix("/device/refresh") {
                var object = try #require(JSONSerialization.jsonObject(with: tokenJSON(access: "newAccess", refresh: "newRefresh")) as? [String: Any])
                var server = try #require(object["server"] as? [String: Any])
                server["api_base"] = "https://evil.example/tfk-manager/remote-api/v1"
                object["server"] = server
                return RemoteHTTPResponse(status: 200, body: try JSONSerialization.data(withJSONObject: object))
            }
            return statusResponse(401, code: "token_expired", error: "abgelaufen")
        }
        await #expect(throws: RemoteClientError.refreshFailed(timeout: false)) {
            _ = try await client(transport, store: store).session()
        }
        #expect(store.current == nil)

        var poisoned = storedTokens()
        poisoned.pairURL = "https://evil.example/tfk-manager/remote/pair"
        let store2 = InMemoryTokenStore(tokens: poisoned)
        let transport2 = MockTransport { request in
            if request.url.path.hasSuffix("/device/refresh") {
                var object = try #require(JSONSerialization.jsonObject(with: tokenJSON(access: "newAccess", refresh: "newRefresh")) as? [String: Any])
                var server = try #require(object["server"] as? [String: Any])
                server.removeValue(forKey: "pair_url")
                object["server"] = server
                return RemoteHTTPResponse(status: 200, body: try JSONSerialization.data(withJSONObject: object))
            }
            if request.url.path.hasSuffix("/session") {
                if request.headers["Authorization"] == "Bearer oldAccess" {
                    return statusResponse(401, code: "token_expired", error: "abgelaufen")
                }
                return RemoteHTTPResponse(status: 200, body: data([
                    "ok": true, "version": "1.1.0", "iserv_user": "muster", "remote_enabled": true,
                    "config": ["opnsense_url": "https://firewall:81", "vlans": []],
                    "opnsense": ["connected": true, "username": "admin", "saved": true, "disconnected": false]
                ]))
            }
            return statusResponse(404, code: "not_found")
        }
        _ = try await client(transport2, store: store2).session()
        #expect(store2.current?.accessToken == "newAccess")
        #expect(store2.current?.pairURL == nil)
    }

    @Test func revokeTreatsTokenInvalidAsRevoked() async throws {
        let store = InMemoryTokenStore(tokens: storedTokens())
        let transport = MockTransport { _ in statusResponse(401, code: "token_invalid", error: "weg") }
        let revoked = try await client(transport, store: store).revokeDevice()
        #expect(revoked)
        #expect(store.current == nil)

        let store2 = InMemoryTokenStore(tokens: storedTokens())
        let transport2 = MockTransport { request in
            #expect(request.url.path.hasSuffix("/device/revoke"))
            return RemoteHTTPResponse(status: 200, body: data(["ok": true, "revoked": true]))
        }
        #expect(try await client(transport2, store: store2).revokeDevice())
        #expect(store2.current == nil)
    }
}

// MARK: - Payload mapping & poll helpers

struct RemoteMapperTests {
    @Test func firewallPollMappingAndBackoff() throws {
        let response = try RemoteJSON.decoder().decode(RemoteFirewallPollResponse.self, from: json(#"""
        {"ok":true,"events":[
          {"cells":["2026-12-17T10:00:00Z","pass","in","lan","tcp","10.6.1.5:52000","8.8.8.8:443","LAN net","42"],"action":"pass","endpoints":["10.6.1.5","8.8.8.8"]},
          {"cells":["2026-12-17T10:00:01Z","block","out","opt4","udp","10.30.0.9","1.1.1.1"],"action":"block","endpoints":["10.30.0.9","1.1.1.1"]}
        ]}
        """#))
        let events = RemoteFirewallEventMapper.events(from: response.events ?? [], startingSequence: 5)
        #expect(events.count == 2)
        #expect(events[0].sequence == 5)
        #expect(events[1].sequence == 6)
        #expect(events[0].timestamp == "2026-12-17T10:00:00Z")
        #expect(events[0].action == "pass")
        #expect(events[0].direction == "in")
        #expect(events[0].interface == "lan")
        #expect(events[0].protocolName == "tcp")
        #expect(events[0].source == "10.6.1.5:52000")
        #expect(events[0].destination == "8.8.8.8:443")
        #expect(events[0].label == "LAN net")
        #expect(events[0].count == "42")
        #expect(events[1].label == "")
        #expect(events[1].count == "")

        var backoff = RemotePollBackoff()
        #expect(backoff.nextDelay() == 2)
        #expect(backoff.nextDelay() == 4)
        #expect(backoff.nextDelay() == 8)
        #expect(backoff.nextDelay() == 10)
        #expect(backoff.nextDelay() == 10)
        backoff.reset()
        #expect(backoff.nextDelay() == 2)
    }

    @Test func vlanMappingAndLeaseMappingHandlesUnknownLabels() throws {
        let vlans = [
            RemoteVLAN(label: "Grünes Netz", iface: "lan", aliases: ["lan", "Gruen"]),
            RemoteVLAN(label: "WLAN BYOD", iface: "opt4", aliases: ["WLANBYOD"]),
            RemoteVLAN(label: "Gäste", iface: "opt7", aliases: ["guest"])
        ]
        let mapped = RemoteVLANMapper.map(vlans: vlans)
        #expect(mapped.map(\.label) == ["Grünes Netz", "BYOD", "Gäste"])
        #expect(mapped[0].appNetwork == .green)
        #expect(mapped[1].appNetwork == .byod)
        #expect(mapped[2].appNetwork == nil)
        #expect(mapped[2].rawLabel == "Gäste")

        let aliasMapped = RemoteVLANMapper.map(vlans: [RemoteVLAN(label: "LAN", iface: "lan")])
        #expect(aliasMapped[0].label == "Grünes Netz")
        #expect(aliasMapped[0].appNetwork == .green)

        let response = try RemoteJSON.decoder().decode(RemoteLeasesRefreshResponse.self, from: json(#"""
        {"ok":true,
         "snapshot":{"managed":[
            [{"name":"pc-1","ip":"10.6.1.5","mac":"aa:bb:cc:dd:ee:ff"}],
            [{"name":"tablet","ip":"10.30.0.5","mac":"aa:bb:cc:dd:ee:01"}],
            [{"name":"gast","ip":"10.70.0.5","mac":"aa:bb:cc:dd:ee:02"}]
          ],"other":[]},
         "dynamic":[
            {"iface":"Grünes Netz","ip":"10.6.1.20","mac":"aa:bb:cc:dd:ee:ff","name":"pc-1","start":"","end":"","status":"active","online":true},
            {"iface":"opt7","ip":"10.70.0.20","mac":"aa:bb:cc:dd:ee:10","name":"handy","status":"expired","online":false}
          ],
         "pools":{"since":null,"message":"","items":[
            {"index":0,"label":"Grünes Netz","iface":"lan","start":"10.6.0.10","end":"10.6.0.250","peak":12,"peak_at":"2026-12-17 14:00",
             "usage":{"used":10,"capacity":241,"statics":8,"dynamic":3,"clashes":0,"percent":4,"level":"success"}}
          ]}}
        """#))
        let leases = RemoteLeaseMapper.map(response, mappedVLANs: mapped)
        #expect(leases.staticReservations.map(\.network) == ["Grünes Netz", "BYOD", "Gäste"])
        #expect(leases.staticReservations[0].mac == "AA:BB:CC:DD:EE:FF")
        #expect(leases.staticReservations[2].hostname == "gast")
        #expect(leases.dynamicLeases.count == 2)
        #expect(leases.dynamicLeases[0].network == "Grünes Netz")
        #expect(leases.dynamicLeases[0].isOnline == true)
        #expect(leases.dynamicLeases[1].network == "Gäste")
        #expect(leases.dynamicLeases[1].status == "expired")

        let pool = RemotePoolMapper.item(forNetwork: "Gäste", in: response.pools, mappedVLANs: mapped)
        #expect(pool == nil)
        let greenPool = try #require(RemotePoolMapper.item(forNetwork: "Grünes Netz", in: response.pools, mappedVLANs: mapped))
        #expect(greenPool.usage?.networkUsage?.used == 10)
        #expect(greenPool.usage?.networkUsage?.level == .normal)

        // Unknown labels must not overwrite or drop leases across networks.
        let fallback = RemoteLeaseMapper.map(response, mappedVLANs: [])
        #expect(fallback.staticReservations.count == 3)
        #expect(fallback.staticReservations[0].network == "Grünes Netz")
    }

    @Test func syslogRequestsAndInventoryPayloads() throws {
        #expect(RemoteSyslogReadRequest(log: "filter", page: 0, count: 250, severity: "any", search: "x").search == "")
        #expect(RemoteSyslogReadRequest(log: "firewall", page: 1, count: 50, severity: "Warning", search: "x").search == "")
        #expect(RemoteSyslogReadRequest(log: "system", page: 2, count: 100, severity: "Warning", search: " x ").search == "x")
        let syslog = RemoteSyslogReadRequest(log: "system", page: 0, count: 100, severity: "any", search: "")
        #expect(syslog.page == 1)
        #expect(syslog.severity == "")

        let csvText = RemoteInventorySourcePayload.csvText("Name;IP;MAC\npc;10.0.0.2;aa:bb:cc:dd:ee:ff", network: 1, label: "a.csv")
        #expect(csvText.isValid)
        #expect(csvText.source == "csv")
        let encodedCSV = try #require(JSONSerialization.jsonObject(with: RemoteJSON.encoder().encode(csvText)) as? [String: Any])
        #expect(encodedCSV["network"] as? Int == 1)
        #expect(encodedCSV["text"] as? String == "Name;IP;MAC\npc;10.0.0.2;aa:bb:cc:dd:ee:ff")
        #expect(encodedCSV["label"] as? String == "a.csv")
        #expect(encodedCSV["text_b64"] == nil)

        let rawBytes = Data([0x4E, 0x61, 0x6D, 0x65, 0x3B, 0xFC, 0x0A]) // Windows-1252 byte
        let csvData = RemoteInventorySourcePayload.csvData(rawBytes, network: 0, label: "win.csv")
        let encodedData = try #require(JSONSerialization.jsonObject(with: RemoteJSON.encoder().encode(csvData)) as? [String: Any])
        #expect(encodedData["text_b64"] as? String == rawBytes.base64EncodedString())
        #expect(encodedData["text"] == nil)
        #expect(csvData.isValid)

        let iserv = RemoteInventorySourcePayload.iserv(network: 2)
        #expect(iserv.isValid)
        let encodedIserv = try #require(JSONSerialization.jsonObject(with: RemoteJSON.encoder().encode(iserv)) as? [String: Any])
        #expect(encodedIserv["source"] as? String == "iserv")
        #expect(encodedIserv["text"] == nil)
        #expect(encodedIserv["text_b64"] == nil)

        let move = RemoteLeaseMoveRequest(network: 0, name: "pc", ip: "10.0.0.5", mac: "AA:BB:CC:DD:EE:FF")
        let encodedMove = try #require(JSONSerialization.jsonObject(with: RemoteJSON.encoder().encode(move)) as? [String: Any])
        #expect(encodedMove["network"] as? Int == 0)
        #expect(encodedMove["update_ip"] as? Bool == true)
        #expect(encodedMove["update_mac"] as? Bool == true)
        #expect(encodedMove["action"] == nil)
        #expect(encodedMove["original"] == nil)
    }

    @Test func mappingHelpersForLogsUpdatesAndActivity() throws {
        let logResponse = try RemoteJSON.decoder().decode(RemoteSyslogReadResponse.self, from: json(#"""
        {"ok":true,"rows":[{"cells":["2026-12-17T10:00:00Z","Warning","dhcpd","no free leases"]}],"total":123,"page":1,"count":100,"has_next":true,"page_count":2}
        """#))
        let entries = RemotePayloadMapper.logEntries(from: logResponse.rows ?? [])
        #expect(entries == [LogEntry(timestamp: "2026-12-17T10:00:00Z", severity: "Warning", process: "dhcpd", line: "no free leases")])
        #expect(logResponse.total == 123)
        #expect(logResponse.hasNext == true)

        let updates = try RemoteJSON.decoder().decode(RemoteUpdatesLoadResponse.self, from: json(#"""
        {"ok":true,"product":[{"label":"Version","value":"24.7"},{"label":"Betriebszeit","value":"3 Tage"},{"label":"Extra","value":"x"}],
         "changes":[{"cells":["t","php82","Aktualisiert","8.2.1","8.2.2"]},{"cells":["t","x","Unbekannt","",""]},{"cells":["t","y","Entfernt","",""]}],
         "config":[{"cells":["t","admin","changed configuration to /x"]}],"errors":["Version nicht lesbar: x"]}
        """#))
        let changes = RemotePayloadMapper.packageChanges(from: updates.changes ?? [])
        #expect(changes.map(\.kind) == [.upgraded, .removed])
        #expect(changes[0].from == "8.2.1")
        let config = RemotePayloadMapper.configChanges(from: updates.config ?? [])
        #expect(config.first?.user == "admin")
        let facts = (updates.product ?? []).compactMap(RemotePayloadMapper.productFact(from:))
        #expect(facts.map(\.kind) == [.version, .uptime])
        #expect(updates.errors == ["Version nicht lesbar: x"])

        let event = FirewallEvent(
            timestamp: "2026-12-17T10:00:00Z", action: "pass", direction: "in", interface: "lan",
            protocolName: "tcp", source: "10.6.1.5:52000", destination: "8.8.8.8:443",
            label: "LAN", count: "3", sequence: 1
        )
        let statics = [Lease(network: "Grünes Netz", ip: "10.6.1.5", mac: "AA:BB:CC:DD:EE:FF", hostname: "pc-1", kind: .staticReservation)]
        let dynamics = [Lease(network: "Grünes Netz", ip: "10.6.1.20", mac: "AA:BB:CC:DD:EE:01", hostname: "ipad", kind: .dynamic, isOnline: true, status: "active")]
        let request = RemoteActivityRequest.make(
            networks: ["Grünes Netz"],
            statics: statics,
            dynamics: dynamics,
            events: [event],
            dynamicInterfaceLabels: ["Grünes Netz": "LAN"]
        )
        let encoded = try #require(JSONSerialization.jsonObject(with: RemoteJSON.encoder().encode(request)) as? [String: Any])
        let events = try #require(encoded["events"] as? [[String: Any]])
        #expect(events.count == 1)
        #expect(events[0]["action"] as? String == "pass")
        #expect(events[0]["time"] as? String == "2026-12-17T10:00:00Z")
        #expect(events[0]["endpoints"] as? [String] == ["10.6.1.5", "8.8.8.8"])
        let snapshot = try #require(encoded["snapshot"] as? [String: Any])
        let managed = try #require(snapshot["managed"] as? [[[String: Any]]])
        #expect(managed.count == 1)
        #expect(managed[0][0]["name"] as? String == "pc-1")
        let dynamicList = try #require(encoded["dynamic"] as? [[String: Any]])
        #expect(dynamicList[0]["iface"] as? String == "LAN")
        #expect(dynamicList[0]["online"] as? Bool == true)

        let analysis = try RemoteJSON.decoder().decode(RemoteActivityAnalysisResponse.self, from: json(#"""
        {"ok":true,"inactive_static":12,"unknown_warning":"Warnung","segments":[{"label":"Statisch Grünes Netz","active":3,"known":10,"blocks":2,"avg_risk":12}],
         "devices":[{"ip":"10.6.1.5","name":"pc-1","segment_label":"Statisch Grünes Netz","mac":"AA:BB:CC:DD:EE:FF","confidence":"high","risk":0,"pass":4,"block":0,"last":"2026-12-17T14:00:00+01:00","destinations":[{"ip":"8.8.8.8","count":2}]}],
         "unknown":[{"ip":"10.6.1.99","pass":1,"block":7}]}
        """#))
        #expect(analysis.inactiveStatic == 12)
        #expect(analysis.devices?.first?.segmentLabel == "Statisch Grünes Netz")
        #expect(analysis.devices?.first?.destinations?.first?.count == 2)
        #expect(analysis.unknown?.first?.block == 7)
    }
}
