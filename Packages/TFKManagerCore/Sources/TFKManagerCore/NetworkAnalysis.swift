import Foundation

public enum IdentityConfidence: String, Sendable {
    case high
    case medium
    case low
}

/// Per-device view of lease identity plus observed firewall activity, mirroring the desktop
/// client's network analysis.
public struct DeviceRisk: Identifiable, Sendable {
    public let ip: IPv4Address
    public let name: String
    public let mac: String
    public let segment: Int
    public let corroborated: Bool
    public let passed: Int
    public let blocked: Int
    public let lastSeen: String
    public let blockedDestinations: [String: Int]

    public var id: UInt32 { ip.rawValue }

    public var confidence: IdentityConfidence {
        if corroborated { return .high }
        if name.isEmpty && mac.isEmpty { return .low }
        return .medium
    }

    public var risk: Int {
        var score = blocked * 6
        if blocked > 0 && confidence == .low { score += 2 }
        return min(score, 100)
    }

    public var isActive: Bool { blocked + passed > 0 }
}

public struct UnknownAddress: Identifiable, Sendable {
    public let ip: IPv4Address
    public let passed: Int
    public let blocked: Int

    public var id: UInt32 { ip.rawValue }

    public var total: Int { blocked + passed }
}

public struct SegmentHealth: Identifiable, Sendable {
    public let segment: Int
    public let isStatic: Bool
    public let network: String
    public let known: Int
    public let active: Int
    public let blocks: Int
    public let averageRisk: Int

    public var id: Int { segment }

    public var title: String {
        (isStatic ? "Static " : "Dynamic ") + network
    }
}

public struct NetworkAnalysisReport: Sendable {
    public let activeDevices: [DeviceRisk]
    public let unknownAddresses: [UnknownAddress]
    public let inactiveStaticCount: Int
    public let segments: [SegmentHealth]
    public let observedEvents: Int
}

public enum NetworkAnalysis {
    /// Static segments come first, one per network, followed by the dynamic ones.
    static func segmentTitle(segment: Int, networks: [LeaseNetwork]) -> String {
        let kind = segment < networks.count ? "Static" : "Dynamic"
        let network = networks[segment % networks.count].rawValue
        return "\(kind) \(network)"
    }

    private struct MutableDevice {
        var name: String
        var mac: String
        var segment: Int
        var corroborated: Bool
        var passed = 0
        var blocked = 0
        var lastSeen = ""
        var blockedDestinations: [String: Int] = [:]
    }

