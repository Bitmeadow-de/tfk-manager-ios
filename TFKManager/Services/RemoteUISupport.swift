import AuthenticationServices
import Foundation
import TFKManagerCore
import UIKit

/// Fills `{}` placeholders in order, preserving both German and English canonical templates.
func L10nF(_ key: String, _ values: String...) -> String {
    var text = L10n.s(key)
    for value in values {
        if let range = text.range(of: "{}") {
            text.replaceSubrange(range, with: value)
        }
    }
    return text
}

struct MessageError: LocalizedError, Sendable {
    let message: String
    var errorDescription: String? { message }

    init(_ message: String) {
        self.message = message
    }
}

struct RemoteOperationError: LocalizedError, Sendable {
    let message: String
    let isStale: Bool
    let isUncertain: Bool

    var errorDescription: String? { message }

    init(message: String, isStale: Bool = false, isUncertain: Bool = false) {
        self.message = message
        self.isStale = isStale
        self.isUncertain = isUncertain
    }
}

final class RemoteSessionRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let original = task.originalRequest?.url, let next = request.url,
              RemoteOrigin.allowsRedirect(from: original, to: next) else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

/// No-cookie URLSession for the remote API. ATS and system TLS validation stay untouched.
final class URLSessionRemoteTransport: RemoteTransport, @unchecked Sendable {
    private let redirectDelegate: RemoteSessionRedirectDelegate
    private let session: URLSession

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldUsePipelining = false
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 120
        let redirect = RemoteSessionRedirectDelegate()
        redirectDelegate = redirect
        session = URLSession(configuration: configuration, delegate: redirect, delegateQueue: nil)
    }

    func send(_ request: RemoteHTTPRequest) async throws -> RemoteHTTPResponse {
        var urlRequest = URLRequest(
            url: request.url,
            cachePolicy: .reloadIgnoringLocalAndRemoteCacheData,
            timeoutInterval: request.timeout
        )
        urlRequest.httpMethod = request.method
        for (name, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: name)
        }
        urlRequest.httpBody = request.body
        let (data, response) = try await session.data(for: urlRequest)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        return RemoteHTTPResponse(status: http.statusCode, body: data)
    }
}

enum RemotePairingSheetError: Error, Equatable, Sendable {
    case cancelled
    case denied
    case startFailed
}

/// Presents IServ OAuth/SSO inside the system `ASWebAuthenticationSession` sheet (non-ephemeral so
/// the IServ session cookie is available). The app never asks for IServ credentials itself.
@MainActor
final class RemotePairingSheet: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?

    func pair(pairURL: URL, state: String, challenge: String, deviceName: String) async throws -> String {
        guard let url = RemotePairingRequest.url(
            pairURL: pairURL,
            state: state,
            challenge: challenge,
            deviceName: deviceName
        ) else {
            throw RemoteClientError.unexpectedResponse
        }
        return try await withCheckedThrowingContinuation { continuation in
            let sheet = ASWebAuthenticationSession(
                url: url,
                callbackURLScheme: RemotePairingCallback.callbackScheme
            ) { [weak self] callbackURL, error in
                Task { @MainActor in
                    let result: Result<String, Error>
                    if let error {
                        if let sheetError = error as? ASWebAuthenticationSessionError,
                           sheetError.code == .canceledLogin {
                            result = .failure(RemotePairingSheetError.cancelled)
                        } else if (error as NSError).domain == ASWebAuthenticationSessionErrorDomain,
                                  (error as NSError).code == ASWebAuthenticationSessionError.canceledLogin.rawValue {
                            result = .failure(RemotePairingSheetError.cancelled)
                        } else {
                            result = .failure(error)
                        }
                    } else if let callbackURL {
                        do {
                            switch try RemotePairingCallback.parse(callbackURL, expectedState: state) {
                            case .code(let code):
                                result = .success(code)
                            case .accessDenied:
                                result = .failure(RemotePairingSheetError.denied)
                            }
                        } catch {
                            result = .failure(error)
                        }
                    } else {
                        result = .failure(PairingCallbackError.missingCode)
                    }
                    self?.session = nil
                    continuation.resume(with: result)
                }
            }
            sheet.presentationContextProvider = self
            sheet.prefersEphemeralWebBrowserSession = false
            self.session = sheet
            if !sheet.start() {
                self.session = nil
                continuation.resume(throwing: RemotePairingSheetError.startFailed)
            }
        }
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first { $0.isKeyWindow } ?? ASPresentationAnchor()
    }
}

