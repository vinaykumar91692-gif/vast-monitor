import Foundation
import Security

struct SavedHost: Codable, Identifiable, Sendable {
    enum Source: String, Codable, Sendable { case agent }
    let source: Source
    let ip: String
    let port: String
    var name = ""
    var email = ""
    var secret: String
    var fingerprint = ""

    var id: String { source.rawValue + "|" + address + "|" }
    var label: String { name.isEmpty ? address : name + " · " + address }
    var address: String { "\(ip):\(port)" }
}

struct SavedHosts: Codable, Sendable {
    var hosts = [SavedHost]()
    var selected: String?
    private(set) var needsMigration = false

    private enum CodingKeys: String, CodingKey { case hosts, selected }
    private struct DecodedHost: Decodable {
        let value: SavedHost?
        private enum Keys: String, CodingKey { case source }
        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: Keys.self)
            let source = try fields.decode(String.self, forKey: .source)
            if source == "beszel" { value = nil }
            else { value = try SavedHost(from: decoder) }
        }
    }

    init() {}
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let decoded = try values.decodeIfPresent([DecodedHost].self, forKey: .hosts) ?? []
        hosts = decoded.compactMap(\.value)
        let previous = try values.decodeIfPresent(String.self, forKey: .selected)
        selected = hosts.contains { $0.id == previous } ? previous : hosts.first?.id
        needsMigration = decoded.count != hosts.count || selected != previous
    }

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

enum KeychainAccess: LocalizedError, Equatable {
    case approvalNeeded
    case removalApprovalNeeded

    var errorDescription: String? {
        switch self {
        case .approvalNeeded:
            return "macOS needs your approval to read the legacy Keychain copy of this saved connection."
        case .removalApprovalNeeded:
            return "macOS needs your approval to remove the legacy Keychain copy. Try Forget again and allow access."
        }
    }
}

/// Low-level storage hooks. Production uses the live Keychain/file functions; tests inject
/// an in-memory Keychain and a temporary container so they never touch real credentials.
struct SavedConnectionEnvironment: Sendable {
    var fileURL: @Sendable () -> URL?
    var interactionAllowed: @Sendable () -> (status: OSStatus, allowed: Bool)
    var setInteractionAllowed: @Sendable (_ allowed: Bool) -> OSStatus
    var keychainCopy: @Sendable (_ service: String, _ account: String) -> (status: OSStatus, data: Data?)
    var keychainDelete: @Sendable (_ service: String, _ account: String) -> OSStatus
}

/// Saves desktop connections in the app's own container:
/// `~/Library/Application Support/Vast Monitor/connections.json`, owned by the user (0600).
/// Builds up to 0.2.1 stored these in the Keychain; those items are migrated once into the
/// file (with the usual approval) and the migration record ensures deleted or damaged files
/// are never silently repopulated from legacy Keychain copies.
enum SavedConnections {
    private static let queue = DispatchQueue(label: "vast-monitor.connections", qos: .userInitiated)
    private static let service = "local.vastmonitor.desktop.connections.v2"
    private static let legacyService = "local.vastmonitor.desktop.connections"
    private static let migrationFileName = "connections.migration.json"
    private static let legacyAccounts = ["vast", "vitals"]

    private struct MigrationRecord: Codable {
        var closed = false
        var resolved: Set<String> = []
    }

    private enum MigrationFile {
        case missing
        case corrupt
        case record(MigrationRecord)
    }

    private struct StoreFile {
        let exists: Bool
        let items: [String: Data]
    }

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

