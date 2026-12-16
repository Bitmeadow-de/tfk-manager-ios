import Foundation

struct RunLogEntry: Identifiable, Equatable {
    let id = UUID()
    let timestamp: Date
    let lines: [String]
}

/// Append-only run history (`history.jsonl`), matching the desktop client's format: one JSON
/// object per recorded batch, preview or write.
enum RunLogStore {
    static func fileURL() -> URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        return base
            .appendingPathComponent("TFKManager", isDirectory: true)
            .appendingPathComponent("history.jsonl")
    }

    static func append(_ lines: [String], at date: Date = Date()) {
        guard let url = fileURL(), !lines.isEmpty else { return }
        let object: [String: Any] = [
            "timestamp": ISO8601DateFormatter().string(from: date),
            "lines": lines
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: object),
              var line = String(data: data, encoding: .utf8) else { return }
        line += "\n"
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            if FileManager.default.fileExists(atPath: url.path) {
                let handle = try FileHandle(forWritingTo: url)
                _ = try handle.seekToEnd()
                try handle.write(contentsOf: Data(line.utf8))
                try handle.close()
            } else {
                try Data(line.utf8).write(to: url, options: .atomic)
            }
        } catch {
            // History is best effort; failing to append must not break the write flow.
        }
    }

    static func load() -> [RunLogEntry] {
        guard let url = fileURL(),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        var entries: [RunLogEntry] = []
        for rawLine in text.split(whereSeparator: \.isNewline) {
            guard let data = rawLine.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let stamp = object["timestamp"] as? String,
                  let strings = object["lines"] as? [String] else { continue }
            let date = fractional.date(from: stamp) ?? plain.date(from: stamp) ?? Date.distantPast
            entries.append(RunLogEntry(timestamp: date, lines: strings))
        }
        return entries.reversed()
    }

    static func document(_ entries: [RunLogEntry]) -> String {
        entries.map { entry in
            entry.timestamp.formatted(date: .numeric, time: .standard) + "\n" + entry.lines.joined(separator: "\n")
        }.joined(separator: "\n\n")
    }
}
