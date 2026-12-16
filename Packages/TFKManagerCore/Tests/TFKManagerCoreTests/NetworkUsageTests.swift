import Foundation
import Testing
@testable import TFKManagerCore

struct NetworkUsageTests {
    private func range(_ start: String, _ end: String) throws -> AddressRange {
        try #require(AddressRange(start: start, end: end))
    }

    private func staticLease(_ ip: String, mac: String, hostname: String = "") -> Lease {
        Lease(network: "Grünes Netz", ip: ip, mac: mac, hostname: hostname, kind: .staticReservation)
    }

    private func dynamicLease(_ ip: String, mac: String, status: String = "active", online: Bool = true) -> Lease {
        Lease(network: "Grünes Netz", ip: ip, mac: mac, hostname: "", kind: .dynamic, isOnline: online, status: status)
    }

    @Test func countsOnlyAddressesInsideTheRange() throws {
        let usage = NetworkUsageCalculator.usage(
            range: try range("10.0.0.10", "10.0.0.20"),
            statics: [staticLease("10.0.0.5", mac: "AA:AA:AA:AA:AA:AA"), staticLease("10.0.0.12", mac: "BB:BB:BB:BB:BB:BB")],
            dynamic: [dynamicLease("10.0.0.13", mac: "CC:CC:CC:CC:CC:CC"), dynamicLease("10.0.1.1", mac: "DD:DD:DD:DD:DD:DD")]
        )
        #expect(usage.capacity == 11)
        #expect(usage.used == 2)
        #expect(usage.statics == 1)
        #expect(usage.dynamic == 1)
        #expect(usage.free == 9)
    }

    @Test func ignoresDynamicRowsThatDoNotHoldAnAddress() throws {
        let usage = NetworkUsageCalculator.usage(
            range: try range("10.0.0.1", "10.0.0.10"),
            statics: [],
            dynamic: [
                dynamicLease("10.0.0.2", mac: "AA:AA:AA:AA:AA:AA", status: "released"),
                dynamicLease("10.0.0.3", mac: "BB:BB:BB:BB:BB:BB", status: "expired"),
                dynamicLease("10.0.0.4", mac: "CC:CC:CC:CC:CC:CC", status: "active")
            ]
        )
        #expect(usage.dynamic == 1)
        #expect(usage.used == 1)
    }

    @Test func detectsClashWhenAnotherMACReceivesAReservedAddress() throws {
        let usage = NetworkUsageCalculator.usage(
            range: try range("10.0.0.1", "10.0.0.10"),
            statics: [staticLease("10.0.0.2", mac: "AA:AA:AA:AA:AA:AA")],
            dynamic: [
                dynamicLease("10.0.0.2", mac: "aa:aa:aa:aa:aa:aa"),
                dynamicLease("10.0.0.2", mac: "FF:FF:FF:FF:FF:FF")
            ]
        )
        #expect(usage.used == 1)
        #expect(usage.dynamic == 2)
        #expect(usage.clashes == 1)
    }

    @Test func reportsWarningAndDangerAtDesktopThresholds() throws {
        let range = try range("10.0.0.0", "10.0.0.99")
        let statics = (0..<85).map { staticLease("10.0.0.\($0)", mac: String(format: "AA:AA:AA:AA:AA:%02X", $0)) }
        let warning = NetworkUsageCalculator.usage(range: range, statics: statics, dynamic: [])
        #expect(warning.percent == 85)
        #expect(warning.level == .warning)

        let crowded = (0..<95).map { staticLease("10.0.0.\($0)", mac: String(format: "BB:BB:BB:BB:BB:%02X", $0)) }
        let danger = NetworkUsageCalculator.usage(range: range, statics: crowded, dynamic: [])
        #expect(danger.percent == 95)
        #expect(danger.level == .danger)
    }

    @Test func rejectsReversedOrMalformedRanges() {
        #expect(AddressRange(start: "10.0.0.20", end: "10.0.0.10") == nil)
        #expect(AddressRange(start: "10.0.0.1", end: "10.0.0.999") == nil)
        #expect(AddressRange(start: "10.0.0", end: "10.0.0.10") == nil)
        #expect(AddressRange(start: "10.0.0.1", end: "10.0.0.1")?.capacity == 1)
    }
}
