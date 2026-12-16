import Foundation

/// One package change from the `pkg` log: time, package, change, from, to.
public struct PackageChange: Identifiable, Hashable, Sendable {
    public enum Kind: String, Sendable {
        case upgraded
        case downgraded
        case installed
        case removed
    }

    public let time: String
    public let package: String
    public let kind: Kind
    public let from: String
    public let to: String

    public var id: String { "\(time)|\(package)|\(kind.rawValue)|\(from)|\(to)" }

    public init(time: String, package: String, kind: Kind, from: String, to: String) {
        self.time = time
        self.package = package
        self.kind = kind
        self.from = from
        self.to = to
    }
}

/// One configuration change from the audit log: time, user, description.
public struct ConfigChange: Identifiable, Hashable, Sendable {
    public let time: String
    public let user: String
    public let detail: String

    public var id: String { "\(time)|\(user)|\(detail)" }

    public init(time: String, user: String, detail: String) {
        self.time = time
        self.user = user
        self.detail = detail
    }
}

/// A product fact from systemInformation/systemTime.
public struct ProductFact: Identifiable, Hashable, Sendable {
    public enum Kind: String, Sendable {
        case version
        case uptime
        case lastConfigChange
    }

    public let kind: Kind
    public let value: String

    public var id: String { "\(kind.rawValue)|\(value)" }

    public init(kind: Kind, value: String) {
        self.kind = kind
        self.value = value
    }
}

public enum UpdatesParserError: Error, Equatable, Sendable {
    case invalidJSON
}

/// Mirrors the desktop client's Updates page parsing.
public enum UpdatesParser {
    /// `pkg` writes `name upgraded: a -> b`, `name-ver installed`, `name-ver deinstalled`.
    public static func packageChange(time: String, message: String) -> PackageChange? {
        if let marker = message.range(of: " upgraded: ") {
            let package = String(message[..<marker.lowerBound])
            let rest = String(message[marker.upperBound...])
            guard let arrow = rest.range(of: " -> ") else { return nil }
            return PackageChange(
                time: time, package: package, kind: .upgraded,
                from: String(rest[..<arrow.lowerBound]), to: String(rest[arrow.upperBound...])
            )
        }
        if let marker = message.range(of: " downgraded: ") {
            let package = String(message[..<marker.lowerBound])
            let rest = String(message[marker.upperBound...])
            guard let arrow = rest.range(of: " -> ") else { return nil }
            return PackageChange(
                time: time, package: package, kind: .downgraded,
                from: String(rest[..<arrow.lowerBound]), to: String(rest[arrow.upperBound...])
            )
        }
        if let package = removingSuffix(" deinstalled", from: message) {
            return PackageChange(time: time, package: package, kind: .removed, from: "", to: "")
        }
        if let package = removingSuffix(" installed", from: message) {
            return PackageChange(time: time, package: package, kind: .installed, from: "", to: "")
        }
        return nil
    }

    private static func removingSuffix(_ suffix: String, from value: String) -> String? {
        guard value.hasSuffix(suffix) else { return nil }
        return String(value.dropLast(suffix.count))
    }

    /// Merges the search replies, newest first, without duplicates ("installed" also finds "deinstalled").
    public static func packageChanges(batches: [[LogEntry]]) -> [PackageChange] {
        var result: [PackageChange] = []
        for batch in batches {
            for entry in batch {
                guard let change = packageChange(time: entry.timestamp, message: entry.line) else { continue }
                if !result.contains(change) { result.append(change) }
            }
        }
        return result.sorted { $0.time > $1.time }
    }

    /// Audit lines read `user U changed configuration to /conf/backup/F in SCRIPT DESCRIPTION`.
    public static func configChange(time: String, line: String) -> ConfigChange? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("user ") else { return nil }
        let rest = String(trimmed.dropFirst("user ".count))
        guard let marker = rest.range(of: " changed configuration to ") else { return nil }
        let user = String(rest[..<marker.lowerBound])
        let after = String(rest[marker.upperBound...])
        var what = ""
        if let inMarker = after.range(of: " in ") {
            what = String(after[inMarker.upperBound...])
        }
        // The script path is repeated at the start of API descriptions; keep it once.
        if let space = what.firstIndex(of: " ") {
            let script = String(what[..<space])
            let description = String(what[what.index(after: space)...])
            if description.hasPrefix(script) {
                what = description
            }
        }
        return ConfigChange(time: time, user: user, detail: what.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    public static func configChanges(entries: [LogEntry]) -> [ConfigChange] {
        entries.compactMap { configChange(time: $0.timestamp, line: $0.line) }
    }

    /// Version lines from systemInformation plus uptime and last change from systemTime.
    public static func productFacts(infoData: Data, timeData: Data) throws -> [ProductFact] {
        guard let info = try? JSONSerialization.jsonObject(with: infoData) as? [String: Any],
              let time = try? JSONSerialization.jsonObject(with: timeData) as? [String: Any] else {
            throw UpdatesParserError.invalidJSON
        }
        var facts: [ProductFact] = []
        if let versions = info["versions"] as? [Any] {
            for item in versions {
                if let version = item as? String {
                    facts.append(ProductFact(kind: .version, value: version))
                }
            }
        }
        if let uptime = time["uptime"] as? String {
            facts.append(ProductFact(kind: .uptime, value: uptime))
        }
        if let config = time["config"] as? String {
            facts.append(ProductFact(kind: .lastConfigChange, value: config))
        }
        return facts
    }
}
