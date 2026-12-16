import Foundation
import Observation
import TFKManagerCore

@MainActor
@Observable
final class AppModel {
    struct Connection {
        let api: ApplianceAPI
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

    /// Kept only between a certificate prompt and the retry, so trusting a certificate does not
    /// ask for the password a second time.
    private var attemptPassword: String?

    init() {
        if let profile = ProfileStore.load() {
            address = profile.address
            username = profile.username
            remembersPassword = profile.remembersPassword
        }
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
        attemptPassword = nil
        password = ""
        errorMessage = nil
        leases = nil
        ranges = [:]
    }

    func refreshLeases() async {
        guard let api = connection?.api, !isLoadingLeases else { return }
        isLoadingLeases = true
        defer { isLoadingLeases = false }
        do {
            leases = try await api.loadLeases()
            errorMessage = nil
        } catch {
            errorMessage = Self.message(for: error)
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

    private func completeSignIn(api: ApplianceAPI, origin: URL, username: String, password: String) {
        attemptPassword = nil
        self.password = ""
        errorMessage = nil
        leases = nil
        ranges = RangeStore.load(origin: origin)
        remember(origin: origin, username: username, password: password)
        connection = Connection(api: api, origin: origin, username: username)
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
