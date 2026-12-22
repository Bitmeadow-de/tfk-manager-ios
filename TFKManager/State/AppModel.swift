import Foundation
import Observation
import TFKManagerCore

enum RemoteLogAccessState: Equatable {
    case unchecked
    case readable
    case empty
    case unreadable(reason: String?)
}

struct PoolSummary {
    let start: String
    let end: String
    let used: UInt64
    let capacity: UInt64
    let statics: UInt64
    let dynamic: UInt64
    let clashes: UInt64
    let percent: UInt64
    let level: NetworkUsage.Level
    let peakUsed: UInt64?
    let peakLabel: String?
}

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

    // MARK: - Direct connection state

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
    var ranges: [String: AddressRange] = [:]
    /// Which interface carries which network on the connected router (direct mode).
    var routerNetworks: RouterNetworks?
    var peaks: [String: UsagePeak] = [:]
    var inventory: [String: [InventoryStore.Role: InventoryStore.Source]] = [:]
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

    // MARK: - Remote (IServ) connection state

    var connectionMode: ConnectionMode = RemoteProfileStore.loadMode()
    var remoteProfile: RemoteProfile = RemoteProfileStore.loadProfile()
    var remoteState: RemoteSessionState = .unpaired
    var remoteStatusDetail: String?
    var remoteMessage: String?
    var remoteInfoMessage: String?
    var remoteMeta: ValidatedRemoteMeta?
    var remoteSession: RemoteSessionResponse?
    var remotePools: RemotePools?
    var remoteIsLoadingSession = false
    var remoteHistory: [RemoteHistoryEntry] = []
    var remoteIsLoadingHistory = false
    var remoteHistoryError: String?
    var remoteOpnsenseStatus: RemoteOpnsenseStatus?
    var remoteOpnsenseError: String?
    var remoteOpnsenseInfo: String?
    var remoteOpnsenseConnecting = false
    var remoteOpnsenseRetryAvailable = false
    var remoteSettingsMessage: String?
    var remoteSettingsWorking = false
    var remoteLiveBatch: RemoteLiveBatchFlag?
    var remoteBatchRunning = false
    var remoteBatchCancelRequested = false
    var remoteBatchLines: [String] = []
    var remoteBatchStatusMessage: String?
    var remoteBatchHaltHeadline: String?
    var remoteBatchHaltDetail: String?
    var remoteBatchInterruptedMessage: String?
    var remoteBatchProgressDone = 0
    var remoteBatchProgressTotal = 0
    var remoteBatchLastCounts: RemoteBatchCounts?
    var remoteResumePrompt: RemoteLiveBatchFlag?
    var remoteBatchSheetActive = false
    var remoteLogProbes: [String: RemoteLogAccessState] = [:]
    var remoteLogProbing = false
    var remoteLogProbeProgress = 0
    var remoteLogProbeCompleted = false
    var remoteLogProbeError: String?
    var firewallScreenActive = false
    var firewallPausedForBackground = false

    @ObservationIgnored var remoteTransport: any RemoteTransport = URLSessionRemoteTransport()
    @ObservationIgnored var remoteClient: RemoteClient?
    @ObservationIgnored var remotePairingSheet: RemotePairingSheet?
    @ObservationIgnored var remoteTask: Task<Void, Never>?
    @ObservationIgnored var remoteRetryTask: Task<Void, Never>?
    @ObservationIgnored var remoteGeneration = 0
    @ObservationIgnored var remoteRetryFailures = 0

    /// In-app language override; persisted and applied immediately.
    var language: AppLanguage = LanguageStore.stored {
        didSet {
            guard language != oldValue else { return }
            LanguageStore.stored = language
            LanguageBundle.apply(language)
        }
    }

    /// Refreshes leases in the background (about two minutes, backing off on failures).
    var autoRefreshLeases = false {
        didSet {
            guard autoRefreshLeases != oldValue else { return }
            UserDefaults.standard.set(autoRefreshLeases, forKey: Self.autoRefreshKey)
            restartAutoRefresh()
        }
    }

    private static let autoRefreshKey = "lease.autoRefresh"
    var autoRefreshTask: Task<Void, Never>?
    private var leaseFailures = 0
    private var reviewDepth = 0

    /// Kept only between a certificate prompt and the retry, so trusting a certificate does not
    /// ask for the password a second time.
    private var attemptPassword: String?
    private var loggedUsage: [String: NetworkUsage] = [:]

    init() {
        LanguageBundle.apply(LanguageStore.stored)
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

    /// True when the remote IServ mode (not direct, not demo) is selected.
    var isRemoteMode: Bool {
        connectionMode == .remote && !isDemo
    }

    /// Signed in, or showing the debug fixture for screenshots and previews.
    var showsLeases: Bool {
        connection != nil || isDemo || (isRemoteMode && remoteState == .ready)
    }

    var remoteMappedVLANs: [RemoteMappedVLAN] {
        RemoteVLANMapper.map(vlans: remoteSession?.config?.vlans ?? [])
    }

    /// Network labels shown in pickers. Direct mode has the managed networks this router carries; remote mode
    /// follows the server VLAN list in order and keeps unknown labels instead of mislabelling them.
    var availableNetworks: [String] {
        if isRemoteMode {
            let mapped = remoteMappedVLANs
            if !mapped.isEmpty {
                let present = mapped.filter(\.isAvailable)
                return (present.isEmpty ? mapped : present).map(\.label)
            }
        } else if let routerNetworks, !routerNetworks.ifaces.isEmpty {
            return LeaseNetwork.allCases.filter { routerNetworks.ifaces[$0] != nil }.map(\.rawValue)
        }
        return LeaseNetwork.allCases.map(\.rawValue)
    }

    var canSubmit: Bool {
        !isConnecting
            && !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: - Mode selection

    func setConnectionMode(_ mode: ConnectionMode) {
        guard connectionMode != mode else { return }
        connectionMode = mode
        RemoteProfileStore.saveMode(mode)
        remoteGeneration &+= 1
        remoteTask?.cancel()
        remoteTask = nil
        remoteRetryTask?.cancel()
        remoteRetryTask = nil
        stopAutoRefresh()
        firewall.reset()
        if mode == .remote, !isDemo {
            Task { [weak self] in
                await self?.handleModeSwitchToRemote()
            }
        }
    }

    func saveRemoteProfile() {
        RemoteProfileStore.saveProfile(remoteProfile)
    }

    // MARK: - Direct connect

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
            errorMessage = L10n.s("Benutzername fehlt.")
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
                    prompt: L10n.s("Passwort für den TFK Router eingeben.")
                ) else {
                    errorMessage = L10n.s("Bitte das Passwort eingeben.")
                    return
                }
                secret = saved
            } catch {
                errorMessage = Self.message(for: error)
                return
            }
        } else {
            errorMessage = L10n.s("Bitte das Passwort eingeben.")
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
        if let host = connection?.origin.host?.lowercased() {
            let normalized = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            for cookie in HTTPCookieStorage.shared.cookies ?? [] {
                let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
                if domain == normalized || domain == host {
                    HTTPCookieStorage.shared.deleteCookie(cookie)
                }
            }
        }
        connection = nil
        routerNetworks = nil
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

    /// Ends the current session: direct mode signs out locally (saved password stays); remote
    /// mode only disconnects this device's OPNsense session (saved credentials stay on IServ).
    func disconnectAction() async {
        if isDemo {
            signOut()
            return
        }
        if isRemoteMode {
            await disconnectOpnsense()
        } else {
            signOut()
        }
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
        if isRemoteMode {
            return await refreshRemoteLeases()
        }
        guard let api = connection?.api else { return false }
        guard !isLoadingLeases else { return true }
        isLoadingLeases = true
        defer { isLoadingLeases = false }
        do {
            defer { routerNetworks = connection == nil ? nil : api.networks }
            leases = try await api.loadLeases()
            errorMessage = nil
            recordUsage(origin: api.origin)
            return true
        } catch {
            errorMessage = Self.message(for: error)
            return false
        }
    }

    /// Store a manual network assignment (`nil`: detect automatically) and reload the leases.
    func chooseNetworks(_ choice: [LeaseNetwork: String]?) async {
        guard let api = connection?.api else { return }
        api.chooseNetworks(choice)
        routerNetworks = api.networks
        await refreshLeases()
    }

    func restartAutoRefresh() {
        autoRefreshTask?.cancel()
        autoRefreshTask = nil
        guard autoRefreshLeases,
              connection != nil || (isRemoteMode && remoteState == .ready) else { return }
        autoRefreshTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if self.reviewDepth > 0 || self.remoteBatchRunning
                    || (self.isRemoteMode && self.remoteState != .ready) {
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

    func stopAutoRefresh() {
        autoRefreshTask?.cancel()
        autoRefreshTask = nil
    }

    /// Utilisation for one network, or `nil` while no address range is configured.
    func usage(for network: String) -> NetworkUsage? {
        if isRemoteMode {
            return remotePoolItem(for: network)?.usage?.networkUsage
        }
        guard let range = ranges[network], let leases else { return nil }
        return NetworkUsageCalculator.usage(
            range: range,
            statics: leases.staticReservations.filter { $0.network == network },
            dynamic: leases.dynamicLeases.filter { $0.network == network }
        )
    }

    func poolSummary(for network: String) -> PoolSummary? {
        if isRemoteMode {
            guard let item = remotePoolItem(for: network),
                  let usage = item.usage?.networkUsage else { return nil }
            return PoolSummary(
                start: item.start ?? "",
                end: item.end ?? "",
                used: usage.used,
                capacity: usage.capacity,
                statics: usage.statics,
                dynamic: usage.dynamic,
                clashes: usage.clashes,
                percent: item.usage?.percent ?? usage.percent,
                level: usage.level,
                peakUsed: (item.peak ?? 0) > 0 ? item.peak : nil,
                peakLabel: item.peakAt
            )
        }
        guard let usage = usage(for: network) else { return nil }
        let range = ranges[network]
        let peak = peaks[network]
        return PoolSummary(
            start: range?.start.description ?? "",
            end: range?.end.description ?? "",
            used: usage.used,
            capacity: usage.capacity,
            statics: usage.statics,
            dynamic: usage.dynamic,
            clashes: usage.clashes,
            percent: usage.percent,
            level: usage.level,
            peakUsed: (peak?.used ?? 0) > 0 ? peak?.used : nil,
            peakLabel: peak.map { $0.at.formatted(date: .abbreviated, time: .shortened) }
        )
    }

    func peak(for network: String) -> UsagePeak? {
        if isRemoteMode {
            guard let item = remotePoolItem(for: network), let peak = item.peak, peak > 0, let label = item.peakAt else {
                return nil
            }
            return UsagePeak(used: peak, at: Self.remotePoolDate(label) ?? Date())
        }
        return peaks[network]
    }

    static func remotePoolDate(_ value: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.date(from: value)
    }

    /// Saves address ranges. Direct mode stores them locally; remote mode sends `pools/save`.
    /// Returns an error message, or `nil` on success.
    @discardableResult
    func saveRanges(_ ranges: [String: AddressRange]) async -> String? {
        if isRemoteMode {
            return await saveRemoteRanges(ranges)
        }
        self.ranges = ranges
        guard let origin = connection?.origin else { return nil }
        RangeStore.save(ranges, origin: origin)
        return nil
    }

    // MARK: - Inventory (direct/local)

    func reloadInventory() {
        var loaded: [String: [InventoryStore.Role: InventoryStore.Source]] = [:]
        for network in LeaseNetwork.allCases.map(\.rawValue) {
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
        network: String,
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

    func clearInventory(network: String, role: InventoryStore.Role) {
        InventoryStore.remove(network: network, role: role)
        inventory[network]?[role] = nil
        inventoryError = nil
    }

    func inventorySource(for network: String, role: InventoryStore.Role) -> InventoryStore.Source? {
        inventory[network]?[role]
    }

    /// Reservations currently configured on the appliance, used when no CSV is imported.
    func liveInventory(for network: String) -> InventoryStore.Source? {
        guard let leases, connection != nil || isDemo else { return nil }
        let rows = leases.staticReservations
            .filter { $0.network == network }
            .map { InventoryEntry(name: $0.hostname, ip: $0.ip, mac: $0.mac) }
        let host = connection?.origin.host ?? "firewall.schule.de"
        return InventoryStore.Source(name: "OPNsense · \(host)", rows: rows, ignored: [])
    }

    /// Imported CSV wins; otherwise the live snapshot stands in for the existing inventory.
    func existingInventory(for network: String) -> InventoryStore.Source? {
        inventorySource(for: network, role: .existing) ?? liveInventory(for: network)
    }

    // MARK: - Services

    func refreshServices() async {
        if isRemoteMode {
            await refreshRemoteServices()
            return
        }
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
        if isRemoteMode {
            await performRemoteServiceAction(action, on: service)
            return
        }
        guard let api = connection?.api, !isActingOnService else {
            if !isActingOnService {
                serviceMessage = L10n.s("Im Demo-Modus wird nichts auf den TFK Router geschrieben.")
            }
            return
        }
        guard action.isAvailable(service) else {
            serviceMessage = L10n.s("Diese Aktion ist für den Dienst nicht verfügbar.")
            return
        }
        isActingOnService = true
        serviceMessage = L10n.s("Wird ausgeführt…")
        defer { isActingOnService = false }
        do {
            try await api.serviceAction(action, id: service.id)
            try? await Task.sleep(for: .seconds(2))
            let rows = try? await api.loadServices()
            if let rows { services = rows }
            let now = rows?.first { $0.id == service.id }?.running ?? service.running
            serviceMessage = L10n.s("Dienst aktualisiert: ") + "\(service.name) · \(Self.serviceState(before: service.running, after: now))"
        } catch {
            serviceMessage = Self.message(for: error)
            if case ApplianceWriteError.uncertain = error {
                let rows = try? await api.loadServices()
                if let rows { services = rows }
            }
        }
    }

    static func serviceState(before: Bool, after: Bool) -> String {
        let was = before ? L10n.s("läuft") : L10n.s("gestoppt")
        let now = after ? L10n.s("läuft") : L10n.s("gestoppt")
        return "\(was) → \(now)"
    }

    // MARK: - Conversion (direct/local)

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

    /// Create, change or delete one reservation (direct mode). The check is repeated on fresh
    /// reservations right before writing.
    func saveReservation(_ draft: ReservationDraft, action: ReservationPreparation.Action) async -> Bool {
        guard let api = connection?.api else {
            writeError = L10n.s("Im Demo-Modus wird nichts auf den TFK Router geschrieben.")
            return false
        }
        guard !isWriting else { return false }
        isWriting = true
        writeError = nil
        writeMessage = nil
        defer { isWriting = false }
        do {
            let current = try await api.loadReservationSnapshot()
            let change = try ReservationPreparation.prepare(draft: draft, action: action, snapshot: current)
            try await api.applyReservation(change)
            recordRun(["OK · " + Self.describe(change)])
            await refreshLeases()
            writeMessage = change.path == "del_static_lease"
                ? L10n.s("Lease gelöscht.")
                : L10n.s("Reservierung gespeichert.")
            return true
        } catch {
            writeError = Self.message(for: error)
            if case ApplianceWriteError.uncertain = error {
                await refreshLeases()
            }
            return false
        }
    }

    /// Delete one reservation, directly or through IServ. Sets `writeError` when it fails.
    func deleteReservation(_ lease: Lease) async -> Bool {
        var draft = ReservationDraft.from(dynamic: lease)
        draft.original = lease
        guard isRemoteMode else { return await saveReservation(draft, action: .delete) }
        guard !isWriting else { return false }
        isWriting = true
        writeError = nil
        writeMessage = nil
        defer { isWriting = false }
        guard let index = remoteNetworkIndex(for: lease.network) else {
            writeError = L10n.s("Netz nicht gefunden.")
            return false
        }
        let values = RemoteLeaseDTO(name: lease.hostname, ip: lease.ip, mac: lease.mac)
        var request = RemoteLeaseMoveRequest(
            network: index, name: values.name, ip: values.ip, mac: values.mac, original: values
        )
        request.iface = remoteInterface(at: index)
        do {
            _ = try await applyRemoteLeaseMove(request, action: "delete")
            writeMessage = L10n.s("Lease gelöscht.")
            return true
        } catch is CancellationError {
            return false
        } catch {
            writeError = Self.message(for: error)
            return false
        }
    }

    /// The listed static lease with these values, if it is in a network this app manages.
    func managedLease(matching lease: Lease) -> Lease? {
        let rows = (leases?.staticReservations ?? []).filter {
            $0.isSameReservation(as: lease) && availableNetworks.contains($0.network)
        }
        return rows.first { $0.network == lease.network } ?? rows.first
    }

    /// Existing reservations as leases, for the batch precheck.
    func existingLeaseRows(for network: String) -> [Lease] {
        (existingInventory(for: network)?.rows ?? []).map {
            Lease(
                network: network,
                ip: $0.ip,
                mac: $0.mac.uppercased(),
                hostname: $0.name,
                kind: .staticReservation
            )
        }
    }

    /// Runs a reviewed batch sequentially (direct mode): stops before the next item when
    /// cancelled, on a rejected write it continues, and on an uncertain write it stops and
    /// refreshes the leases.
    func applyBatch(
        _ batch: ReservationBatch,
        shouldCancel: () -> Bool = { false }
    ) async -> [String] {
        guard let api = connection?.api else {
            return [L10n.s("Im Demo-Modus wird nichts auf den TFK Router geschrieben.")]
        }
        guard !isWriting else { return [] }
        isWriting = true
        writeError = nil
        writeMessage = nil
        defer { isWriting = false }
        // The reviewed list may be an imported file or minutes old: check against the router.
        let current: ReservationSnapshot
        do {
            current = try await api.loadReservationSnapshot()
        } catch {
            return [L10nF("Vorprüfung hat den Stapel gestoppt: {}", Self.message(for: error))]
        }
        do {
            try batch.validate(against: current.managed[batch.network] ?? [])
        } catch let error as ReservationBatchError {
            return [L10nF("Vorprüfung hat den Stapel gestoppt: {}", Self.batchMessage(for: error))]
        } catch {
            return [Self.message(for: error)]
        }
        let changes = batch.changes()
        var lines: [String] = []
        var written = 0
        for (index, change) in changes.enumerated() {
            if shouldCancel() {
                lines.append(L10nF("Vor Eintrag {} von {} abgebrochen.", "\(index + 1)", "\(changes.count)"))
                break
            }
            do {
                try await api.applyReservation(change)
                written += 1
                lines.append("OK · " + Self.describe(change))
            } catch ApplianceWriteError.rejected(let detail) {
                lines.append(L10n.s("Abgelehnt") + " · \(Self.describe(change)): \(detail)")
            } catch {
                let remaining = changes.count - index - 1
                lines.append(
                    L10n.s("Unbestätigt") + " · \(Self.describe(change)): "
                        + Self.message(for: error) + " "
                        + L10nF("{} verbleibende Vorgänge übersprungen.", "\(remaining)")
                )
                break
            }
        }
        recordRun(lines)
        await refreshLeases()
        if written == changes.count {
            writeMessage = L10n.s("Stapel abgeschlossen.")
        } else {
            writeError = L10nF("Stapel nicht vollständig: {} von {} Änderungen gespeichert.", "\(written)", "\(changes.count)")
        }
        return lines
    }

    static func describe(_ change: ReservationChange) -> String {
        let verb: String
        switch change.path {
        case "add_static_lease": verb = L10n.s("Hinzufügen")
        case "update_static_lease": verb = L10n.s("Aktualisieren")
        case "del_static_lease": verb = L10n.s("Löschen")
        default: verb = change.path
        }
        return "\(verb) \(change.lease.hostname) · \(change.lease.ip) · \(change.lease.mac)"
    }

    static func batchMessage(for error: ReservationBatchError) -> String {
        switch error {
        case .staleReservation(let name, let ip):
            return L10nF("Reservierung geändert: {} · {}. Aktualisieren und erneut prüfen.", name, ip)
        case .duplicateMAC(let mac):
            return L10n.s("Mehrere Reservierungen nutzen") + " \(mac)."
        case .conflict(let name, let key):
            return L10nF("{} steht im Konflikt mit bestehendem {}.", name, key)
        }
    }

    func inventoryRows(for network: String) -> [InventoryComparisonRow] {
        let incoming = inventorySource(for: network, role: .incoming)
        let existing = existingInventory(for: network)
        guard incoming != nil || existing != nil else { return [] }
        return InventoryComparison.compare(incoming: incoming?.rows, existing: existing?.rows)
    }

    /// The append-only CSV, once at least one sample has been recorded (direct mode).
    var usageExportURL: URL? {
        guard !isRemoteMode,
              let origin = connection?.origin,
              let url = UsageLogStore.fileURL(origin: origin),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    func recordRun(_ lines: [String]) {
        guard !lines.isEmpty, !isDemo, !isRemoteMode else { return }
        RunLogStore.append(lines)
        runHistory = RunLogStore.load()
    }

    private func recordUsage(origin: URL) {
        let now = Date()
        var peaks = self.peaks
        var samples: [UsageSample] = []
        for network in LeaseNetwork.allCases.map(\.rawValue) {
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
                samples.append(UsageSample(timestamp: now, network: network, usage: usage))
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
        routerNetworks = nil
        ranges = RangeStore.load(origin: origin)
        peaks = PeakStore.load(origin: origin)
        loggedUsage = [:]
        firewall.reset()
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
        if error is RemoteClientError || error is RemoteProbeError || error is RemoteAddressError
            || error is MessageError || error is RemoteOperationError
            || error is PairingCallbackError || error is RemotePairingSheetError {
            return RemoteErrorText.message(for: error)
        }
        if error is CancellationError {
            return L10n.s("Abgebrochen.")
        }
        if let error = error as? ApplianceAPIError {
            switch error {
            case .invalidResponse:
                return L10n.s("Der TFK Router hat unerwartet geantwortet.")
            case .httpStatus(let status):
                return L10n.s("Der TFK Router hat einen HTTP-Fehler gemeldet.") + " (HTTP \(status))"
            case .loginRejected:
                return L10n.s("Anmeldung abgelehnt. Benutzername und Passwort prüfen.")
            case .missingOrigin:
                return L10n.s("Der TFK Router hat eine ungültige Weiterleitung geliefert.")
            case .sessionExpired:
                return L10n.s("Sitzung abgelaufen. Bitte erneut anmelden.")
            case .certificateNeedsApproval:
                return L10n.s("Das Zertifikat des TFK Routers ist nicht vertraut.")
            }
        }
        if let error = error as? LeaseParserError {
            switch error {
            case .invalidJSON:
                return L10n.s("Der TFK Router hat ungültige Lease-Daten geliefert.")
            case .missingStaticNetwork(let name):
                return L10n.s("Der TFK Router hat ein Netz nicht geliefert.") + " (\(name))"
            case .invalidStaticLease:
                return L10n.s("Der TFK Router hat eine unvollständige Reservierung geliefert.")
            case .missingDynamicRows:
                return L10n.s("Der TFK Router hat keine dynamischen Leases geliefert.")
            }
        }
        if error is ServiceParserError {
            return L10n.s("Der TFK Router hat keine Dienstliste geliefert.")
        }
        if let error = error as? SystemLogError {
            switch error {
            case .invalidLogName:
                return L10n.s("Der Logname ist ungültig.")
            case .invalidJSON, .missingRows:
                return L10n.s("Dieses Log kann auf dem TFK Router nicht gelesen werden.")
            }
        }
        if let error = error as? ApplianceWriteError {
            switch error {
            case .rejected(let detail):
                return L10n.s("Der TFK Router hat die Änderung abgelehnt.") + " (\(detail))"
            case .uncertain(let detail):
                return L10n.s("Unklar, ob die Änderung gespeichert wurde. Leases aktualisieren.") + " (\(detail))"
            }
        }
        if let error = error as? ReservationDraftError {
            switch error {
            case .missingHostname: return L10n.s("Hostnamen eingeben.")
            case .invalidMAC: return L10n.s("Gültige MAC-Adresse eingeben.")
            case .invalidIP: return L10n.s("Gültige IPv4-Adresse eingeben.")
            case .conflict: return L10n.s("Für dieses Lease existiert bereits ein statisches Lease. Aktuelle Werte prüfen.")
            case .noUpdateSelection: return L10n.s("IP oder MAC zum Aktualisieren auswählen.")
            case .staleReservation: return L10n.s("Das ausgewählte statische Lease hat sich geändert oder gehört zu einer anderen Schnittstelle.")
            case .duplicateValue: return L10n.s("Ein anderes statisches Lease verwendet einen ausgewählten Wert.")
            case .ambiguousMAC: return L10n.s("Diese MAC-Adresse ist im Netz mehrfach reserviert. Bitte zuerst einen der Einträge löschen.")
            }
        }
        if error is UpdatesParserError {
            return L10n.s("Der TFK Router hat ungültige Updatedaten geliefert.")
        }
        if let error = error as? ReservationBatchError {
            return Self.batchMessage(for: error)
        }
        if let error = error as? InventoryCSVError {
            switch error {
            case .missingColumn(let column):
                return L10n.s("In der CSV-Datei fehlt eine Spalte.") + " (\(column))"
            }
        }
        if let error = error as? ConnectionOriginError {
            switch error {
            case .invalidAddress:
                return L10n.s("Bitte eine gültige TFK-Router-Adresse eingeben, zum Beispiel https://tfk-router.schule.de.")
            case .httpsRequired:
                return L10n.s("Die Adresse muss mit https:// beginnen.")
            case .originOnly:
                return L10n.s("Nur die Adresse des TFK Routers eingeben, ohne Pfad, Abfrage oder Zugangsdaten.")
            }
        }
        if error is SecureStore.StoreError {
            return L10n.s("Der Zugriff auf den Schlüsselbund ist fehlgeschlagen.")
        }
        if let error = error as? URLError {
            switch error.code {
            case .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .timedOut,
                 .networkConnectionLost, .dnsLookupFailed:
                return L10n.s("Der TFK Router ist nicht erreichbar. Adresse und Netzwerk prüfen.")
            case .serverCertificateUntrusted, .secureConnectionFailed:
                return L10n.s("Das Zertifikat des TFK Routers ist nicht vertraut.")
            default:
                return L10n.s("Die Verbindung ist fehlgeschlagen.")
            }
        }
        return L10n.s("Die Verbindung ist fehlgeschlagen.")
    }
}

extension AppModel {
    /// Opens the app with local sample data for App Review and screenshots. No network requests
    /// are made and no writes reach an appliance.
    func enterDemoMode() {
        remoteGeneration &+= 1
        remoteTask?.cancel()
        remoteTask = nil
        remoteRetryTask?.cancel()
        remoteRetryTask = nil
        remoteClient = nil
        autoRefreshTask?.cancel()
        autoRefreshTask = nil
        firewall.reset()
        connection = nil
        routerNetworks = nil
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
            LeaseNetwork.green.rawValue: AddressRange(start: "10.20.0.100", end: "10.20.0.199")!,
            LeaseNetwork.byod.rawValue: AddressRange(start: "10.30.0.100", end: "10.30.0.199")!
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
            LeaseNetwork.green.rawValue: UsagePeak(used: 74, at: Date().addingTimeInterval(-86_400 * 12)),
            LeaseNetwork.byod.rawValue: UsagePeak(used: 41, at: Date().addingTimeInterval(-86_400 * 3))
        ]
        services = [
            ApplianceService(id: "dhcpd", name: "dhcpd", description: "ISC DHCPv4 server", running: true, locked: true),
            ApplianceService(id: "unbound", name: "unbound", description: "Unbound DNS resolver", running: true, locked: false),
            ApplianceService(id: "nginx", name: "nginx", description: "Web server", running: false, locked: false),
            ApplianceService(id: "cron", name: "cron", description: "Scheduled jobs", running: true, locked: false)
        ]
        inventory[LeaseNetwork.green.rawValue] = [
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
