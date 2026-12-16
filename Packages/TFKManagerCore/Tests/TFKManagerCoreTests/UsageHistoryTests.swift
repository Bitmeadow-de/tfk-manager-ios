import Foundation
import Testing
@testable import TFKManagerCore

struct UsageHistoryTests {
    private var utc: TimeZone { TimeZone(secondsFromGMT: 0)! }

    @Test func formatsRowsLikeTheDesktopClient() throws {
        let range = try #require(AddressRange(start: "10.0.0.1", end: "10.0.0.100"))
        let usage = NetworkUsageCalculator.usage(
            range: range,
            statics: [Lease(network: "Grünes Netz", ip: "10.0.0.2", mac: "AA", hostname: "", kind: .staticReservation)],
            dynamic: [Lease(network: "Grünes Netz", ip: "10.0.0.3", mac: "BB", hostname: "", kind: .dynamic, status: "active")]
        )
        let timestamp = Date(timeIntervalSince1970: 1_766_000_000)
        let sample = UsageSample(timestamp: timestamp, network: "Grünes Netz", usage: usage)
        #expect(UsageHistoryCSV.line(for: sample, timeZone: utc) == "2025-12-17 19:33;Grünes Netz;2;100;1;1;0")
    }

    @Test func writesHeaderOnceAndEndsWithNewline() {
        let range = AddressRange(start: IPv4Address("10.0.0.1")!, end: IPv4Address("10.0.0.10")!)
        let usage = NetworkUsageCalculator.usage(range: range, statics: [], dynamic: [])
        let sample = UsageSample(timestamp: Date(timeIntervalSince1970: 0), network: "BYOD", usage: usage)
        let document = UsageHistoryCSV.document([sample], timeZone: utc)
        let lines = document.split(separator: "\n")
        #expect(lines.count == 2)
        #expect(lines[0] == Substring(UsageHistoryCSV.header))
        #expect(lines[1].hasSuffix(";BYOD;0;10;0;0;0"))
    }
}
