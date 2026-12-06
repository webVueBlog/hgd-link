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

    private let defaultsKey = "hgd.savedHosts"
    private let keychainService = "com.hgd.remote.savedhost"

    private init() {
        load()
    }

    func add(name: String, host: String, port: UInt16, code: String) {
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHost.isEmpty else { return }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = trimmedName.isEmpty ? trimmedHost : trimmedName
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
        SecItemDelete(query as CFDictionary)
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var add = query
        add[kSecValueData as String] = Data(trimmed.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }

    private func readCode(for id: UUID) -> String? {
        var query = baseQuery(id)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func deleteCode(for id: UUID) {
        SecItemDelete(baseQuery(id) as CFDictionary)
    }
}
