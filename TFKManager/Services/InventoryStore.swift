import Foundation
import TFKManagerCore

/// Imported inventory CSVs, one file per network and role. They are configuration-like data,
/// not secrets, so plain files in Application Support are enough.
enum InventoryStore {
    enum Role: String, CaseIterable {
        case incoming
        case existing
    }

    struct Source {
        var name: String
        var rows: [InventoryEntry]
        var ignored: [InventoryIgnoredRow]
    }

    static func load(network: LeaseNetwork, role: Role) -> Source? {
        guard let url = fileURL(network: network, role: role),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        guard let parsed = try? InventoryCSV.parse(text) else { return nil }
        return Source(name: url.lastPathComponent, rows: parsed.rows, ignored: parsed.ignored)
    }

    static func save(
        _ text: String,
        name: String,
        network: LeaseNetwork,
        role: Role
    ) throws -> Source {
        let parsed = try InventoryCSV.parse(text)
        guard let url = fileURL(network: network, role: role) else {
            throw CocoaError(.fileNoSuchFile)
        }
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try text.write(to: url, atomically: true, encoding: .utf8)
        return Source(name: name, rows: parsed.rows, ignored: parsed.ignored)
    }

    static func remove(network: LeaseNetwork, role: Role) {
        guard let url = fileURL(network: network, role: role) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    private static func fileURL(network: LeaseNetwork, role: Role) -> URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        return base
            .appendingPathComponent("TFKManager", isDirectory: true)
            .appendingPathComponent("inventory", isDirectory: true)
            .appendingPathComponent("\(slug(network.rawValue))-\(role.rawValue).csv")
    }

    private static func slug(_ value: String) -> String {
        value.replacingOccurrences(
            of: "[^A-Za-z0-9.-]",
            with: "_",
            options: .regularExpression
        )
    }
}
