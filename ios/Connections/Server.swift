import Foundation
import Security

struct Server: Identifiable, Codable, Equatable {
    var id = UUID()
    var label = ""
    var host = ""
    var port = 22
    var user = ""
    var keyAuth = false
    var root = "."
    var shell = "POSIX"

    func validate() throws {
        guard !label.isEmpty, !host.isEmpty, !user.isEmpty, !root.isEmpty, (1...65535).contains(port),
              !host.contains("/"), !host.contains("@"),
              !host.unicodeScalars.contains(where: CharacterSet.whitespacesAndNewlines.contains),
              ![host, user, root].contains(where: { $0.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) })
        else { throw GitFailure("Enter a label, bare hostname or IP, port, username and SFTP root.") }
    }
    private var endpoint: String { "\(host.lowercased().utf8.count)/\(host.lowercased())/\(port)" }
    var trust: DeviceKeychainItem { DeviceKeychainItem(service: "org.kipd0.Workbench.ssh.hosts", account: endpoint) }
    var credential: DeviceKeychainItem {
        DeviceKeychainItem(service: "org.kipd0.Workbench.ssh.credentials", account: "\(id)/\(endpoint)/\(keyAuth)/\(user)")
    }
}

struct DeviceKeychainItem {
    let service: String
    let account: String
    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service, kSecAttrAccount as String: account]
    }
    func read() throws -> Data? {
        var q = query
        q[kSecReturnData as String] = true
        var value: CFTypeRef?
        let rc = SecItemCopyMatching(q as CFDictionary, &value)
        if rc == errSecItemNotFound { return nil }
        guard rc == errSecSuccess, let data = value as? Data else { throw GitFailure("Keychain unavailable.") }
        return data
    }
    func store(_ data: Data) throws {
        var q = query
        q[kSecValueData as String] = data
        q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        var rc = SecItemAdd(q as CFDictionary, nil)
        if rc == errSecDuplicateItem {
            rc = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        }
        guard rc == errSecSuccess else { throw GitFailure("Could not save Keychain item.") }
    }
    func remove() throws {
        let rc = SecItemDelete(query as CFDictionary)
        guard [errSecSuccess, errSecItemNotFound].contains(rc) else { throw GitFailure("Could not remove saved credential.") }
    }
}

struct HostChallenge: Error, Identifiable {
    let server: Server
    let old: Data?
    let new: Data
    var id: UUID { server.id }
    func fingerprint(_ data: Data) -> String {
        "SHA256:" + data.base64EncodedString().replacingOccurrences(of: "=", with: "")
    }
    func accept() throws {
        guard try server.trust.read() == old else { throw GitFailure("Trust changed. Test the connection again.") }
        try server.trust.store(new)
    }
}