    public static func analyze(
        statics: [Lease],
        dynamics: [Lease],
        events: [FirewallEvent],
        networks: [LeaseNetwork] = LeaseNetwork.allCases
    ) -> NetworkAnalysisReport {
        let networkIndex = Dictionary(uniqueKeysWithValues: networks.enumerated().map { ($0.element.rawValue, $0.offset) })
        var devices: [IPv4Address: MutableDevice] = [:]

        for lease in statics {
            guard let ip = IPv4Address(lease.ip) else { continue }
            let segment = networkIndex[lease.network] ?? 0
            devices[ip] = MutableDevice(
                name: lease.hostname,
                mac: lease.mac,
                segment: segment,
                corroborated: false
            )
        }

        for lease in dynamics {
            guard let ip = IPv4Address(lease.ip) else { continue }
            let dynamicSegment = networks.count + (networkIndex[lease.network] ?? 0)
            if devices[ip] == nil {
                devices[ip] = MutableDevice(name: "", mac: "", segment: dynamicSegment, corroborated: false)
            }
            guard var device = devices[ip] else { continue }
            if device.segment < networks.count {
                let macMatches = !device.mac.isEmpty
                    && device.mac.caseInsensitiveCompare(lease.mac) == .orderedSame
                let nameMatches = !device.name.isEmpty
                    && device.name.caseInsensitiveCompare(lease.hostname) == .orderedSame
                device.corroborated = device.corroborated || macMatches || nameMatches
            }
            if device.mac.isEmpty { device.mac = lease.mac }
            if device.name.isEmpty { device.name = lease.hostname }
            devices[ip] = device
        }

        var unknown: [IPv4Address: (passed: Int, blocked: Int)] = [:]
        for event in events {
            let endpoints = [event.sourceAddress, event.destinationAddress]
            for (index, endpoint) in endpoints.enumerated() {
                if index == 1 && endpoint == endpoints[0] { continue }
                guard let ip = IPv4Address(endpoint) else { continue }
                let isKnown = devices[ip] != nil
                let lastOctet = ip.rawValue & 0xFF
                let isUnknownCandidate = !isKnown && ip.isPrivate && lastOctet != 1 && lastOctet != 255
                if !isKnown && !isUnknownCandidate { continue }

                let action = event.action.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                switch action {
                case "pass":
                    if isKnown {
                        devices[ip]?.passed += 1
                    } else {
                        unknown[ip, default: (0, 0)].passed += 1
                    }
                case "drop", "block":
                    if isKnown {
                        devices[ip]?.blocked += 1
                        if index == 0 && !endpoints[1].isEmpty {
                            devices[ip]?.blockedDestinations[endpoints[1], default: 0] += 1
                        }
                    } else {
                        unknown[ip, default: (0, 0)].blocked += 1
                    }
                default:
                    continue
                }
                if isKnown, event.timestamp > (devices[ip]?.lastSeen ?? "") {
                    devices[ip]?.lastSeen = event.timestamp
                }
            }
        }

        let allDevices: [DeviceRisk] = devices.map { ip, device in
            DeviceRisk(
                ip: ip,
                name: device.name,
                mac: device.mac,
                segment: device.segment,
                corroborated: device.corroborated,
                passed: device.passed,
                blocked: device.blocked,
                lastSeen: device.lastSeen,
                blockedDestinations: device.blockedDestinations
            )
        }

        let active = allDevices
            .filter(\.isActive)
            .sorted { lhs, rhs in
                let left = lhs.risk * 10 + lhs.blocked * 3 + lhs.passed
                let right = rhs.risk * 10 + rhs.blocked * 3 + rhs.passed
                if left != right { return left > right }
                return lhs.ip < rhs.ip
            }

        let unknownAddresses = unknown
            .map { UnknownAddress(ip: $0.key, passed: $0.value.passed, blocked: $0.value.blocked) }
            .sorted { lhs, rhs in
                if lhs.total != rhs.total { return lhs.total > rhs.total }
                return lhs.ip < rhs.ip
            }

        let inactiveStaticCount = allDevices.filter { $0.segment < networks.count && !$0.isActive }.count

        let segments: [SegmentHealth] = (0..<(2 * networks.count)).map { segment in
            let known = allDevices.filter { $0.segment == segment }.count
            let rows = active.filter { $0.segment == segment }
            let blocks = rows.reduce(0) { $0 + $1.blocked }
            let riskSum = rows.reduce(0) { $0 + $1.risk }
            let average = Int((Double(riskSum) / Double(max(rows.count, 1))).rounded())
            return SegmentHealth(
                segment: segment,
                isStatic: segment < networks.count,
                network: networks[segment % networks.count].rawValue,
                known: known,
                active: rows.count,
                blocks: blocks,
                averageRisk: average
            )
        }

        return NetworkAnalysisReport(
            activeDevices: active,
            unknownAddresses: unknownAddresses,
            inactiveStaticCount: inactiveStaticCount,
            segments: segments,
            observedEvents: events.count
        )
    }
}

extension IPv4Address {
    public var isPrivate: Bool {
        let first = (rawValue >> 24) & 0xFF
        let second = (rawValue >> 16) & 0xFF
        return first == 10
            || (first == 172 && (16...31).contains(second))
            || (first == 192 && second == 168)
    }
}
