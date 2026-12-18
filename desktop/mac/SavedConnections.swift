import Foundation
import Security

struct SavedHost: Codable, Identifiable, Sendable {
    enum Source: String, Codable, Sendable { case agent, beszel }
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

struct SavedHosts: Codable, Sendable {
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

enum KeychainAccess: LocalizedError {
    case approvalNeeded

    var errorDescription: String? {
        "macOS needs your approval to open this saved connection."
    }
}

enum SavedConnections {
    private static let queue = DispatchQueue(label: "vast-monitor.keychain", qos: .userInitiated)
    /// Items created by the app after 0.2.0 use this service so their Keychain ACL
    /// belongs to the stable "Vast Monitor Local Signing" identity.
    private static let service = "local.vastmonitor.desktop.connections.v2"
    /// Pre-0.2.0 builds (ad hoc signed) stored items under this service. They are
    /// read once, then copied to `service` so macOS never asks for approval again.
    private static let legacyService = "local.vastmonitor.desktop.connections"

    private static func perform<Value: Sendable>(
        _ work: @escaping @Sendable () throws -> Value
    ) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result { try work() }) }
        }
    }

    private static func query(_ account: String, service: String = service) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }

    private static func fetch(_ account: String, service: String) -> (OSStatus, Data?) {
        var lookup = query(account, service: service)
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else {
            return (status == errSecSuccess ? errSecDecode : status, nil)
        }
        // Copy the legacy item into our own service so future reads need no approval.
        if service == legacyService {
            var add = query(account)
            add[kSecValueData as String] = data
            _ = SecItemAdd(add as CFDictionary, nil)
        }
        return (status, data)
    }

    static func read<Value: Decodable & Sendable>(
        _ account: String, as type: Value.Type, interactive: Bool = false
    ) async throws -> Value? {
        try await perform {
            // Existing installations use the macOS file-based Keychain.
            var previous = DarwinBoolean(true)
            if !interactive {
                try check(SecKeychainGetUserInteractionAllowed(&previous))
                try check(SecKeychainSetUserInteractionAllowed(false))
            }
            defer {
                if !interactive { _ = SecKeychainSetUserInteractionAllowed(previous.boolValue) }
            }
            var (status, data) = fetch(account, service: service)
            if status == errSecItemNotFound {
                (status, data) = fetch(account, service: legacyService)
            }
            if status == errSecItemNotFound { return nil }
            try check(status)
            guard let data else { throw Problem("The saved connection could not be read.") }
            return try JSONDecoder().decode(type, from: data)
        }
    }

    static func write<Value: Encodable & Sendable>(_ value: Value, to account: String) async throws {
        try await perform {
            let data = try JSONEncoder().encode(value)
            let lookup = query(account)
            let update = [kSecValueData as String: data]
            let status = SecItemUpdate(lookup as CFDictionary, update as CFDictionary)
            if status == errSecItemNotFound {
                try check(SecItemAdd(lookup.merging(update) { _, new in new } as CFDictionary, nil))
            } else {
                try check(status)
            }
            // Drop the legacy copy once the new item exists.
            _ = SecItemDelete(query(account, service: legacyService) as CFDictionary)
        }
    }

    static func remove(_ account: String) async throws {
        try await perform {
            for service in [service, legacyService] {
                let status = SecItemDelete(query(account, service: service) as CFDictionary)
                if status != errSecItemNotFound { try check(status) }
            }
        }
    }

    private static func check(_ status: OSStatus) throws {
        if [errSecInteractionNotAllowed, errSecUserCanceled, errSecAuthFailed].contains(status) {
            throw KeychainAccess.approvalNeeded
        }
        guard status == errSecSuccess else {
            let reason = SecCopyErrorMessageString(status, nil) as String? ?? "Keychain error \(status)"
            throw Problem("Couldn’t access the saved connection in Keychain. " + reason)
        }
    }
}
