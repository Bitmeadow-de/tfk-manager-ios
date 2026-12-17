import Foundation

/// One live firewall log event from `/api/diagnostics/firewall/streamLog` (SSE `data:` lines).
public struct FirewallEvent: Hashable, Sendable, Identifiable {
    public let timestamp: String
    public let action: String
    public let direction: String
    public let interface: String
    public let protocolName: String
    public let source: String
    public let destination: String
    public let label: String
    public let count: String
    public let sequence: UInt64

    public var id: UInt64 { sequence }

    public init(
        timestamp: String,
        action: String,
        direction: String,
        interface: String,
        protocolName: String,
        source: String,
        destination: String,
        label: String,
        count: String,
        sequence: UInt64 = 0
    ) {
        self.timestamp = timestamp
        self.action = action
        self.direction = direction
        self.interface = interface
        self.protocolName = protocolName
        self.source = source
        self.destination = destination
        self.label = label
        self.count = count
        self.sequence = sequence
    }

    public var sourceAddress: String {
        source.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? source
    }

    public var destinationAddress: String {
        destination.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? destination
    }

    public var searchText: String {
        [timestamp, action, direction, interface, protocolName, source, destination, label, count]
            .joined(separator: " ")
            .lowercased()
    }
}

public enum FirewallEventParser {
    /// Builds an event from a decoded JSON object, or `nil` when the payload is not an event.
    public static func event(from value: Any, sequence: UInt64 = 0) -> FirewallEvent? {
        guard let object = value as? [String: Any], object["action"] != nil else { return nil }
        var source = text(object["src"])
        var destination = text(object["dst"])
        let sourcePort = text(object["srcport"])
        let destinationPort = text(object["dstport"])
        if !sourcePort.isEmpty { source += ":" + sourcePort }
        if !destinationPort.isEmpty { destination += ":" + destinationPort }
        return FirewallEvent(
            timestamp: text(object["__timestamp__"]),
            action: text(object["action"]).trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
            direction: text(object["dir"]),
            interface: text(object["interface"]),
            protocolName: text(object["protoname"]),
            source: source,
            destination: destination,
            label: text(object["label"]),
            count: text(object["counter"]),
            sequence: sequence
        )
    }

    /// Parses one newline-terminated stream line. Non-data lines and invalid JSON yield `nil`.
    public static func parse(line: Data, sequence: UInt64 = 0) -> FirewallEvent? {
        let prefix = Data("data:".utf8)
        guard line.starts(with: prefix) else { return nil }
        let payload = line.dropFirst(prefix.count)
        guard let value = try? JSONSerialization.jsonObject(with: Data(payload)) else { return nil }
        return event(from: value, sequence: sequence)
    }

    private static func text(_ value: Any?) -> String {
        if let string = value as? String { return string }
        if let number = value as? NSNumber { return number.stringValue }
        return ""
    }
}

public enum FirewallLogFilter: Int, CaseIterable, Sendable, Identifiable {
    case all
    case pass
    case block
    case redirect

    public var id: Int { rawValue }

    public func matches(_ event: FirewallEvent) -> Bool {
        switch self {
        case .all: true
        case .pass: event.action == "pass"
        case .block: ["block", "drop"].contains(event.action)
        case .redirect: event.action == "rdr"
        }
    }
}

/// Line splitter for the SSE stream: keeps partial lines across chunks and rejects lines that
/// grow past the supported size.
public struct FirewallStreamBuffer: Sendable {
    public let maxLineBytes: Int
    private var line = Data()

    public init(maxLineBytes: Int = 1024 * 1024) {
        self.maxLineBytes = maxLineBytes
    }

    public enum Failure: Error, Equatable, Sendable {
        case lineTooLong
    }

    /// Feeds a chunk and returns every complete line in it.
    public mutating func append(_ chunk: Data) throws -> [Data] {
        var lines: [Data] = []
        var start = chunk.startIndex
        while start < chunk.endIndex {
            if let newline = chunk[start...].firstIndex(of: 0x0A) {
                line.append(chunk[start...newline])
                if line.count > maxLineBytes { throw Failure.lineTooLong }
                lines.append(line)
                line.removeAll(keepingCapacity: true)
                start = chunk.index(after: newline)
            } else {
                line.append(chunk[start...])
                if line.count > maxLineBytes { throw Failure.lineTooLong }
                break
            }
        }
        return lines
    }
}
