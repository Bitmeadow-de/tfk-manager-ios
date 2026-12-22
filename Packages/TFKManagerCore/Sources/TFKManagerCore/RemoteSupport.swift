import Foundation
import CryptoKit

// MARK: - Origin & address normalisation

public enum RemoteOrigin {
    /// Same scheme (https), case-insensitive host and effective port (443 when omitted).
    public static func sameOrigin(_ lhs: URL, _ rhs: URL) -> Bool {
        guard lhs.scheme?.lowercased() == "https", rhs.scheme?.lowercased() == "https",
              let leftHost = lhs.host?.lowercased(), let rightHost = rhs.host?.lowercased(),
              !leftHost.isEmpty, leftHost == rightHost else {
            return false
        }
        return (lhs.port ?? 443) == (rhs.port ?? 443)
    }

    /// URL that is HTTPS, contains no credentials/query/fragment, and has the same origin as `base`.
    public static func validatedSameOriginURL(_ raw: String?, base: URL) -> URL? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty,
              let url = URL(string: raw),
              url.scheme?.lowercased() == "https",
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              let host = url.host, !host.isEmpty,
              sameOrigin(url, base) else { return nil }
        return url
    }

    /// Redirects are allowed only within the original HTTPS origin.
    public static func allowsRedirect(from original: URL, to next: URL) -> Bool {
        sameOrigin(next, original)
    }

    /// Canonical `https://host[:port]` used to key tokens per IServ instance.
    public static func canonicalOrigin(_ url: URL) -> String? {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(), !host.isEmpty else { return nil }
        if let port = url.port, port != 443 {
            return "https://\(host):\(port)"
        }
        return "https://\(host)"
    }
}

public enum RemoteProbe {
    public static let packagePath = "/tfk-manager"
    public static let apiSuffix = "/remote-api/v1"
    public static let metaPath = "/remote-api/v1/meta"

    /// Normalises an origin (`https://iserv.schule.de` → `/tfk-manager`) or a package URL
    /// (`https://iserv.schule.de/tfk-manager` → `/remote-api/v1/meta`). No port 81 default.
    public static func normalize(_ address: String) throws -> RemoteProbeTarget {
        let value = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: value),
              let scheme = components.scheme?.lowercased(),
              let host = components.host, !host.isEmpty else {
            throw RemoteAddressError.invalidAddress
        }
        guard scheme == "https" else {
            throw RemoteAddressError.httpsRequired
        }
        guard components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil else {
            throw RemoteAddressError.invalidAddress
        }
        var path = components.path
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        if path == "/" { path = "" }
        if path.hasSuffix("/remote-api/v1/meta") {
            path.removeLast("/remote-api/v1/meta".count)
        } else if path.hasSuffix("/remote-api/v1") {
            path.removeLast("/remote-api/v1".count)
        }
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        if path.isEmpty {
            path = packagePath
        }
        guard path.hasPrefix("/") else { throw RemoteAddressError.invalidAddress }

        var packageComponents = URLComponents()
        packageComponents.scheme = "https"
        packageComponents.host = host
        packageComponents.port = components.port
        packageComponents.path = path
        guard let packageURL = packageComponents.url else { throw RemoteAddressError.invalidAddress }

