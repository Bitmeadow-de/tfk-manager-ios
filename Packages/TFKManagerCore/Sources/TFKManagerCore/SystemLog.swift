import Foundation

/// One row of `/api/diagnostics/log/core/{log}`.
public struct LogEntry: Hashable, Sendable {
    public let timestamp: String
    public let severity: String
    public let process: String
    public let line: String

    public init(timestamp: String, severity: String, process: String, line: String) {
        self.timestamp = timestamp
        self.severity = severity
        self.process = process
        self.line = line
    }

    public func matches(_ needle: String) -> Bool {
        let trimmed = needle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return true }
        return [timestamp, severity, process, line]
            .contains { $0.lowercased().contains(trimmed) }
    }
}

public enum SystemLogCatalog {
    /// Logs known readable by the GUI account first, then names other setups may have.
    public static let names: [String] = [
        "system", "audit", "configd", "gateways", "resolver", "dhcpd", "dnsmasq",
        "openvpn", "pkg", "filter", "firewall", "lighttpd", "portalauth", "ntpd",
        "routing", "ipsec", "wireguard", "suricata", "haproxy", "unbound", "kea",
        "dhcpd6", "radvd", "ppps", "wireless", "monit", "squid", "nginx"
    ]

    public static let rowCounts = [50, 100, 250, 500]

    public static let severities = [
        "any", "Emergency", "Alert", "Critical", "Error", "Warning", "Notice",
        "Informational", "Debug"
    ]

    public static func isValidName(_ name: String) -> Bool {
        !name.isEmpty && name.allSatisfy { character in
            character.isASCII && (character.isLetter || character.isNumber || character == "_")
        }
    }

    /// The appliance scans the whole file for a search phrase on these logs and times out.
    public static func scansAll(_ log: String) -> Bool {
        log == "filter" || log == "firewall"
    }

    /// Request body for the log endpoint. Whole-file logs always send an empty phrase.
    public static func requestBody(
        log: String,
        page: Int,
        count: Int,
        severity: String,
        search: String
    ) -> Data {
        let phrase = scansAll(log) ? "" : search.trimmingCharacters(in: .whitespacesAndNewlines)
        let body: [String: Any] = [
            "current": max(page, 1),
            "rowCount": min(max(count, 1), 500),
            "severity": severity,
            "searchPhrase": phrase
        ]
        return (try? JSONSerialization.data(withJSONObject: body)) ?? Data("{}".utf8)
    }
}

public enum SystemLogError: Error, Equatable, Sendable, LocalizedError {
    case invalidLogName
    case invalidJSON
    case missingRows

    public var errorDescription: String? {
        switch self {
        case .invalidLogName: "Invalid log name."
        case .invalidJSON: "The appliance returned invalid log data."
        case .missingRows: "Log not readable on this appliance."
        }
    }
}

public enum SystemLogParser {
    /// OPNsense escapes log lines for HTML; `&amp;` goes last so `&amp;lt;` stays `&lt;`.
    public static func unescape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&#039;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    public static func parse(_ data: Data) throws -> (entries: [LogEntry], total: UInt64?) {
        let json: Any
        do {
            json = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw SystemLogError.invalidJSON
        }
        guard let root = json as? [String: Any] else { throw SystemLogError.invalidJSON }
        guard let rows = root["rows"] as? [Any] else { throw SystemLogError.missingRows }
        let entries: [LogEntry] = rows.compactMap { row in
            guard let object = row as? [String: Any] else { return nil }
            return LogEntry(
                timestamp: text(object["timestamp"]),
                severity: text(object["severity"]),
                process: text(object["process_name"]),
                line: unescape(text(object["line"])).trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
        let total: UInt64?
        if let number = root["total"] as? NSNumber {
            total = number.uint64Value
        } else if let string = root["total"] as? String {
            total = UInt64(string.trimmingCharacters(in: .whitespacesAndNewlines))
        } else {
            total = nil
        }
        return (entries, total)
    }

    private static func text(_ value: Any?) -> String {
        if let string = value as? String { return string }
        if let number = value as? NSNumber { return number.stringValue }
        return ""
    }
}

public enum SystemLogCSV {
    public static let header = "Time;Severity;Process;Message"

    public static func field(_ value: String) -> String {
        guard value.contains(where: { $0 == ";" || $0 == "\"" || $0 == "\n" || $0 == "\r" }) else {
            return value
        }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    public static func document(_ entries: [LogEntry], includeHeader: Bool = true) -> String {
        var lines: [String] = includeHeader ? [header] : []
        lines.append(contentsOf: entries.map { entry in
            [entry.timestamp, entry.severity, entry.process, entry.line]
                .map(field)
                .joined(separator: ";")
        })
        return lines.joined(separator: "\n") + "\n"
    }
}
