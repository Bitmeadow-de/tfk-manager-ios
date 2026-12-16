import Foundation
import TFKManagerCore

struct ApplianceLeases: Sendable {
    let staticReservations: [Lease]
    let dynamicLeases: [Lease]

    var all: [Lease] { staticReservations + dynamicLeases }
}

enum ApplianceAPIError: LocalizedError {
    case invalidResponse
    case httpStatus(Int)
    case loginRejected
    case missingOrigin
    case certificateNeedsApproval(String)

    var errorDescription: String? {
        switch self {
        case .invalidResponse:
            "The appliance returned an unexpected response."
        case .httpStatus(let status):
            "The appliance returned HTTP \(status). Check the account permissions and connection."
        case .loginRejected:
            "Sign-in was declined. Check the username and password."
        case .missingOrigin:
            "The appliance returned an invalid redirect."
        case .certificateNeedsApproval(let fingerprint):
            "Certificate fingerprint:\n\(fingerprint)"
        }
    }
}

final class ApplianceAPI: @unchecked Sendable {
    let origin: URL
    private let session: URLSession
    private let delegate: TLSChallengeDelegate
    private let csrfToken: String?

    private init(origin: URL, session: URLSession, delegate: TLSChallengeDelegate, csrfToken: String?) {
        self.origin = origin
        self.session = session
        self.delegate = delegate
        self.csrfToken = csrfToken
    }

    static func signIn(
        address: String,
        username: String,
        password: String,
        approvedFingerprint: String?
    ) async throws -> ApplianceAPI {
        let origin = try ConnectionOrigin.normalize(address)
        let delegate = TLSChallengeDelegate(origin: origin, approvedFingerprint: approvedFingerprint)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = HTTPCookieStorage()
        configuration.httpShouldSetCookies = true
        configuration.httpCookieAcceptPolicy = .always
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 60
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        let client = ApplianceAPI(origin: origin, session: session, delegate: delegate, csrfToken: nil)

        do {
            let loginHTML = try await client.page(at: origin)
            let dashboardURL = client.url("ui/core/dashboard")
            let form = Self.hiddenFields(in: loginHTML).merging([
                "usernamefld": username,
                "passwordfld": password,
                "login": "1"
            ]) { _, new in new }
            var request = URLRequest(url: origin)
            request.httpMethod = "POST"
            request.setValue(origin.absoluteString, forHTTPHeaderField: "Origin")
            request.setValue(origin.absoluteString, forHTTPHeaderField: "Referer")
            request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
            request.httpBody = Self.formEncoded(form)
            _ = try await client.page(for: request)

            let dashboard = try await client.page(at: dashboardURL)
            let lowercased = dashboard.lowercased()
            guard !lowercased.contains("name=\"usernamefld\"")
                    && !lowercased.contains("name='usernamefld'")
                    && !lowercased.contains("id=\"usernamefld\"") else {
                throw ApplianceAPIError.loginRejected
            }
            let csrf = Self.csrfToken(in: dashboard) ?? Self.csrfToken(in: loginHTML)
            return ApplianceAPI(origin: origin, session: session, delegate: delegate, csrfToken: csrf)
        } catch {
            if let fingerprint = delegate.unapprovedFingerprint {
                throw ApplianceAPIError.certificateNeedsApproval(fingerprint)
            }
            throw error
        }
    }

    func loadLeases() async throws -> ApplianceLeases {
        async let staticData = get("api/tfk/dhcp/static_leases")
        async let dynamicData = get("api/tfk/dhcp/dynamic_leases")
        let (staticBytes, dynamicBytes) = try await (staticData, dynamicData)
        return ApplianceLeases(
            staticReservations: try LeaseParser.parseStatic(staticBytes),
            dynamicLeases: try LeaseParser.parseDynamic(dynamicBytes)
        )
    }

    private func get(_ path: String) async throws -> Data {
        var request = URLRequest(url: url(path))
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        request.setValue(origin.absoluteString, forHTTPHeaderField: "Origin")
        request.setValue(url("ui/core/dashboard").absoluteString, forHTTPHeaderField: "Referer")
        if let csrfToken {
            request.setValue(csrfToken, forHTTPHeaderField: "X-CSRFToken")
        }
        return try await data(for: request)
    }

    private func page(at url: URL) async throws -> String {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        return try await page(for: request)
    }

    private func page(for request: URLRequest) async throws -> String {
        let data = try await data(for: request)
        guard let html = String(data: data, encoding: .utf8) else {
            throw ApplianceAPIError.invalidResponse
        }
        return html
    }

    private func data(for request: URLRequest) async throws -> Data {
        do {
            let (data, response) = try await session.data(for: request)
            guard let response = response as? HTTPURLResponse else {
                throw ApplianceAPIError.invalidResponse
            }
            guard (200..<300).contains(response.statusCode) else {
                throw ApplianceAPIError.httpStatus(response.statusCode)
            }
            return data
        } catch {
            if let fingerprint = delegate.unapprovedFingerprint {
                throw ApplianceAPIError.certificateNeedsApproval(fingerprint)
            }
            throw error
        }
    }

    private func url(_ path: String) -> URL {
        URL(string: path, relativeTo: origin.appendingPathComponent("/"))!.absoluteURL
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

    private static func csrfToken(in html: String) -> String? {
        let scriptPattern = #"(?i)X-CSRFToken"\s*,\s*"([^"]+)""#
        if let regex = try? NSRegularExpression(pattern: scriptPattern),
           let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..<html.endIndex, in: html)),
           let range = Range(match.range(at: 1), in: html) {
            return String(html[range])
        }
        return hiddenFields(in: html).first(where: { $0.key.lowercased().contains("csrf") })?.value
            ?? hiddenFields(in: html).values.first
    }

    private static func formEncoded(_ fields: [String: String]) -> Data {
        var components = URLComponents()
        components.queryItems = fields.sorted(by: { $0.key < $1.key }).map {
            URLQueryItem(name: $0.key, value: $0.value)
        }
        return Data((components.percentEncodedQuery ?? "").utf8)
    }

    private static func decodeHTMLEntities(_ value: String) -> String {
        value.replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
    }
}
