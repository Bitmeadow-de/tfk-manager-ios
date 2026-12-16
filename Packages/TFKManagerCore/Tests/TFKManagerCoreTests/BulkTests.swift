import Foundation
import Testing
@testable import TFKManagerCore

struct BulkTests {
    private func entry(_ name: String, _ ip: String, _ mac: String) -> InventoryEntry {
        InventoryEntry(name: name, ip: ip, mac: mac)
    }

    private func lease(_ name: String, _ ip: String, _ mac: String, network: LeaseNetwork = .green) -> Lease {
        Lease(network: network.rawValue, ip: ip, mac: mac, hostname: name, kind: .staticReservation)
    }

    @Test func choicesFromComparisonAndBatchOrdering() throws {
        let existing = [
            entry("Alt", "10.0.0.1", "02:00:00:00:00:01"),
            entry("Weg", "10.0.0.2", "02:00:00:00:00:02"),
            entry("Doppelt", "10.0.0.3", "02:00:00:00:00:03")
        ]
        let incoming = [
            entry("Neu", "10.0.0.4", "02:00:00:00:00:04"),
            entry("Alt", "10.0.0.11", "02:00:00:00:00:01")
        ]
        let rows = InventoryComparison.compare(incoming: incoming, existing: existing)
        var choices = ReservationBatch.choices(rows: rows, network: .green)
        #expect(choices.count == 4)
        #expect(choices.filter { $0.operation.verb == .add }.allSatisfy { $0.selected })
        #expect(choices.filter { $0.operation.verb == .delete }.allSatisfy { !$0.selected })

        // Select the stale rows too so the batch deletes, then updates and adds.
        for index in choices.indices where choices[index].operation.verb == .delete {
            choices[index].selected = true
        }
        let batch = ReservationBatch.batch(network: LeaseNetwork.green.rawValue, choices: choices)
        #expect(batch.operations.map(\.verb) == [.delete, .delete, .update, .add])

        try batch.validate(against: existing.map {
            lease($0.name, $0.ip, $0.mac)
        })
        let changes = batch.changes()
        #expect(changes.map(\.path) == ["del_static_lease", "del_static_lease", "update_static_lease", "add_static_lease"])
        #expect(changes[0].body["hostname"] == nil)
        #expect(changes[0].body["if"] == "lan")
        #expect(changes[2].body["oldmac"] == "02:00:00:00:00:01")
        #expect(changes[2].body["ip"] == "10.0.0.11")
        #expect(changes[3].body["hostname"] == "Neu")
    }

    @Test func conflictWithSeveralExistingRowsAddsBlockers() throws {
        let existing = [
            entry("A", "10.0.0.5", "02:00:00:00:00:0A"),
            entry("B", "10.0.0.6", "02:00:00:00:00:0B")
        ]
        let incoming = [entry("A", "10.0.0.6", "02:00:00:00:00:0A")]
        let rows = InventoryComparison.compare(incoming: incoming, existing: existing)
        let choices = ReservationBatch.choices(rows: rows, network: .green)
        #expect(choices.count == 1)
        #expect(!choices[0].selected)
        #expect(choices[0].blockers.count == 1)
        #expect(choices[0].blockers[0].hostname == "B")

        var selected = choices
        selected[0].selected = true
        let batch = ReservationBatch.batch(network: LeaseNetwork.green.rawValue, choices: selected)
        #expect(batch.operations.count == 2)
        #expect(batch.operations[0].verb == .delete)
        #expect(batch.operations[1].verb == .update)
        try batch.validate(against: existing.map { lease($0.name, $0.ip, $0.mac) })
    }

    @Test func precheckRejectsStaleConflictingAndDuplicateChanges() {
        let current = [lease("A", "10.0.0.1", "02:00:00:00:00:01")]
        let stale = ReservationBatch(network: LeaseNetwork.green.rawValue, operations: [
            .delete(lease("A", "10.0.0.1", "02:00:00:00:00:99"))
        ])
        #expect(throws: ReservationBatchError.staleReservation("A", "10.0.0.1")) {
            try stale.validate(against: current)
        }

        let conflict = ReservationBatch(network: LeaseNetwork.green.rawValue, operations: [
            .add(lease("B", "10.0.0.1", "02:00:00:00:00:02"))
        ])
        #expect(throws: ReservationBatchError.conflict("B", "ip:10.0.0.1")) {
            try conflict.validate(against: current)
        }

        let swap = ReservationBatch(network: LeaseNetwork.green.rawValue, operations: [
            .add(lease("B", "10.0.0.2", "02:00:00:00:00:02")),
            .update(old: lease("A", "10.0.0.1", "02:00:00:00:00:01"), new: lease("A", "10.0.0.2", "02:00:00:00:00:01"))
        ])
        #expect(throws: ReservationBatchError.conflict("A", "ip:10.0.0.2")) {
            try swap.validate(against: current)
        }
    }
}
