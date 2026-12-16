import Foundation

public enum ConnectionOriginError: Error, Equatable, LocalizedError, Sendable {
    case invalidAddress
    case httpsRequired
    case originOnly

    public var errorDescription: String? {
        switch self {
        case .invalidAddress:
            "Enter a valid appliance address, such as https://opnsense.example.org."
        case .httpsRequired:
            "The appliance address must use HTTPS."
        case .originOnly:
            "Enter only the appliance origin, without a path, query, or credentials."
        }
    }
}

public enum ConnectionOrigin {
    /// Mirrors the desktop client by applying port 81 when the address omits one.
    public static func normalize(_ address: String) throws -> URL {
        let value = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: value),
              let scheme = components.scheme?.lowercased(),
              let host = components.host, !host.isEmpty else {
            throw ConnectionOriginError.invalidAddress
        }
        guard scheme == "https" else {
            throw ConnectionOriginError.httpsRequired
        }
        guard components.user == nil,
              components.password == nil,
              components.path.isEmpty || components.path == "/",
              components.query == nil,
              components.fragment == nil else {
            throw ConnectionOriginError.originOnly
        }

        components.scheme = scheme
        components.path = ""
        if components.port == nil {
            components.port = 81
        }
        guard let url = components.url else {
            throw ConnectionOriginError.invalidAddress
        }
        return url
    }
}
