import Foundation

/// One row of an inventory export (the CSV the school hands over).
public struct InventoryEntry: Hashable, Sendable {
    public let name: String
    public let ip: String
    public let mac: String

    public init(name: String, ip: String, mac: String) {
        self.name = name
        self.ip = ip
        self.mac = mac
    }
}

/// Row that could not be used, kept so the import can explain itself.
public struct InventoryIgnoredRow: Hashable, Sendable {
    public let line: Int
    public let reason: String
    public let raw: String

    public init(line: Int, reason: String, raw: String) {
        self.line = line
        self.reason = reason
        self.raw = raw
    }
}

public enum InventoryCSVError: Error, Equatable {
    case missingColumn(String)
}

public enum InventoryCSV {
    /// Semicolon separated, tolerant of column order and BOM. Mirrors `inventory::parse`.
    public static func parse(_ text: String) throws -> (rows: [InventoryEntry], ignored: [InventoryIgnoredRow]) {
        let clean = text.hasPrefix("\u{feff}") ? String(text.dropFirst()) : text
        let lines = clean.split(whereSeparator: \.isNewline).map(String.init)
        guard let headerLine = lines.first else { return ([], []) }
        let headers = split(headerLine).map { $0.trimmingCharacters(in: .whitespaces) }

        func column(_ aliases: [String]) throws -> Int {
            guard let index = headers.firstIndex(where: { header in
                aliases.contains { $0.caseInsensitiveCompare(header) == .orderedSame }
            }) else {
                throw InventoryCSVError.missingColumn(aliases[0])
            }
            return index
        }

        let nameColumn = try column(["Name", "Geraet"])
        let ipColumn = try column(["IP", "IP-Adresse", "IPAdresse"])
        let macColumn = try column(["MAC", "MAC-Adresse", "MACAdresse"])

        var rows: [InventoryEntry] = []
        var ignored: [InventoryIgnoredRow] = []
        for (offset, line) in lines.dropFirst().enumerated() where !line.trimmingCharacters(in: .whitespaces).isEmpty {
            let fields = split(line)
            let lineNumber = offset + 2
            let rawName = field(fields, nameColumn)
            let rawIP = field(fields, ipColumn)
            let normalizedMAC = field(fields, macColumn)
                .replacingOccurrences(of: "-", with: ":")
                .uppercased()

            var missing: [String] = []
            if rawName.isEmpty { missing.append("Name") }
            if rawIP.isEmpty { missing.append("IP") }
            if normalizedMAC.isEmpty { missing.append("MAC") }

            if !missing.isEmpty {
                ignored.append(.init(line: lineNumber, reason: "missing: \(missing.joined(separator: ", "))", raw: line))
            } else if !isMAC(normalizedMAC) {
                ignored.append(.init(line: lineNumber, reason: "invalid MAC \(normalizedMAC)", raw: line))
            } else if !isIPv4(rawIP) {
                ignored.append(.init(line: lineNumber, reason: "invalid IP \(rawIP)", raw: line))
            } else {
                rows.append(InventoryEntry(name: rawName, ip: rawIP, mac: normalizedMAC))
            }
        }
        return (rows, ignored)
    }

    private static func field(_ fields: [String], _ index: Int) -> String {
        index < fields.count ? fields[index] : ""
    }

    private static func isMAC(_ value: String) -> Bool {
        let parts = value.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 6 else { return false }
        return parts.allSatisfy { part in
            part.count == 2 && part.allSatisfy(\.isHexDigit)
        }
    }

    private static func isIPv4(_ value: String) -> Bool {
        IPv4Address(value) != nil
    }

    /// Splits one CSV line on `;`, honouring double quotes and `""` escapes.
    static func split(_ line: String) -> [String] {
        var fields: [String] = []
        var current = ""
        var quoted = false
        var index = line.startIndex
        while index < line.endIndex {
            let character = line[index]
            if quoted {
                if character == "\"" {
                    let next = line.index(after: index)
                    if next < line.endIndex, line[next] == "\"" {
                        current.append("\"")
                        index = next
                    } else {
                        quoted = false
                    }
                } else {
                    current.append(character)
                }
            } else if character == "\"" {
                quoted = true
            } else if character == ";" {
                fields.append(current)
                current = ""
            } else {
                current.append(character)
            }
            index = line.index(after: index)
        }
        fields.append(current)
        return fields
    }
}

