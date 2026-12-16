import Foundation

/// Static reservations the appliance reported, split into the networks this app manages and
/// everything else (other interfaces), so a draft can be checked against all of them.
public struct ReservationSnapshot: Sendable {
    public let managed: [String: [Lease]]
    public let other: [Lease]

    public init(managed: [String: [Lease]] = [:], other: [Lease] = []) {
        self.managed = managed
        self.other = other
    }

    /// Reservations of one network first, so a review prefers a match on the target interface.
    func rows(for network: String) -> [Lease] {
        let own = managed[network] ?? []
        let rest = managed
            .filter { $0.key != network }
            .sorted { $0.key < $1.key }
            .flatMap(\.value)
        return own + rest + other
    }
}

public enum ReservationDraftError: Error, Equatable, Sendable {
    case missingHostname
    case invalidMAC
    case invalidIP
    case conflict
    case noUpdateSelection
    case staleReservation
    case duplicateValue
}

/// What the user wants to write: a new reservation, or an update of an existing one.
public struct ReservationDraft: Sendable {
    public var network: String
    public var name: String
    public var ip: String
    public var mac: String
    public var updateIP: Bool
    public var updateMAC: Bool

    public init(
        network: String,
        name: String,
        ip: String,
        mac: String,
        updateIP: Bool = true,
        updateMAC: Bool = true
    ) {
        self.network = network
        self.name = name
        self.ip = ip
        self.mac = mac
        self.updateIP = updateIP
        self.updateMAC = updateMAC
    }

    public static func from(dynamic lease: Lease) -> ReservationDraft {
        ReservationDraft(
            network: lease.network,
            name: lease.hostname,
            ip: lease.ip,
            mac: lease.mac
        )
    }

    /// The validated reservation, without the conflict checks.
    public func lease() throws -> Lease {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { throw ReservationDraftError.missingHostname }
        guard MACAddress.isValid(mac) else { throw ReservationDraftError.invalidMAC }
        let address = ip.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = IPv4Address(address) else { throw ReservationDraftError.invalidIP }
        return Lease(
            network: network,
            ip: parsed.description,
            mac: mac,
            hostname: trimmedName,
            kind: .staticReservation
        )
    }
}

public enum MACAddress {
    public static func isValid(_ value: String) -> Bool {
        let parts = value.split(separator: ":", omittingEmptySubsequences: false)
        let partsWithDashes = parts.count == 1
            ? value.split(separator: "-", omittingEmptySubsequences: false)
            : parts
        return partsWithDashes.count == 6 && partsWithDashes.allSatisfy { part in
            part.count == 2 && part.allSatisfy(\.isHexDigit)
        }
    }

    public static func equal(_ lhs: String, _ rhs: String) -> Bool {
        lhs.caseInsensitiveCompare(rhs) == .orderedSame
    }

    /// Firmware looks up stored MAC addresses as lowercase, colon separated text.
    public static func normalized(_ value: String) -> String {
        value
            .replacingOccurrences(of: "-", with: ":")
            .uppercased()
    }
}

/// Matches found for a draft, mirroring the desktop client's review.
public struct ReservationReview: Sendable {
    /// Same IP and MAC: the reservation already exists.
    public let exists: Lease?
    /// Same IP, different MAC.
    public let ipOwner: Lease?
    /// Same hostname, different MAC.
    public let nameOwner: Lease?
    /// Same MAC, different IP.
    public let macOwner: Lease?
    public let freeIP: IPv4Address?
    public let freeName: String?

    public var target: Lease? {
        ipOwner ?? nameOwner ?? macOwner ?? exists
    }

    public var hasConflict: Bool {
        target != nil
    }
}

public enum ReservationPreparation {
    public static func review(_ draft: ReservationDraft, snapshot: ReservationSnapshot) -> ReservationReview {
        let rows = snapshot.rows(for: draft.network)
        let address = IPv4Address(draft.ip.trimmingCharacters(in: .whitespacesAndNewlines))
        let draftName = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)

        var exists: Lease?
        var ipOwner: Lease?
        var nameOwner: Lease?
        var macOwner: Lease?
        for row in rows {
            let sameAddress = address != nil && IPv4Address(row.ip) == address
            let sameMAC = MACAddress.equal(row.mac, draft.mac)
            let sameName = !row.hostname.isEmpty
                && row.hostname.caseInsensitiveCompare(draftName) == .orderedSame
            if sameAddress && sameMAC, exists == nil { exists = row }
            if sameAddress && !sameMAC, ipOwner == nil { ipOwner = row }
            if sameName && !sameMAC, nameOwner == nil { nameOwner = row }
            if sameMAC && !sameAddress, macOwner == nil { macOwner = row }
        }

