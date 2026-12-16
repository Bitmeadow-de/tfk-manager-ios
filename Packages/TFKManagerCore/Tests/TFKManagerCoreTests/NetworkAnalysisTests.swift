import Foundation
import Testing
@testable import TFKManagerCore

struct NetworkAnalysisTests {
    private func staticLease(_ name: String, _ ip: String, _ mac: String, network: LeaseNetwork = .green) -> Lease {
        Lease(network: network.rawValue, ip: ip, mac: mac, hostname: name, kind: .staticReservation)
    }

    private func dynamicLease(_ name: String, _ ip: String, _ mac: String, network: LeaseNetwork = .green) -> Lease {
        Lease(network: network.rawValue, ip: ip, mac: mac, hostname: name, kind: .dynamic, isOnline: true, status: "active")
    }

    private func event(_ action: String, _ src: String, _ dst: String, at time: String = "2026-12-16T12:00:00+01:00") -> FirewallEvent {
        FirewallEvent(
            timestamp: time,
            action: action,
            direction: "in",
            interface: "lan",
            protocolName: "tcp",
            source: src,
            destination: dst,
            label: "",
            count: "1"
        )
    }

    @Test func countsActivityAndRiskForKnownDevices() {
        let statics = [
            staticLease("whiteboard", "10.20.0.10", "00:1A:2B:3C:4D:01"),
            staticLease("idle", "10.20.0.11", "00:1A:2B:3C:4D:02")
        ]
        let dynamics = [
            dynamicLease("schueler-ipad", "10.20.0.10", "00:1A:2B:3C:4D:01"),
            dynamicLease("unbekannt", "10.20.0.200", "AA:BB:CC:00:00:01")
        ]
        let events = [
            event("pass", "10.20.0.10:50000", "1.1.1.1:443"),
            event("block", "10.20.0.10:50001", "10.20.0.1:22"),
            event("block", "10.20.0.10:50002", "10.20.0.1:22"),
            event("rdr", "10.20.0.10:80", "10.20.0.1:8080"),
            event("pass", "10.20.0.200:40000", "8.8.8.8:53")
        ]
        let report = NetworkAnalysis.analyze(statics: statics, dynamics: dynamics, events: events)

        let board = report.activeDevices.first { $0.ip.description == "10.20.0.10" }
        #expect(board?.name == "whiteboard")
        #expect(board?.corroborated == true)
        #expect(board?.confidence == .high)
        #expect(board?.passed == 1)
        #expect(board?.blocked == 2)
        #expect(board?.risk == 12)
        #expect(board?.blockedDestinations["10.20.0.1"] == 2)
        #expect(board?.lastSeen == "2026-12-16T12:00:00+01:00")

        #expect(report.inactiveStaticCount == 1)
        #expect(report.observedEvents == 5)
        let dynamicDevice = report.activeDevices.first { $0.ip.description == "10.20.0.200" }
        #expect(dynamicDevice?.segment == 3)
        #expect(dynamicDevice?.confidence == .medium)

        let staticGreen = report.segments.first { $0.segment == 0 }
        #expect(staticGreen?.known == 2)
        #expect(staticGreen?.active == 1)
        #expect(staticGreen?.blocks == 2)
        #expect(staticGreen?.averageRisk == 12)
        #expect(staticGreen?.title == "Static Grünes Netz")
        #expect(report.segments.count == 6)
    }

    @Test func flagsUnknownPrivateAddressesButNotNetworkOrRouterAddresses() {
        let events = [
            event("block", "10.20.0.99:1234", "10.20.0.1:22"),
            event("block", "10.20.0.99:1235", "10.20.0.1:22"),
            event("block", "10.20.0.1:1", "10.20.0.99:2"),
            event("block", "10.20.0.255:1", "10.20.0.99:3"),
            event("block", "8.8.8.8:53", "10.20.0.99:4")
        ]
        let report = NetworkAnalysis.analyze(statics: [], dynamics: [], events: events)
        #expect(report.unknownAddresses.map(\.ip.description) == ["10.20.0.99"])
        #expect(report.unknownAddresses.first?.blocked == 5)
        #expect(report.unknownAddresses.first?.passed == 0)
        #expect(report.activeDevices.isEmpty)
    }

    @Test func lowConfidenceDevicesGetExtraRiskAndSortFirst() {
        let dynamics = [
            dynamicLease("", "10.20.0.50", ""),
            dynamicLease("", "10.20.0.51", "")
        ]
        let events = [
            event("block", "10.20.0.50:1", "1.1.1.1:80"),
            event("block", "10.20.0.50:2", "1.1.1.1:80"),
            event("block", "10.20.0.51:1", "1.1.1.1:80"),
            event("pass", "10.20.0.51:2", "1.1.1.1:443")
        ]
        let report = NetworkAnalysis.analyze(statics: [], dynamics: dynamics, events: events)
        #expect(report.activeDevices.first?.ip.description == "10.20.0.50")
        #expect(report.activeDevices.first?.confidence == .low)
        #expect(report.activeDevices.first?.risk == 14)
    }
}