/// How an incoming row relates to the leases currently configured on the appliance.
public enum InventoryStatus: String, CaseIterable, Sendable, Equatable {
    case incoming
    case existing
    case added
    case conflict
    case same
    case duplicate
    case missing
}

public struct InventoryComparisonRow: Identifiable, Sendable {
    public let entry: InventoryEntry
    public let status: InventoryStatus
    /// Existing reservations that clash with this row (only for `.conflict`).
    public let existing: [InventoryEntry]

    public var id: String { "\(status.rawValue)|\(entry.mac)|\(entry.ip)|\(entry.name)" }

    public init(entry: InventoryEntry, status: InventoryStatus, existing: [InventoryEntry] = []) {
        self.entry = entry
        self.status = status
        self.existing = existing
    }
}

public enum InventoryComparison {
    /// Same matching rules as the desktop client: a row matches existing reservations by name,
    /// MAC or IP; repeats inside the incoming list are flagged as duplicates.
    public static func compare(
        incoming: [InventoryEntry]?,
        existing: [InventoryEntry]?
    ) -> [InventoryComparisonRow] {
        let incomingRows = incoming ?? []
        let existingRows = existing ?? []
        guard !incomingRows.isEmpty || !existingRows.isEmpty else { return [] }

        var names: [String: [Int]] = [:]
        var macs: [String: [Int]] = [:]
        var ips: [String: [Int]] = [:]
        for (index, row) in existingRows.enumerated() {
            if !row.name.isEmpty { names[row.name, default: []].append(index) }
            macs[row.mac, default: []].append(index)
            ips[row.ip, default: []].append(index)
        }

        var seenNames = Set<String>()
        var seenMACs = Set<String>()
        var seenIPs = Set<String>()
        var used = Set<Int>()
        var rows: [InventoryComparisonRow] = []

        for row in incomingRows {
            var ids: [Int] = []
            ids.append(contentsOf: names[row.name] ?? [])
            ids.append(contentsOf: macs[row.mac] ?? [])
            ids.append(contentsOf: ips[row.ip] ?? [])
            let unique = Array(Set(ids)).sorted()
            used.formUnion(unique)

            let repeated = (!row.name.isEmpty && seenNames.contains(row.name))
                || seenMACs.contains(row.mac)
                || seenIPs.contains(row.ip)
            if !repeated {
                if !row.name.isEmpty { seenNames.insert(row.name) }
                seenMACs.insert(row.mac)
                seenIPs.insert(row.ip)
            }

            let status: InventoryStatus
            if repeated {
                status = .duplicate
            } else if existing == nil {
                status = .incoming
            } else if unique.isEmpty {
                status = .added
            } else if unique.count == 1,
                      existingRows[unique[0]].name == row.name,
                      existingRows[unique[0]].ip == row.ip,
                      existingRows[unique[0]].mac == row.mac {
                status = .same
            } else {
                status = .conflict
            }

            let peers = status == .conflict ? unique.map { existingRows[$0] } : []
            rows.append(InventoryComparisonRow(entry: row, status: status, existing: peers))
        }

        for (index, row) in existingRows.enumerated() where !used.contains(index) {
            rows.append(InventoryComparisonRow(
                entry: row,
                status: incoming == nil ? .existing : .missing
            ))
        }
        return rows
    }

    public static func summary(_ rows: [InventoryComparisonRow]) -> [(status: InventoryStatus, count: Int)] {
        let order: [InventoryStatus] = [.added, .conflict, .duplicate, .missing, .same]
        return order.compactMap { status in
            let count = rows.count { $0.status == status }
            return count > 0 ? (status, count) : nil
        }
    }
}