        var freeIP: IPv4Address?
        if ipOwner != nil, let address {
            let used = Set(rows.compactMap { IPv4Address($0.ip)?.rawValue })
            let base = address.rawValue & 0xFFFF_FF00
            freeIP = (2...254)
                .map { IPv4Address(rawValue: base | UInt32($0)) }
                .first { !used.contains($0.rawValue) }
        }

        var freeName: String?
        if nameOwner != nil {
            let used = Set(rows.map { $0.hostname.lowercased() })
            freeName = (2...999)
                .lazy
                .map { "\(draftName)-\($0)" }
                .first { !used.contains($0.lowercased()) }
        }

        return ReservationReview(
            exists: exists,
            ipOwner: ipOwner,
            nameOwner: nameOwner,
            macOwner: macOwner,
            freeIP: freeIP,
            freeName: freeName
        )
    }

    public enum Action: Sendable {
        case add
        case update(Lease)
    }

    public static func prepare(
        draft: ReservationDraft,
        action: Action,
        snapshot: ReservationSnapshot
    ) throws -> ReservationChange {
        var lease = try draft.lease()
        let review = review(draft, snapshot: snapshot)

        let path: String
        let oldMAC: String?
        switch action {
        case .add:
            if review.target != nil { throw ReservationDraftError.conflict }
            path = "add_static_lease"
            oldMAC = nil
        case .update(let old):
            if !draft.updateIP && !draft.updateMAC {
                throw ReservationDraftError.noUpdateSelection
            }
            let managed = snapshot.managed[draft.network] ?? []
            guard managed.contains(old),
                  review.target == old,
                  MACAddress.isValid(old.mac) else {
                throw ReservationDraftError.staleReservation
            }
            lease = Lease(
                network: lease.network,
                ip: lease.ip,
                mac: lease.mac,
                hostname: old.hostname,
                kind: .staticReservation
            )
            if !draft.updateIP { lease = lease.replacing(ip: old.ip) }
            if !draft.updateMAC { lease = lease.replacing(mac: old.mac) }

            let clash = snapshot.rows(for: draft.network).contains { row in
                guard row != old else { return false }
                let sameAddress = lease.ip != old.ip && row.ip == lease.ip
                let sameMAC = !MACAddress.equal(lease.mac, old.mac)
                    && MACAddress.equal(lease.mac, row.mac)
                return sameAddress || sameMAC
            }
            if clash { throw ReservationDraftError.duplicateValue }
            path = "update_static_lease"
            oldMAC = old.mac
        }

        return ReservationChange(path: path, network: draft.network, lease: lease, oldMAC: oldMAC)
    }
}

/// One write against `/api/tfk/dhcp/<path>`.
public struct ReservationChange: Sendable, Equatable {
    public let path: String
    public let network: String
    public let lease: Lease
    public let oldMAC: String?

    public init(path: String, network: String, lease: Lease, oldMAC: String? = nil) {
        self.path = path
        self.network = network
        self.lease = lease
        self.oldMAC = oldMAC
    }

    /// JSON body, matching what the desktop client sends.
    public var body: [String: String] {
        var body = [
            "if": ReservationChange.interface(for: network) ?? network,
            "ip": lease.ip,
            "mac": MACAddress.normalized(lease.mac).lowercased()
        ]
        if path != "del_static_lease" {
            body["hostname"] = lease.hostname
        }
        if let oldMAC {
            body["oldmac"] = MACAddress.normalized(oldMAC).lowercased()
        }
        return body
    }

    /// OPNsense interface identifiers of the networks this app manages.
    public static func interface(for network: String) -> String? {
        switch network {
        case LeaseNetwork.green.rawValue: "lan"
        case LeaseNetwork.byod.rawValue: "opt4"
        case LeaseNetwork.peripherals.rawValue: "opt10"
        default: nil
        }
    }

    public var description: String {
        switch path {
        case "add_static_lease": "Add \(lease.hostname) · \(lease.ip) · \(lease.mac)"
        case "update_static_lease": "Update \(lease.hostname) · \(lease.ip) · \(lease.mac)"
        case "del_static_lease": "Delete \(lease.hostname) · \(lease.ip) · \(lease.mac)"
        default: path
        }
    }
}

extension Lease {
    func replacing(ip newIP: String? = nil, mac newMAC: String? = nil) -> Lease {
        Lease(
            network: network,
            ip: newIP ?? ip,
            mac: newMAC ?? mac,
            hostname: hostname,
            kind: kind,
            isOnline: isOnline,
            status: status
        )
    }
}
