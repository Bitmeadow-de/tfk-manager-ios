import Foundation

public enum BulkVerb: String, CaseIterable, Sendable {
    case add
    case update
    case delete
}

public enum BulkOperation: Equatable, Sendable {
    case add(Lease)
    case update(old: Lease, new: Lease)
    case delete(Lease)

    public var lease: Lease {
        switch self {
        case .add(let row), .delete(let row): row
        case .update(_, let new): new
        }
    }

    public var verb: BulkVerb {
        switch self {
        case .add: .add
        case .update: .update
        case .delete: .delete
        }
    }
}

public struct BulkChoice: Identifiable, Sendable {
    public let id: String
    public let operation: BulkOperation
    public var selected: Bool
    /// Additional existing reservations that selecting this update also deletes.
    public let blockers: [Lease]

    public init(operation: BulkOperation, selected: Bool, blockers: [Lease] = []) {
        self.id = "\(operation.verb.rawValue)|\(operation.lease.mac)|\(operation.lease.ip)|\(operation.lease.network)"
        self.operation = operation
        self.selected = selected
        self.blockers = blockers
    }
}

public enum ReservationBatchError: Error, Equatable, Sendable {
    case staleReservation(String, String)
    case duplicateMAC(String)
    case conflict(String, String)
}

/// An ordered list of reservation writes with a precheck against the current reservation list,
/// mirroring the desktop client's bulk review.
public struct ReservationBatch: Sendable {
    public let network: String
    public let operations: [BulkOperation]

    public init(network: String, operations: [BulkOperation]) {
        self.network = network
        self.operations = operations
    }

    /// Choices shown in the review: missing rows are deleted (not pre-selected), new rows are
    /// added, conflicts update the first matching reservation. A conflict with several existing
    /// rows can only be applied together with deleting the extra rows (the blockers).
    public static func choices(rows: [InventoryComparisonRow], network: LeaseNetwork) -> [BulkChoice] {
        var choices: [BulkChoice] = []
        for row in rows {
            let lease = Lease(
                network: network.rawValue,
                ip: row.entry.ip,
                mac: row.entry.mac.uppercased(),
                hostname: row.entry.name,
                kind: .staticReservation
            )
            switch row.status {
            case .missing:
                choices.append(BulkChoice(operation: .delete(lease), selected: false))
            case .added:
                choices.append(BulkChoice(operation: .add(lease), selected: true))
            case .conflict:
                let existing = row.existing.map {
                    Lease(
                        network: network.rawValue,
                        ip: $0.ip,
                        mac: $0.mac.uppercased(),
                        hostname: $0.name,
                        kind: .staticReservation
                    )
                }
                guard let first = existing.first else { continue }
                let blockers = Array(existing.dropFirst())
                choices.append(BulkChoice(
                    operation: .update(old: first, new: lease),
                    selected: blockers.isEmpty,
                    blockers: blockers
                ))
            case .incoming, .existing, .same, .duplicate:
                continue
            }
        }
        return choices
    }

    /// Builds the ordered batch: deletes (including blockers of selected updates), then
    /// updates, then adds. This frees addresses before they are assigned again.
    public static func batch(network: String, choices: [BulkChoice]) -> ReservationBatch {
        let selected = choices.filter(\.selected)
        var deleted = Set<Lease>()
        var operations: [BulkOperation] = []
        for choice in selected {
            let explicit: [Lease]
            if case .delete(let row) = choice.operation {
                explicit = [row]
            } else {
                explicit = []
            }
            for row in explicit + choice.blockers where deleted.insert(row).inserted {
                operations.append(.delete(row))
            }
        }
        for verb in [BulkVerb.update, .add] {
            operations.append(contentsOf: selected.filter { $0.operation.verb == verb }.map(\.operation))
        }
        return ReservationBatch(network: network, operations: operations)
    }

    public func validate(against current: [Lease]) throws {
        var state = ReservationState(rows: current)
        for operation in operations {
            try state.check(operation)
            state.record(operation)
        }
    }

    public func changes() -> [ReservationChange] {
        operations.map { operation in
            switch operation {
            case .add(let lease):
                ReservationChange(path: "add_static_lease", network: network, lease: lease)
            case .update(let old, let new):
                ReservationChange(path: "update_static_lease", network: network, lease: new, oldMAC: old.mac)
            case .delete(let lease):
                ReservationChange(path: "del_static_lease", network: network, lease: lease)
            }
        }
    }
}

/// Tracks which names, MACs and IPs are taken while a batch is checked and applied.
struct ReservationState {
    var rows: Set<Lease>
    var keys: [String: Int]

    init(rows: [Lease]) {
        self.rows = []
        self.keys = [:]
        for row in rows { insert(row) }
    }

    static func keys(_ row: Lease) -> [String] {
        [
            row.hostname.isEmpty
                ? "nameless:\(row.mac.uppercased())"
                : "name:\(row.hostname.lowercased())",
            "mac:\(row.mac.uppercased().replacingOccurrences(of: "-", with: ":"))",
            "ip:\(row.ip)"
        ]
    }

    private mutating func insert(_ row: Lease) {
        if rows.insert(row).inserted {
            for key in Self.keys(row) {
                keys[key, default: 0] += 1
            }
        }
    }

    func check(_ operation: BulkOperation) throws {
        let old: Lease?
        switch operation {
        case .delete(let row): old = row
        case .update(let row, _): old = row
        case .add: old = nil
        }
        if let old {
            guard rows.contains(old) else {
                throw ReservationBatchError.staleReservation(old.hostname, old.ip)
            }
            let mac = Self.keys(old)[1]
            guard keys[mac] == 1 else {
                throw ReservationBatchError.duplicateMAC(old.mac)
            }
        }
        guard operation.verb != .delete else { return }
        let previous = old.map(Self.keys)
        for key in Self.keys(operation.lease) {
            let own = previous?.contains(key) == true ? 1 : 0
            if keys[key, default: 0] > own {
                throw ReservationBatchError.conflict(operation.lease.hostname, key)
            }
        }
    }

    mutating func record(_ operation: BulkOperation) {
        let old: Lease?
        switch operation {
        case .delete(let row): old = row
        case .update(let row, _): old = row
        case .add: old = nil
        }
        if let old {
            rows.remove(old)
            for key in Self.keys(old) {
                keys[key, default: 0] -= 1
            }
        }
        if operation.verb != .delete {
            insert(operation.lease)
        }
    }
}
