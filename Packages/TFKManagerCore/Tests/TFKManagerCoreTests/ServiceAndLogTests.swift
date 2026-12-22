import Foundation
import Testing
@testable import TFKManagerCore

struct ServiceAndLogTests {
    @Test func parsesServicesAndFlags() throws {
        let data = Data("""
        {"rows":[
          {"id":"dhcpd","name":"dhcpd","description":"DHCP","running":1,"locked":1},
          {"id":"nginx","name":"nginx","description":"Web","running":"true","locked":0},
          {"name":"kein-id"}
        ]}
        """.utf8)
        let services = try ServiceParser.parse(data)
        #expect(services.map(\.id) == ["dhcpd", "nginx"])
        #expect(services[0].running && services[0].locked)
        #expect(services[1].running && !services[1].locked)
        #expect(!services[0].canStop)
        #expect(services[1].canStop)
        #expect(!ServiceAction.stop.isAvailable(services[0]))
        #expect(ServiceAction.restart.isAvailable(services[0]))
        #expect(ServiceAction.start.isAvailable(ApplianceService(id: "x", name: "x", description: "", running: false, locked: false)))
    }

    @Test func rejectsMissingServiceRowsAndUnsafeIDs() {
        #expect(throws: ServiceParserError.missingServiceList) {
            try ServiceParser.parse(Data("{}".utf8))
        }
        #expect(ServiceParser.isValidID("dhcpd"))
        #expect(ServiceParser.isValidID("os-dhcp-server"))
        #expect(!ServiceParser.isValidID(""))
        #expect(!ServiceParser.isValidID(".."))
        #expect(ServiceParser.isValidID("dpinger/WAN"))
        #expect(!ServiceParser.isValidID("a/../b"))
        #expect(!ServiceParser.isValidID("a//b"))
        #expect(!ServiceParser.isValidID("a b"))
        #expect(!SystemLogCatalog.isValidName("../etc/passwd"))
        #expect(SystemLogCatalog.isValidName("dhcpd"))
    }

    @Test func wholeFileLogsNeverSendASearchPhrase() throws {
        let filterData = SystemLogCatalog.requestBody(log: "filter", page: 2, count: 100, severity: "Error", search: "  blocked ")
        let filter = try #require(JSONSerialization.jsonObject(with: filterData) as? [String: Any])
        #expect(filter["current"] as? Int == 2)
        #expect(filter["searchPhrase"] as? String == "")
        #expect(filter["severity"] as? String == "Error")

        let systemData = SystemLogCatalog.requestBody(log: "system", page: 0, count: 999, severity: "any", search: " sshd ")
        let system = try #require(JSONSerialization.jsonObject(with: systemData) as? [String: Any])
        #expect(system["current"] as? Int == 1)
        #expect(system["rowCount"] as? Int == 500)
        #expect(system["searchPhrase"] as? String == "sshd")
    }

    @Test func parsesRowsUnescapesAndReadsTotal() throws {
        let data = Data("""
        {"total":"1200","rows":[
          {"timestamp":"2026-12-16T10:00:00+01:00","severity":"Notice","process_name":"dhcpd","line":"  DHCPACK &amp;lt;10.0.0.2&amp;gt; &amp;quot;ok&amp;quot;  "},
          {"timestamp":1,"severity":"Error","line":"x"}
        ]}
        """.utf8)
        let (entries, total) = try SystemLogParser.parse(data)
        #expect(total == 1200)
        #expect(entries.count == 2)
        #expect(entries[0].line == "DHCPACK &lt;10.0.0.2&gt; &quot;ok&quot;")
        #expect(entries[0].process == "dhcpd")
        #expect(entries[1].timestamp == "1")
        #expect(entries[0].matches("dhcpack"))
        #expect(!entries[0].matches("sshd"))
    }

    @Test func missingRowsIsReportedAsUnreadable() {
        #expect(throws: SystemLogError.missingRows) {
            try SystemLogParser.parse(Data("{}".utf8))
        }
        #expect(throws: SystemLogError.invalidJSON) {
            try SystemLogParser.parse(Data("<html>login</html>".utf8))
        }
    }

    @Test func exportsLogLinesAsQuotedSemicolonCSV() {
        let entries = [
            LogEntry(timestamp: "2026-12-16T10:00:00+01:00", severity: "Notice", process: "dhcpd", line: "a;b \"quoted\""),
            LogEntry(timestamp: "t", severity: "Error", process: "p", line: "plain")
        ]
        let document = SystemLogCSV.document(entries)
        #expect(document.hasPrefix("Time;Severity;Process;Message\n"))
        #expect(document.contains("Notice;dhcpd;\"a;b \"\"quoted\"\"\"\n"))
        #expect(document.contains("Error;p;plain\n"))
    }
}
