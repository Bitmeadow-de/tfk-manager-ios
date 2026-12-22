import Foundation

/// One entry of `/api/core/service/search`, as shown on the desktop client's services page.
public struct ApplianceService: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let description: String
    public let running: Bool
    public let locked: Bool
    public let canStop: Bool

    public init(id: String, name: String, description: String, running: Bool, locked: Bool, canStop: Bool? = nil) {
        self.id = id
        self.name = name
        self.description = description
        self.running = running
        self.locked = locked
        self.canStop = canStop ?? (!locked && !Self.noStop.contains(name))
    }

    /// Core services that may be restarted but never stopped from the app.
    public static let noStop: Set<String> = [
        "dhcpd", "dnsmasq", "unbound", "openvpn", "openssh", "dpinger"
    ]
}

public enum ServiceAction: String, CaseIterable, Sendable {
    case start
    case restart
    case stop

    public var isAvailable: (ApplianceService) -> Bool {
        switch self {
        case .start: { !$0.running }
        case .restart: { $0.running }
        case .stop: { $0.running && $0.canStop }
        }
    }
}

public enum ServiceParserError: Error, Equatable {
    case missingServiceList
}

public enum ServiceParser {
    /// Service IDs go into a URL path: plain segments such as `dpinger/WAN`, never `..`.
    public static func isValidID(_ id: String) -> Bool {
        id.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { segment in
            !segment.isEmpty && segment != "." && segment != ".." && segment.allSatisfy { character in
                character.isASCII && (character.isLetter || character.isNumber
                    || "_.-".contains(character))
            }
        }
    }

    public static func parse(_ data: Data) throws -> [ApplianceService] {
        guard let json = try? JSONSerialization.jsonObject(with: data),
              let root = json as? [String: Any],
              let rows = root["rows"] as? [Any] else {
            throw ServiceParserError.missingServiceList
        }
        return rows.compactMap { row in
            guard let object = row as? [String: Any],
                  let id = object["id"] as? String, !id.isEmpty else { return nil }
            return ApplianceService(
                id: id,
                name: object["name"] as? String ?? "",
                description: object["description"] as? String ?? "",
                running: flag(object["running"]),
                locked: flag(object["locked"])
            )
        }
    }

    private static func flag(_ value: Any?) -> Bool {
        if let bool = value as? Bool { return bool }
        if let number = value as? NSNumber { return number.doubleValue != 0 }
        if let string = value as? String {
            return string == "1" || string.caseInsensitiveCompare("true") == .orderedSame
        }
        return false
    }
}
