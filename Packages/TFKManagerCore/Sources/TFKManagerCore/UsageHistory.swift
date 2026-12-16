import Foundation

/// One recorded utilisation sample, appended to the history when the values change.
public struct UsageSample: Sendable, Equatable {
    public let timestamp: Date
    public let network: String
    public let used: UInt64
    public let capacity: UInt64
    public let statics: UInt64
    public let dynamic: UInt64
    public let clashes: UInt64

    public init(timestamp: Date, network: String, usage: NetworkUsage) {
        self.timestamp = timestamp
        self.network = network
        self.used = usage.used
        self.capacity = usage.capacity
        self.statics = usage.statics
        self.dynamic = usage.dynamic
        self.clashes = usage.clashes
    }
}

/// CSV export of the utilisation history, matching the desktop client's `usage.csv` format.
public enum UsageHistoryCSV {
    public static let header = "Time;Network;Used;Capacity;Static;Dynamic;StaticHandedOutAsDynamic"

    public static func line(for sample: UsageSample, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return [
            formatter.string(from: sample.timestamp),
            sample.network,
            String(sample.used),
            String(sample.capacity),
            String(sample.statics),
            String(sample.dynamic),
            String(sample.clashes)
        ].joined(separator: ";")
    }

    public static func document(
        _ samples: [UsageSample],
        includeHeader: Bool = true,
        timeZone: TimeZone = .current
    ) -> String {
        var lines: [String] = includeHeader ? [header] : []
        lines.append(contentsOf: samples.map { line(for: $0, timeZone: timeZone) })
        return lines.joined(separator: "\n") + "\n"
    }
}
