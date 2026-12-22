import Foundation

/// One interface of the TFK Router with the name the vendor gave it.
public struct RouterInterface: Hashable, Sendable, Identifiable {
    public let iface: String
    public var name: String
    /// Address ranges, or a sample address for the manual choice.
    public var ranges: [String]

    public var id: String { iface }

    public init(iface: String, name: String = "", ranges: [String] = []) {
        self.iface = iface
        self.name = name
        self.ranges = ranges
    }

    public var label: String {
        let base = name.isEmpty ? iface : "\(name) · \(iface)"
        guard let range = ranges.first else { return base }
        return "\(base) (\(range))"
    }
}

/// Which interface carries which school network. Every TFK Router names the networks the same way,
/// but the interface behind a name (`lan`, `opt4`, …) differs from school to school.
public struct RouterNetworks: Equatable, Sendable {
    public var ifaces: [LeaseNetwork: String]
    /// Several interfaces fit and none was chosen.
    public var ambiguous: [LeaseNetwork]
    /// Recognised by name or confirmed by the user. Until then nothing is written.
    public var confirmed: Bool
    public var interfaces: [RouterInterface]

    public init(
        ifaces: [LeaseNetwork: String],
        ambiguous: [LeaseNetwork] = [],
        confirmed: Bool,
        interfaces: [RouterInterface] = []
    ) {
        self.ifaces = ifaces
        self.ambiguous = ambiguous
        self.confirmed = confirmed
        self.interfaces = interfaces
    }

    public static let usualInterfaces: [LeaseNetwork: String] = [
        .green: "lan", .byod: "opt4", .peripherals: "opt10"
    ]
    /// The usual interfaces, not matched against a router yet.
    public static let unconfirmed = RouterNetworks(ifaces: usualInterfaces, confirmed: false)

    /// The usual interfaces as a recognised assignment.
    public static let usual = RouterNetworks(ifaces: usualInterfaces, confirmed: true)

    public var missing: [LeaseNetwork] {
        LeaseNetwork.allCases.filter { ifaces[$0] == nil && !ambiguous.contains($0) }
    }

    /// The network behind an interface id or behind the router's own network name.
    public func network(for key: String) -> LeaseNetwork? {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if let match = LeaseNetwork.allCases.first(where: {
            ifaces[$0]?.caseInsensitiveCompare(trimmed) == .orderedSame
        }) {
            return match
        }
        let name = Self.normalize(trimmed)
        return LeaseNetwork.allCases.first { Self.names($0).exact.contains(name) }
    }

    // MARK: - Detection

    private static func names(_ network: LeaseNetwork) -> (exact: [String], part: String) {
        switch network {
        case .green: (["gruen", "gruenesnetz"], "gruen")
        case .byod: (["byod", "wlanbyod"], "byod")
        case .peripherals: (["peripherie"], "peripherie")
        }
    }