        var metaComponents = packageComponents
        metaComponents.path = path + metaPath
        guard let metaURL = metaComponents.url else { throw RemoteAddressError.invalidAddress }
        guard let originString = RemoteOrigin.canonicalOrigin(packageURL) else {
            throw RemoteAddressError.invalidAddress
        }
        return RemoteProbeTarget(packageURL: packageURL, metaURL: metaURL, originString: originString)
    }

    public static func probe(
        address: String,
        transport: any RemoteTransport
    ) async throws -> RemoteProbeResult {
        let target: RemoteProbeTarget
        do {
            target = try normalize(address)
        } catch RemoteAddressError.httpsRequired {
            throw RemoteProbeError.httpsRequired
        } catch {
            throw RemoteProbeError.invalidAddress
        }
        let request = RemoteHTTPRequest(
            url: target.metaURL,
            method: "GET",
            headers: ["Accept": "application/json"],
            body: nil,
            timeout: 15
        )
        let response: RemoteHTTPResponse
        do {
            response = try await transport.send(request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError {
            throw RemoteProbeError.network(timeout: error.code == .timedOut)
        } catch {
            throw RemoteProbeError.network(timeout: false)
        }
        if response.status == 404 {
            throw RemoteProbeError.packageNotFound
        }
        guard (200..<300).contains(response.status) else {
            throw RemoteProbeError.unexpectedResponse
        }
        let meta: RemoteMeta
        do {
            meta = try RemoteJSON.decoder().decode(RemoteMeta.self, from: response.body)
        } catch {
            throw RemoteProbeError.unexpectedResponse
        }
        guard meta.ok else { throw RemoteProbeError.unexpectedResponse }
        guard meta.product == ValidatedRemoteMeta.expectedProduct else {
            throw RemoteProbeError.wrongProduct
        }
        let validated: ValidatedRemoteMeta
        do {
            validated = try meta.validated(probeOrigin: target.packageURL)
        } catch RemoteMetaValidationError.wrongProduct {
            throw RemoteProbeError.wrongProduct
        } catch RemoteMetaValidationError.notHTTPS {
            throw RemoteProbeError.httpsRequired
        } catch {
            throw RemoteProbeError.unexpectedResponse
        }
        return RemoteProbeResult(target: target, meta: validated)
    }
}

// MARK: - VLAN mapping

public struct RemoteMappedVLAN: Equatable, Sendable {
    public let index: Int
    public let label: String
    public let rawLabel: String
    public let iface: String
    public let aliases: [String]
    public let appNetwork: LeaseNetwork?
    public let isAvailable: Bool
}

public enum RemoteVLANMapper {
    private static let knownAliases: [(network: LeaseNetwork, tokens: [String])] = [
        (.green, ["Grünes Netz", "lan", "Gruen", "Grünes", "Green"]),
        (.byod, ["BYOD", "opt4", "WLANBYOD"]),
        (.peripherals, ["Peripherie", "opt10", "Peripherals"])
    ]

    /// Lowercase variants with umlauts expanded (`ü`→`ue`) and folded (`ü`→`u`) so labels,
    /// aliases and ifaces match regardless of spelling.
    static func variants(_ raw: String) -> Set<String> {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let expanded = trimmed
            .replacingOccurrences(of: "ä", with: "ae")
            .replacingOccurrences(of: "Ä", with: "Ae")
            .replacingOccurrences(of: "ö", with: "oe")
            .replacingOccurrences(of: "Ö", with: "Oe")
            .replacingOccurrences(of: "ü", with: "ue")
            .replacingOccurrences(of: "Ü", with: "Ue")
            .replacingOccurrences(of: "ß", with: "ss")
            .lowercased()
        let folded = trimmed
            .folding(options: [.diacriticInsensitive, .widthInsensitive, .caseInsensitive], locale: Locale(identifier: "de"))
            .lowercased()
        return [expanded, folded]
    }

    static func knownNetwork(for token: String) -> LeaseNetwork? {
        let tokenVariants = variants(token)
        guard !tokenVariants.isEmpty else { return nil }
        for entry in knownAliases {
            let candidates = entry.tokens.reduce(into: Set<String>()) { result, value in
                result.formUnion(variants(value))
            }
            if !tokenVariants.isDisjoint(with: candidates) {
                return entry.network
            }
        }
        return nil
    }

    public static func map(vlans: [RemoteVLAN]) -> [RemoteMappedVLAN] {
        var result: [RemoteMappedVLAN] = []
        var usedLabels = Set<String>()
        for (index, vlan) in vlans.enumerated() {
            let labelToken = vlan.label.trimmingCharacters(in: .whitespacesAndNewlines)
            let ifaceToken = vlan.iface.trimmingCharacters(in: .whitespacesAndNewlines)
            let matched = knownNetwork(for: labelToken)
                ?? (ifaceToken.isEmpty ? nil : knownNetwork(for: ifaceToken))
                ?? vlan.aliasList.lazy.compactMap { knownNetwork(for: $0) }.first
            let rawLabel: String
            let display: String
            if let matched {
                rawLabel = labelToken
                display = matched.rawValue
            } else {
                rawLabel = labelToken
                let base = !labelToken.isEmpty ? labelToken : (!ifaceToken.isEmpty ? ifaceToken : "Netz \(index + 1)")
                display = base
            }
            var label = display
            if usedLabels.contains(label) {
                let suffix = !ifaceToken.isEmpty ? " (\(ifaceToken))" : " #\(index + 1)"
                label = display + suffix
            }
            usedLabels.insert(label)
            result.append(RemoteMappedVLAN(
                index: index,
                label: label,
                rawLabel: rawLabel,
                iface: ifaceToken,
                aliases: vlan.aliasList,
                appNetwork: matched,
                isAvailable: vlan.available ?? true
            ))
        }
        return result
    }

    /// Network label for a dynamic lease's `iface` value.
    public static func networkLabel(for token: String, mapped: [RemoteMappedVLAN]) -> String {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if let vlan = mapped.first(where: { vlan in
            let tokens = [vlan.label, vlan.rawLabel, vlan.iface] + vlan.aliases
            let tokenVariants = tokens.reduce(into: Set<String>()) { $0.formUnion(variants($1)) }
            return !tokenVariants.isDisjoint(with: variants(trimmed))
        }) {
            return vlan.label
        }
        // With a server list, an id such as `opt4` that is not in it is some other network here.
        let isForeignID = !mapped.isEmpty
            && RouterNetworks.usualInterfaces.values.contains(trimmed.lowercased())
        if !isForeignID, let known = knownNetwork(for: trimmed) {
            return known.rawValue
        }
        return trimmed.isEmpty ? "Unbekannt" : trimmed
    }
}

// MARK: - Leases mapping

public struct RemoteMappedLeases: Equatable, Sendable {
    public let staticReservations: [Lease]
    public let dynamicLeases: [Lease]
}

public enum RemoteLeaseMapper {
    public static let fallbackNetworkLabels = LeaseNetwork.allCases.map(\.rawValue)

    public static func map(
        _ response: RemoteLeasesRefreshResponse,
        mappedVLANs: [RemoteMappedVLAN]
    ) -> RemoteMappedLeases {
        let networks = mappedVLANs.isEmpty ? fallbackNetworkLabels : mappedVLANs.map(\.label)
        var statics: [Lease] = []
        var seenStatic = Set<String>()
        for (index, bucket) in (response.snapshot?.managed ?? []).enumerated() {
            let label: String
            if index < networks.count {
                label = networks[index]
            } else if mappedVLANs.isEmpty && index < LeaseNetwork.allCases.count {
                label = LeaseNetwork.allCases[index].rawValue
            } else {
                label = "Netz \(index + 1)"
            }
            for dto in bucket {
                let ip = dto.ip.trimmingCharacters(in: .whitespacesAndNewlines)
                let mac = dto.mac.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                guard !ip.isEmpty, !mac.isEmpty else { continue }
                let key = "\(label)|\(ip)|\(mac)"
                guard seenStatic.insert(key).inserted else { continue }
                statics.append(Lease(
                    network: label,
                    ip: ip,
                    mac: mac,
                    hostname: dto.name,
                    kind: .staticReservation
                ))
            }
        }

        var dynamics: [Lease] = []
        var seenDynamic = Set<String>()
        for dto in response.dynamic ?? [] {
            let ip = dto.ip.trimmingCharacters(in: .whitespacesAndNewlines)
            let mac = dto.mac.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            guard !ip.isEmpty, !mac.isEmpty else { continue }
            let network = RemoteVLANMapper.networkLabel(for: dto.iface, mapped: mappedVLANs)
            let key = "\(network)|\(ip)|\(mac)"
            guard seenDynamic.insert(key).inserted else { continue }
            dynamics.append(Lease(
                network: network,
                ip: ip,
                mac: mac,
                hostname: (dto.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                kind: .dynamic,
                isOnline: dto.online,
                status: dto.status ?? ""
            ))
        }
        return RemoteMappedLeases(staticReservations: statics, dynamicLeases: dynamics)
    }
}

public enum RemotePoolMapper {
    /// Finds the pool item for an app network label using the mapped VLAN order and aliases.
    public static func item(
        forNetwork network: String,
        in pools: RemotePools?,
        mappedVLANs: [RemoteMappedVLAN]
    ) -> RemotePoolItem? {
        guard let items = pools?.items else { return nil }
        if let vlan = mappedVLANs.first(where: { $0.label == network }) {
            if let byIndex = items.first(where: { $0.index == vlan.index }) { return byIndex }
            let tokens = ([vlan.rawLabel, vlan.iface, vlan.label] + vlan.aliases)
                .reduce(into: Set<String>()) { $0.formUnion(RemoteVLANMapper.variants($1)) }
            if let byName = items.first(where: { item in
                let candidates = [item.label ?? "", item.iface ?? ""]
                    .reduce(into: Set<String>()) { $0.formUnion(RemoteVLANMapper.variants($1)) }
                return !tokens.isDisjoint(with: candidates)
            }) {
                return byName
            }
        }
        let networkVariants = RemoteVLANMapper.variants(network)
        return items.first(where: { item in
            let candidates = [item.label ?? "", item.iface ?? ""]
                .reduce(into: Set<String>()) { $0.formUnion(RemoteVLANMapper.variants($1)) }
            return !networkVariants.isDisjoint(with: candidates)
        })
    }
}

// MARK: - Firewall poll mapping

public enum RemoteFirewallEventMapper {
    /// Maps `{cells:[time, action, dir, interface, protoname, src[:port], dst[:port], label, counter],
    /// action, endpoints}` into app events.
    public static func events(
        from dtos: [RemoteFirewallEventDTO],
        startingSequence: UInt64 = 0
    ) -> [FirewallEvent] {
        dtos.enumerated().map { index, dto in
            let cells = dto.cells ?? []
            func cell(_ position: Int) -> String {
                position < cells.count ? cells[position] : ""
            }
            let endpoints = dto.endpoints ?? []
            let source = cell(5).isEmpty ? (endpoints.first ?? "") : cell(5)
            let destinationCell = cell(6).isEmpty
                ? (endpoints.count > 1 ? endpoints[1] : "")
                : cell(6)
            let action = (dto.action ?? cell(1)).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return FirewallEvent(
                timestamp: cell(0),
                action: action,
                direction: cell(2),
                interface: cell(3),
                protocolName: cell(4),
                source: source,
                destination: destinationCell,
                label: cell(7),
                count: cell(8),
                sequence: startingSequence &+ UInt64(index)
            )
        }
    }
}

// MARK: - Poll backoff

public struct RemotePollBackoff: Equatable, Sendable {
    public let initial: TimeInterval
    public let maximum: TimeInterval
    public private(set) var current: TimeInterval

    public init(initial: TimeInterval = 2, maximum: TimeInterval = 10) {
        self.initial = initial
        self.maximum = maximum
        self.current = initial
    }

    public mutating func nextDelay() -> TimeInterval {
        let delay = current
        current = min(current * 2, maximum)
        return delay
    }

    public mutating func reset() {
        current = initial
    }
}

// MARK: - Mapping helpers for response payloads

public enum RemotePayloadMapper {
    public static func logEntries(from rows: [RemoteCellsRow]) -> [LogEntry] {
        rows.map { row in
            func cell(_ index: Int) -> String {
                index < row.cells.count ? row.cells[index] : ""
            }
            return LogEntry(
                timestamp: cell(0),
                severity: cell(1),
                process: cell(2),
                line: cell(3)
            )
        }
    }

    public static func packageChanges(from rows: [RemoteCellsRow]) -> [PackageChange] {
        rows.compactMap { row in
            func cell(_ index: Int) -> String {
                index < row.cells.count ? row.cells[index] : ""
            }
            let kind: PackageChange.Kind
            switch cell(2).trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "aktualisiert", "upgraded", "upgrade": kind = .upgraded
            case "herabgestuft", "downgraded", "downgrade": kind = .downgraded
            case "installiert", "installed", "install": kind = .installed
            case "entfernt", "removed", "remove", "deinstalled": kind = .removed
            default: return nil
            }
            let package = cell(1)
            guard !package.isEmpty else { return nil }
            return PackageChange(
                time: cell(0),
                package: package,
                kind: kind,
                from: cell(3),
                to: cell(4)
            )
        }
    }

    public static func configChanges(from rows: [RemoteCellsRow]) -> [ConfigChange] {
        rows.compactMap { row in
            func cell(_ index: Int) -> String {
                index < row.cells.count ? row.cells[index] : ""
            }
            let detail = cell(2)
            guard !detail.isEmpty || !cell(0).isEmpty else { return nil }
            return ConfigChange(time: cell(0), user: cell(1), detail: detail)
        }
    }

    /// Maps the server's product label to the known fact kind, if recognised.
    public static func productFact(from item: RemoteLabeledValue) -> ProductFact? {
        let label = item.label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let kind: ProductFact.Kind
        switch label {
        case "version": kind = .version
        case "betriebszeit", "laufzeit", "uptime": kind = .uptime
        case "letzte konfigurationsänderung", "last config change": kind = .lastConfigChange
        default: return nil
        }
        return ProductFact(kind: kind, value: item.value)
    }
}
