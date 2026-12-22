import Foundation
import Testing
@testable import TFKManagerCore

struct RouterNetworksTests {
    /// The same cases run in the IServ package and the desktop app.
    @Test func sharedCases() throws {
        let url = try #require(Bundle.module.url(forResource: "networks", withExtension: "json", subdirectory: "Fixtures"))
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url))
        for testCase in try #require(json as? [[String: Any]]) {
            let name = testCase["name"] as? String ?? ""
            let merged = RouterNetworks.merge(
                RouterNetworks.interfaces(fromList: ["rows": testCase["rows"] ?? [Any]()]),
                leaseAPI: RouterNetworks.interfaces(fromStatic: testCase["static"])
            )
            let result = RouterNetworks.detect(
                RouterNetworks.naming(merged, byDynamicLeases: ["rows": testCase["dynamic"] ?? [Any]()])
            )
            let expected = try #require(testCase["expect"] as? [Any]).map { $0 as? String }
            let ambiguous = try #require(testCase["ambiguous"] as? [Int]).map { LeaseNetwork.allCases[$0] }
            #expect(result.confirmed, "\(name)")
            #expect(LeaseNetwork.allCases.map { result.ifaces[$0] } == expected, "\(name)")
            #expect(result.ambiguous == ambiguous, "\(name)")
        }
    }

    @Test func routersWithoutNamesStayUnconfirmed() {
        let result = RouterNetworks.detect(
            RouterNetworks.interfaces(fromStatic: ["lan": [Any](), "opt4": [Any]()])
        )
        #expect(!result.confirmed)
        #expect(result.network(for: "opt4") == .byod)
        let chosen = RouterNetworks.chosen([.green: "opt4", .byod: "gone"], interfaces: result.interfaces)
        #expect(chosen.confirmed)
        #expect(chosen.ifaces == [.green: "opt4"])
    }

    @Test func leasesFollowTheRecognisedInterfaces() throws {
        let data = Data("""
        {"opt2":{"name":"Gruen","leases":{"0":{"hostname":"pc","ip":"10.0.0.1","mac":"00:11:22:33:44:55"}}},
         "opt4":{"name":"Verwaltung","leases":{"0":{"hostname":"x","ip":"10.5.0.1","mac":"00:11:22:33:44:56"},
                 "1":{"hostname":"kaputt","ip":"10.5.0.2"}}},
         "opt7":{"name":"WLANBYOD","leases":{}}}
        """.utf8)
        let networks = RouterNetworks.detect(
            RouterNetworks.interfaces(fromStatic: try JSONSerialization.jsonObject(with: data))
        )
        let snapshot = try LeaseParser.parseReservationSnapshot(data, networks: networks)
        #expect(snapshot.managed["Grünes Netz"]?.count == 1)
        #expect(snapshot.managed["BYOD"]?.isEmpty == true)
        #expect(snapshot.other.map(\.hostname) == ["x"], "opt4 is another network here; its broken row is skipped")
        #expect(networks.ifaces[.byod] == "opt7")
        let dynamic = Data(#"{"rows":[{"iface":"WLANBYOD","ip":"10.7.0.1","mac":"00:11:22:33:44:57"}]}"#.utf8)
        #expect(try LeaseParser.parseDynamic(dynamic, networks: networks).first?.network == "BYOD")
    }
}
