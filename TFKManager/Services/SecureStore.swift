import Foundation
import LocalAuthentication
import Security

struct SecureStore {
    private static let service = "de.bitmeadow.tfkmanager"

    enum StoreError: LocalizedError {
        case keychain(OSStatus)
        case accessControl

        var errorDescription: String? {
            switch self {
            case .keychain(let status):
                SecCopyErrorMessageString(status, nil) as String? ?? "Keychain error \(status)"
            case .accessControl:
                "Could not create a Keychain access policy."
            }
        }
    }

    /// Reads an item. Items written with user presence prompt for Face ID, Touch ID or the device
    /// passcode; `prompt` is the reason shown in that system dialog.
    static func read(_ account: String, prompt: String? = nil) throws -> Data? {
        var query = baseQuery(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        if let prompt {
            let context = LAContext()
            context.localizedReason = prompt
            query[kSecUseAuthenticationContext as String] = context
        }
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecItemNotFound:
            return nil
        case errSecUserCanceled:
            throw CancellationError()
        case errSecSuccess:
            guard let data = result as? Data else { throw StoreError.keychain(status) }
            return data
        default:
            throw StoreError.keychain(status)
        }
    }

    /// Replaces the item. `requireUserPresence` protects the value with the device owner's
    /// authentication, so later reads cannot happen without Face ID, Touch ID or the passcode.
    static func write(_ data: Data, account: String, requireUserPresence: Bool = false) throws {
        try remove(account)
        var item = baseQuery(account)
        item[kSecValueData as String] = data
        if requireUserPresence {
            var error: Unmanaged<CFError>?
            guard let access = SecAccessControlCreateWithFlags(
                nil,
                kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                .userPresence,
                &error
            ) else {
                _ = error?.takeRetainedValue()
                throw StoreError.accessControl
            }
            item[kSecAttrAccessControl as String] = access
        } else {
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        }
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw StoreError.keychain(status) }
    }

    static func remove(_ account: String) throws {
        let status = SecItemDelete(baseQuery(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw StoreError.keychain(status)
        }
    }

    private static func baseQuery(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }
}