    private static let liveEnvironment = SavedConnectionEnvironment(
        fileURL: { SavedConnections.fileURL },
        interactionAllowed: {
            var previous = DarwinBoolean(true)
            let status = SecKeychainGetUserInteractionAllowed(&previous)
            return (status, previous.boolValue)
        },
        setInteractionAllowed: { allowed in SecKeychainSetUserInteractionAllowed(allowed) },
        keychainCopy: { service, account in
            let lookup: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account,
                kSecReturnData as String: true,
                kSecMatchLimit as String: kSecMatchLimitOne
            ]
            var item: CFTypeRef?
            let status = SecItemCopyMatching(lookup as CFDictionary, &item)
            return (status, item as? Data)
        },
        keychainDelete: { service, account in
            SecItemDelete([
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account
            ] as CFDictionary)
        }
    )

    private static func requireFileURL(_ environment: SavedConnectionEnvironment) throws -> URL {
        guard let url = environment.fileURL() else {
            throw Problem("The saved connection could not be saved.")
        }
        return url
    }

    private static func loadFile(_ url: URL) throws -> StoreFile {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return StoreFile(exists: false, items: [:])
        }
        let raw: Data
        do {
            raw = try Data(contentsOf: url)
        } catch {
            throw Problem("Couldn’t read the saved connections file. " + error.localizedDescription)
        }
        do {
            let items = try JSONDecoder().decode([String: Data].self, from: raw)
            return StoreFile(exists: true, items: items)
        } catch {
            // Never treat a damaged file as an empty store: that used to re-import legacy
            // Keychain items and also overwrote other saved connections on the next write.
            throw Problem("The saved connections file is damaged. Restore it from a backup or remove the file and reconnect.")
        }
    }

    private static func saveFile(_ items: [String: Data], to url: URL) throws {
        do {
            let directory = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory,
                                                    withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let data = try JSONEncoder().encode(items)
            try data.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            throw Problem("The saved connection could not be saved. " + error.localizedDescription)
        }
    }

    private static func migrationURL(_ directory: URL) -> URL {
        directory.appendingPathComponent(migrationFileName)
    }

    private static func loadMigration(_ directory: URL) -> MigrationFile {
        let url = migrationURL(directory)
        guard FileManager.default.fileExists(atPath: url.path) else { return .missing }
        guard let data = try? Data(contentsOf: url),
              let record = try? JSONDecoder().decode(MigrationRecord.self, from: data) else {
            // A damaged migration record fails closed: never fall back to Keychain.
            return .corrupt
        }
        return .record(record)
    }

    private static func saveMigration(_ record: MigrationRecord, to directory: URL) throws {
        do {
            try FileManager.default.createDirectory(at: directory,
                                                    withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let url = migrationURL(directory)
            let data = try JSONEncoder().encode(record)
            try data.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            throw Problem("The saved connection migration state could not be saved. " + error.localizedDescription)
        }
    }

    private static func closedMigration() -> MigrationRecord {
        MigrationRecord(closed: true, resolved: Set(legacyAccounts))
    }

    private static func closeIfResolved(_ record: inout MigrationRecord) {
        if Set(legacyAccounts).isSubset(of: record.resolved) { record.closed = true }
    }

    static func read<Value: Decodable & Sendable>(
        _ account: String, as type: Value.Type, interactive: Bool = false
    ) async throws -> Value? {
        try await perform {
            try readStored(account, as: type, interactive: interactive, environment: liveEnvironment)
        }
    }

    static func readStored<Value: Decodable & Sendable>(
        _ account: String, as type: Value.Type, interactive: Bool = false,
        environment: SavedConnectionEnvironment
    ) throws -> Value? {
        let url = try requireFileURL(environment)
        let directory = url.deletingLastPathComponent()
        let file = try loadFile(url)
        let migration = loadMigration(directory)

        if let data = file.items[account] {
            switch migration {
            case .missing:
                // Existing 0.2.1+ store without a record: it is authoritative.
                try saveMigration(closedMigration(), to: directory)
            case .record(var record):
                if !record.closed && !record.resolved.contains(account) {
                    record.resolved.insert(account)
                    closeIfResolved(&record)
                    try saveMigration(record, to: directory)
                }
            case .corrupt:
                break
            }
            return try JSONDecoder().decode(type, from: data)
        }

        switch migration {
        case .corrupt:
            return nil
        case .record(let record) where record.closed || record.resolved.contains(account):
            return nil
        case .missing where file.exists:
            // An existing store file is authoritative; do not resurrect deleted entries.
            try saveMigration(closedMigration(), to: directory)
            return nil
        case .missing:
            return try migrateLegacy(account, as: type, interactive: interactive,
                                     file: file, url: url, directory: directory, environment: environment)
        case .record(let record):
            return try migrateLegacyAccount(account, as: type, interactive: interactive,
                                            file: file, resolved: record, url: url,
                                            directory: directory, environment: environment)
        }
    }

    /// One-time migration from builds that stored credentials in the Keychain.
    private static func migrateLegacy<Value: Decodable & Sendable>(
        _ account: String, as type: Value.Type, interactive: Bool,
        file: StoreFile, url: URL, directory: URL, environment: SavedConnectionEnvironment
    ) throws -> Value? {
        var accounts = legacyAccounts
        if !accounts.contains(account) { accounts.append(account) }
        var items = file.items
        var record = MigrationRecord()
        var requestedError: Error?
        var imported = false

        for candidate in accounts {
            do {
                let allowInteraction = interactive && candidate == account
                if let data = try legacyRead(candidate, interactive: allowInteraction,
                                             environment: environment) {
                    items[candidate] = data
                    imported = true
                }
                record.resolved.insert(candidate)
            } catch {
                if candidate == account { requestedError = error }
            }
        }
        closeIfResolved(&record)

        if imported { try saveFile(items, to: url) }
        if !record.resolved.isEmpty || record.closed {
            try saveMigration(record, to: directory)
        }
        if imported {
            for candidate in accounts where items[candidate] != nil && record.resolved.contains(candidate) {
                deleteLegacyKeychainBestEffort(candidate, environment: environment)
            }
        }
        if let requestedError { throw requestedError }
        guard let data = items[account] else { return nil }
        return try JSONDecoder().decode(type, from: data)
    }

    private static func migrateLegacyAccount<Value: Decodable & Sendable>(
        _ account: String, as type: Value.Type, interactive: Bool, file: StoreFile,
        resolved: MigrationRecord, url: URL, directory: URL, environment: SavedConnectionEnvironment
    ) throws -> Value? {
        let data = try legacyRead(account, interactive: interactive, environment: environment)
        var record = resolved
        if let data {
            var items = file.items
            items[account] = data
            try saveFile(items, to: url)
        }
        record.resolved.insert(account)
        closeIfResolved(&record)
        try saveMigration(record, to: directory)
        if data != nil { deleteLegacyKeychainBestEffort(account, environment: environment) }
        guard let data else { return nil }
        return try JSONDecoder().decode(type, from: data)
    }

    private static func legacyRead(
        _ account: String, interactive: Bool, environment: SavedConnectionEnvironment
    ) throws -> Data? {
        try withInteraction(interactive, environment: environment) {
            for name in [service, legacyService] {
                let result = environment.keychainCopy(name, account)
                if result.status == errSecItemNotFound { continue }
                try check(result.status)
                if let data = result.data { return data }
            }
            return nil
        }
    }

    static func write<Value: Encodable & Sendable>(_ value: Value, to account: String) async throws {
        try await perform {
            try writeStored(value, to: account, environment: liveEnvironment)
        }
    }

    static func writeStored<Value: Encodable & Sendable>(
        _ value: Value, to account: String, environment: SavedConnectionEnvironment
    ) throws {
        let url = try requireFileURL(environment)
        let directory = url.deletingLastPathComponent()
        let file = try loadFile(url)
        var items = file.items
        items[account] = try JSONEncoder().encode(value)
        try saveFile(items, to: url)

        let migration = loadMigration(directory)
        switch migration {
        case .missing:
            if file.exists {
                // Upgrading an existing store: legacy migration is already over.
                try saveMigration(closedMigration(), to: directory)
            } else {
                var record = MigrationRecord()
                record.resolved.insert(account)
                closeIfResolved(&record)
                try saveMigration(record, to: directory)
            }
        case .record(var record):
            if !record.closed {
                record.resolved.insert(account)
                closeIfResolved(&record)
                try saveMigration(record, to: directory)
            }
        case .corrupt:
            try saveMigration(closedMigration(), to: directory)
        }
    }

    static func remove(_ account: String) async throws {
        try await perform {
            try removeLocked(account, environment: liveEnvironment)
        }
    }

    static func removeLocked(_ account: String, environment env: SavedConnectionEnvironment) throws {
        do {
            let url = try requireFileURL(env)
            let file = try loadFile(url)
            var items = file.items
            items.removeValue(forKey: account)
            // Best-effort cleanup of the legacy Keychain copies (errors propagate; explicit removal may ask for approval).
            try deleteLegacyKeychain(account, environment: env)
            try saveFile(items, to: url)
            try recordRemoval(account, hadStoredFile: file.exists, environment: env)
        }
    }

    private static func recordRemoval(
        _ account: String, hadStoredFile: Bool, environment: SavedConnectionEnvironment
    ) throws {
        let url = try requireFileURL(environment)
        let directory = url.deletingLastPathComponent()
        var record: MigrationRecord
        switch loadMigration(directory) {
        case .record(let current):
            record = current
        case .missing:
            record = hadStoredFile ? closedMigration() : MigrationRecord()
        case .corrupt:
            record = closedMigration()
        }
        record.resolved.insert(account)
        closeIfResolved(&record)
        try saveMigration(record, to: directory)
    }

    /// Removes the legacy Keychain copies for an explicit Forget/Disconnect. Only
    /// `errSecItemNotFound` (and success) are ignored; any other failure is surfaced so the
    /// UI never reports credentials as removed while a copy survives.
    private static func deleteLegacyKeychain(
        _ account: String, environment env: SavedConnectionEnvironment
    ) throws {
        let state = env.interactionAllowed()
        var disabled = false
        if state.status == errSecSuccess, state.allowed {
            if env.setInteractionAllowed(false) == errSecSuccess { disabled = true }
        }
        defer { if disabled { _ = env.setInteractionAllowed(state.allowed) } }

        for name in [service, legacyService] {
            let status = env.keychainDelete(name, account)
            if status == errSecSuccess || status == errSecItemNotFound { continue }
            if status == errSecInteractionNotAllowed {
                // Deletion required approval/UI; retry once with interaction allowed because
                // the user explicitly asked to remove this saved connection.
                if env.setInteractionAllowed(true) == errSecSuccess {
                    let retry = env.keychainDelete(name, account)
                    _ = env.setInteractionAllowed(false)
                    try checkDeletion(retry)
                    continue
                }
            }
            try checkDeletion(status)
        }
    }

    /// Migration cleanup is non-prompting and non-fatal: the migration record already
    /// prevents resurrection, and explicit removal retries deletion with approval.
    private static func deleteLegacyKeychainBestEffort(
        _ account: String, environment env: SavedConnectionEnvironment
    ) {
        let state = env.interactionAllowed()
        var disabled = false
        if state.status == errSecSuccess, state.allowed {
            if env.setInteractionAllowed(false) == errSecSuccess { disabled = true }
        }
        defer { if disabled { _ = env.setInteractionAllowed(state.allowed) } }
        for name in [service, legacyService] {
            _ = env.keychainDelete(name, account)
        }
    }

    private static func withInteraction<Value>(
        _ interactive: Bool, environment env: SavedConnectionEnvironment,
        _ body: () throws -> Value
    ) throws -> Value {
        if interactive { return try body() }
        let state = env.interactionAllowed()
        try check(state.status)
        try check(env.setInteractionAllowed(false))
        defer { _ = env.setInteractionAllowed(state.allowed) }
        return try body()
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

    private static func checkDeletion(_ status: OSStatus) throws {
        if status == errSecSuccess || status == errSecItemNotFound { return }
        if [errSecInteractionNotAllowed, errSecUserCanceled, errSecAuthFailed].contains(status) {
            throw KeychainAccess.removalApprovalNeeded
        }
        let reason = SecCopyErrorMessageString(status, nil) as String? ?? "Keychain error \(status)"
        throw Problem("Couldn’t remove the saved Keychain copy. " + reason)
    }
}
