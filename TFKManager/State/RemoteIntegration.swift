import Foundation
import TFKManagerCore
import UIKit

/// Remote (IServ) mode integration for AppModel: meta discovery, ASWebAuthenticationSession
/// pairing, token bootstrap, OPNsense credentials, device unpair and all remote operations.
extension AppModel {
    // MARK: - Helpers

    func ensureRemoteClient() -> RemoteClient? {
        if let remoteClient { return remoteClient }
        guard !remoteProfile.instance.isEmpty,
              let apiBase = URL(string: remoteProfile.apiBase),
              apiBase.scheme?.lowercased() == "https" else { return nil }
        let client = RemoteClient(
            instance: remoteProfile.instance,
            apiBase: apiBase,
            transport: remoteTransport,
            tokenStore: KeychainRemoteTokenStore(instance: remoteProfile.instance)
        )
        remoteClient = client
        return client
    }

    @discardableResult
    func makeRemoteClient(instance: String, apiBase: URL) -> RemoteClient {
        let client = RemoteClient(
            instance: instance,
            apiBase: apiBase,
            transport: remoteTransport,
            tokenStore: KeychainRemoteTokenStore(instance: instance)
        )
        remoteClient = client
        return client
    }

    func remotePoolItem(for network: String) -> RemotePoolItem? {
        guard isRemoteMode else { return nil }
        let mapped = remoteMappedVLANs
        if let item = RemotePoolMapper.item(forNetwork: network, in: remotePools, mappedVLANs: mapped) {
            return item
        }
        // Without a VLAN list, pool items carry the server labels; match those as fallback.
        return remotePools?.items.first { item in
            item.label == network || item.iface == network
        }
    }

    func networkInterface(for network: String) -> String? {
        let mapped = remoteMappedVLANs
        if let vlan = mapped.first(where: { $0.label == network || $0.rawLabel == network }), !vlan.iface.isEmpty {
            return vlan.iface
        }
        if let vlan = mapped.first(where: { $0.aliases.contains(network) }), !vlan.iface.isEmpty {
            return vlan.iface
        }
        return ReservationChange.interface(for: network)
    }

    /// Interface behind a server network number, sent along so the server can refuse a mismatch.
    func remoteInterface(at index: Int) -> String? {
        let iface = remoteMappedVLANs.first { $0.index == index }?.iface ?? ""
        return iface.isEmpty ? nil : iface
    }

    func remoteNetworkIndex(for network: String) -> Int? {
        if isRemoteMode {
            let mapped = remoteMappedVLANs
            if !mapped.isEmpty {
                if let vlan = mapped.first(where: { $0.label == network }) { return vlan.index }
                return mapped.firstIndex(where: { $0.label == network })
            }
            return availableNetworks.firstIndex(of: network)
        }
        return availableNetworks.firstIndex(of: network)
    }

    func remoteRangeDraft(for network: String) -> (start: String, end: String) {
        if let item = remotePoolItem(for: network) {
            return (item.start ?? "", item.end ?? "")
        }
        if let vlan = remoteMappedVLANs.first(where: { $0.label == network }),
           let item = remotePools?.items.first(where: { $0.index == vlan.index }) {
            return (item.start ?? "", item.end ?? "")
        }
        return ("", "")
    }

    // MARK: - State transitions

    func stopRemoteBackgroundWork() {
        stopAutoRefresh()
        remoteRetryTask?.cancel()
        remoteRetryTask = nil
        firewall.stopIfRunning()
    }

    func wipeRemoteLocalData(clearBatchFlag: Bool = true) {
        leases = nil
        remotePools = nil
        remoteSession = nil
        remoteHistory = []
        remoteHistoryError = nil
        remoteIsLoadingHistory = false
        firewall.reset()
        errorMessage = nil
        writeError = nil
        writeMessage = nil
        services = nil
        serviceMessage = nil
        isLoadingServices = false
        isActingOnService = false
        remoteBatchLines = []
        remoteBatchStatusMessage = nil
        remoteBatchHaltHeadline = nil
        remoteBatchHaltDetail = nil
        remoteBatchInterruptedMessage = nil
        remoteBatchProgressDone = 0
        remoteBatchProgressTotal = 0
        remoteBatchLastCounts = nil
        remoteLogProbes = [:]
        remoteLogProbing = false
        remoteLogProbeProgress = 0
        remoteLogProbeCompleted = false
        remoteLogProbeError = nil
        remoteOpnsenseError = nil
        remoteOpnsenseInfo = nil
        remoteOpnsenseRetryAvailable = false
        remoteOpnsenseConnecting = false
        remoteSettingsMessage = nil
        if clearBatchFlag {
            if !remoteProfile.instance.isEmpty {
                RemoteLiveBatchStore.clear(instance: remoteProfile.instance)
            }
            remoteLiveBatch = nil
            remoteResumePrompt = nil
        }
    }

    func enterUnpairedAfterAuthLoss(message: String) {
        if !remoteProfile.instance.isEmpty {
            try? KeychainRemoteTokenStore(instance: remoteProfile.instance).clear()
            RemoteLiveBatchStore.clear(instance: remoteProfile.instance)
        }
        remoteClient = nil
        stopRemoteBackgroundWork()
        remoteSession = nil
        remoteOpnsenseStatus = nil
        wipeRemoteLocalData(clearBatchFlag: true)
        remoteState = .unpaired
        remoteStatusDetail = nil
        remoteMessage = message
        remoteInfoMessage = nil
        saveRemoteProfile()
    }

    func enterAccessDenied(message: String) {
        stopRemoteBackgroundWork()
        remoteState = .accessDenied
        remoteStatusDetail = nil
        remoteMessage = message
        remoteInfoMessage = nil
    }

    func enterRemoteDisabled(message: String) {
        stopRemoteBackgroundWork()
        remoteState = .remoteDisabled
        remoteStatusDetail = nil
        remoteMessage = message
        remoteInfoMessage = nil
    }

    func enterOpnsenseLoginRequired(
        username: String?,
        error: String?,
        info: String? = nil,
        retryAvailable: Bool = false
    ) {
        stopAutoRefresh()
        firewall.stopIfRunning()
        remoteState = .opnsenseLoginRequired(username: username)
        remoteStatusDetail = nil
        remoteOpnsenseError = error
        remoteOpnsenseInfo = info
        remoteOpnsenseRetryAvailable = retryAvailable
        remoteOpnsenseConnecting = false
    }

    @discardableResult
    func handleRemoteClientFailure(_ error: Error) -> String {
        let mapped = RemoteErrorText.message(for: error)
        if let clientError = error as? RemoteClientError {
            switch clientError {
            case .tokenInvalid, .refreshInvalid, .refreshFailed, .notPaired, .tokenStoreFailure:
                enterUnpairedAfterAuthLoss(message: mapped)
            case .forbidden:
                enterAccessDenied(message: mapped)
            case .remoteDisabled:
                enterRemoteDisabled(message: mapped)
            default:
                break
            }
        }
        return mapped
    }

    func applyRemoteSession(_ session: RemoteSessionResponse) {
        remoteSession = session
        if let version = session.version, !version.isEmpty {
            remoteProfile.serverVersion = version
        }
        if let user = session.iservUser, !user.isEmpty {
            remoteProfile.iservUser = user
        }
        if let status = session.opnsense {
            remoteOpnsenseStatus = status
        }
        saveRemoteProfile()
    }

    func enterRemoteReady(reloadBatchFlag: Bool = true) {
        remoteState = .ready
        remoteStatusDetail = nil
        remoteMessage = nil
        remoteInfoMessage = nil
        remoteOpnsenseError = nil
        remoteOpnsenseInfo = nil
        remoteOpnsenseRetryAvailable = false
        remoteOpnsenseConnecting = false
        errorMessage = nil
        if reloadBatchFlag && !remoteBatchRunning {
            if let stored = RemoteLiveBatchStore.load(instance: remoteProfile.instance) {
                remoteLiveBatch = stored
                if remoteResumePrompt == nil {
                    remoteResumePrompt = stored
                }
            } else {
                remoteLiveBatch = nil
            }
        }
        restartAutoRefresh()
    }

    // MARK: - Discovery / activation / pairing

    func onLaunch() async {
        guard isRemoteMode else { return }
        let hasAddress = !remoteProfile.iservAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !remoteProfile.packageURL.isEmpty
        if hasAddress {
            _ = await activateRemote(addressOverride: nil, updateField: false)
        }
    }

    func handleModeSwitchToRemote() async {
        guard isRemoteMode else { return }
        let hasAddress = !remoteProfile.iservAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !remoteProfile.packageURL.isEmpty
        if hasAddress {
            _ = await activateRemote(addressOverride: nil, updateField: false)
        } else {
            remoteState = .unpaired
            remoteMessage = nil
            remoteInfoMessage = nil
        }
    }

