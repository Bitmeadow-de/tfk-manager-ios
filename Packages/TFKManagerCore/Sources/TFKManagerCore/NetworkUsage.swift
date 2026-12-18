import Foundation

/// Minimal dotted-quad IPv4 value, enough for address ranges without pulling in Networking.
public struct IPv4Address: Hashable, Comparable, Sendable, CustomStringConvertible {
    public let rawValue: UInt32

    public init?(_ text: String) {
        let parts = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var value: UInt32 = 0
        for part in parts {
            guard !part.isEmpty,
                  part.count <= 3,
                  part.allSatisfy(\.isNumber),
                  let octet = UInt32(part),
                  octet <= 255 else { return nil }
            value = value << 8 | octet
        }
        self.rawValue = value
    }

    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    public var description: String {
        let octets = [
            UInt8((rawValue >> 24) & 0xFF),
            UInt8((rawValue >> 16) & 0xFF),
            UInt8((rawValue >> 8) & 0xFF),
            UInt8(rawValue & 0xFF)
        ]
        return octets.map(String.init).joined(separator: ".")
    }

    public static func < (lhs: IPv4Address, rhs: IPv4Address) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// Inclusive DHCP range of one network, as configured in the app.
public struct AddressRange: Equatable, Sendable, CustomStringConvertible {
    public let start: IPv4Address
    public let end: IPv4Address

    public init?(start: String, end: String) {
        guard let start = IPv4Address(start.trimmingCharacters(in: .whitespacesAndNewlines)),
              let end = IPv4Address(end.trimmingCharacters(in: .whitespacesAndNewlines)),
              start <= end else { return nil }
        self.start = start
        self.end = end
    }

    public init(start: IPv4Address, end: IPv4Address) {
        self.start = start
        self.end = end
    }

    public var capacity: UInt64 {
        UInt64(end.rawValue - start.rawValue) + 1
    }

    public func contains(_ address: IPv4Address) -> Bool {
        start <= address && address <= end
    }

    public var description: String {
        "\(start) – \(end)"
    }
}

/// Address utilisation of one network. Mirrors the desktop client's `pool::usage`.
public struct NetworkUsage: Equatable, Sendable {
    public enum Level: Sendable {
        case normal
        case warning
        case danger

        public init(serverLevel: String?) {
            switch serverLevel?.lowercased() {
            case "danger": self = .danger
            case "warning": self = .warning
            default: self = .normal
            }
        }
    }

    public let capacity: UInt64
    public let used: UInt64
    public let statics: UInt64
    public let dynamic: UInt64
    /// Dynamic leases on an address reserved for a different MAC address.
    public let clashes: UInt64
    /// Server-provided level in remote mode; local pools derive it from `percent`.
    public let levelOverride: Level?

    public init(
        capacity: UInt64,
        used: UInt64,
        statics: UInt64,
        dynamic: UInt64,
        clashes: UInt64,
        levelOverride: Level? = nil
    ) {
        self.capacity = capacity
        self.used = used
        self.statics = statics
        self.dynamic = dynamic
        self.clashes = clashes
        self.levelOverride = levelOverride
    }

    public var percent: UInt64 {
        capacity == 0 ? 0 : used * 100 / capacity
    }

    public var free: UInt64 {
        capacity > used ? capacity - used : 0
    }

    public var level: Level {
        if let levelOverride { return levelOverride }
        return switch percent {
        case 95...: .danger
        case 85...: .warning
        default: .normal
        }
    }
}

public enum NetworkUsageCalculator {
    /// ISC binding states that do not hold an address.
    static func holdsAddress(_ status: String) -> Bool {
        !["free", "expired", "released", "reset", "backup"]
            .contains(status.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    public static func usage(range: AddressRange, statics: [Lease], dynamic: [Lease]) -> NetworkUsage {
        var reserved: [IPv4Address: String] = [:]
        for lease in statics {
            guard let address = IPv4Address(lease.ip), range.contains(address) else { continue }
            reserved[address] = lease.mac
        }

        var used = Set(reserved.keys)
        var dynamicCount: UInt64 = 0
        var clashes: UInt64 = 0
        for lease in dynamic where holdsAddress(lease.status) {
            guard let address = IPv4Address(lease.ip), range.contains(address) else { continue }
            dynamicCount += 1
            used.insert(address)
            if let reservedMAC = reserved[address],
               reservedMAC.caseInsensitiveCompare(lease.mac) != .orderedSame {
                clashes += 1
            }
        }

        return NetworkUsage(
            capacity: range.capacity,
            used: UInt64(used.count),
            statics: UInt64(reserved.count),
            dynamic: dynamicCount,
            clashes: clashes
        )
    }
}
