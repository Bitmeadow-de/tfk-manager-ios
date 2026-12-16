import Foundation
import Testing
@testable import TFKManagerCore

struct FirewallEventTests {
    @Test func parsesSseDataLineWithPortsAndIgnoresOtherPayloads() throws {
        let line = Data("data:{\"__timestamp__\":\"2026-12-16T12:00:00+01:00\",\"action\":\"pass\",\"dir\":\"in\",\"interface\":\"lan\",\"protoname\":\"tcp\",\"src\":\"10.20.0.12\",\"srcport\":\"51234\",\"dst\":\"1.1.1.1\",\"dstport\":\"443\",\"label\":\"LAN net\",\"counter\":\"3\"}\n".utf8)
        let event = try #require(FirewallEventParser.parse(line: line, sequence: 7))
        #expect(event.source == "10.20.0.12:51234")
        #expect(event.destination == "1.1.1.1:443")
        #expect(event.label == "LAN net")
        #expect(event.count == "3")
        #expect(event.sequence == 7)
        #expect(event.searchText.contains("lan net"))

        #expect(FirewallEventParser.parse(line: Data("data:{\"foo\":1}\n".utf8)) == nil)
        #expect(FirewallEventParser.parse(line: Data("event: message\n".utf8)) == nil)
        #expect(FirewallEventParser.parse(line: Data("data:not json\n".utf8)) == nil)
    }

    @Test func chunksSplitAcrossLinesAreReassembled() throws {
        var buffer = FirewallStreamBuffer()
        let first = try buffer.append(Data("data:{\"action\":\"block\"}\ndata:{\"act".utf8))
        #expect(first == [Data("data:{\"action\":\"block\"}\n".utf8)])
        let second = try buffer.append(Data("ion\":\"pass\"}\n".utf8))
        #expect(second == [Data("data:{\"action\":\"pass\"}\n".utf8)])
        #expect(try #require(FirewallEventParser.parse(line: second[0])).action == "pass")
    }

    @Test func oversizedLineIsRejected() {
        var buffer = FirewallStreamBuffer(maxLineBytes: 8)
        #expect(throws: FirewallStreamBuffer.Failure.lineTooLong) {
            try buffer.append(Data("data:{\"action\":\"pass\"}".utf8))
        }
    }

    @Test func filtersSplitPassBlockAndRedirect() {
        let event = { action in
            FirewallEventParser.event(from: ["action": action])!
        }
        #expect(FirewallLogFilter.all.matches(event("rdr")))
        #expect(FirewallLogFilter.pass.matches(event("pass")))
        #expect(FirewallLogFilter.block.matches(event("block")))
        #expect(FirewallLogFilter.block.matches(event("drop")))
        #expect(!FirewallLogFilter.pass.matches(event("block")))
        #expect(FirewallLogFilter.redirect.matches(event("rdr")))
        #expect(FirewallLogFilter.allCases.count == 4)
    }
}
