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

/// Saves desktop connections in the app's own container:
/// `~/Library/Application Support/Vast Monitor/connections.json`, owned by the user (0600).
/// Builds up to 0.2.1 stored these in the Keychain; those items are read once (with the
/// usual approval) and copied here so later launches never prompt again.
enum SavedConnections {
    private static let queue = DispatchQueue(label: "vast-monitor.connections", qos: .userInitiated)
    private static let service = "local.vastmonitor.desktop.connections.v2"
    private static let legacyService = "local.vastmonitor.desktop.connections"

    private static func perform<Value: Sendable>(
        _ work: @escaping @Sendable () throws -> Value
    ) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result { try work() }) }
        }
    }

    private static var fileURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Vast Monitor", isDirectory: true)
            .appendingPathComponent("connections.json")
    }

    private static func load() throws -> [String: Data] {
        guard let url = fileURL, let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: Data].self, from: data)) ?? [:]
    }

    private static func save(_ items: [String: Data]) throws {
        guard let url = fileURL else { throw Problem("The saved connection could not be saved.") }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let data = try JSONEncoder().encode(items)
        try data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    static func read<Value: Decodable & Sendable>(
        _ account: String, as type: Value.Type, interactive: Bool = false
    ) async throws -> Value? {
        try await perform {
            if let data = try load()[account] {
                return try JSONDecoder().decode(type, from: data)
            }
            guard let data = try keychainRead(account, interactive: interactive) else { return nil }
            var items = try load()
            items[account] = data
            try? save(items)
            return try JSONDecoder().decode(type, from: data)
        }
    }

    /// Reads the Keychain items written by older builds. Used only until the value
    /// has been copied into the container file.
    private static func keychainRead(_ account: String, interactive: Bool) throws -> Data? {
        var previous = DarwinBoolean(true)
        if !interactive {
            try check(SecKeychainGetUserInteractionAllowed(&previous))
            try check(SecKeychainSetUserInteractionAllowed(false))
        }
        defer { if !interactive { _ = SecKeychainSetUserInteractionAllowed(previous.boolValue) } }
        for name in [service, legacyService] {
            var lookup: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: name,
                kSecAttrAccount as String: account,
                kSecReturnData as String: true,
                kSecMatchLimit as String: kSecMatchLimitOne
            ]
            var item: CFTypeRef?
            let status = SecItemCopyMatching(lookup as CFDictionary, &item)
            if status == errSecItemNotFound { continue }
            try check(status)
            if let data = item as? Data { return data }
        }
        return nil
    }

    static func write<Value: Encodable & Sendable>(_ value: Value, to account: String) async throws {
        try await perform {
            var items = try load()
            items[account] = try JSONEncoder().encode(value)
            try save(items)
        }
    }

    static func remove(_ account: String) async throws {
        try await perform {
            var items = try load()
            items.removeValue(forKey: account)
            try save(items)
            // Best-effort cleanup of the legacy Keychain copies (never prompts).
            var previous = DarwinBoolean(true)
            let allowed = SecKeychainGetUserInteractionAllowed(&previous) == errSecSuccess
            if allowed { _ = SecKeychainSetUserInteractionAllowed(false) }
            defer { if allowed { _ = SecKeychainSetUserInteractionAllowed(previous.boolValue) } }
            for name in [service, legacyService] {
                _ = SecItemDelete([
                    kSecClass as String: kSecClassGenericPassword,
                    kSecAttrService as String: name,
                    kSecAttrAccount as String: account
                ] as CFDictionary)
            }
        }
    }

    private static func check(_ status: OSStatus) throws {
        if [errSecInteractionNotAllowed, errSecUserCanceled, errSecAuthFailed].contains(status) {
            throw KeychainAccess.approvalNeeded
        }
        guard status == errSecSuccess else {
            let reason = SecCopyErrorMessageString(status, nil) as String? ?? "Keychain error \(status)"
            throw Problem("Couldn’t access the saved connection. " + reason)
        }
    }
}
