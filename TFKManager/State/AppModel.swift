import Foundation
import Observation
import TFKManagerCore

@MainActor
@Observable
final class AppModel {
    struct Connection {
        let api: any ApplianceBackend
        let origin: URL
        let username: String
    }

    struct PendingCertificate: Identifiable {
        let id = UUID()
        let origin: URL
        let fingerprint: String
    }

    var address = ""
    var username = ""
    var password = ""
    var remembersPassword = true
    var isConnecting = false
    var connection: Connection?
    var pendingCertificate: PendingCertificate?
    var errorMessage: String?
    var leases: ApplianceLeases?
    var isLoadingLeases = false
    var ranges: [LeaseNetwork: AddressRange] = [:]
    var peaks: [LeaseNetwork: UsagePeak] = [:]
    var inventory: [LeaseNetwork: [InventoryStore.Role: InventoryStore.Source]] = [:]
    var inventoryError: String?
    let firewall = FirewallLogModel()
    var runHistory: [RunLogEntry] = []
    var isWriting = false
    var writeMessage: String?
    var writeError: String?
    var services: [ApplianceService]?
    var isLoadingServices = false
    var isActingOnService = false
    var serviceMessage: String?
    /// Screenshot and preview fixture; never used against an appliance.
    private(set) var isDemo = false

    /// Refreshes leases in the background (about two minutes, backing off on failures).
    var autoRefreshLeases = false {
        didSet {
            guard autoRefreshLeases != oldValue else { return }
            UserDefaults.standard.set(autoRefreshLeases, forKey: Self.autoRefreshKey)
            restartAutoRefresh()
        }
    }

    private static let autoRefreshKey = "lease.autoRefresh"
    private var autoRefreshTask: Task<Void, Never>?
    private var leaseFailures = 0
    private var reviewDepth = 0

    /// Kept only between a certificate prompt and the retry, so trusting a certificate does not
    /// ask for the password a second time.
    private var attemptPassword: String?
    private var loggedUsage: [LeaseNetwork: NetworkUsage] = [:]

    init() {
        if let profile = ProfileStore.load() {
            address = profile.address
            username = profile.username
            remembersPassword = profile.remembersPassword
        }
        autoRefreshLeases = UserDefaults.standard.bool(forKey: Self.autoRefreshKey)
        reloadInventory()
        runHistory = RunLogStore.load()
        #if DEBUG
        isDemo = ProcessInfo.processInfo.arguments.contains("-demoLeases")
        if isDemo {
            loadDemoLeases()
        }
        #endif
    }

    /// Signed in, or showing the debug fixture for screenshots and previews.
    var showsLeases: Bool {
        connection != nil || isDemo
    }

