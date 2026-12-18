import Foundation
import Security

struct SavedHost: Codable, Identifiable {
    enum Source: String, Codable { case agent, beszel }
    let source: Source
    let ip: String
    let port: String
    var name = ""
    var email = ""
    var secret: String
    var fingerprint = ""

    var id: String { source.rawValue + "|" + address + "|" + (source == .beszel ? name : "") }
    var label: String { name.isEmpty ? address : name + " · " + address }
    var address: String { "\(ip):\(port)" }
}

struct SavedHosts: Codable {
    var hosts = [SavedHost]()
    var selected: String?

    var active: SavedHost? { hosts.first { $0.id == selected } }

    mutating func save(_ host: SavedHost) {
        if let index = hosts.firstIndex(where: { $0.id == host.id }) {
            hosts[index] = host
        } else {
            hosts.append(host)
        }
        selected = host.id
    }
}

enum SavedConnections {
    private static func query(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "local.vastmonitor.desktop.connections",
            kSecAttrAccount as String: account
        ]
    }

    static func read<Value: Decodable>(_ account: String, as type: Value.Type) throws -> Value? {
        var lookup = query(account)
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        try check(status)
        guard let data = item as? Data else { throw Problem("The saved connection could not be read.") }
        return try JSONDecoder().decode(type, from: data)
    }

    static func write<Value: Encodable>(_ value: Value, to account: String) throws {
        let data = try JSONEncoder().encode(value)
        let lookup = query(account)
        let update = [kSecValueData as String: data]
        let status = SecItemUpdate(lookup as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            try check(SecItemAdd(lookup.merging(update) { _, new in new } as CFDictionary, nil))
        } else {
            try check(status)
        }
    }

    static func remove(_ account: String) throws {
        let status = SecItemDelete(query(account) as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }

    private static func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else {
            let reason = SecCopyErrorMessageString(status, nil) as String? ?? "Keychain error \(status)"
            throw Problem("Couldn’t access the saved connection in Keychain. " + reason)
        }
    }
}
