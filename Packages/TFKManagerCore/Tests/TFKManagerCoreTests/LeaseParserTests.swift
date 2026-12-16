import Foundation
import Testing
@testable import TFKManagerCore

struct LeaseParserTests {
    @Test func parsesStaticBucketsAndOptionalPeripherals() throws {
        let data = Data(#"{"rows":{"lan":{"name":"Gruen","leases":{"0":{"hostname":"Desk","ip":"10.0.0.1","mac":"00:11:22:33:44:55"}}},"opt4":{"name":"WLANBYOD","leases":{}}}}"#.utf8)
        let leases = try LeaseParser.parseStatic(data)
        #expect(leases.count == 1)
        #expect(leases[0].network == "Grünes Netz")
        #expect(leases[0].hostname == "Desk")
        #expect(leases[0].mac == "00:11:22:33:44:55")
        #expect(leases[0].kind == .staticReservation)
    }

    @Test func parsesDynamicRowsNormalizesAliasesAndDeduplicates() throws {
        let data = Data(#"{"rows":[{"iface":"WLANBYOD","ip":"10.7.0.1","mac":"aa:bb:cc:dd:ee:ff","hostname":"Phone","online":"1"},{"iface":"WLANBYOD","ip":"10.7.0.1","mac":"AA:BB:CC:DD:EE:FF","hostname":"Phone","online":true}]}"#.utf8)
        let leases = try LeaseParser.parseDynamic(data)
        #expect(leases.count == 1)
        #expect(leases[0].network == "BYOD")
        #expect(leases[0].isOnline == true)
        #expect(leases[0].kind == .dynamic)
    }

    @Test func missingManagedStaticBucketIsRejected() {
        let data = Data(#"{"opt4":[]}"#.utf8)
        #expect(throws: LeaseParserError.missingStaticNetwork("Grünes Netz")) {
            try LeaseParser.parseStatic(data)
        }
    }

    @Test func optionalPeripheralsAndEmptyDynamicRowsAreAllowed() throws {
        let staticData = Data(#"{"lan":[],"opt4":[]}"#.utf8)
        let dynamicData = Data(#"{"rows":[]}"#.utf8)
        #expect(try LeaseParser.parseStatic(staticData).isEmpty)
        #expect(try LeaseParser.parseDynamic(dynamicData).isEmpty)
    }

    @Test func snapshotSeparatesManagedNetworksFromOtherInterfaces() throws {
        let data = Data("""
        {"rows":{
          "lan":{"leases":[{"hostname":"aula","ip":"10.20.0.10","mac":"00:aa:bb:cc:dd:01"}]},
          "opt4":{"leases":[]},
          "opt8":{"leases":[{"hostname":"gaeste-ap","ip":"10.90.0.2","mac":"00:aa:bb:cc:dd:02"}]}
        }}
        """.utf8)
        let snapshot = try LeaseParser.parseReservationSnapshot(data)
        #expect(snapshot.managed["Grünes Netz"]?.count == 1)
        #expect(snapshot.managed["BYOD"]?.isEmpty == true)
        #expect(snapshot.other.map(\.hostname) == ["gaeste-ap"])
        #expect(throws: LeaseParserError.missingStaticNetwork("BYOD")) {
            try LeaseParser.parseReservationSnapshot(Data(#"{"rows":{"lan":[]}}"#.utf8))
        }
    }
}
