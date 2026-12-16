import Foundation
import Testing
@testable import TFKManagerCore

struct UpdatesTests {
    private func entry(_ time: String, _ line: String) -> LogEntry {
        LogEntry(timestamp: time, severity: "Notice", process: "pkg", line: line)
    }

    @Test func parsesPackageMessages() throws {
        let upgraded = try #require(UpdatesParser.packageChange(time: "t", message: "php82 upgraded: 8.2.27 -> 8.2.35_1"))
        #expect(upgraded.package == "php82")
        #expect(upgraded.kind == .upgraded)
        #expect(upgraded.from == "8.2.27")
        #expect(upgraded.to == "8.2.35_1")
        #expect(UpdatesParser.packageChange(time: "t", message: "os-foo-1.2 deinstalled")?.kind == .removed)
        #expect(UpdatesParser.packageChange(time: "t", message: "os-foo-1.2 installed")?.package == "os-foo-1.2")
        #expect(UpdatesParser.packageChange(time: "t", message: "x downgraded: 2 -> 1")?.kind == .downgraded)
        #expect(UpdatesParser.packageChange(time: "t", message: "Invoked with name=['os-tfk-base'] state=latest") == nil)
    }

    @Test func mergesDedupesAndSortsNewestFirst() {
        let changes = UpdatesParser.packageChanges(batches: [
            [entry("2026-10-26T08:36:58", "php82 upgraded: 8.2.27 -> 8.2.35_1")],
            [
                entry("2026-10-26T20:03:29", "os-tfk-dhcp upgraded: 1.0.2 -> 1.0.4"),
                entry("2026-10-26T08:36:58", "php82 upgraded: 8.2.27 -> 8.2.35_1")
            ]
        ])
        #expect(changes.count == 2)
        #expect(changes[0].package == "os-tfk-dhcp")
    }

    @Test func readsAuditConfigChanges() throws {
        let first = try #require(UpdatesParser.configChange(
            time: "t",
            line: " user tfkconfapiuser@10.6.168.2 changed configuration to /conf/backup/config-1.xml in /api/firewall/filter/add_rule /api/firewall/filter/add_rule made changes"
        ))
        #expect(first.user == "tfkconfapiuser@10.6.168.2")
        #expect(first.detail == "/api/firewall/filter/add_rule made changes")

        let second = try #require(UpdatesParser.configChange(
            time: "t",
            line: "user (root) changed configuration to /conf/backup/c.xml in /usr/local/x/register_plugin.php Registered plugin \"os-tfk-base\"."
        ))
        #expect(second.detail == "/usr/local/x/register_plugin.php Registered plugin \"os-tfk-base\".")
        #expect(UpdatesParser.configChange(time: "t", line: "user soeren authenticated successfully for WebGui") == nil)
    }

    @Test func readsProductFields() throws {
        let info = Data(#"{"versions":["Schulrouter Plus 4 based on OPNsense 24.7.12_4-amd64","FreeBSD 14.1-RELEASE-p6"]}"#.utf8)
        let time = Data(#"{"uptime":"29 Tage","config":"Sat Dec 5 23:03:26 CET 2026"}"#.utf8)
        let facts = try UpdatesParser.productFacts(infoData: info, timeData: time)
        #expect(facts.count == 4)
        #expect(facts[0] == ProductFact(kind: .version, value: "Schulrouter Plus 4 based on OPNsense 24.7.12_4-amd64"))
        #expect(facts[3] == ProductFact(kind: .lastConfigChange, value: "Sat Dec 5 23:03:26 CET 2026"))
        #expect(throws: UpdatesParserError.invalidJSON) {
            try UpdatesParser.productFacts(infoData: Data("bad".utf8), timeData: time)
        }
    }
}
