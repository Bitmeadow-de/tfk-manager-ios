import Foundation
import TFKManagerCore

/// Everything the app needs from an appliance connection. The direct OPNsense session is one
/// implementation; the IServ remote mode lives in `RemoteIntegration`.
protocol ApplianceBackend: AnyObject, Sendable {
    var origin: URL { get }
    var username: String { get }

    /// Which interface of this router carries which network, as far as known.
    var networks: RouterNetworks { get }
    /// Store a manual assignment; `nil` returns to automatic detection.
    func chooseNetworks(_ choice: [LeaseNetwork: String]?)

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
