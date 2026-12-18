import Foundation
import TFKManagerCore

/// Highest measured utilisation per network, persisted per appliance origin.
struct UsagePeak: Codable, Equatable {
    var used: UInt64
    var at: Date
}

enum PeakStore {
    static func load(origin: URL) -> [String: UsagePeak] {
        guard let data = UserDefaults.standard.data(forKey: key(origin)),
              let stored = try? JSONDecoder().decode([String: UsagePeak].self, from: data) else {
            return [:]
        }
        return stored
    }

    static func save(_ peaks: [String: UsagePeak], origin: URL) {
        guard let data = try? JSONEncoder().encode(peaks) else { return }
        UserDefaults.standard.set(data, forKey: key(origin))
    }

    private static func key(_ origin: String) -> String {
        "peaks.\(origin)"
    }

    private static func key(_ origin: URL) -> String {
        key(origin.absoluteString)
    }
}

/// Append-only `usage-history.csv`, one file per appliance origin. The format matches the
/// desktop client so exported files can be combined.
enum UsageLogStore {
    static func fileURL(origin: URL) -> URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        return base
            .appendingPathComponent("TFKManager", isDirectory: true)
            .appendingPathComponent(slug(origin), isDirectory: true)
            .appendingPathComponent("usage-history.csv")
    }

    static func append(_ samples: [UsageSample], origin: URL) {
        guard !samples.isEmpty, let url = fileURL(origin: origin) else { return }
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let rows = samples.map { UsageHistoryCSV.line(for: $0) + "\n" }.joined()
            if FileManager.default.fileExists(atPath: url.path) {
                let handle = try FileHandle(forWritingTo: url)
                _ = try handle.seekToEnd()
                try handle.write(contentsOf: Data(rows.utf8))
                try handle.close()
            } else {
                try Data((UsageHistoryCSV.header + "\n" + rows).utf8).write(to: url, options: .atomic)
            }
        } catch {
            // History is best effort; a failed append must not break the lease view.
        }
    }

    private static func slug(_ origin: URL) -> String {
        origin.absoluteString.replacingOccurrences(
            of: "[^A-Za-z0-9.-]",
            with: "_",
            options: .regularExpression
        )
    }
}