    func retryRemoteActivation() async {
        let address = remoteProfile.iservAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        if address.isEmpty {
            await activateRemote(addressOverride: nil, updateField: true)
        } else {
            await activateRemote(addressOverride: address, updateField: true)
        }
    }

    /// Probes `GET <package>/remote-api/v1/meta`, validates HTTPS/same-origin/product, and enters
    /// bootstrapping when tokens exist or `.unpaired` when the user still has to pair. Returns the
    /// probe validation result (`true` when meta is valid and remote is enabled).
    @discardableResult
    func activateRemote(addressOverride: String?, updateField: Bool) async -> Bool {
        guard !isDemo else { return false }
        remoteGeneration &+= 1
        let generation = remoteGeneration
        remoteTask?.cancel()
        remoteTask = nil
        remoteRetryTask?.cancel()
        remoteRetryTask = nil
        stopAutoRefresh()
        let rawAddress = (addressOverride ?? remoteProfile.iservAddress)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if updateField {
            remoteProfile.iservAddress = rawAddress
            saveRemoteProfile()
        }
        guard !rawAddress.isEmpty else {
            remoteState = .unpaired
            remoteMessage = L10n.s("Ungültige IServ-Adresse.")
            remoteInfoMessage = nil
            remoteStatusDetail = nil
            return false
        }
        remoteMessage = nil
        remoteInfoMessage = nil
        remoteMeta = nil
        remoteOpnsenseError = nil
        remoteOpnsenseInfo = nil
        remoteState = .bootstrapping
        remoteStatusDetail = L10n.s("IServ-Paket wird geprüft…")

        let result: RemoteProbeResult
        do {
            result = try await RemoteProbe.probe(address: rawAddress, transport: remoteTransport)
        } catch is CancellationError {
            return false
        } catch {
            guard generation == remoteGeneration else { return false }
            let message = RemoteErrorText.message(for: error)
            if let probeError = error as? RemoteProbeError, case .network = probeError {
                remoteState = .networkError(message)
                remoteStatusDetail = nil
                remoteMessage = nil
            } else {
                remoteState = .unpaired
                remoteStatusDetail = nil
                remoteMessage = message
            }
            return false
        }
        guard generation == remoteGeneration, !isDemo else { return false }

        let meta = result.meta
        let previousInstance = remoteProfile.instance
        if !previousInstance.isEmpty && previousInstance != meta.instanceString {
            // A different IServ instance must never reuse tokens or cached remote state.
            try? KeychainRemoteTokenStore(instance: previousInstance).clear()
            RemoteLiveBatchStore.clear(instance: previousInstance)
            remoteClient = nil
            wipeRemoteLocalData(clearBatchFlag: true)
            remoteProfile.deviceID = ""
            remoteProfile.iservUser = ""
            remoteSession = nil
            remoteOpnsenseStatus = nil
        }
        remoteMeta = meta
        remoteProfile.iservAddress = rawAddress
        remoteProfile.packageURL = result.target.packageURL.absoluteString
        remoteProfile.instance = meta.instanceString
        remoteProfile.apiBase = meta.apiBase.absoluteString
        remoteProfile.pairURL = meta.pairURL.absoluteString
        remoteProfile.serverVersion = meta.version
        if remoteProfile.deviceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            remoteProfile.deviceName = RemotePairingRequest.sanitizedDeviceName(UIDevice.current.name)
        }
        saveRemoteProfile()

        guard meta.remoteEnabled else {
            remoteState = .remoteDisabled
            remoteStatusDetail = nil
            remoteMessage = L10n.s("Remote-Zugriff ist auf diesem IServ nicht aktiviert.")
            remoteInfoMessage = nil
            stopAutoRefresh()
            return false
        }

        remoteInfoMessage = L10nF("TFK Manager {} auf {} gefunden.", meta.version, meta.instanceString)
        _ = makeRemoteClient(instance: meta.instanceString, apiBase: meta.apiBase)

