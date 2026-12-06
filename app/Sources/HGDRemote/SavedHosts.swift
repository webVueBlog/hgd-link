import Foundation
import Security

/// A saved peer. The 6-digit code is **not** stored here; it lives in the
/// login Keychain keyed by the saved host's UUID.
struct SavedHost: Codable, Identifiable, Equatable {
    let id: UUID
    var name: String
    var host: String
    var port: UInt16
    var createdAt: Date
}

final class SavedHostStore: ObservableObject {
    static let shared = SavedHostStore()

    @Published private(set) var hosts: [SavedHost] = []
    @Published private(set) var lastError: String?

    private let defaultsKey = "hgd.savedHosts"
    private let keychainService = "com.hgd.remote.savedhost"

    private init() {
        load()
    }

    func clearError() {
        lastError = nil
    }

    func add(name: String, host: String, port: UInt16, code: String) {
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHost.isEmpty else { return }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = trimmedName.isEmpty ? trimmedHost : trimmedName

        // Update the existing host/port instead of creating a duplicate when
        // the user re-saves after the host rotated its connection code.
        if let index = hosts.firstIndex(where: {
            $0.host.caseInsensitiveCompare(trimmedHost) == .orderedSame && $0.port == port
        }) {
            var existing = hosts[index]
            existing.name = resolvedName
            hosts[index] = existing
            save()
            setCode(code, for: existing.id)
            return
        }

        let saved = SavedHost(
            id: UUID(),
            name: resolvedName,
            host: trimmedHost,
            port: port,
            createdAt: Date()
        )
        hosts.append(saved)
        hosts.sort { $0.createdAt < $1.createdAt }
        save()
        setCode(code, for: saved.id)
    }

    func remove(_ host: SavedHost) {
        hosts.removeAll { $0.id == host.id }
        save()
        deleteCode(for: host.id)
    }

    func code(for host: SavedHost) -> String? {
        readCode(for: host.id)
    }

    // MARK: - UserDefaults (no codes)

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode([SavedHost].self, from: data) else {
            hosts = []
            return
        }
        hosts = decoded.sorted { $0.createdAt < $1.createdAt }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(hosts) else { return }
        UserDefaults.standard.set(data, forKey: defaultsKey)
    }

    // MARK: - Keychain

    private func baseQuery(_ id: UUID) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: id.uuidString
        ]
    }

    private func setCode(_ code: String, for id: UUID) {
        let query = baseQuery(id)
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let attributes: [String: Any] = [
            kSecValueData as String: Data(trimmed.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add.merge(attributes) { _, new in new }
            status = SecItemAdd(add as CFDictionary, nil)
        }
        if status != errSecSuccess {
            lastError = "连接码写入钥匙串失败（\(status)），请检查钥匙串访问权限"
        } else {
            lastError = nil
        }
    }

    private func readCode(for id: UUID) -> String? {
        var query = baseQuery(id)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else {
            lastError = "连接码读取失败（\(status)）；请重新输入连接码并保存"
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    private func deleteCode(for id: UUID) {
        SecItemDelete(baseQuery(id) as CFDictionary)
    }
}