    var canSubmit: Bool {
        !isConnecting
            && !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func connect() async {
        guard !isConnecting else { return }
        errorMessage = nil
        isConnecting = true
        defer { isConnecting = false }

        let origin: URL
        do {
            origin = try ConnectionOrigin.normalize(address)
        } catch {
            errorMessage = Self.message(for: error)
            return
        }
        address = origin.absoluteString

        let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !user.isEmpty else {
            errorMessage = String(localized: "Benutzername fehlt.")
            return
        }
        username = user

        let secret: String
        if !password.isEmpty {
            secret = password
        } else if let attemptPassword {
            secret = attemptPassword
        } else if remembersPassword {
            do {
                guard let saved = try CredentialStore.password(
                    origin: origin,
                    username: user,
                    prompt: String(localized: "Passwort für die Firewall eingeben.")
                ) else {
                    errorMessage = String(localized: "Bitte das Passwort eingeben.")
                    return
                }
                secret = saved
            } catch {
                errorMessage = Self.message(for: error)
                return
            }
        } else {
            errorMessage = String(localized: "Bitte das Passwort eingeben.")
            return
        }
        attemptPassword = secret

        do {
            let api = try await ApplianceAPI.signIn(
                origin: origin,
                username: user,
                password: secret,
                approvedFingerprint: CredentialStore.approvedFingerprint(origin: origin)
            )
            completeSignIn(api: api, origin: origin, username: user, password: secret)
        } catch ApplianceAPIError.certificateNeedsApproval(let fingerprint) {
            pendingCertificate = PendingCertificate(origin: origin, fingerprint: fingerprint)
        } catch {
            attemptPassword = nil
            errorMessage = Self.message(for: error)
        }
    }

    /// Whether a Keychain password is stored for the address and username currently entered.
    func hasSavedPassword() -> Bool {
        guard let origin = try? ConnectionOrigin.normalize(address) else { return false }
        let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !user.isEmpty else { return false }
        return CredentialStore.hasStoredPassword(origin: origin, username: user)
    }

    /// Removes the stored password for the address and username currently entered.
    func forgetSavedPassword() {
        guard let origin = try? ConnectionOrigin.normalize(address) else { return }
        let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !user.isEmpty else { return }
        do {
            try CredentialStore.removePassword(origin: origin, username: user)
        } catch {
            errorMessage = Self.message(for: error)
        }
    }

    func trustPendingCertificate() async {
        guard let pending = pendingCertificate else { return }
        do {
            try CredentialStore.storeFingerprint(pending.fingerprint, origin: pending.origin)
        } catch {
            errorMessage = Self.message(for: error)
            return
        }
        pendingCertificate = nil
        await connect()
    }

    func cancelPendingCertificate() {
        pendingCertificate = nil
    }

    func signOut() {
        connection = nil
        isDemo = false
        attemptPassword = nil
        password = ""
        errorMessage = nil
        leases = nil
        ranges = [:]
        peaks = [:]
        loggedUsage = [:]
        services = nil
        serviceMessage = nil
        writeMessage = nil
        writeError = nil
        firewall.stop()
        firewall.clear()
        autoRefreshTask?.cancel()
        autoRefreshTask = nil
        leaseFailures = 0
        reviewDepth = 0
        inventory = [:]
        reloadInventory()
    }

    /// Suspends automatic lease refreshes while a review or write sheet is open.
    func beginReview() {
        reviewDepth += 1
    }

    func endReview() {
        reviewDepth = max(0, reviewDepth - 1)
    }

    @discardableResult
    func refreshLeases() async -> Bool {
        guard let api = connection?.api else { return false }
        guard !isLoadingLeases else { return true }
        isLoadingLeases = true
        defer { isLoadingLeases = false }
        do {
            leases = try await api.loadLeases()
            errorMessage = nil
            recordUsage(origin: api.origin)
            return true
        } catch {
            errorMessage = Self.message(for: error)
            return false
        }
    }

    private func restartAutoRefresh() {
        autoRefreshTask?.cancel()
        autoRefreshTask = nil
        guard autoRefreshLeases, connection != nil else { return }
        autoRefreshTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if self.reviewDepth > 0 {
                    try? await Task.sleep(for: .seconds(5))
                    continue
                }
                let success = await self.refreshLeases()
                guard !Task.isCancelled else { break }
                let base: Double
                if success {
                    self.leaseFailures = 0
                    base = 120
                } else {
                    base = min(10 * pow(2, Double(min(self.leaseFailures, 5))), 180)
                    self.leaseFailures += 1
                }
                let jitter = Double.random(in: 0.85...1.15)
                try? await Task.sleep(for: .seconds(base * jitter))
            }
        }
    }

    /// Utilisation for one network, or `nil` while no address range is configured.
    func usage(for network: LeaseNetwork) -> NetworkUsage? {
        guard let range = ranges[network], let leases else { return nil }
        return NetworkUsageCalculator.usage(
            range: range,
            statics: leases.staticReservations.filter { $0.network == network.rawValue },
            dynamic: leases.dynamicLeases.filter { $0.network == network.rawValue }
        )
    }

    func saveRanges(_ ranges: [LeaseNetwork: AddressRange]) {
        self.ranges = ranges
        guard let origin = connection?.origin else { return }
        RangeStore.save(ranges, origin: origin)
    }

    func peak(for network: LeaseNetwork) -> UsagePeak? {
        peaks[network]
    }

    // MARK: - Inventory

    func reloadInventory() {
        var loaded: [LeaseNetwork: [InventoryStore.Role: InventoryStore.Source]] = [:]
        for network in LeaseNetwork.allCases {
            for role in InventoryStore.Role.allCases {
                guard let source = InventoryStore.load(network: network, role: role) else { continue }
                loaded[network, default: [:]][role] = source
            }
        }
        inventory = loaded
    }

    func importInventory(
        _ text: String,
        name: String,
        network: LeaseNetwork,
        role: InventoryStore.Role
    ) {
        do {
            let source = try InventoryStore.save(text, name: name, network: network, role: role)
            inventory[network, default: [:]][role] = source
            inventoryError = nil
        } catch let error as InventoryCSVError {
            inventoryError = Self.message(for: error)
        } catch {
            inventoryError = Self.message(for: error)
        }
    }

    func clearInventory(network: LeaseNetwork, role: InventoryStore.Role) {
        InventoryStore.remove(network: network, role: role)
        inventory[network]?[role] = nil
        inventoryError = nil
    }

    func inventorySource(for network: LeaseNetwork, role: InventoryStore.Role) -> InventoryStore.Source? {
        inventory[network]?[role]
    }

    /// Reservations currently configured on the appliance, used when no CSV is imported.
    func liveInventory(for network: LeaseNetwork) -> InventoryStore.Source? {
        guard let leases, connection != nil || isDemo else { return nil }
        let rows = leases.staticReservations
            .filter { $0.network == network.rawValue }
            .map { InventoryEntry(name: $0.hostname, ip: $0.ip, mac: $0.mac) }
        let host = connection?.origin.host ?? "firewall.schule.de"
        return InventoryStore.Source(name: "OPNsense · \(host)", rows: rows, ignored: [])
    }

    /// Imported CSV wins; otherwise the live snapshot stands in for the existing inventory.
    func existingInventory(for network: LeaseNetwork) -> InventoryStore.Source? {
        inventorySource(for: network, role: .existing) ?? liveInventory(for: network)
    }

    // MARK: - Services

    func refreshServices() async {
        guard let api = connection?.api, !isLoadingServices else { return }
        isLoadingServices = true
        defer { isLoadingServices = false }
        do {
            services = try await api.loadServices()
            serviceMessage = nil
        } catch {
            if services != nil { serviceMessage = Self.message(for: error) }
        }
    }

    func performServiceAction(_ action: ServiceAction, on service: ApplianceService) async {
        guard let api = connection?.api, !isActingOnService else {
            if !isActingOnService {
                serviceMessage = String(localized: "Im Demo-Modus wird nichts auf die Firewall geschrieben.")
            }
            return
        }
        guard action.isAvailable(service) else {
            serviceMessage = String(localized: "Diese Aktion ist für den Dienst nicht verfügbar.")
            return
        }
        isActingOnService = true
        serviceMessage = String(localized: "Aktion läuft…")
        defer { isActingOnService = false }
        do {
            try await api.serviceAction(action, id: service.id)
            try? await Task.sleep(for: .seconds(2))
            let rows = try? await api.loadServices()
            if let rows { services = rows }
            let now = rows?.first { $0.id == service.id }?.running ?? service.running
            serviceMessage = String(localized: "Dienst aktualisiert: ") + "\(service.name) · \(Self.serviceState(before: service.running, after: now))"
        } catch {
            serviceMessage = Self.message(for: error)
            if case ApplianceWriteError.uncertain = error {
                let rows = try? await api.loadServices()
                if let rows { services = rows }
            }
        }
    }

    private static func serviceState(before: Bool, after: Bool) -> String {
        let was = before ? String(localized: "läuft") : String(localized: "gestoppt")
        let now = after ? String(localized: "läuft") : String(localized: "gestoppt")
        return "\(was) → \(now)"
    }

    // MARK: - Conversion

    /// Reservation snapshot for conversion reviews. The plugin reports every interface; without
    /// it the three managed networks from the last lease refresh have to do.
    func conversionSnapshot() async -> ReservationSnapshot {
        if let api = connection?.api,
           let snapshot = try? await api.loadReservationSnapshot() {
            return snapshot
        }
        guard let leases else { return ReservationSnapshot() }
        var managed: [String: [Lease]] = [:]
        for network in LeaseNetwork.allCases {
            managed[network.rawValue] = leases.staticReservations.filter { $0.network == network.rawValue }
        }
        return ReservationSnapshot(managed: managed)
    }

    func applyReservation(_ change: ReservationChange) async -> Bool {
        guard let api = connection?.api else {
            writeError = String(localized: "Im Demo-Modus wird nichts auf die Firewall geschrieben.")
            return false
        }
        guard !isWriting else { return false }
        isWriting = true
        writeError = nil
        writeMessage = nil
        defer { isWriting = false }
        do {
            try await api.applyReservation(change)
            recordRun(["OK · " + Self.describe(change)])
            await refreshLeases()
            writeMessage = String(localized: "Reservierung gespeichert.")
            return true
        } catch {
            writeError = Self.message(for: error)
            if case ApplianceWriteError.uncertain = error {
                await refreshLeases()
            }
            return false
        }
    }

    /// Existing reservations as leases, for the batch precheck.
    func existingLeaseRows(for network: LeaseNetwork) -> [Lease] {
        (existingInventory(for: network)?.rows ?? []).map {
            Lease(
                network: network.rawValue,
                ip: $0.ip,
                mac: $0.mac.uppercased(),
                hostname: $0.name,
                kind: .staticReservation
            )
        }
    }

    /// Runs a reviewed batch sequentially: stops before the next item when cancelled, on a
    /// rejected write it continues, and on an uncertain write it stops and refreshes the leases.
    func applyBatch(
        _ batch: ReservationBatch,
        baseline: [Lease],
        shouldCancel: () -> Bool = { false }
    ) async -> [String] {
        guard let api = connection?.api else {
            return [String(localized: "Im Demo-Modus wird nichts auf die Firewall geschrieben.")]
        }
        guard !isWriting else { return [] }
        isWriting = true
        writeError = nil
        writeMessage = nil
        defer { isWriting = false }
        do {
            try batch.validate(against: baseline)
        } catch let error as ReservationBatchError {
            return [String(localized: "Vorprüfung gestoppt: ") + Self.batchMessage(for: error)]
        } catch {
            return [Self.message(for: error)]
        }
        let changes = batch.changes()
        var lines: [String] = []
        for (index, change) in changes.enumerated() {
            if shouldCancel() {
                lines.append(String(localized: "Abgebrochen vor Element") + " \(index + 1) \(String(localized: "von")) \(changes.count).")
                break
            }
            do {
                try await api.applyReservation(change)
                lines.append("OK · " + Self.describe(change))
            } catch ApplianceWriteError.rejected(let detail) {
                lines.append(String(localized: "Abgelehnt") + " · \(Self.describe(change)): \(detail)")
            } catch {
                let remaining = changes.count - index - 1
                lines.append(
                    String(localized: "Unbestätigt") + " · \(Self.describe(change)): "
                        + Self.message(for: error) + " "
                        + String(localized: "Verbleibende Aktionen übersprungen.") + " (\(remaining))"
                )
                break
            }
        }
        recordRun(lines)
        await refreshLeases()
        writeMessage = String(localized: "Stapel abgeschlossen.")
        return lines
    }

    static func describe(_ change: ReservationChange) -> String {
        let verb: String
        switch change.path {
        case "add_static_lease": verb = String(localized: "Hinzufügen")
        case "update_static_lease": verb = String(localized: "Aktualisieren")
        case "del_static_lease": verb = String(localized: "Entfernen")
        default: verb = change.path
        }
        return "\(verb) \(change.lease.hostname) · \(change.lease.ip) · \(change.lease.mac)"
    }

    private static func batchMessage(for error: ReservationBatchError) -> String {
        switch error {
        case .staleReservation(let name, let ip):
            return String(localized: "Reservierung geändert: ") + "\(name) · \(ip). " + String(localized: "Leases aktualisieren und erneut prüfen.")
        case .duplicateMAC(let mac):
            return String(localized: "Mehrere Reservierungen nutzen") + " \(mac)."
        case .conflict(let name, let key):
            return "\(name) " + String(localized: "kollidiert mit") + " \(key)."
        }
    }

    func inventoryRows(for network: LeaseNetwork) -> [InventoryComparisonRow] {
        let incoming = inventorySource(for: network, role: .incoming)
        let existing = existingInventory(for: network)
        guard incoming != nil || existing != nil else { return [] }
        return InventoryComparison.compare(incoming: incoming?.rows, existing: existing?.rows)
    }

    /// The append-only CSV, once at least one sample has been recorded.
    var usageExportURL: URL? {
        guard let origin = connection?.origin,
              let url = UsageLogStore.fileURL(origin: origin),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    func recordRun(_ lines: [String]) {
        guard !lines.isEmpty, !isDemo else { return }
        RunLogStore.append(lines)
        runHistory = RunLogStore.load()
    }

    private func recordUsage(origin: URL) {
        let now = Date()
        var peaks = self.peaks
        var samples: [UsageSample] = []
        for network in LeaseNetwork.allCases {
            guard let usage = usage(for: network) else { continue }
            if let peak = peaks[network] {
                if usage.used > peak.used {
                    peaks[network] = UsagePeak(used: usage.used, at: now)
                }
            } else {
                peaks[network] = UsagePeak(used: usage.used, at: now)
            }
            if loggedUsage[network] != usage {
                loggedUsage[network] = usage
                samples.append(UsageSample(timestamp: now, network: network.rawValue, usage: usage))
            }
        }
        if peaks != self.peaks {
            self.peaks = peaks
            PeakStore.save(peaks, origin: origin)
        }
        UsageLogStore.append(samples, origin: origin)
    }

    private func completeSignIn(api: any ApplianceBackend, origin: URL, username: String, password: String) {
        attemptPassword = nil
        self.password = ""
        errorMessage = nil
        leases = nil
        ranges = RangeStore.load(origin: origin)
        peaks = PeakStore.load(origin: origin)
        loggedUsage = [:]
        remember(origin: origin, username: username, password: password)
        connection = Connection(api: api, origin: origin, username: username)
        leaseFailures = 0
        restartAutoRefresh()
        if let direct = api as? ApplianceAPI, !CredentialStore.hasStoredAPIAccount(origin: origin) {
            Task {
                guard let account = try? await direct.discoverAPIAccount() else { return }
                try? CredentialStore.storeAPIAccount(account, origin: origin)
            }
        }
    }

    private func remember(origin: URL, username: String, password: String) {
        ProfileStore.save(SavedProfile(
            address: origin.absoluteString,
            username: username,
            remembersPassword: remembersPassword
        ))
        do {
            if remembersPassword {
                try CredentialStore.storePassword(password, origin: origin, username: username)
            } else {
                try CredentialStore.removePassword(origin: origin, username: username)
            }
        } catch {
            errorMessage = Self.message(for: error)
        }
    }

    static func message(for error: Error) -> String {
        if error is CancellationError {
            return String(localized: "Abgebrochen.")
        }
        if let error = error as? ApplianceAPIError {
            switch error {
            case .invalidResponse:
                return String(localized: "Die Firewall hat unerwartet geantwortet.")
            case .httpStatus(let status):
                return String(localized: "Die Firewall hat einen HTTP-Fehler gemeldet.") + " (HTTP \(status))"
            case .loginRejected:
                return String(localized: "Anmeldung abgelehnt. Benutzername und Passwort prüfen.")
            case .missingOrigin:
                return String(localized: "Die Firewall hat eine ungültige Weiterleitung geliefert.")
            case .sessionExpired:
                return String(localized: "Sitzung abgelaufen. Bitte erneut anmelden.")
            case .certificateNeedsApproval:
                return String(localized: "Das Zertifikat der Firewall ist nicht vertraut.")
            }
        }
        if let error = error as? LeaseParserError {
            switch error {
            case .invalidJSON:
                return String(localized: "Die Firewall hat ungültige Lease-Daten geliefert.")
            case .missingStaticNetwork(let name):
                return String(localized: "Die Firewall hat ein Netz nicht geliefert.") + " (\(name))"
            case .invalidStaticLease:
                return String(localized: "Die Firewall hat eine unvollständige Reservierung geliefert.")
            case .missingDynamicRows:
                return String(localized: "Die Firewall hat keine dynamischen Leases geliefert.")
            }
        }
        if error is ServiceParserError {
            return String(localized: "Die Firewall hat keine Dienstliste geliefert.")
        }
        if let error = error as? SystemLogError {
            switch error {
            case .invalidLogName:
                return String(localized: "Der Protokollname ist ungültig.")
            case .invalidJSON, .missingRows:
                return String(localized: "Dieses Protokoll kann auf der Firewall nicht gelesen werden.")
            }
        }
        if let error = error as? ApplianceWriteError {
            switch error {
            case .rejected(let detail):
                return String(localized: "Die Firewall hat die Änderung abgelehnt.") + " (\(detail))"
            case .uncertain(let detail):
                return String(localized: "Unklar, ob die Änderung gespeichert wurde. Leases aktualisieren.") + " (\(detail))"
            }
        }
        if let error = error as? ReservationBatchError {
            return Self.batchMessage(for: error)
        }
        if let error = error as? InventoryCSVError {
            switch error {
            case .missingColumn(let column):
                return String(localized: "In der CSV-Datei fehlt eine Spalte.") + " (\(column))"
            }
        }
        if let error = error as? ConnectionOriginError {
            switch error {
            case .invalidAddress:
                return String(localized: "Bitte eine gültige Firewall-Adresse eingeben, zum Beispiel https://firewall.schule.de.")
            case .httpsRequired:
                return String(localized: "Die Adresse muss mit https:// beginnen.")
            case .originOnly:
                return String(localized: "Nur die Adresse der Firewall eingeben, ohne Pfad, Abfrage oder Zugangsdaten.")
            }
        }
        if error is SecureStore.StoreError {
            return String(localized: "Der Zugriff auf den Schlüsselbund ist fehlgeschlagen.")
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

extension AppModel {
    /// Opens the app with local sample data for App Review and screenshots. No network requests
    /// are made and no writes reach an appliance.
    func enterDemoMode() {
        autoRefreshTask?.cancel()
        autoRefreshTask = nil
        firewall.stop()
        firewall.clear()
        connection = nil
        attemptPassword = nil
        password = ""
        errorMessage = nil
        writeMessage = nil
        writeError = nil
        serviceMessage = nil
        inventoryError = nil
        isDemo = true
        ranges = [:]
        peaks = [:]
        loggedUsage = [:]
        services = nil
        inventory = [:]
        leases = nil
        loadDemoLeases()
    }

    /// Sample data for the demo mode, screenshots and previews, never used against a real appliance.
    func loadDemoLeases() {
        ranges = [
            .green: AddressRange(start: "10.20.0.100", end: "10.20.0.199")!,
            .byod: AddressRange(start: "10.30.0.100", end: "10.30.0.199")!
        ]
        leases = ApplianceLeases(
            staticReservations: [
                Lease(network: LeaseNetwork.green.rawValue, ip: "10.20.0.10", mac: "00:1A:2B:3C:4D:01", hostname: "beamer-aula", kind: .staticReservation),
                Lease(network: LeaseNetwork.green.rawValue, ip: "10.20.0.11", mac: "00:1A:2B:3C:4D:02", hostname: "drucker-sekretariat", kind: .staticReservation),
                Lease(network: LeaseNetwork.green.rawValue, ip: "10.20.0.105", mac: "00:1A:2B:3C:4D:03", hostname: "whiteboard-2.3", kind: .staticReservation),
                Lease(network: LeaseNetwork.byod.rawValue, ip: "10.30.0.10", mac: "00:1A:2B:3C:4D:04", hostname: "ap-lehrerzimmer", kind: .staticReservation)
            ],
            dynamicLeases: [
                Lease(network: LeaseNetwork.green.rawValue, ip: "10.20.0.105", mac: "AA:BB:CC:00:11:22", hostname: "schueler-ipad-17", kind: .dynamic, isOnline: true, status: "active"),
                Lease(network: LeaseNetwork.green.rawValue, ip: "10.20.0.112", mac: "AA:BB:CC:00:11:23", hostname: "schueler-ipad-04", kind: .dynamic, isOnline: true, status: "active"),
                Lease(network: LeaseNetwork.green.rawValue, ip: "10.20.0.121", mac: "AA:BB:CC:00:11:24", hostname: "", kind: .dynamic, isOnline: false, status: "expired"),
                Lease(network: LeaseNetwork.byod.rawValue, ip: "10.30.0.141", mac: "AA:BB:CC:00:11:25", hostname: "iPhone-von-Meyer", kind: .dynamic, isOnline: true, status: "active"),
                Lease(network: LeaseNetwork.byod.rawValue, ip: "10.30.0.142", mac: "AA:BB:CC:00:11:26", hostname: "iPad-Elternabend", kind: .dynamic, isOnline: true, status: "active")
            ]
        )
        peaks = [
            .green: UsagePeak(used: 74, at: Date().addingTimeInterval(-86_400 * 12)),
            .byod: UsagePeak(used: 41, at: Date().addingTimeInterval(-86_400 * 3))
        ]
        services = [
            ApplianceService(id: "dhcpd", name: "dhcpd", description: "ISC DHCPv4 server", running: true, locked: true),
            ApplianceService(id: "unbound", name: "unbound", description: "Unbound DNS resolver", running: true, locked: false),
            ApplianceService(id: "nginx", name: "nginx", description: "Web server", running: false, locked: false),
            ApplianceService(id: "cron", name: "cron", description: "Scheduled jobs", running: true, locked: false)
        ]
        inventory[.green] = [
            .incoming: InventoryStore.Source(
                name: "inventar-gruenes-netz.csv",
                rows: [
                    InventoryEntry(name: "beamer-aula", ip: "10.20.0.10", mac: "00:1A:2B:3C:4D:01"),
                    InventoryEntry(name: "drucker-sekretariat", ip: "10.20.0.11", mac: "AA:BB:CC:00:99:01"),
                    InventoryEntry(name: "neuer-beamer", ip: "10.20.0.150", mac: "00:1A:2B:3C:4D:77"),
                    InventoryEntry(name: "neuer-beamer", ip: "10.20.0.151", mac: "00:1A:2B:3C:4D:78")
                ],
                ignored: [
                    InventoryIgnoredRow(line: 7, reason: "invalid MAC 00:1A:2B", raw: "altes-tablet;10.20.0.140;00:1A:2B")
                ]
            )
        ]
    }
}
