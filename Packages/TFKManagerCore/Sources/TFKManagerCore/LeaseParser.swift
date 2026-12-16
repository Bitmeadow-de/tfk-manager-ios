import Foundation

public enum LeaseParserError: Error, Equatable, LocalizedError, Sendable {
    case invalidJSON
    case missingStaticNetwork(String)
    case invalidStaticLease
    case missingDynamicRows

    public var errorDescription: String? {
        switch self {
        case .invalidJSON:
            "The appliance returned invalid lease data."
        case .missingStaticNetwork(let name):
            "The static lease response is missing \(name)."
        case .invalidStaticLease:
            "The static lease response contains an incomplete or invalid IPv4 reservation."
        case .missingDynamicRows:
            "The dynamic lease response does not contain a rows array."
        }
    }
}

public enum LeaseParser {
    private static let networkBuckets: [(label: String, aliases: [String], required: Bool)] = [
        ("Grünes Netz", ["lan", "Gruen"], true),
        ("BYOD", ["opt4", "WLANBYOD"], true),
        ("Peripherie", ["opt10", "Peripherie"], false)
    ]

    public static func parseStatic(_ data: Data) throws -> [Lease] {
        let json: Any
        do {
            json = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw LeaseParserError.invalidJSON
        }
        guard let rootObject = json as? [String: Any] else {
            throw LeaseParserError.invalidJSON
        }
        let root = (value(in: rootObject, keys: ["rows"]) as? [String: Any]) ?? rootObject
        var result: [Lease] = []
        var seen = Set<String>()

        for network in networkBuckets {
            var found = false
            for alias in network.aliases {
                guard let bucket = value(in: root, keys: [alias]) else { continue }
                found = true
                let collection: Any
                if let object = bucket as? [String: Any], let leases = value(in: object, keys: ["leases"]) {
                    collection = leases
                } else {
                    collection = bucket
                }
                try collectStatic(collection, network: network.label, into: &result, seen: &seen)
            }
            if network.required && !found {
                throw LeaseParserError.missingStaticNetwork(network.label)
            }
        }
        return result
    }

    /// Snapshot used for conversion reviews: managed networks plus every other interface, so a
    /// draft cannot silently duplicate a MAC or IP elsewhere on the appliance.
    public static func parseReservationSnapshot(_ data: Data) throws -> ReservationSnapshot {
        let json: Any
        do {
            json = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw LeaseParserError.invalidJSON
        }
        guard let rootObject = json as? [String: Any] else {
            throw LeaseParserError.invalidJSON
        }
        let root = (value(in: rootObject, keys: ["rows"]) as? [String: Any]) ?? rootObject

        var managed: [String: [Lease]] = [:]
        var other: [Lease] = []
        for (key, bucket) in root {
            guard bucket is [String: Any] || bucket is [Any] else { continue }
            let collection: Any
            if let object = bucket as? [String: Any], let leases = value(in: object, keys: ["leases"]) {
                collection = leases
            } else {
                collection = bucket
            }
            let label = networkBuckets.first { $0.aliases.contains { $0.caseInsensitiveCompare(key) == .orderedSame } }?.label
            let network = label ?? key
            var collected: [Lease] = []
            var seen = Set<String>()
            try collectStatic(collection, network: network, into: &collected, seen: &seen)
            if let label {
                managed[label, default: []].append(contentsOf: collected)
            } else {
                other.append(contentsOf: collected)
            }
        }
        for network in networkBuckets where network.required && managed[network.label] == nil {
            throw LeaseParserError.missingStaticNetwork(network.label)
        }
        return ReservationSnapshot(managed: managed, other: other)
    }

    public static func parseDynamic(_ data: Data) throws -> [Lease] {        let json: Any
        do {
            json = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw LeaseParserError.invalidJSON
        }
        guard let root = json as? [String: Any],
              let rows = value(in: root, keys: ["rows"]) as? [Any] else {
            throw LeaseParserError.missingDynamicRows
        }

        var result: [Lease] = []
        var seen = Set<String>()
        for row in rows {
            guard let object = row as? [String: Any] else { continue }
            let iface = string(in: object, keys: ["iface"])
            let ip = string(in: object, keys: ["ip"])
            let mac = string(in: object, keys: ["mac"]).uppercased()
            guard !iface.isEmpty, !ip.isEmpty, !mac.isEmpty else { continue }
            let key = "\(iface.lowercased())|\(ip)|\(mac)"
            guard seen.insert(key).inserted else { continue }
            result.append(Lease(
                network: LeaseNetwork.label(for: iface),
                ip: ip,
                mac: mac,
                hostname: string(in: object, keys: ["hostname"]),
                kind: .dynamic,
                isOnline: onlineValue(value(in: object, keys: ["online"])),
                status: string(in: object, keys: ["status"])
            ))
        }
        return result
    }

    private static func collectStatic(
        _ node: Any,
        network: String,
        into result: inout [Lease],
        seen: inout Set<String>
    ) throws {
        if let array = node as? [Any] {
            for item in array {
                try collectStatic(item, network: network, into: &result, seen: &seen)
            }
            return
        }
        guard let object = node as? [String: Any] else { return }
        let ip = string(in: object, keys: ["ip", "ipv4", "address"])
        let mac = string(in: object, keys: ["mac"]).uppercased()
        if !ip.isEmpty || !mac.isEmpty {
            guard !ip.isEmpty, !mac.isEmpty, isIPv4(ip) else {
                throw LeaseParserError.invalidStaticLease
            }
            let key = "\(network)|\(ip)|\(mac)"
            if seen.insert(key).inserted {
                result.append(Lease(
                    network: network,
                    ip: ip,
                    mac: mac,
                    hostname: string(in: object, keys: ["hostname", "name"]),
                    kind: .staticReservation
                ))
            }
            return
        }
        if let leases = value(in: object, keys: ["leases"]) {
            try collectStatic(leases, network: network, into: &result, seen: &seen)
            return
        }
        for child in object.values {
            if child is [String: Any] || child is [Any] {
                try collectStatic(child, network: network, into: &result, seen: &seen)
            }
        }
    }

    private static func value(in object: [String: Any], keys: [String]) -> Any? {
        for key in keys {
            if let match = object.first(where: { $0.key.caseInsensitiveCompare(key) == .orderedSame }) {
                return match.value
            }
        }
        return nil
    }

    private static func string(in object: [String: Any], keys: [String]) -> String {
        guard let raw = value(in: object, keys: keys) as? String else { return "" }
        return raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func onlineValue(_ value: Any?) -> Bool {
        if let bool = value as? Bool { return bool }
        if let number = value as? NSNumber { return number.intValue != 0 }
        if let string = value as? String {
            return ["1", "true", "yes", "y", "on"].contains(string.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        }
        return false
    }

    private static func isIPv4(_ address: String) -> Bool {
        let pieces = address.split(separator: ".", omittingEmptySubsequences: false)
        guard pieces.count == 4 else { return false }
        return pieces.allSatisfy { piece in
            guard !piece.isEmpty, piece.allSatisfy(\.isNumber), let value = UInt16(piece) else { return false }
            return value <= 255
        }
    }
}
