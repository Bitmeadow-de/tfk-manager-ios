import Foundation
import Testing
@testable import TFKManagerCore

struct InventoryTests {
    @Test func parsesReorderedQuotedColumnsWithBOM() throws {
        let text = "\u{feff}Geraet;IP-Adresse;MAC\n\"Desk;1\";10.0.0.1;00-11-22-33-44-55\n"
        let (rows, ignored) = try InventoryCSV.parse(text)
        #expect(ignored.isEmpty)
        #expect(rows == [InventoryEntry(name: "Desk;1", ip: "10.0.0.1", mac: "00:11:22:33:44:55")])
    }

    @Test func reportsRowsWithMissingOrInvalidFields() throws {
        let text = """
        Name;IP;MAC
        ;10.0.0.1;00:11:22:33:44:55
        Drucker;10.0.0.999;00:11:22:33:44:55
        Beamer;10.0.0.2;00:11:22:33:44
        Tablett;10.0.0.3;00:11:22:33:44:56
        """
        let (rows, ignored) = try InventoryCSV.parse(text)
        #expect(rows.count == 1)
        #expect(ignored.map(\.line) == [2, 3, 4])
        #expect(ignored[0].reason.contains("Name"))
        #expect(ignored[1].reason.contains("invalid IP"))
        #expect(ignored[2].reason.contains("invalid MAC"))
    }

    @Test func trimsFieldsAndKeepsLineNumbersAcrossBlankLinesAndQuotedBreaks() throws {
        let text = "Name ; IP ; MAC\r\n\r\n PC01 ; 10.0.0.1 ;00:11:22:33:44:55 \r\n\"Raum\n2\";10.0.0.2;00:11:22:33:44:56\r\nX;bad;00:11:22:33:44:57\r\n"
        let (rows, ignored) = try InventoryCSV.parse(text)
        #expect(rows.first == InventoryEntry(name: "PC01", ip: "10.0.0.1", mac: "00:11:22:33:44:55"))
        #expect(rows.last?.name == "Raum\n2")
        #expect(ignored.map(\.line) == [6])
    }

    @Test func readsExcelFilesInWindows1252() throws {
        let bytes = Data([0x4E, 0x61, 0x6D, 0x65, 0x3B, 0xFC]) // "Name;ü"
        #expect(InventoryCSV.decode(bytes) == "Name;ü")
        #expect(InventoryCSV.decode(Data("Name;ü".utf8)) == "Name;ü")
    }

    @Test func rejectsAFileWithoutTheRequiredHeaders() {
        #expect(throws: InventoryCSVError.missingColumn("Name")) {
            try InventoryCSV.parse("IP;MAC\n10.0.0.1;00:11:22:33:44:55\n")
        }
    }

    @Test func classifiesAddedConflictAndSameRows() throws {
        let incoming = try InventoryCSV.parse("""
        Name;IP-Adresse;MAC
        New;10.0.0.10;00:11:22:33:44:10
        Moved;10.0.0.11;00:11:22:33:44:11
        Same;10.0.0.12;00:11:22:33:44:12
        """).rows
        let existing = try InventoryCSV.parse("""
        MAC;Name;IP
        00:11:22:33:44:11;Moved;10.0.0.21
        00:11:22:33:44:12;Same;10.0.0.12
        """).rows

        let rows = InventoryComparison.compare(incoming: incoming, existing: existing)
        #expect(rows.count == 3)
        #expect(rows[0].status == .added)
        #expect(rows[1].status == .conflict)
        #expect(rows[1].existing.map(\.ip) == ["10.0.0.21"])
        #expect(rows[2].status == .same)
        #expect(InventoryComparison.summary(rows).map(\.status) == [.added, .conflict, .same])
    }

    @Test func flagsRepeatedRowsAndExistingOnlyRows() throws {
        let incoming = try InventoryCSV.parse("""
        Name;IP;MAC
        Doppelt;10.0.0.10;00:11:22:33:44:10
        Doppelt;10.0.0.11;00:11:22:33:44:11
        """).rows
        let existing = [InventoryEntry(name: "Alt", ip: "10.0.0.50", mac: "00:11:22:33:44:50")]

        let rows = InventoryComparison.compare(incoming: incoming, existing: existing)
        #expect(rows.map(\.status) == [.added, .duplicate, .missing])
    }

    @Test func listsExistingRowsWhenNoIncomingFileIsLoaded() {
        let existing = [InventoryEntry(name: "Alt", ip: "10.0.0.50", mac: "00:11:22:33:44:50")]
        let rows = InventoryComparison.compare(incoming: nil, existing: existing)
        #expect(rows.map(\.status) == [.existing])
    }
}