    /// Lower case, umlauts spelled out, letters and digits only.
    static func normalize(_ name: String) -> String {
        let spelled = name.precomposedStringWithCanonicalMapping.lowercased()
            .replacingOccurrences(of: "ä", with: "ae")
            .replacingOccurrences(of: "ö", with: "oe")
            .replacingOccurrences(of: "ü", with: "ue")
            .replacingOccurrences(of: "ß", with: "ss")
        return spelled.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    /// Exact name first, then a name containing it. An unnamed `lan` counts as Grünes Netz when
    /// nothing else does. Without any names the usual interfaces are shown, but not confirmed.
    public static func detect(_ interfaces: [RouterInterface]) -> RouterNetworks {
        guard interfaces.contains(where: { !$0.name.isEmpty }) else {
            return RouterNetworks(ifaces: usualInterfaces, confirmed: false, interfaces: interfaces)
        }
        var found: [LeaseNetwork: String] = [:]
        var ambiguous: [LeaseNetwork] = []
        for network in LeaseNetwork.allCases {
            let wanted = names(network)
            var hits = interfaces.filter { wanted.exact.contains(normalize($0.name)) }
            if hits.isEmpty {
                hits = interfaces.filter { normalize($0.name).contains(wanted.part) }
            }
            if hits.isEmpty && network == .green {
                hits = interfaces.filter { $0.iface == "lan" && $0.name.isEmpty }
            }
            if hits.count == 1 {
                found[network] = hits[0].iface
            } else if hits.count > 1 {
                ambiguous.append(network)
            }
        }
        return RouterNetworks(ifaces: found, ambiguous: ambiguous, confirmed: true, interfaces: interfaces)
    }

    /// A manual assignment. An interface that no longer exists must not be written to.
    public static func chosen(
        _ choice: [LeaseNetwork: String],
        interfaces: [RouterInterface]
    ) -> RouterNetworks {
        let known = Set(interfaces.map(\.iface))
        let ifaces = choice.filter { !$0.value.isEmpty && (known.isEmpty || known.contains($0.value)) }
        return RouterNetworks(ifaces: ifaces, confirmed: true, interfaces: interfaces)
    }

    // MARK: - Sources

    /// The vendor's lease API: one bucket per interface id, usually with its name, e.g.
    /// `{"opt4": {"name": "WLANBYOD", "leases": {…}}}`.
    public static func interfaces(fromStatic json: Any?) -> [RouterInterface] {
        guard let object = json as? [String: Any] else { return [] }
        let root = (object["rows"] as? [String: Any]) ?? object
        return root.keys.sorted().compactMap { iface in
            guard isInterfaceID(iface), let bucket = root[iface] else { return nil }
            let dictionary = bucket as? [String: Any]
            guard dictionary != nil || bucket is [Any] else { return nil }
            let leases = dictionary?["leases"]
            let name = leases == nil ? "" : useful(dictionary?["name"] as? String, for: iface)
            let sample = firstAddress(in: leases ?? bucket)
            return RouterInterface(iface: iface, name: name, ranges: sample.map { [$0] } ?? [])
        }
    }

    /// The router's interface list. Firmware differs, so the name is taken from any field that has one.
    public static func interfaces(fromList json: Any?) -> [RouterInterface] {
        let rows = (json as? [String: Any])?["rows"] as? [Any] ?? []
        return rows.compactMap { value in
            guard let row = value as? [String: Any], row["enabled"] as? Bool != false else { return nil }
            let config = row["config"] as? [String: Any]
            let id = (row["identifier"] as? String) ?? (config?["identifier"] as? String) ?? ""
            let iface = id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isInterfaceID(iface) else { return nil }
            let candidates: [Any?] = [row["description"], row["descr"], config?["descr"], row["name"]]
            let name = candidates.lazy
                .map { useful($0 as? String, for: iface) }
                .first { !$0.isEmpty } ?? ""
            let routes = (row["routes"] as? [Any] ?? []).compactMap { $0 as? String }
            let addresses = (row["ipv4"] as? [Any] ?? []).compactMap { entry in
                (entry as? [String: Any])?["ipaddr"] as? String ?? entry as? String
            }
            let ranges = (routes + addresses).filter { subnet($0) != nil }
            return RouterInterface(iface: iface, name: name, ranges: ranges)
        }
    }

    /// The interface list, completed and corrected by the names from the lease API.
    public static func merge(_ list: [RouterInterface], leaseAPI: [RouterInterface]) -> [RouterInterface] {
        var result = list
        for row in leaseAPI {
            if let index = result.firstIndex(where: { $0.iface == row.iface }) {
                if !row.name.isEmpty { result[index].name = row.name }
            } else {
                result.append(row)
            }
        }
        return result
    }

    /// Fill missing names from dynamic leases: they carry the network's name, and their address
    /// shows which interface it belongs to. Contradicting rows give no name.
    public static func naming(_ list: [RouterInterface], byDynamicLeases json: Any?) -> [RouterInterface] {
        let rows = ((json as? [String: Any])?["rows"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }
        let ids = Set(list.map { $0.iface.lowercased() })
        return list.map { interface in
            guard interface.name.isEmpty else { return interface }
            var names = Set<String>()
            for row in rows {
                let name = (row["iface"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty, !ids.contains(name.lowercased()),
                      let address = IPv4Address(row["ip"] as? String ?? "") else { continue }
                let inside = interface.ranges.contains { range in
                    guard let subnet = subnet(range) else { return false }
                    return address.rawValue & subnet.mask == subnet.network
                }
                if inside { names.insert(name) }
            }
            var named = interface
            if names.count == 1, let name = names.first { named.name = name }
            return named
        }
    }

    private static func isInterfaceID(_ value: String) -> Bool {
        !value.isEmpty && value.allSatisfy { character in
            character.isASCII && (character.isLetter || character.isNumber || "_.-".contains(character))
        }
    }

    /// A name that only repeats the interface id says nothing.
    private static func useful(_ name: String?, for iface: String) -> String {
        let trimmed = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.caseInsensitiveCompare(iface) == .orderedSame ? "" : trimmed
    }

    private static func firstAddress(in node: Any) -> String? {
        if let object = node as? [String: Any] {
            if let ip = object["ip"] as? String { return ip }
            return object.keys.sorted().lazy.compactMap { key in
                object[key].flatMap { firstAddress(in: $0) }
            }.first
        }
        return (node as? [Any])?.lazy.compactMap { firstAddress(in: $0) }.first
    }

    private static func subnet(_ cidr: String) -> (network: UInt32, mask: UInt32)? {
        let parts = cidr.split(separator: "/")
        guard parts.count == 2, let address = IPv4Address(String(parts[0])),
              let bits = UInt32(parts[1]), bits <= 32 else { return nil }
        let mask: UInt32 = bits == 0 ? 0 : UInt32.max << (32 - bits)
        return (address.rawValue & mask, mask)
    }
}
