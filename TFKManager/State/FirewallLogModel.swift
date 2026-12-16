import Foundation
import Observation
import TFKManagerCore

/// Keeps one live firewall log stream alive: starts, stops, reconnects with backoff when the
/// appliance closes the stream and renews a stream that has been quiet for 75 seconds, matching
/// the desktop client's behaviour. Holds at most the newest 500 events.
@MainActor
@Observable
final class FirewallLogModel {
    enum Status: Equatable, Sendable {
        case idle
        case connecting
        case streaming
        case retrying(seconds: Int, reason: String)
        case stale
        case stopped
        case failed(String)
    }

    static let limit = 500
    private static let staleAfter: TimeInterval = 75

    private(set) var status: Status = .idle
    private(set) var events: [FirewallEvent] = []
    private(set) var total: UInt64 = 0
    private(set) var lastEventAt: Date?
    private(set) var isRunning = false
    var filter: FirewallLogFilter = .all

    private var runTask: Task<Void, Never>?
    private var runToken = 0
    private var failures = 0
    private var lastActivity = Date.distantPast

    func start(api: any ApplianceBackend) {
        guard runTask == nil else { return }
        failures = 0
        runToken &+= 1
        let token = runToken
        runTask = Task { [weak self] in
            await self?.run(api: api, token: token)
        }
    }

    func stop() {
        runToken &+= 1
        runTask?.cancel()
        runTask = nil
        isRunning = false
        if status != .idle {
            status = .stopped
        }
    }

    func reset() {
        stop()
        status = .idle
        clear()
        failures = 0
    }

    /// Drops the collected events without changing the stream state.
    func clear() {
        events = []
        total = 0
        lastEventAt = nil
    }

    /// Stops the stream when the screen goes away, but keeps the collected events.
    func stopIfRunning() {
        if runTask != nil { stop() }
    }

    /// Sample events for screenshots and previews, never used against an appliance.
    func loadDemo() {
        stop()
        status = .streaming
        let samples: [(String, String, String, String, String, String, String, String, String)] = [
            ("12:02:11", "pass", "in", "lan", "tcp", "10.20.0.112:51234", "1.1.1.1:443", "LAN net", "42"),
            ("12:02:09", "block", "in", "lan", "udp", "10.20.0.121:5353", "224.0.0.251:5353", "LAN net", "7"),
            ("12:02:05", "pass", "out", "opt4", "tcp", "10.30.0.141:49812", "142.250.185.78:443", "BYOD net", "118"),
            ("12:02:01", "rdr", "in", "lan", "tcp", "10.20.0.5:80", "10.20.0.1:8080", "Portweiterleitung", "2"),
            ("12:01:58", "block", "in", "opt4", "tcp", "10.30.0.99:22", "10.20.0.1:22", "Blockierliste", "1")
        ]
        let today = ISO8601DateFormatter().string(from: Date()).prefix(10)
        events = samples.enumerated().map { index, row in
            FirewallEvent(
                timestamp: "\(today)T\(row.0)+01:00",
                action: row.1,
                direction: row.2,
                interface: row.3,
                protocolName: row.4,
                source: row.5,
                destination: row.6,
                label: row.7,
                count: row.8,
                sequence: UInt64(index)
            )
        }
        total = 170
        lastEventAt = Date()
    }

    // MARK: - Stream loop

    private func run(api: any ApplianceBackend, token: Int) async {
        isRunning = true
        defer {
            if runToken == token {
                isRunning = false
                runTask = nil
            }
        }
        while !Task.isCancelled && runToken == token {
            status = .connecting
            lastActivity = Date()

            let attempt = Task { [weak self] () -> AttemptOutcome in
                do {
                    try await api.streamFirewallEvents(
                        onConnected: { [weak self] in
                            await self?.markConnected(token: token)
                        },
                        onEvent: { [weak self] event in
                            await self?.append(event, token: token)
                        }
                    )
                    return .ended(String(localized: "Die Firewall hat den Stream beendet."))
                } catch is CancellationError {
                    return .cancelled
                } catch let error as FirewallStreamError where error == .closed {
                    return .ended(String(localized: "Die Firewall hat den Stream beendet."))
                } catch {
                    return .ended(FirewallLogModel.describe(error))
                }
            }

            let watcher = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(5))
                    guard let self, !Task.isCancelled else { return }
                    if Date().timeIntervalSince(self.lastActivity) >= FirewallLogModel.staleAfter {
                        if self.runToken == token {
                            self.status = .stale
                        }
                        attempt.cancel()
                        return
                    }
                }
            }

            let outcome = await attempt.value
            watcher.cancel()
            guard !Task.isCancelled, runToken == token else { break }
            let reason: String
            switch outcome {
            case .cancelled:
                reason = String(localized: "Keine neuen Ereignisse.")
            case .ended(let text):
                reason = text
            }
            let delay = min(5 << min(failures, 4), 60)
            failures += 1
            status = .retrying(seconds: delay, reason: reason)
            try? await Task.sleep(for: .seconds(delay))
        }
    }

    private func markConnected(token: Int) {
        guard runToken == token else { return }
        lastActivity = Date()
        if status == .connecting || status == .stale {
            status = .streaming
        }
    }

    private func append(_ event: FirewallEvent, token: Int) {
        guard runToken == token else { return }
        lastActivity = Date()
        failures = 0
        if status == .connecting || status == .stale {
            status = .streaming
        }
        total &+= 1
        if events.count == Self.limit {
            events.removeFirst()
        }
        events.append(event)
        lastEventAt = Date()
    }

    private static func describe(_ error: Error) -> String {
        if let error = error as? FirewallStreamError {
            switch error {
            case .expired:
                return String(localized: "Die Sitzung ist abgelaufen.")
            case .httpStatus(let status):
                return String(localized: "Die Firewall hat einen HTTP-Fehler gemeldet.") + " (HTTP \(status))"
            case .lineTooLong:
                return String(localized: "Ein Ereignis war zu groß für die Anzeige.")
            case .unreadableResponse:
                return String(localized: "Die Firewall hat unerwartet geantwortet.")
            case .closed:
                return String(localized: "Die Firewall hat den Stream beendet.")
            }
        }
        if let error = error as? ApplianceAPIError {
            switch error {
            case .certificateNeedsApproval:
                return String(localized: "Das Zertifikat der Firewall ist nicht vertraut.")
            case .sessionExpired:
                return String(localized: "Sitzung abgelaufen. Bitte erneut anmelden.")
            case .httpStatus(let status):
                return String(localized: "Die Firewall hat einen HTTP-Fehler gemeldet.") + " (HTTP \(status))"
            default:
                return String(localized: "Die Firewall hat unerwartet geantwortet.")
            }
        }
        if let error = error as? URLError {
            switch error.code {
            case .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .timedOut,
                 .networkConnectionLost, .dnsLookupFailed:
                return String(localized: "Die Firewall ist nicht erreichbar. Adresse und Netzwerk prüfen.")
            case .serverCertificateUntrusted, .secureConnectionFailed:
                return String(localized: "Das Zertifikat der Firewall ist nicht vertraut.")
            default:
                return String(localized: "Die Verbindung ist fehlgeschlagen.")
            }
        }
        return String(localized: "Die Verbindung ist fehlgeschlagen.")
    }
}

private enum AttemptOutcome: Sendable {
    case ended(String)
    case cancelled
}