        let storedTokens = try? KeychainRemoteTokenStore(instance: meta.instanceString).load()
        if let tokens = storedTokens {
            remoteProfile.deviceID = tokens.deviceID
            if !tokens.deviceName.isEmpty { remoteProfile.deviceName = tokens.deviceName }
            if !tokens.iservUser.isEmpty { remoteProfile.iservUser = tokens.iservUser }
            saveRemoteProfile()
            remoteState = .bootstrapping
            remoteStatusDetail = L10n.s("IServ-Sitzung wird geprüft…")
            await bootstrapRemoteSession(generation: generation)
            return remoteState == .ready
        }
        remoteState = .unpaired
        remoteStatusDetail = nil
        return true
    }

    func pairRemoteDevice() async {
        guard isRemoteMode, !isDemo else { return }
        let entered = remoteProfile.iservAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !entered.isEmpty else {
            remoteState = .unpaired
            remoteMessage = L10n.s("Ungültige IServ-Adresse.")
            remoteInfoMessage = nil
            return
        }
        let normalized = try? RemoteProbe.normalize(entered)
        let metaMatches = remoteMeta != nil && normalized?.packageURL.absoluteString == remoteProfile.packageURL
        if !metaMatches {
            let ok = await activateRemote(addressOverride: entered, updateField: true)
            guard ok, remoteMeta != nil, remoteState == .unpaired, !isDemo else { return }
        }
        guard let meta = remoteMeta, meta.remoteEnabled,
              !remoteProfile.instance.isEmpty,
              let apiBase = URL(string: remoteProfile.apiBase),
              let pairURL = RemoteOrigin.validatedSameOriginURL(remoteProfile.pairURL, base: apiBase) else {
            if remoteState != .remoteDisabled {
                remoteState = .unpaired
                remoteMessage = RemoteErrorText.message(for: RemoteProbeError.unexpectedResponse)
            }
            return
        }

        remoteGeneration &+= 1
        let pairingGeneration = remoteGeneration
        remoteTask?.cancel()
        remoteTask = nil
        remoteRetryTask?.cancel()
        remoteRetryTask = nil
        stopAutoRefresh()
        firewall.stopIfRunning()
        remoteMessage = nil
        remoteInfoMessage = nil
        remoteStatusDetail = nil
        remoteState = .pairing

        // PKCE secret, state and code stay local to this function scope until the exchange ends;
        // they are never logged, persisted or shown.
        let pkce = RemotePKCE.generate()
        let deviceName = RemotePairingRequest.sanitizedDeviceName(
            remoteProfile.deviceName.isEmpty ? UIDevice.current.name : remoteProfile.deviceName
        )
        remoteProfile.deviceName = deviceName
        saveRemoteProfile()
        let sheet = RemotePairingSheet()
        remotePairingSheet = sheet
        let code: String
        do {
            code = try await sheet.pair(
                pairURL: pairURL,
                state: pkce.state,
                challenge: pkce.challenge,
                deviceName: deviceName
            )
        } catch {
            guard pairingGeneration == remoteGeneration else { return }
            remotePairingSheet = nil
            remoteStatusDetail = nil
            remoteState = .unpaired
            if let sheetError = error as? RemotePairingSheetError {
                switch sheetError {
                case .cancelled:
                    remoteMessage = nil
                    remoteInfoMessage = L10n.s("Kopplung abgebrochen.")
                case .denied:
                    remoteMessage = nil
                    remoteInfoMessage = L10n.s("Die Kopplung wurde auf dem IServ abgebrochen.")
                case .startFailed:
                    remoteMessage = L10n.s("Kopplung fehlgeschlagen. Bitte erneut versuchen.")
                    remoteInfoMessage = nil
                }
            } else if let callbackError = error as? PairingCallbackError,
                      case .stateMismatch = callbackError {
                remoteMessage = RemoteErrorText.message(for: callbackError)
                remoteInfoMessage = nil
            } else {
                remoteMessage = RemoteErrorText.message(for: error)
                remoteInfoMessage = nil
            }
            return
        }
        guard pairingGeneration == remoteGeneration else {
            remotePairingSheet = nil
            return
        }
        remotePairingSheet = nil

        let client = makeRemoteClient(instance: remoteProfile.instance, apiBase: apiBase)
        do {
            let stored = try await client.pairDevice(code: code, codeVerifier: pkce.verifier)
            guard pairingGeneration == remoteGeneration, !isDemo else { return }
            remoteProfile.deviceID = stored.deviceID
            remoteProfile.deviceName = stored.deviceName
            remoteProfile.iservUser = stored.iservUser
            if let version = stored.serverVersion, !version.isEmpty {
                remoteProfile.serverVersion = version
            }
            if let pair = stored.pairURL, !pair.isEmpty,
               let validated = RemoteOrigin.validatedSameOriginURL(pair, base: apiBase) {
                remoteProfile.pairURL = validated.absoluteString
            }
            remoteProfile.apiBase = stored.apiBase
            saveRemoteProfile()
            remoteMessage = nil
            remoteInfoMessage = L10n.s("Gerät gekoppelt.")
            remoteState = .bootstrapping
            remoteStatusDetail = L10n.s("Verbindung zu IServ wird hergestellt…")
            await bootstrapRemoteSession(generation: pairingGeneration)
        } catch is CancellationError {
            guard pairingGeneration == remoteGeneration else { return }
            remoteState = .unpaired
            remoteStatusDetail = nil
            remoteMessage = L10n.s("Kopplung abgebrochen.")
        } catch {
            guard pairingGeneration == remoteGeneration else { return }
            remoteStatusDetail = nil
            if let clientError = error as? RemoteClientError {
                switch clientError {
                case .remoteDisabled:
                    enterRemoteDisabled(message: RemoteErrorText.message(for: error))
                    return
                case .pairing(let code, let message):
                    // Code/PKCE were consumed or rejected: wipe temporaries (scope ends) and
                    // require a fresh state/verifier/code on the next attempt.
                    remoteState = .unpaired
                    remoteMessage = RemoteErrorText.pairingText(forCode: code, message: message)
                    remoteInfoMessage = nil
                    return
                case .forbidden:
                    _ = handleRemoteClientFailure(error)
                    return
                case .tokenInvalid, .refreshInvalid, .refreshFailed, .notPaired:
                    enterUnpairedAfterAuthLoss(message: RemoteErrorText.message(for: error))
                    return
                default:
                    remoteState = .unpaired
                    remoteMessage = RemoteErrorText.message(for: error)
                    remoteInfoMessage = nil
                    return
                }
            }
            remoteState = .unpaired
            remoteMessage = RemoteErrorText.message(for: error)
            remoteInfoMessage = nil
        }
    }

    // MARK: - Session bootstrap & OPNsense

    func bootstrapRemoteSession(generation: Int) async {
        guard generation == remoteGeneration, !isDemo else { return }
        guard let client = ensureRemoteClient() else {
            remoteState = .unpaired
            remoteStatusDetail = nil
            remoteMessage = RemoteErrorText.message(for: RemoteClientError.notPaired)
            return
        }
        if case .bootstrapping = remoteState {
            if remoteStatusDetail == nil {
                remoteStatusDetail = L10n.s("Verbindung zu IServ wird hergestellt…")
            }
        } else {
            remoteState = .bootstrapping
            remoteStatusDetail = L10n.s("Verbindung zu IServ wird hergestellt…")
        }
        do {
            let session = try await client.session()
            guard generation == remoteGeneration, !isDemo else { return }
            if !session.ok {
                if session.remoteEnabled == false {
                    enterRemoteDisabled(message: L10n.s("Remote-Zugriff ist auf diesem IServ nicht aktiviert."))
                    return
                }
                if session.flags.needsLogin {
                    let username = session.username ?? session.opnsense?.username
                    enterOpnsenseLoginRequired(
                        username: username,
                        error: RemoteErrorText.operationFailure(session.flags)
                    )
                    return
                }
                let message = RemoteErrorText.operationFailure(session.flags)
                remoteState = .networkError(message)
                remoteStatusDetail = nil
                return
            }
            if session.remoteEnabled == false {
                enterRemoteDisabled(message: L10n.s("Remote-Zugriff ist auf diesem IServ nicht aktiviert."))
                return
            }
            applyRemoteSession(session)
            remoteMessage = nil
            if session.opnsense?.connected == true || remoteOpnsenseStatus?.connected == true {
                enterRemoteReady()
                _ = await refreshRemoteLeases()
            } else {
                await connectOpnsense(force: false, fromBootstrap: true, generation: generation)
            }
        } catch is CancellationError {
            return
        } catch {
            guard generation == remoteGeneration else { return }
            handleBootstrapFailure(error, generation: generation)
        }
    }

    func handleBootstrapFailure(_ error: Error, generation: Int) {
        if let clientError = error as? RemoteClientError {
            switch clientError {
            case .tokenInvalid, .refreshInvalid, .refreshFailed, .notPaired,
                 .forbidden, .remoteDisabled:
                _ = handleRemoteClientFailure(error)
                return
            case .accessCheckFailed:
                let message = RemoteErrorText.message(for: error)
                remoteState = .networkError(message)
                remoteStatusDetail = nil
                scheduleBootstrapRetry(generation: generation)
                return
            default:
                let message = RemoteErrorText.message(for: error)
                remoteState = .networkError(message)
                remoteStatusDetail = nil
                return
            }
        }
        remoteState = .networkError(RemoteErrorText.message(for: error))
        remoteStatusDetail = nil
    }

    func scheduleBootstrapRetry(generation: Int) {
        remoteRetryTask?.cancel()
        remoteRetryFailures += 1
        let delay = min(2 * pow(2, Double(min(remoteRetryFailures - 1, 5))), 30)
        remoteRetryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, !Task.isCancelled else { return }
            guard self.remoteGeneration == generation, self.isRemoteMode, !self.isDemo else { return }
            guard case .networkError = self.remoteState else { return }
            await self.bootstrapRemoteSession(generation: generation)
        }
    }

    func connectOpnsense(force: Bool, fromBootstrap: Bool, generation: Int) async {
        guard let client = ensureRemoteClient() else { return }
        let hadSaved = remoteOpnsenseStatus?.saved ?? remoteSession?.opnsense?.saved ?? false
        remoteOpnsenseConnecting = true
        if fromBootstrap {
            remoteState = .bootstrapping
            remoteStatusDetail = L10n.s("Verbinde mit OPNsense…")
        } else {
            remoteOpnsenseError = nil
            remoteOpnsenseInfo = nil
            remoteOpnsenseRetryAvailable = false
        }
        do {
            let response = try await client.connectOpnsense(force: force)
            guard generation == remoteGeneration || !fromBootstrap, !isDemo else { return }
            remoteOpnsenseConnecting = false
            if response.ok {
                let status = response.opnsense ?? RemoteOpnsenseStatus(
                    connected: true,
                    username: remoteOpnsenseStatus?.username,
                    saved: remoteOpnsenseStatus?.saved ?? hadSaved,
                    disconnected: false
                )
                remoteOpnsenseStatus = status
                remoteOpnsenseError = nil
                remoteOpnsenseInfo = nil
                remoteOpnsenseRetryAvailable = false
                enterRemoteReady()
                _ = await refreshRemoteLeases()
                return
            }
            if response.needsLogin == true {
                let username = response.username ?? remoteOpnsenseStatus?.username ?? remoteSession?.opnsense?.username
                enterOpnsenseLoginRequired(
                    username: username,
                    error: hadSaved
                        ? L10n.s("Die gespeicherte OPNsense-Anmeldung wurde abgelehnt. Bitte erneut anmelden.")
                        : (response.error?.isEmpty == false ? response.error : nil)
                )
                await refreshRemoteSessionSnapshot()
                if case .opnsenseLoginRequired(let current) = remoteState {
                    let updated = remoteOpnsenseStatus?.username ?? current
                    remoteState = .opnsenseLoginRequired(username: updated)
                }
            } else {
                enterOpnsenseLoginRequired(
                    username: response.username ?? remoteOpnsenseStatus?.username ?? remoteSession?.opnsense?.username,
                    error: response.error?.isEmpty == false
                        ? response.error
                        : L10n.s("Verbindung zu OPNsense fehlgeschlagen."),
                    retryAvailable: true
                )
            }
        } catch is CancellationError {
            remoteOpnsenseConnecting = false
        } catch {
            remoteOpnsenseConnecting = false
            let mapped = RemoteErrorText.message(for: error)
            if let clientError = error as? RemoteClientError {
                switch clientError {
                case .tokenInvalid, .refreshInvalid, .refreshFailed, .notPaired:
                    enterUnpairedAfterAuthLoss(message: mapped)
                    return
                case .forbidden:
                    enterAccessDenied(message: mapped)
                    return
                case .remoteDisabled:
                    enterRemoteDisabled(message: mapped)
                    return
                default:
                    break
                }
            }
            if fromBootstrap {
                let message = mapped
                remoteState = .networkError(message)
                remoteStatusDetail = nil
                if let clientError = error as? RemoteClientError, case .accessCheckFailed = clientError {
                    scheduleBootstrapRetry(generation: generation)
                }
            } else {
                enterOpnsenseLoginRequired(
                    username: remoteOpnsenseStatus?.username ?? remoteSession?.opnsense?.username,
                    error: mapped,
                    retryAvailable: true
                )
            }
        }
    }

    func refreshRemoteSessionSnapshot() async {
        guard let client = ensureRemoteClient() else { return }
        do {
            let session = try await client.session()
            if session.ok {
                applyRemoteSession(session)
            } else if session.flags.needsLogin {
                enterOpnsenseLoginRequired(
                    username: session.username ?? session.opnsense?.username,
                    error: RemoteErrorText.operationFailure(session.flags)
                )
            }
        } catch {
            if let clientError = error as? RemoteClientError {
                switch clientError {
                case .tokenInvalid, .refreshInvalid, .refreshFailed, .notPaired, .tokenStoreFailure:
                    enterUnpairedAfterAuthLoss(message: RemoteErrorText.message(for: error))
                case .forbidden:
                    enterAccessDenied(message: RemoteErrorText.message(for: error))
                case .remoteDisabled:
                    enterRemoteDisabled(message: RemoteErrorText.message(for: error))
                default:
                    break
                }
            }
        }
    }

    func retryOpnsenseConnect() async {
        guard isRemoteMode, !remoteOpnsenseConnecting else { return }
        await connectOpnsense(force: false, fromBootstrap: false, generation: remoteGeneration)
    }

    func loginOpnsense(username: String, password: String) async {
        guard isRemoteMode, !remoteOpnsenseConnecting else { return }
        let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !user.isEmpty, !password.isEmpty else {
            remoteOpnsenseError = L10n.s("Benutzername und Passwort eingeben.")
            remoteOpnsenseInfo = nil
            remoteOpnsenseRetryAvailable = false
            return
        }
        guard let client = ensureRemoteClient() else { return }
        let hadSaved = remoteOpnsenseStatus?.saved ?? remoteSession?.opnsense?.saved ?? false
        remoteOpnsenseConnecting = true
        remoteOpnsenseError = nil
        remoteOpnsenseInfo = nil
        remoteOpnsenseRetryAvailable = false
        defer { remoteOpnsenseConnecting = false }
        do {
            let response = try await client.loginOpnsense(username: user, password: password)
            if response.ok {
                let status = response.opnsense ?? RemoteOpnsenseStatus(
                    connected: true,
                    username: user,
                    saved: true,
                    disconnected: false
                )
                remoteOpnsenseStatus = status
                remoteOpnsenseError = nil
                remoteOpnsenseInfo = nil
                remoteOpnsenseRetryAvailable = false
                enterRemoteReady()
                _ = await refreshRemoteLeases()
            } else if response.needsLogin == true {
                let returnedUser = response.username ?? user
                remoteOpnsenseStatus = RemoteOpnsenseStatus(
                    connected: false,
                    username: returnedUser,
                    saved: hadSaved,
                    disconnected: remoteOpnsenseStatus?.disconnected
                )
                let serverError = response.error?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let wrongCredentials = serverError.isEmpty
                    || serverError.contains("Benutzername oder Passwort")
                    || serverError.contains("Anmeldung bei OPNsense fehlgeschlagen")
                enterOpnsenseLoginRequired(
                    username: returnedUser,
                    error: wrongCredentials
                        ? L10n.s("Anmeldung bei OPNsense fehlgeschlagen. Benutzername oder Passwort prüfen.")
                        : serverError
                )
                await refreshRemoteSessionSnapshot()
                if case .opnsenseLoginRequired = remoteState {
                    remoteState = .opnsenseLoginRequired(username: remoteOpnsenseStatus?.username ?? returnedUser)
                }
            } else {
                enterOpnsenseLoginRequired(
                    username: remoteOpnsenseStatus?.username ?? user,
                    error: response.error?.isEmpty == false
                        ? response.error
                        : L10n.s("Verbindung zu OPNsense fehlgeschlagen."),
                    retryAvailable: true
                )
                await refreshRemoteSessionSnapshot()
            }
        } catch is CancellationError {
            return
        } catch {
            let mapped = RemoteErrorText.message(for: error)
            if let clientError = error as? RemoteClientError {
                switch clientError {
                case .tokenInvalid, .refreshInvalid, .refreshFailed, .notPaired:
                    enterUnpairedAfterAuthLoss(message: mapped)
                    return
                case .forbidden:
                    enterAccessDenied(message: mapped)
                    return
                case .remoteDisabled:
                    enterRemoteDisabled(message: mapped)
                    return
                default:
                    break
                }
            }
            enterOpnsenseLoginRequired(
                username: remoteOpnsenseStatus?.username ?? user,
                error: mapped,
                retryAvailable: false
            )
        }
    }

    func connectSavedOpnsense() async {
        guard isRemoteMode, !remoteOpnsenseConnecting else { return }
        await connectOpnsense(force: true, fromBootstrap: false, generation: remoteGeneration)
    }

    func disconnectOpnsense() async {
        guard isRemoteMode, !remoteOpnsenseConnecting else { return }
        guard let client = ensureRemoteClient() else { return }
        remoteOpnsenseConnecting = true
        defer { remoteOpnsenseConnecting = false }
        do {
            let response = try await client.disconnectOpnsense()
            if response.ok {
                let username = response.opnsense?.username
                    ?? remoteOpnsenseStatus?.username
                    ?? remoteSession?.opnsense?.username
                let status = response.opnsense ?? RemoteOpnsenseStatus(
                    connected: false,
                    username: username,
                    saved: true,
                    disconnected: true
                )
                remoteOpnsenseStatus = status
                enterOpnsenseLoginRequired(
                    username: username,
                    error: nil,
                    info: L10n.s("Getrennt. Gespeicherte Zugangsdaten wurden beibehalten.")
                )
                await refreshRemoteSessionSnapshot()
                if case .opnsenseLoginRequired = remoteState {
                    remoteState = .opnsenseLoginRequired(username: remoteOpnsenseStatus?.username ?? username)
                }
            } else if response.needsLogin == true {
                enterOpnsenseLoginRequired(
                    username: response.username ?? remoteOpnsenseStatus?.username ?? remoteSession?.opnsense?.username,
                    error: response.error?.isEmpty == false ? response.error : L10n.s("Trennen fehlgeschlagen.")
                )
            } else {
                remoteSettingsMessage = response.error?.isEmpty == false
                    ? response.error
                    : L10n.s("Trennen fehlgeschlagen.")
            }
        } catch is CancellationError {
            return
        } catch {
            let mapped = handleRemoteClientFailure(error)
            if remoteState == .ready {
                remoteSettingsMessage = mapped
                await refreshRemoteSessionSnapshot()
                if remoteOpnsenseStatus?.connected == false || remoteOpnsenseStatus?.disconnected == true {
                    enterOpnsenseLoginRequired(
                        username: remoteOpnsenseStatus?.username,
                        error: mapped
                    )
                }
            } else if case .opnsenseLoginRequired = remoteState {
                remoteOpnsenseError = mapped
            }
        }
    }

    func forgetOpnsenseCredentials() async {
        guard isRemoteMode, !remoteOpnsenseConnecting else { return }
        guard let client = ensureRemoteClient() else { return }
        remoteOpnsenseConnecting = true
        defer { remoteOpnsenseConnecting = false }
        do {
            let response = try await client.forgetOpnsense()
            if response.ok {
                remoteOpnsenseStatus = response.opnsense ?? RemoteOpnsenseStatus(
                    connected: false,
                    username: nil,
                    saved: false,
                    disconnected: true
                )
                enterOpnsenseLoginRequired(
                    username: nil,
                    error: nil,
                    info: L10n.s("Zugangsdaten gelöscht.")
                )
                await refreshRemoteSessionSnapshot()
                if case .opnsenseLoginRequired = remoteState {
                    remoteState = .opnsenseLoginRequired(username: nil)
                }
            } else if response.needsLogin == true {
                enterOpnsenseLoginRequired(
                    username: response.username ?? remoteOpnsenseStatus?.username,
                    error: response.error?.isEmpty == false ? response.error : L10n.s("Zugangsdaten konnten nicht gelöscht werden.")
                )
            } else {
                remoteSettingsMessage = response.error?.isEmpty == false
                    ? response.error
                    : L10n.s("Zugangsdaten konnten nicht gelöscht werden.")
            }
        } catch is CancellationError {
            return
        } catch {
            let mapped = handleRemoteClientFailure(error)
            if remoteState == .ready {
                remoteSettingsMessage = mapped
                await refreshRemoteSessionSnapshot()
                if remoteOpnsenseStatus?.saved == false {
                    enterOpnsenseLoginRequired(username: nil, error: mapped)
                }
            } else if case .opnsenseLoginRequired = remoteState {
                remoteOpnsenseError = mapped
            }
        }
    }

    /// Revokes this device via `device/revoke` when possible and always clears local tokens and
    /// cached remote leases/batches/history/logs.
    func unpairRemoteDevice() async {
        guard !remoteSettingsWorking else { return }
        remoteSettingsWorking = true
        defer { remoteSettingsWorking = false }
        let instance = remoteProfile.instance
        var revokeError: String?
        if !instance.isEmpty,
           let tokens = try? KeychainRemoteTokenStore(instance: instance).load(),
           !tokens.accessToken.isEmpty {
            let client = ensureRemoteClient() ?? RemoteClient(
                instance: instance,
                apiBase: URL(string: remoteProfile.apiBase) ?? URL(string: "https://invalid.example")!,
                transport: remoteTransport,
                tokenStore: KeychainRemoteTokenStore(instance: instance)
            )
            do {
                let revoked = try await client.revokeDevice()
                if !revoked {
                    revokeError = L10nF(
                        "Gerät konnte nicht entkoppelt werden: {}",
                        L10n.s("Unerwartete IServ-Antwort. IServ-Adresse prüfen.")
                    )
                }
            } catch {
                revokeError = L10nF(
                    "Gerät konnte nicht entkoppelt werden: {}",
                    RemoteErrorText.message(for: error)
                )
            }
        }
        if !instance.isEmpty {
            try? KeychainRemoteTokenStore(instance: instance).clear()
            RemoteLiveBatchStore.clear(instance: instance)
        }
        remoteGeneration &+= 1
        remoteTask?.cancel()
        remoteTask = nil
        remoteRetryTask?.cancel()
        remoteRetryTask = nil
        stopAutoRefresh()
        remoteClient = nil
        remoteMeta = nil
        remoteSession = nil
        remoteOpnsenseStatus = nil
        remoteIsLoadingSession = false
        wipeRemoteLocalData(clearBatchFlag: true)
        remoteProfile.deviceID = ""
        remoteProfile.iservUser = ""
        saveRemoteProfile()
        remoteState = .unpaired
        remoteStatusDetail = nil
        remoteMessage = revokeError
        remoteInfoMessage = revokeError == nil ? L10n.s("Gerät entkoppelt.") : nil
    }

    // MARK: - Background / foreground

    func handleBackground() {
        guard !isDemo else { return }
        stopAutoRefresh()
        remoteRetryTask?.cancel()
        remoteRetryTask = nil
        if firewall.isRunning {
            firewallPausedForBackground = true
        }
        firewall.stopIfRunning()
    }

    func handleForeground() async {
        guard !isDemo else { return }
        let shouldResumeFirewall = firewallPausedForBackground && firewallScreenActive
        firewallPausedForBackground = false
        if connection != nil {
            restartAutoRefresh()
            _ = await refreshLeases()
            if shouldResumeFirewall, firewallScreenActive, !firewall.isRunning {
                startFirewallLog()
            }
            return
        }
        guard connectionMode == .remote else { return }
        remoteRetryFailures = 0
        switch remoteState {
        case .ready:
            await foregroundRemoteRefresh()
        case .unpaired, .accessDenied, .remoteDisabled, .networkError:
            let hasAddress = !remoteProfile.iservAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !remoteProfile.packageURL.isEmpty
            if hasAddress {
                _ = await activateRemote(addressOverride: nil, updateField: false)
            }
        case .opnsenseLoginRequired:
            await refreshRemoteSessionSnapshot()
            if remoteOpnsenseStatus?.connected == true {
                enterRemoteReady(reloadBatchFlag: false)
                _ = await refreshRemoteLeases()
            }
        case .bootstrapping, .pairing:
            restartAutoRefresh()
        }
        if shouldResumeFirewall, firewallScreenActive, !firewall.isRunning, remoteState == .ready {
            startFirewallLog()
        }
    }

    func foregroundRemoteRefresh() async {
        guard isRemoteMode, remoteState == .ready, let client = ensureRemoteClient() else { return }
        do {
            let session = try await client.session()
            guard isRemoteMode else { return }
            if !session.ok {
                if session.remoteEnabled == false {
                    enterRemoteDisabled(message: L10n.s("Remote-Zugriff ist auf diesem IServ nicht aktiviert."))
                    return
                }
                if session.flags.needsLogin {
                    enterOpnsenseLoginRequired(
                        username: session.username ?? session.opnsense?.username,
                        error: RemoteErrorText.operationFailure(session.flags)
                    )
                    return
                }
                errorMessage = RemoteErrorText.operationFailure(session.flags)
                return
            }
            if session.remoteEnabled == false {
                enterRemoteDisabled(message: L10n.s("Remote-Zugriff ist auf diesem IServ nicht aktiviert."))
                return
            }
            applyRemoteSession(session)
            if session.opnsense?.connected == false, remoteOpnsenseStatus?.connected != true {
                await connectOpnsense(force: false, fromBootstrap: false, generation: remoteGeneration)
                return
            }
            enterRemoteReady(reloadBatchFlag: false)
            restartAutoRefresh()
            _ = await refreshRemoteLeases()
        } catch is CancellationError {
            return
        } catch {
            let mapped = handleRemoteClientFailure(error)
            if remoteState == .ready {
                errorMessage = mapped
            }
        }
    }

    // MARK: - Leases, pools, export

    func refreshRemoteLeases() async -> Bool {
        guard isRemoteMode, let client = ensureRemoteClient() else { return false }
        guard !isLoadingLeases else { return true }
        isLoadingLeases = true
        defer { isLoadingLeases = false }
        do {
            let response = try await client.refreshLeases()
            guard isRemoteMode else { return false }
            guard response.ok else {
                let message = RemoteErrorText.operationFailure(response.flags)
                if response.needsLogin == true {
                    enterOpnsenseLoginRequired(
                        username: response.username ?? remoteOpnsenseStatus?.username ?? remoteSession?.opnsense?.username,
                        error: response.error?.isEmpty == false ? response.error : L10n.s("Die OPNsense-Sitzung ist abgelaufen. Bitte erneut anmelden.")
                    )
                }
                errorMessage = message
                return false
            }
            if let config = response.config {
                // The server may have recognised the networks during this very refresh.
                remoteSession = remoteSession?.replacing(config: config)
            }
            let mapped = RemoteLeaseMapper.map(response, mappedVLANs: remoteMappedVLANs)
            leases = ApplianceLeases(
                staticReservations: mapped.staticReservations,
                dynamicLeases: mapped.dynamicLeases
            )
            if let pools = response.pools {
                remotePools = pools
            }
            errorMessage = nil
            return true
        } catch is CancellationError {
            return false
        } catch {
            let mapped = handleRemoteClientFailure(error)
            if remoteState == .ready {
                errorMessage = mapped
            }
            return false
        }
    }

    func saveRemoteRanges(_ ranges: [String: AddressRange]) async -> String? {
        guard let client = ensureRemoteClient() else {
            return L10n.s("Nicht gekoppelt")
        }
        // The server expects every network in its own order, including those hidden here.
        let mapped = remoteMappedVLANs
        let networks = mapped.isEmpty ? availableNetworks : mapped.map(\.label)
        let ordered: [RemoteRange] = networks.map { network in
            guard availableNetworks.contains(network) else {
                let saved = remoteRangeDraft(for: network)
                return RemoteRange(start: saved.start, end: saved.end)
            }
            if let range = ranges[network] {
                return RemoteRange(start: range.start.description, end: range.end.description)
            }
            return RemoteRange(start: "", end: "")
        }
        do {
            let response = try await client.savePools(ranges: ordered)
            guard isRemoteMode else { return nil }
            if response.ok {
                if let pools = response.pools { remotePools = pools }
                _ = await refreshRemoteLeases()
                return nil
            }
            let message = RemoteErrorText.operationFailure(response.flags)
            if response.needsLogin == true {
                enterOpnsenseLoginRequired(
                    username: response.username ?? remoteOpnsenseStatus?.username,
                    error: message
                )
            }
            errorMessage = message
            return message
        } catch is CancellationError {
            return L10n.s("Abgebrochen.")
        } catch {
            return handleRemoteClientFailure(error)
        }
    }

    func detectRemoteAddressRange(for network: String) async throws -> (start: String, end: String) {
        guard let client = ensureRemoteClient() else {
            throw MessageError(RemoteErrorText.message(for: RemoteClientError.notPaired))
        }
        guard let iface = networkInterface(for: network), !iface.isEmpty else {
            throw MessageError(L10n.s("Netz nicht gefunden."))
        }
        do {
            let response = try await client.detectPool(iface: iface)
            if response.ok, let start = response.start, let end = response.end, !start.isEmpty, !end.isEmpty {
                return (start, end)
            }
            let message = RemoteErrorText.operationFailure(response.flags)
            if response.needsLogin == true {
                enterOpnsenseLoginRequired(
                    username: response.username ?? remoteOpnsenseStatus?.username,
                    error: message
                )
            }
            throw MessageError(message)
        } catch let error as MessageError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw MessageError(handleRemoteClientFailure(error))
        }
    }

    func exportRemoteUsageCSV() async throws -> URL {
        guard isRemoteMode, let client = ensureRemoteClient() else {
            throw MessageError(RemoteErrorText.message(for: RemoteClientError.notPaired))
        }
        do {
            let response = try await client.usageCSV()
            if response.ok, let csv = response.csv, !csv.isEmpty {
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("usage-history.csv")
                try Data(csv.utf8).write(to: url, options: .atomic)
                return url
            }
            let message: String
            if let error = response.error, error.contains("Noch keine Auslastung") {
                message = L10n.s("Noch keine Auslastung aufgezeichnet.")
            } else {
                message = RemoteErrorText.operationFailure(response.flags)
            }
            if response.needsLogin == true {
                enterOpnsenseLoginRequired(
                    username: response.username ?? remoteOpnsenseStatus?.username,
                    error: message
                )
            }
            throw MessageError(message)
        } catch let error as MessageError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw MessageError(handleRemoteClientFailure(error))
        }
    }

    // MARK: - Services

    func refreshRemoteServices() async {
        guard isRemoteMode, let client = ensureRemoteClient(), !isLoadingServices else { return }
        isLoadingServices = true
        defer { isLoadingServices = false }
        do {
            let response = try await client.listServices()
            guard isRemoteMode else { return }
            guard response.ok else {
                let message = RemoteErrorText.operationFailure(response.flags)
                if response.needsLogin == true {
                    enterOpnsenseLoginRequired(
                        username: response.username ?? remoteOpnsenseStatus?.username,
                        error: message
                    )
                    serviceMessage = message
                    return
                }
                if services != nil { serviceMessage = message }
                return
            }
            services = (response.services ?? []).map(\.service)
            serviceMessage = nil
        } catch is CancellationError {
            return
        } catch {
            let mapped = handleRemoteClientFailure(error)
            if remoteState == .ready, services != nil {
                serviceMessage = mapped
            }
        }
    }

    func performRemoteServiceAction(_ action: ServiceAction, on service: ApplianceService) async {
        guard isRemoteMode, !isActingOnService else { return }
        guard action.isAvailable(service) else {
            serviceMessage = L10n.s("Diese Aktion ist für den Dienst nicht verfügbar.")
            return
        }
        if action == .stop && (service.locked || !service.canStop) {
            serviceMessage = L10n.s("Gesperrter oder zentraler Dienst: Stoppen ist gesperrt. Neu starten verwenden.")
            return
        }
        guard let client = ensureRemoteClient() else { return }
        isActingOnService = true
        serviceMessage = L10n.s("Wird ausgeführt…")
        defer { isActingOnService = false }
        do {
            let response = try await client.serviceAction(action: action.rawValue, id: service.id)
            guard isRemoteMode else { return }
            if let rows = response.services {
                services = rows.map(\.service)
            }
            if response.ok {
                if let message = response.message, !message.isEmpty {
                    serviceMessage = message
                } else {
                    let now = services?.first { $0.id == service.id }?.running ?? service.running
                    serviceMessage = L10n.s("Dienst aktualisiert: ")
                        + "\(service.name) · \(Self.serviceState(before: service.running, after: now))"
                }
            } else {
                let message = response.error?.isEmpty == false
                    ? response.error!
                    : RemoteErrorText.operationFailure(response.flags)
                if response.needsLogin == true {
                    enterOpnsenseLoginRequired(
                        username: response.username ?? remoteOpnsenseStatus?.username,
                        error: message
                    )
                    serviceMessage = message
                    return
                }
                serviceMessage = message
                if response.uncertain == true || response.services == nil {
                    if let reloaded = try? await client.listServices(), reloaded.ok,
                       let rows = reloaded.services {
                        services = rows.map(\.service)
                    }
                }
            }
        } catch is CancellationError {
            return
        } catch {
            let mapped = handleRemoteClientFailure(error)
            serviceMessage = mapped
            // Never auto-retry a service action after a transport error; reload to verify state.
            if let clientError = error as? RemoteClientError, case .writeTransportUncertain = clientError {
                if let reloaded = try? await client.listServices(), reloaded.ok,
                   let rows = reloaded.services {
                    services = rows.map(\.service)
                }
            }
        }
    }

    // MARK: - Inventory compare / batch

    func remoteCompareInventory(_ payload: RemoteInventorySourcePayload) async throws -> RemoteInventoryCompareResponse {
        guard isRemoteMode, let client = ensureRemoteClient() else {
            throw MessageError(RemoteErrorText.message(for: RemoteClientError.notPaired))
        }
        do {
            let response = try await client.compareInventory(payload)
            guard response.ok else {
                let message = RemoteErrorText.operationFailure(response.flags)
                if response.needsLogin == true {
                    enterOpnsenseLoginRequired(
                        username: response.username ?? remoteOpnsenseStatus?.username,
                        error: message
                    )
                }
                throw MessageError(message)
            }
            return response
        } catch let error as MessageError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw MessageError(handleRemoteClientFailure(error))
        }
    }

    func remotePrepareBatch(_ payload: RemoteInventorySourcePayload) async throws -> RemoteBatchPrepareResponse {
        guard isRemoteMode, let client = ensureRemoteClient() else {
            throw MessageError(RemoteErrorText.message(for: RemoteClientError.notPaired))
        }
        do {
            let response = try await client.prepareBatch(payload)
            guard response.ok else {
                let message = RemoteErrorText.operationFailure(response.flags)
                if response.needsLogin == true {
                    enterOpnsenseLoginRequired(
                        username: response.username ?? remoteOpnsenseStatus?.username,
                        error: message
                    )
                }
                throw MessageError(message)
            }
            return response
        } catch let error as MessageError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw MessageError(handleRemoteClientFailure(error))
        }
    }

    func remoteApplyBatch(selected: [Int], dryRun: Bool) async throws -> RemoteBatchApplyResponse {
        guard isRemoteMode, let client = ensureRemoteClient() else {
            throw MessageError(RemoteErrorText.message(for: RemoteClientError.notPaired))
        }
        do {
            let response = try await client.applyBatch(selected: selected, dryRun: dryRun)
            if response.needsLogin == true {
                let message = RemoteErrorText.operationFailure(response.flags)
                enterOpnsenseLoginRequired(
                    username: response.username ?? remoteOpnsenseStatus?.username,
                    error: message
                )
                throw RemoteOperationError(message: message)
            }
            return response
        } catch let error as RemoteOperationError {
            throw error
        } catch let error as MessageError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            var uncertain = false
            if let clientError = error as? RemoteClientError, case .writeTransportUncertain = clientError { uncertain = true }
            let mapped = handleRemoteClientFailure(error)
            throw RemoteOperationError(message: mapped, isUncertain: uncertain)
        }
    }

    func beginRemoteLiveBatch(total: Int, label: String) {
        let flag = RemoteLiveBatchFlag(total: total, label: label, startedAt: Date())
        remoteLiveBatch = flag
        remoteBatchHaltHeadline = nil
        remoteBatchHaltDetail = nil
        remoteBatchInterruptedMessage = nil
        remoteBatchStatusMessage = nil
        remoteBatchProgressDone = 0
        remoteBatchProgressTotal = total
        remoteBatchLastCounts = nil
        if !remoteProfile.instance.isEmpty {
            RemoteLiveBatchStore.save(flag, instance: remoteProfile.instance)
        }
    }

    func finishRemoteLiveBatch(flagCleared: Bool) {
        if flagCleared {
            if !remoteProfile.instance.isEmpty {
                RemoteLiveBatchStore.clear(instance: remoteProfile.instance)
            }
            remoteLiveBatch = nil
            remoteBatchCancelRequested = false
        }
    }

    func promptRemoteBatchResumeIfNeeded() {
        guard !remoteBatchRunning, remoteResumePrompt == nil, let flag = remoteLiveBatch else { return }
        remoteResumePrompt = flag
    }

    func runRemoteLiveBatch() async {
        guard isRemoteMode, !remoteBatchRunning, remoteState == .ready, let flag = remoteLiveBatch else { return }
        remoteBatchRunning = true
        remoteBatchCancelRequested = false
        remoteBatchStatusMessage = L10n.s("Stapel wird in Teilen ausgeführt…")
        remoteBatchHaltHeadline = nil
        remoteBatchHaltDetail = nil
        remoteBatchInterruptedMessage = nil
        remoteBatchLines = []
        remoteBatchProgressDone = 0
        remoteBatchProgressTotal = flag.total
        remoteBatchLastCounts = nil
        defer { remoteBatchRunning = false }

        var accumulator = RemoteBatchRunAccumulator()
        while !Task.isCancelled && !remoteBatchCancelRequested {
            guard isRemoteMode, remoteState == .ready else { break }
            let response: RemoteBatchRunResponse
            do {
                response = try await remoteBatchRunChunk()
            } catch is CancellationError {
                return
            } catch {
                let mapped = RemoteErrorText.message(for: error)
                if remoteState == .ready {
                    // Never auto-retry writes after a transport/server error; keep the live-batch
                    // flag for resume/cancel and verify leases first.
                    remoteBatchStatusMessage = nil
                    remoteBatchInterruptedMessage = mapped
                }
                _ = await refreshRemoteLeases()
                return
            }
            let decision = accumulator.apply(response)
            remoteBatchLines = accumulator.lines
            remoteBatchProgressDone = accumulator.doneSteps
            if accumulator.total > 0 { remoteBatchProgressTotal = accumulator.total }
            remoteBatchLastCounts = accumulator.counts
            switch decision {
            case .continueRunning:
                continue
            case .completed:
                finishRemoteLiveBatch(flagCleared: true)
                remoteBatchStatusMessage = L10n.s("Stapel abgeschlossen.")
                remoteBatchHaltHeadline = nil
                remoteBatchHaltDetail = nil
                remoteBatchInterruptedMessage = nil
                await loadRemoteHistory()
                _ = await refreshRemoteLeases()
                return
            case .notActive:
                finishRemoteLiveBatch(flagCleared: true)
                remoteBatchStatusMessage = L10n.s("Kein Stapel aktiv.")
                remoteBatchInterruptedMessage = nil
                await loadRemoteHistory()
                _ = await refreshRemoteLeases()
                return
            case .halted(let reason, let rawReason, let error, let uncertain, let needsLogin, let username):
                finishRemoteLiveBatch(flagCleared: true)
                let headline = remoteBatchHaltHeadlineText(reason: reason, rawReason: rawReason)
                let detail = error.flatMap { $0.isEmpty ? nil : $0 }
                remoteBatchHaltHeadline = headline
                remoteBatchHaltDetail = detail
                remoteBatchStatusMessage = nil
                remoteBatchInterruptedMessage = nil
                switch reason {
                case .needsLogin:
                    let loginName = username ?? remoteOpnsenseStatus?.username ?? remoteSession?.opnsense?.username
                    let message = [headline, detail].compactMap { $0 }.joined(separator: " ")
                    enterOpnsenseLoginRequired(username: loginName, error: message)
                case .deviceRevoked:
                    let message = [headline, detail].compactMap { $0 }.joined(separator: " ")
                    try? KeychainRemoteTokenStore(instance: remoteProfile.instance).clear()
                    enterUnpairedAfterAuthLoss(message: message)
                case .remoteDisabled:
                    let message = [headline, detail].compactMap { $0 }.joined(separator: " ")
                    enterRemoteDisabled(message: message)
                case .uncertain, .transport, .none:
                    _ = await refreshRemoteLeases()
                    if remoteState == .ready {
                        await loadRemoteHistory()
                    }
                }
                _ = (needsLogin, uncertain)
                return
            case .failed(let error):
                remoteBatchStatusMessage = nil
                if response.needsLogin == true {
                    let message = error?.isEmpty == false
                        ? error!
                        : L10n.s("Die OPNsense-Sitzung ist abgelaufen. Bitte erneut anmelden.")
                    enterOpnsenseLoginRequired(
                        username: response.username ?? remoteOpnsenseStatus?.username ?? remoteSession?.opnsense?.username,
                        error: message
                    )
                    return
                }
                remoteBatchInterruptedMessage = error?.isEmpty == false
                    ? error
                    : L10n.s("Unerwartete IServ-Antwort. IServ-Adresse prüfen.")
                _ = await refreshRemoteLeases()
                return
            }
        }
        if remoteBatchCancelRequested && !Task.isCancelled {
            remoteBatchCancelRequested = false
            await performRemoteBatchCancel()
        }
    }

    func remoteBatchRunChunk() async throws -> RemoteBatchRunResponse {
        guard let client = ensureRemoteClient() else {
            throw MessageError(RemoteErrorText.message(for: RemoteClientError.notPaired))
        }
        do {
            return try await client.runBatch()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            var uncertain = false
            if let clientError = error as? RemoteClientError, case .writeTransportUncertain = clientError { uncertain = true }
            let mapped = handleRemoteClientFailure(error)
            throw RemoteOperationError(message: mapped, isUncertain: uncertain)
        }
    }

    func remoteBatchHaltHeadlineText(reason: RemoteBatchHaltReason?, rawReason: String?) -> String {
        switch reason {
        case .uncertain:
            L10n.s("Stapel angehalten: Das Ergebnis eines Schreibvorgangs auf dem TFK Router ist unklar. Leases aktualisieren und das Ergebnis prüfen.")
        case .needsLogin:
            L10n.s("Stapel angehalten: OPNsense-Anmeldung erforderlich. Erneut anmelden, danach Leases aktualisieren und den Stapel erneut prüfen.")
        case .transport:
            L10n.s("Stapel angehalten: Verbindung zum TFK Router unterbrochen. Leases aktualisieren und das Ergebnis prüfen.")
        case .deviceRevoked:
            L10n.s("Stapel angehalten: Dieses Gerät wurde widerrufen. Gerät erneut koppeln, bevor weitergearbeitet wird.")
        case .remoteDisabled:
            L10n.s("Stapel angehalten: Remote-Zugriff ist auf diesem IServ nicht aktiviert.")
        case .none:
            rawReason.map { "\(L10n.s("Stapel angehalten")) (\($0))" } ?? L10n.s("Stapel angehalten")
        }
    }

    func cancelRemoteLiveBatch() async {
        if remoteBatchRunning {
            remoteBatchCancelRequested = true
            return
        }
        await performRemoteBatchCancel()
    }

    func performRemoteBatchCancel() async {
        guard isRemoteMode, let client = ensureRemoteClient() else { return }
        do {
            let response = try await client.cancelBatch()
            guard isRemoteMode else { return }
            if response.ok {
                if let lines = response.lines {
                    remoteBatchLines.append(contentsOf: lines)
                }
                finishRemoteLiveBatch(flagCleared: true)
                remoteBatchStatusMessage = nil
                remoteBatchInterruptedMessage = nil
                remoteBatchHaltHeadline = nil
                remoteBatchHaltDetail = nil
                await loadRemoteHistory()
                _ = await refreshRemoteLeases()
            } else if response.flags.isNoActiveBatch {
                finishRemoteLiveBatch(flagCleared: true)
                remoteBatchStatusMessage = L10n.s("Kein Stapel aktiv.")
                remoteBatchInterruptedMessage = nil
                await loadRemoteHistory()
                _ = await refreshRemoteLeases()
            } else if response.needsLogin == true {
                let message = RemoteErrorText.operationFailure(response.flags)
                enterOpnsenseLoginRequired(
                    username: response.username ?? remoteOpnsenseStatus?.username,
                    error: message
                )
            } else {
                remoteBatchInterruptedMessage = RemoteErrorText.operationFailure(response.flags)
            }
        } catch is CancellationError {
            return
        } catch {
            let mapped = handleRemoteClientFailure(error)
            if remoteState == .ready {
                remoteBatchInterruptedMessage = mapped
                await loadRemoteHistory()
            } else if case .unpaired = remoteState {
                finishRemoteLiveBatch(flagCleared: true)
            }
        }
    }

    // MARK: - Lease move

    func reviewRemoteLeaseMove(_ request: RemoteLeaseMoveRequest) async throws -> RemoteMoveReport {
        guard isRemoteMode, let client = ensureRemoteClient() else {
            throw MessageError(RemoteErrorText.message(for: RemoteClientError.notPaired))
        }
        do {
            let response = try await client.reviewMove(request)
            guard response.ok, let report = response.report else {
                let message = RemoteErrorText.operationFailure(response.flags)
                if response.needsLogin == true {
                    enterOpnsenseLoginRequired(
                        username: response.username ?? remoteOpnsenseStatus?.username,
                        error: message
                    )
                }
                throw MessageError(message)
            }
            return report
        } catch let error as MessageError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw MessageError(handleRemoteClientFailure(error))
        }
    }

    func applyRemoteLeaseMove(_ request: RemoteLeaseMoveRequest, action: String) async throws -> String? {
        guard isRemoteMode, let client = ensureRemoteClient() else {
            throw MessageError(RemoteErrorText.message(for: RemoteClientError.notPaired))
        }
        var outcome: Result<String?, RemoteOperationError> = .success(nil)
        do {
            let response = try await client.applyMove(request, action: action)
            if response.ok {
                outcome = .success(response.description)
            } else if response.needsLogin == true {
                let message = response.error?.isEmpty == false
                    ? response.error!
                    : RemoteErrorText.operationFailure(response.flags)
                enterOpnsenseLoginRequired(
                    username: response.username ?? remoteOpnsenseStatus?.username,
                    error: message
                )
                outcome = .failure(RemoteOperationError(message: message, isStale: response.stale ?? false, isUncertain: response.uncertain ?? false))
            } else {
                let message: String
                if response.stale == true {
                    message = response.error?.isEmpty == false
                        ? response.error!
                        : L10n.s("Die Daten haben sich geändert. Aktualisieren und erneut prüfen.")
                } else if response.uncertain == true {
                    message = L10n.s("Das Ergebnis des Schreibvorgangs ist unklar. Nicht automatisch wiederholen; zuerst den Bestand aktualisieren und prüfen.")
                } else {
                    message = response.error?.isEmpty == false
                        ? response.error!
                        : RemoteErrorText.operationFailure(response.flags)
                }
                outcome = .failure(RemoteOperationError(
                    message: message,
                    isStale: response.stale ?? false,
                    isUncertain: response.uncertain ?? false
                ))
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            let message = handleRemoteClientFailure(error)
            var uncertain = false
            if let clientError = error as? RemoteClientError, case .writeTransportUncertain = clientError { uncertain = true }
            outcome = .failure(RemoteOperationError(message: message, isUncertain: uncertain))
        }
        // Refresh leases after both success and failure; uncertain writes may have been applied.
        _ = await refreshRemoteLeases()
        return try outcome.get()
    }

    // MARK: - Firewall polling

    func startFirewallLog() {
        if isDemo {
            firewall.loadDemo()
            return
        }
        if isRemoteMode {
            guard let client = ensureRemoteClient() else { return }
            firewall.startRemote(
                client: client,
                onNeedsLogin: { [weak self] username in
                    guard let self, self.isRemoteMode else { return }
                    if case .ready = self.remoteState {
                        self.enterOpnsenseLoginRequired(
                            username: username ?? self.remoteOpnsenseStatus?.username,
                            error: L10n.s("Für die TFK-Router-Abfrage ist eine gültige OPNsense-Anmeldung erforderlich.")
                        )
                    }
                },
                onAuthFailure: { [weak self] error in
                    guard let self, self.isRemoteMode else { return }
                    let mapped = self.handleRemoteClientFailure(error)
                    if case .ready = self.remoteState {
                        self.errorMessage = mapped
                    }
                }
            )
        } else if let api = connection?.api {
            firewall.start(api: api)
        }
    }

    // MARK: - Syslog

    func remoteLogSortedNames() -> [String] {
        let order = SystemLogCatalog.names
        func rank(_ name: String) -> Int {
            switch remoteLogProbes[name] ?? .unchecked {
            case .readable: 0
            case .empty: 1
            case .unreadable: 2
            case .unchecked: 3
            }
        }
        let positions = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
        return order.sorted { lhs, rhs in
            let left = rank(lhs)
            let right = rank(rhs)
            if left != right { return left < right }
            return (positions[lhs] ?? 0) < (positions[rhs] ?? 0)
        }
    }

    func remoteLogIsUnreadable(_ name: String) -> Bool {
        if case .unreadable = remoteLogProbes[name] { return true }
        return false
    }

    func remoteLogIsEmpty(_ name: String) -> Bool {
        if case .empty = remoteLogProbes[name] { return true }
        return false
    }

    func probeRemoteLogs() async {
        guard isRemoteMode, !isDemo, let client = ensureRemoteClient(), !remoteLogProbing else { return }
        remoteLogProbing = true
        remoteLogProbeCompleted = false
        remoteLogProbeError = nil
        remoteLogProbeProgress = 0
        remoteLogProbes = Dictionary(uniqueKeysWithValues: SystemLogCatalog.names.map { ($0, .unchecked) })
        defer { remoteLogProbing = false }
        for (index, log) in SystemLogCatalog.names.enumerated() {
            if Task.isCancelled { break }
            remoteLogProbeProgress = index + 1
            do {
                let response = try await client.probeLog(log: log)
                guard isRemoteMode else { break }
                if response.needsLogin == true {
                    let message = RemoteErrorText.operationFailure(response.flags)
                    enterOpnsenseLoginRequired(
                        username: response.username ?? remoteOpnsenseStatus?.username,
                        error: message
                    )
                    remoteLogProbeError = L10nF(
                        "Logzugriff konnte nicht geprüft werden: {}",
                        message
                    )
                    break
                }
                guard response.ok else {
                    remoteLogProbeError = L10nF(
                        "Logzugriff konnte nicht geprüft werden: {}",
                        RemoteErrorText.operationFailure(response.flags)
                    )
                    break
                }
                switch response.access?.lowercased() {
                case "readable":
                    remoteLogProbes[log] = .readable
                case "empty":
                    remoteLogProbes[log] = .empty
                default:
                    remoteLogProbes[log] = .unreadable(reason: response.reason)
                }
            } catch is CancellationError {
                break
            } catch {
                let mapped = handleRemoteClientFailure(error)
                remoteLogProbeError = L10nF("Logzugriff konnte nicht geprüft werden: {}", mapped)
                break
            }
        }
        remoteLogProbeCompleted = true
    }

    func loadRemoteLog(
        _ log: String,
        page: Int,
        count: Int,
        severity: String,
        search: String
    ) async throws -> (entries: [LogEntry], total: UInt64?) {
        guard isRemoteMode, let client = ensureRemoteClient() else {
            throw MessageError(RemoteErrorText.message(for: RemoteClientError.notPaired))
        }
        let request = RemoteSyslogReadRequest(
            log: log,
            page: page,
            count: count,
            severity: severity,
            search: search
        )
        do {
            let response = try await client.readLog(request)
            if response.ok {
                let total = response.total.map { UInt64(max($0, 0)) }
                return (RemotePayloadMapper.logEntries(from: response.rows ?? []), total)
            }
            let message = RemoteErrorText.operationFailure(response.flags)
            if response.needsLogin == true {
                enterOpnsenseLoginRequired(
                    username: response.username ?? remoteOpnsenseStatus?.username,
                    error: message
                )
            }
            throw MessageError(message)
        } catch let error as MessageError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw MessageError(handleRemoteClientFailure(error))
        }
    }

    // MARK: - Updates

    func loadRemoteUpdates() async throws -> RemoteUpdatesLoadResponse {
        guard isRemoteMode, let client = ensureRemoteClient() else {
            throw MessageError(RemoteErrorText.message(for: RemoteClientError.notPaired))
        }
        do {
            let response = try await client.loadUpdates()
            guard response.ok else {
                let message = RemoteErrorText.operationFailure(response.flags)
                if response.needsLogin == true {
                    enterOpnsenseLoginRequired(
                        username: response.username ?? remoteOpnsenseStatus?.username,
                        error: message
                    )
                }
                throw MessageError(message)
            }
            return response
        } catch let error as MessageError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw MessageError(handleRemoteClientFailure(error))
        }
    }

    // MARK: - Network activity

    func analyzeRemoteActivity() async throws -> RemoteActivityAnalysisResponse {
        guard isRemoteMode, let client = ensureRemoteClient() else {
            throw MessageError(RemoteErrorText.message(for: RemoteClientError.notPaired))
        }
        if leases == nil {
            _ = await refreshRemoteLeases()
        }
        guard let leases else {
            let message = errorMessage ?? L10n.s("Keine Leases geladen")
            throw MessageError(message)
        }
        let mappedVLANs = remoteMappedVLANs
        let dynamicLabels = Dictionary(uniqueKeysWithValues: mappedVLANs.map { vlan in
            (vlan.label, vlan.rawLabel.isEmpty ? (vlan.iface.isEmpty ? vlan.label : vlan.iface) : vlan.rawLabel)
        })
        let request = RemoteActivityRequest.make(
            networks: availableNetworks,
            statics: leases.staticReservations,
            dynamics: leases.dynamicLeases,
            events: firewall.events,
            dynamicInterfaceLabels: dynamicLabels
        )
        do {
            let response = try await client.analyzeActivity(request)
            guard response.ok else {
                let message = RemoteErrorText.operationFailure(response.flags)
                if response.needsLogin == true {
                    enterOpnsenseLoginRequired(
                        username: response.username ?? remoteOpnsenseStatus?.username,
                        error: message
                    )
                }
                throw MessageError(message)
            }
            return response
        } catch let error as MessageError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw MessageError(handleRemoteClientFailure(error))
        }
    }

    // MARK: - History

    func loadRemoteHistory() async {
        guard isRemoteMode, let client = ensureRemoteClient() else { return }
        guard !remoteIsLoadingHistory else { return }
        remoteIsLoadingHistory = true
        defer { remoteIsLoadingHistory = false }
        do {
            let response = try await client.listHistory()
            guard isRemoteMode else { return }
            guard response.ok else {
                let message = RemoteErrorText.operationFailure(response.flags)
                if response.needsLogin == true {
                    enterOpnsenseLoginRequired(
                        username: response.username ?? remoteOpnsenseStatus?.username,
                        error: message
                    )
                }
                remoteHistoryError = message
                return
            }
            remoteHistory = response.entries ?? []
            remoteHistoryError = nil
        } catch is CancellationError {
            return
        } catch {
            let mapped = handleRemoteClientFailure(error)
            if remoteState == .ready {
                remoteHistoryError = mapped
            }
        }
    }
}
