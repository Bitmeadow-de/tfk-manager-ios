import Foundation
import TFKManagerCore

/// Everything the app needs from an appliance connection. The direct OPNsense session is one
/// implementation; a delegated `tfk-manager-server` backend can be added without touching the
/// screens or the app state.
protocol ApplianceBackend: AnyObject, Sendable {
    var origin: URL { get }
    var username: String { get }

    func loadLeases() async throws -> ApplianceLeases
    func loadReservationSnapshot() async throws -> ReservationSnapshot
    func applyReservation(_ change: ReservationChange) async throws

    func loadServices() async throws -> [ApplianceService]
    func loadSystemInformation() async throws -> Data
    func loadSystemTime() async throws -> Data
    func serviceAction(_ action: ServiceAction, id: String) async throws

    func loadLog(
        _ log: String,
        page: Int,
        count: Int,
        severity: String,
        search: String
    ) async throws -> (entries: [LogEntry], total: UInt64?)

    func streamFirewallEvents(
        onConnected: @escaping @Sendable () async -> Void,
        onEvent: @escaping @Sendable (FirewallEvent) async -> Void
    ) async throws
}
