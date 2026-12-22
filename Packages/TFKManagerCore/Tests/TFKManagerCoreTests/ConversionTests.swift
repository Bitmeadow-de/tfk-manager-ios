import Foundation
import Testing
@testable import TFKManagerCore

struct ConversionTests {
    private func draft(_ network: LeaseNetwork = .green) -> ReservationDraft {
        ReservationDraft(
            network: network.rawValue,
            name: "Tablet",
            ip: "10.7.1.7",
            mac: "02:11:22:33:44:55"
        )
    }

    private func lease(_ name: String, _ ip: String, _ mac: String, network: LeaseNetwork = .green) -> Lease {
        Lease(network: network.rawValue, ip: ip, mac: mac, hostname: name, kind: .staticReservation)
    }

    @Test func preparesAddForEveryManagedNetwork() throws {
        for network in LeaseNetwork.allCases {
            let change = try ReservationPreparation.prepare(
                draft: draft(network),
                action: .add,
                snapshot: ReservationSnapshot()
            )
            #expect(change.path == "add_static_lease")
            #expect(change.body["if"] == ReservationChange.interface(for: network.rawValue))
            #expect(change.body["mac"] == "02:11:22:33:44:55")
            #expect(change.body["hostname"] == "Tablet")
        }
    }

    @Test func rejectsDuplicatesAndInvalidInput() throws {
        let existing = lease("Old", "10.7.1.7", "02:11:22:33:44:55")
        let snapshot = ReservationSnapshot(managed: [LeaseNetwork.green.rawValue: [existing]])
        #expect(throws: ReservationDraftError.conflict) {
            try ReservationPreparation.prepare(draft: draft(), action: .add, snapshot: snapshot)
        }

        var invalidIP = draft()
        invalidIP.ip = "10.7.1.999"
        #expect(throws: ReservationDraftError.invalidIP) {
            try ReservationPreparation.prepare(draft: invalidIP, action: .add, snapshot: ReservationSnapshot())
        }

        var invalidMAC = draft()
        invalidMAC.mac = "aa-b"
        #expect(throws: ReservationDraftError.invalidMAC) {
            try ReservationPreparation.prepare(draft: invalidMAC, action: .add, snapshot: ReservationSnapshot())
        }

        var blankName = draft()
        blankName.name = "  "
        #expect(throws: ReservationDraftError.missingHostname) {
            try ReservationPreparation.prepare(draft: blankName, action: .add, snapshot: ReservationSnapshot())
        }
    }

    @Test func updateKeepsUnselectedFieldsAndOldHostname() throws {
        let old = lease("TABLET", "10.7.1.9", "02:09:08:07:06:05")
        let snapshot = ReservationSnapshot(managed: [LeaseNetwork.green.rawValue: [old]])

        for (updateIP, updateMAC) in [(true, false), (false, true), (true, true)] {
            var draft = draft()
            draft.updateIP = updateIP
            draft.updateMAC = updateMAC
            let change = try ReservationPreparation.prepare(draft: draft, action: .update(old), snapshot: snapshot)
            #expect(change.path == "update_static_lease")
            #expect(change.body["hostname"] == "TABLET")
            #expect(change.body["oldmac"] == "02:09:08:07:06:05")
            #expect(change.body["mac"] == (updateMAC ? "02:11:22:33:44:55" : "02:09:08:07:06:05"))
            #expect(change.body["ip"] == (updateIP ? "10.7.1.7" : "10.7.1.9"))
        }

        var none = draft()
        none.updateIP = false
        none.updateMAC = false
        #expect(throws: ReservationDraftError.noUpdateSelection) {
            try ReservationPreparation.prepare(draft: none, action: .update(old), snapshot: snapshot)
        }
    }

    @Test func staleUpdatesAreBlocked() throws {
        let old = lease("TABLET", "10.7.1.9", "02:09:08:07:06:05")
        let changed = old.replacing(ip: "10.7.1.10")
        let snapshot = ReservationSnapshot(managed: [LeaseNetwork.green.rawValue: [changed]])
        #expect(throws: ReservationDraftError.staleReservation) {
            try ReservationPreparation.prepare(draft: draft(), action: .update(old), snapshot: snapshot)
        }
    }

    @Test func findsFixesForConflictingIPAndName() {
        let snapshot = ReservationSnapshot(
            managed: [LeaseNetwork.green.rawValue: [
                lease("Tablet-2", "10.7.1.2", "AA:AA:AA:AA:AA:01"),
                lease("Tablet", "10.7.1.20", "AA:AA:AA:AA:AA:02")
            ]],
            other: [lease("Andere", "10.7.1.3", "AA:AA:AA:AA:AA:03")]
        )
        var draft = draft()
        draft.ip = "10.7.1.20"
        let review = ReservationPreparation.review(draft, snapshot: snapshot)
        #expect(review.ipOwner?.hostname == "Tablet")
        #expect(review.freeIP?.description == "10.7.1.4")
        #expect(review.freeName == "Tablet-3")
        #expect(review.hasConflict)
    }

    @Test func macSeparatorsDoNotHideAConflict() {
        #expect(MACAddress.equal("02-11-22-33-44-55", "02:11:22:33:44:55"))
        #expect(!MACAddress.equal("02-11-22-33-44-55", "02:11:22:33:44:56"))
    }

    @Test func rejectsAMACUsedOnAnotherNetwork() {
        let foreign = lease("Fremd", "10.8.1.7", "02:11:22:33:44:55", network: .byod)
        let snapshot = ReservationSnapshot(managed: [LeaseNetwork.byod.rawValue: [foreign]])
        let review = ReservationPreparation.review(draft(), snapshot: snapshot)
        #expect(review.macOwner?.hostname == "Fremd")
    }
}