@MainActor
enum RemoteErrorText {
    static func canonical(forCode code: String?) -> String? {
        switch code {
        case "remote_disabled": L10n.s("Remote-Zugriff ist auf diesem IServ nicht aktiviert.")
        case "forbidden": L10n.s("Kein Zugriff auf TFK Manager. Das IServ-Konto ist nicht in einer zulässigen Gruppe oder Rolle.")
        case "access_check_failed": L10n.s("Die IServ-Berechtigung konnte nicht geprüft werden. Bitte später erneut versuchen.")
        case "token_expired": L10n.s("Die IServ-Anmeldung ist abgelaufen. Die Verbindung wird automatisch erneuert.")
        case "token_invalid": L10n.s("Die IServ-Anmeldung dieses Geräts ist nicht mehr gültig. Bitte das Gerät erneut koppeln.")
        case "refresh_invalid": L10n.s("Die IServ-Anmeldung ist abgelaufen. Bitte das Gerät erneut koppeln.")
        case "pairing_invalid": L10n.s("Der Kopplungscode ist ungültig oder abgelaufen. Bitte die Kopplung erneut starten.")
        case "pairing_expired": L10n.s("Der Kopplungscode ist abgelaufen. Bitte das Gerät erneut koppeln.")
        case "pkce_failed": L10n.s("Die Sicherheitsprüfung (PKCE) ist fehlgeschlagen. Bitte das Gerät erneut koppeln.")
        case "invalid_request": L10n.s("Ungültige Anfrage an die Remote-API.")
        case "payload_too_large": L10n.s("Die Anfrage ist zu groß für die Remote-API.")
        case "not_found": L10n.s("Die Remote-API des IServ wurde nicht gefunden. IServ-Adresse und Paketversion prüfen.")
        case "method_not_allowed": L10n.s("Die Remote-API des IServ hat die Anfrage-Methode abgelehnt.")
        case "internal_error": L10n.s("Die Remote-API des IServ hat einen internen Fehler gemeldet.")
        default: nil
        }
    }

