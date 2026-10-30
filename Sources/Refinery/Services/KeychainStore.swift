import Foundation
import Security

enum KeychainStore {
    private static let account = "api-key"
    private static let sharedGroup = "29Y863K94H.app.refinery.shared"
    private static let syncPreference = "syncAPIKeysThroughICloudKeychain"

    private static func service(for provider: WritingProvider) -> String {
        switch provider {
        case .openAI: "app.refinery.openai"
        case .claude: "app.refinery.claude"
        case .apple: ""
        }
    }

    static var canSyncKeys: Bool {
        guard let task = SecTaskCreateFromSelf(nil),
              let groups = SecTaskCopyValueForEntitlement(task, "keychain-access-groups" as CFString, nil) as? [String] else {
            return false
        }
        return groups.contains(sharedGroup)
    }

    static var syncEnabled: Bool { canSyncKeys && UserDefaults.standard.bool(forKey: syncPreference) }

    @discardableResult static func setSyncEnabled(_ enabled: Bool) -> Bool {
        guard !enabled || canSyncKeys else { return false }
        if enabled {
            for provider in [WritingProvider.openAI, .claude] {
                if hasDeletionMarker(for: provider) {
                    writeLocal("", for: provider)
                    _ = writeShared("", for: provider)
                    continue
                }
                let local = readLocal(for: provider)
                if !local.isEmpty {
                    // The Mac's existing device-only item is the source on first opt-in.
                    guard writeShared(local, for: provider) else { return false }
                } else {
                    let remote = readShared(for: provider)
                    if !remote.isEmpty { writeLocal(remote, for: provider) }
                }
            }
        }
        UserDefaults.standard.set(enabled, forKey: syncPreference)
        return true
    }

    static func read(for provider: WritingProvider = .openAI) -> String {
        guard provider != .apple else { return "" }
        if syncEnabled {
            if hasDeletionMarker(for: provider) {
                writeLocal("", for: provider)
                _ = writeShared("", for: provider)
                return ""
            }
            let shared = readShared(for: provider)
            if !shared.isEmpty {
                if readLocal(for: provider) != shared { writeLocal(shared, for: provider) }
                return shared
            }
        }
        return readLocal(for: provider)
    }

    private static func readLocal(for provider: WritingProvider) -> String {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service(for: provider),
                                    kSecAttrAccount as String: account,
                                    kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    static func write(_ value: String, for provider: WritingProvider = .openAI) {
        guard provider != .apple else { return }
        if !value.isEmpty && canSyncKeys { _ = deleteDeletionMarker(for: provider) }
        writeLocal(value, for: provider)
        if syncEnabled { _ = writeShared(value, for: provider) }
    }

    private static func writeLocal(_ value: String, for provider: WritingProvider) {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service(for: provider),
                                    kSecAttrAccount as String: account]
        guard !value.isEmpty else { SecItemDelete(query as CFDictionary); return }
        let data = Data(value.utf8)
        let update: [String: Any] = [kSecValueData as String: data]
        if SecItemUpdate(query as CFDictionary, update as CFDictionary) == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(item as CFDictionary, nil)
        }
    }

    private static func sharedQuery(for provider: WritingProvider) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "app.refinery.shared.\(provider == .openAI ? "openai" : "claude")",
         kSecAttrAccount as String: account,
         kSecAttrAccessGroup as String: sharedGroup,
         kSecAttrSynchronizable as String: true]
    }

    private static func deletionQuery(for provider: WritingProvider) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "app.refinery.shared.key-deletion.\(provider == .openAI ? "openai" : "claude")",
         kSecAttrAccount as String: "marker",
         kSecAttrAccessGroup as String: sharedGroup,
         kSecAttrSynchronizable as String: true]
    }

    private static func hasDeletionMarker(for provider: WritingProvider) -> Bool {
        guard canSyncKeys else { return false }
        var query = deletionQuery(for: provider)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        return SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess
    }

    @discardableResult private static func deleteDeletionMarker(for provider: WritingProvider) -> Bool {
        let status = SecItemDelete(deletionQuery(for: provider) as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    private static func readShared(for provider: WritingProvider) -> String {
        var query = sharedQuery(for: provider)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    @discardableResult private static func writeShared(_ value: String, for provider: WritingProvider) -> Bool {
        let query = sharedQuery(for: provider)
        guard !value.isEmpty else {
            let status = SecItemDelete(query as CFDictionary)
            return status == errSecSuccess || status == errSecItemNotFound
        }
        let data = Data(value.utf8)
        let update: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
        }
        return status == errSecSuccess
    }
}