    static func pairingText(forCode code: String?, message: String?) -> String {
        if let code, let text = canonical(forCode: code) { return text }
        if let message, !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return message }
        return L10n.s("Kopplung fehlgeschlagen. Bitte erneut versuchen.")
    }

    static func message(for error: Error) -> String {
        if error is CancellationError { return L10n.s("Abgebrochen.") }
        if let error = error as? RemoteOperationError { return error.message }
        if let error = error as? MessageError { return error.message }
        if let error = error as? RemotePairingSheetError {
            switch error {
            case .cancelled: return L10n.s("Kopplung abgebrochen.")
            case .denied: return L10n.s("Die Kopplung wurde auf dem IServ abgebrochen.")
            case .startFailed: return L10n.s("Kopplung fehlgeschlagen. Bitte erneut versuchen.")
            }
        }
        if let error = error as? PairingCallbackError {
            switch error {
            case .wrongScheme, .wrongHost: return L10n.s("Die Kopplungsantwort konnte nicht geprüft werden. Bitte die Kopplung erneut starten.")
            case .stateMismatch: return L10n.s("Die Kopplungsantwort konnte nicht geprüft werden. Bitte die Kopplung erneut starten.")
            case .missingCode: return L10n.s("Die Kopplungsseite hat keinen Code zurückgegeben. Bitte die Kopplung erneut starten.")
            case .rejected(let value): return L10nF("Die Kopplung wurde abgelehnt ({}). Bitte die Kopplung erneut starten.", value)
            }
        }
        if let error = error as? RemoteAddressError {
            switch error {
            case .invalidAddress: return L10n.s("Ungültige IServ-Adresse.")
            case .httpsRequired: return L10n.s("Die IServ-Adresse muss HTTPS verwenden.")
            }
        }
        if let error = error as? RemoteProbeError {
            switch error {
            case .invalidAddress: return L10n.s("Ungültige IServ-Adresse.")
            case .httpsRequired: return L10n.s("Die IServ-Adresse muss HTTPS verwenden.")
            case .packageNotFound: return L10n.s("TFK Manager wurde unter dieser Adresse nicht gefunden. IServ-Adresse prüfen.")
            case .wrongProduct: return L10n.s("Unter dieser Adresse läuft kein TFK-Manager-Paket für IServ.")
            case .unexpectedResponse: return L10n.s("Unerwartete IServ-Antwort. IServ-Adresse prüfen.")
            case .network(let timeout):
                return timeout
                    ? L10n.s("Zeitüberschreitung bei der IServ-Anfrage.")
                    : L10n.s("IServ ist nicht erreichbar. Netzwerk und IServ-Adresse prüfen.")
            }
        }
        if let error = error as? RemoteClientError {
            switch error {
            case .notPaired:
                return L10n.s("Dieses Gerät mit IServ koppeln, um TFK Manager aus der Ferne zu nutzen.")
            case .tokenExpired:
                return L10n.s("Die IServ-Anmeldung ist abgelaufen. Die Verbindung wird automatisch erneuert.")
            case .tokenInvalid:
                return L10n.s("Die IServ-Anmeldung dieses Geräts ist nicht mehr gültig. Bitte das Gerät erneut koppeln.")
            case .refreshInvalid, .refreshFailed:
                return L10n.s("Die IServ-Anmeldung ist abgelaufen. Bitte das Gerät erneut koppeln.")
            case .forbidden:
                return L10n.s("Kein Zugriff auf TFK Manager. Das IServ-Konto ist nicht in einer zulässigen Gruppe oder Rolle.")
            case .remoteDisabled:
                return L10n.s("Remote-Zugriff ist auf diesem IServ nicht aktiviert.")
            case .accessCheckFailed:
                return L10n.s("Die IServ-Berechtigung konnte nicht geprüft werden. Bitte später erneut versuchen.")
            case .invalidRequest(let message):
                return canonical(forCode: "invalid_request") ?? message ?? L10n.s("Ungültige Anfrage an die Remote-API.")
            case .notFound:
                return canonical(forCode: "not_found") ?? L10n.s("Die Remote-API des IServ wurde nicht gefunden. IServ-Adresse und Paketversion prüfen.")
            case .methodNotAllowed:
                return canonical(forCode: "method_not_allowed") ?? L10n.s("Die Remote-API des IServ hat die Anfrage-Methode abgelehnt.")
            case .payloadTooLarge:
                return canonical(forCode: "payload_too_large") ?? L10n.s("Die Anfrage ist zu groß für die Remote-API.")
            case .serverError:
                return L10n.s("Die Remote-API des IServ hat einen internen Fehler gemeldet.")
            case .httpError(_, let code, _):
                return code.flatMap(canonical(forCode:)) ?? L10n.s("Unerwartete IServ-Antwort. IServ-Adresse prüfen.")
            case .network(let timeout):
                return timeout
                    ? L10n.s("Zeitüberschreitung bei der IServ-Anfrage.")
                    : L10n.s("IServ ist nicht erreichbar. Netzwerk und IServ-Adresse prüfen.")
            case .writeTransportUncertain(let timeout):
                let base = timeout
                    ? L10n.s("Zeitüberschreitung bei der IServ-Anfrage.")
                    : L10n.s("IServ ist nicht erreichbar. Netzwerk und IServ-Adresse prüfen.")
                return base + " " + L10n.s("Das Ergebnis des Schreibvorgangs ist unklar. Nicht automatisch wiederholen; zuerst den Bestand aktualisieren und prüfen.")
            case .unexpectedResponse:
                return L10n.s("Unerwartete IServ-Antwort. IServ-Adresse prüfen.")
            case .tokenStoreFailure:
                return L10n.s("Der Zugriff auf den Schlüsselbund ist fehlgeschlagen.")
            case .pairing(let code, let message):
                return pairingText(forCode: code, message: message)
            case .operationFailed(let message):
                return message ?? L10n.s("Unerwartete IServ-Antwort. IServ-Adresse prüfen.")
            }
        }
        return AppModel.message(for: error)
    }

    /// Maps an HTTP 200 `{ok:false,...}` operation failure. Server error text (German wire text)
    /// is shown when there is no canonical flag-specific copy; special flags use canonical labels.
    static func operationFailure(_ flags: RemoteResponseFlags) -> String {
        if flags.isNoActiveBatch { return L10n.s("Kein Stapel aktiv.") }
        let trimmed = flags.error?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed == "Kein Stapel vorbereitet." { return L10n.s("Kein Stapel vorbereitet.") }
        if trimmed == "Keine Änderungen ausgewählt." { return L10n.s("Keine Änderungen ausgewählt.") }
        if flags.uncertain { return L10n.s("Das Ergebnis des Schreibvorgangs ist unklar. Nicht automatisch wiederholen; zuerst den Bestand aktualisieren und prüfen.") }
        if flags.stale { return L10n.s("Die Live-Leases haben sich geändert. Der vorbereitete Stapel wurde verworfen. Bitte den Stapel erneut vorbereiten.") }
        if !trimmed.isEmpty { return trimmed }
        return L10n.s("Unerwartete IServ-Antwort. IServ-Adresse prüfen.")
    }
}
