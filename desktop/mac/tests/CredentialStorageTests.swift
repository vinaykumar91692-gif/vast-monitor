import Foundation
import Security

// Compiled with desktop/mac/SavedConnections.swift only:
// xcrun swiftc -swift-version 5 -parse-as-library desktop/mac/SavedConnections.swift \
//   desktop/mac/tests/CredentialStorageTests.swift -o "$TMPDIR/credential-storage-tests"
// The fixture defines the same Problem error type that Services.swift provides in the app.

struct Problem: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

private let v2Service = "local.vastmonitor.desktop.connections.v2"
private let legacyService = "local.vastmonitor.desktop.connections"
private let markerName = "connections.migration.json"

final class FakeKeychain: @unchecked Sendable {
    var items: [String: [String: Data]] = [:]
    var interactionAllowed = true
    var requiresInteractionForRead = false
    var requiresInteractionForDelete = false
    var forcedDeleteStatus: [String: OSStatus] = [:]
    private(set) var readCalls: [(String, String)] = []
    private(set) var deleteCalls: [(String, String)] = []

    func environment(fileURL: URL) -> SavedConnectionEnvironment {
        SavedConnectionEnvironment(
            fileURL: { fileURL },
            interactionAllowed: { (errSecSuccess, self.interactionAllowed) },
            setInteractionAllowed: { allowed in
                self.interactionAllowed = allowed
                return errSecSuccess
            },
            keychainCopy: { service, account in
                self.readCalls.append((service, account))
                if self.requiresInteractionForRead && !self.interactionAllowed {
                    return (errSecInteractionNotAllowed, nil)
                }
                if let data = self.items[service]?[account] {
                    return (errSecSuccess, data)
                }
                return (errSecItemNotFound, nil)
            },
            keychainDelete: { service, account in
                self.deleteCalls.append((service, account))
                if let forced = self.forcedDeleteStatus["\(service)|\(account)"] {
                    return forced
                }
                if self.requiresInteractionForDelete && !self.interactionAllowed {
                    return (errSecInteractionNotAllowed as OSStatus)
                }
                if self.items[service]?.removeValue(forKey: account) != nil {
                    return errSecSuccess
                }
                return errSecItemNotFound
            }
        )
    }
}

func encoded<T: Encodable>(_ value: T) throws -> Data {
    try JSONEncoder().encode(value)
}

func withTempDirectory(_ body: (URL) throws -> Void) throws {
    let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        .appendingPathComponent("vast-credential-tests-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try body(root)
}

func permissions(_ url: URL) -> Int? {
    guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
          let value = attributes[.posixPermissions] as? NSNumber else { return nil }
    return value.intValue
}

func makeHosts() -> SavedHosts {
    var hosts = SavedHosts()
    hosts.save(SavedHost(source: .agent, ip: "127.0.0.1", port: "9455", name: "fixture",
                         email: "", secret: "fixture-bearer", fingerprint: "fixture-pin"))
    return hosts
}

@main struct CredentialStorageTests {
    static func main() throws {
        try existingConnectionsStayUsableAndCloseMigration()
        try legacyMigrationImportsOnceAndCleansKeychain()
        try legacyFallbackServiceMigrates()
        try approvalFlowDoesNotWritePartialState()
        try deletedFileDoesNotResurrectLegacyItems()
        try corruptFileAndMarkerFailClosed()
        try removePropagatesDeletionFailures()
        try removeIgnoresItemNotFound()
        try removeRetriesNoninteractiveNotAllowed()
        try migrationCleanupFailureDoesNotResurrect()
        print("Credential storage tests passed")
    }

    static func existingConnectionsStayUsableAndCloseMigration() throws {
        try withTempDirectory { dir in
            let url = dir.appendingPathComponent("connections.json")
            let keychain = FakeKeychain()
            let env = keychain.environment(fileURL: url)
            let raw = try encoded(["vast": try encoded("existing-key")])
            try raw.write(to: url, options: .atomic)

            let value = try SavedConnections.readStored("vast", as: String.self, environment: env)
            precondition(value == "existing-key")
            precondition(keychain.readCalls.isEmpty, "existing file must not read Keychain")
            let marker = dir.appendingPathComponent(markerName)
            precondition(FileManager.default.fileExists(atPath: marker.path))

            // Hosts saved in the existing [String: Data] format still decode.
            let hostsRaw = try encoded(["vitals": try encoded(makeHosts())])
            try hostsRaw.write(to: url, options: .atomic)
            let hosts = try SavedConnections.readStored("vitals", as: SavedHosts.self, environment: env)
            precondition(hosts?.active?.secret == "fixture-bearer")
            precondition(keychain.readCalls.isEmpty)

            // Deleting the store file after migration must not re-import Keychain.
            keychain.items[v2Service] = ["vast": try encoded("legacy-still-there")]
            try FileManager.default.removeItem(at: url)
            let deleted = try SavedConnections.readStored("vast", as: String.self, environment: env)
            precondition(deleted == nil)
            precondition(keychain.readCalls.isEmpty, "deleted file re-imported legacy Keychain")
        }
    }

    static func legacyMigrationImportsOnceAndCleansKeychain() throws {
        try withTempDirectory { dir in
            let url = dir.appendingPathComponent("connections.json")
            let keychain = FakeKeychain()
            let env = keychain.environment(fileURL: url)
            keychain.items[v2Service] = ["vast": try encoded("v2-key")]
            keychain.items[legacyService] = ["vast": try encoded("old-key")]

            let value = try SavedConnections.readStored("vast", as: String.self, environment: env)
            precondition(value == "v2-key")
            precondition(FileManager.default.fileExists(atPath: url.path))
            precondition(permissions(url) == 0o600, "connections file must be 0600")
            let marker = dir.appendingPathComponent(markerName)
            precondition(permissions(marker) == 0o600, "migration marker must be 0600")
            precondition(keychain.items[v2Service]?["vast"] == nil)
            precondition(keychain.items[legacyService]?["vast"] == nil)

            // A second read comes from the file, not Keychain, and the marker stays closed.
            let reads = keychain.readCalls.count
            let again = try SavedConnections.readStored("vast", as: String.self, environment: env)
            precondition(again == "v2-key")
            precondition(keychain.readCalls.count == reads)

            // Even if legacy copies linger later, deleting the file does not resurrect them.
            keychain.items[v2Service] = ["vast": try encoded("lingering")]
            try FileManager.default.removeItem(at: url)
            let deleted = try SavedConnections.readStored("vast", as: String.self, environment: env)
            precondition(deleted == nil)
            precondition(keychain.readCalls.count == reads, "migration marker was not closed")
        }
    }

    static func legacyFallbackServiceMigrates() throws {
        try withTempDirectory { dir in
            let url = dir.appendingPathComponent("connections.json")
            let keychain = FakeKeychain()
            let env = keychain.environment(fileURL: url)
            keychain.items[legacyService] = ["vast": try encoded("old-service-key")]

            let value = try SavedConnections.readStored("vast", as: String.self, environment: env)
            precondition(value == "old-service-key")
            precondition(keychain.items[legacyService]?["vast"] == nil)
        }
    }

    static func approvalFlowDoesNotWritePartialState() throws {
        try withTempDirectory { dir in
            let url = dir.appendingPathComponent("connections.json")
            let keychain = FakeKeychain()
            let env = keychain.environment(fileURL: url)
            keychain.requiresInteractionForRead = true
            keychain.items[v2Service] = [
                "vast": try encoded("vast-key"),
                "vitals": try encoded(makeHosts())
            ]
            let marker = dir.appendingPathComponent(markerName)

            var denied = false
            do {
                _ = try SavedConnections.readStored("vast", as: String.self, environment: env)
            } catch let error as KeychainAccess {
                denied = error == .approvalNeeded
            }
            precondition(denied)
            precondition(!FileManager.default.fileExists(atPath: url.path))
            precondition(!FileManager.default.fileExists(atPath: marker.path))

            let value = try SavedConnections.readStored("vast", as: String.self, interactive: true,
                                                         environment: env)
            precondition(value == "vast-key")
            // The other account was still pending approval; its interactive retry still migrates.
            let hosts = try SavedConnections.readStored("vitals", as: SavedHosts.self,
                                                         interactive: true, environment: env)
            precondition(hosts?.active?.secret == "fixture-bearer")
            precondition(keychain.items[v2Service]?["vitals"] == nil)
            precondition(keychain.interactionAllowed, "interaction setting was not restored")
        }
    }

    static func deletedFileDoesNotResurrectLegacyItems() throws {
        try withTempDirectory { dir in
            let url = dir.appendingPathComponent("connections.json")
            let keychain = FakeKeychain()
            let env = keychain.environment(fileURL: url)
            keychain.items[v2Service] = ["vast": try encoded("legacy-key")]

            let value = try SavedConnections.readStored("vast", as: String.self, environment: env)
            precondition(value == "legacy-key")
            let reads = keychain.readCalls.count
            try FileManager.default.removeItem(at: url)
            let deleted = try SavedConnections.readStored("vast", as: String.self, environment: env)
            precondition(deleted == nil)
            precondition(keychain.readCalls.count == reads)
        }
    }

    static func corruptFileAndMarkerFailClosed() throws {
        try withTempDirectory { dir in
            let url = dir.appendingPathComponent("connections.json")
            let keychain = FakeKeychain()
            let env = keychain.environment(fileURL: url)
            keychain.items[v2Service] = ["vast": try encoded("legacy-key")]
            try Data("{not-json".utf8).write(to: url, options: .atomic)

            var failed = false
            do {
                _ = try SavedConnections.readStored("vast", as: String.self, environment: env)
            } catch {
                failed = true
            }
            precondition(failed, "corrupt connections file must fail closed")
            precondition(keychain.readCalls.isEmpty, "corrupt file re-imported legacy Keychain")
            let marker = dir.appendingPathComponent(markerName)
            precondition(!FileManager.default.fileExists(atPath: marker.path))

            // A corrupt migration record also fails closed without touching Keychain.
            try FileManager.default.removeItem(at: url)
            let corruptDir = dir.appendingPathComponent("second", isDirectory: true)
            try FileManager.default.createDirectory(at: corruptDir, withIntermediateDirectories: true)
            let secondURL = corruptDir.appendingPathComponent("connections.json")
            let secondEnv = keychain.environment(fileURL: secondURL)
            try Data("broken".utf8).write(to: corruptDir.appendingPathComponent(markerName),
                                           options: .atomic)
            let value = try SavedConnections.readStored("vast", as: String.self, environment: secondEnv)
            precondition(value == nil)
            precondition(keychain.readCalls.isEmpty)
        }
    }

    static func removePropagatesDeletionFailures() throws {
        try withTempDirectory { dir in
            let url = dir.appendingPathComponent("connections.json")
            let keychain = FakeKeychain()
            let env = keychain.environment(fileURL: url)
            try SavedConnections.writeStored("saved-key", to: "vast", environment: env)
            keychain.items[v2Service] = ["vast": try encoded("legacy-copy")]

            keychain.forcedDeleteStatus["\(v2Service)|vast"] = errSecParam
            var failed = false
            do {
                try SavedConnections.removeLocked("vast", environment: env)
            } catch {
                failed = true
            }
            precondition(failed, "Keychain deletion failure was ignored")
            let retained = try SavedConnections.readStored("vast", as: String.self, environment: env)
            precondition(retained == "saved-key")
            precondition(keychain.items[v2Service]?["vast"] != nil)

            // Noninteractive not-allowed is retried interactively, not treated as success.
            keychain.forcedDeleteStatus["\(v2Service)|vast"] = errSecInteractionNotAllowed
            var needsApproval = false
            do {
                try SavedConnections.removeLocked("vast", environment: env)
            } catch let error as KeychainAccess {
                needsApproval = error == .removalApprovalNeeded
            }
            precondition(needsApproval)
            let retainedAfterDenial = try SavedConnections.readStored("vast", as: String.self, environment: env)
            precondition(retainedAfterDenial == "saved-key")
            precondition(keychain.interactionAllowed, "interaction setting was not restored")

            // A successful removal clears both stores and does not resurrect later.
            keychain.forcedDeleteStatus.removeAll()
            try SavedConnections.removeLocked("vast", environment: env)
            precondition(keychain.items[v2Service]?["vast"] == nil)
            let absent = try SavedConnections.readStored("vast", as: String.self, environment: env)
            precondition(absent == nil)
            let reads = keychain.readCalls.count
            try FileManager.default.removeItem(at: url)
            let absentAfterFileDeletion = try SavedConnections.readStored("vast", as: String.self, environment: env)
            precondition(absentAfterFileDeletion == nil)
            precondition(keychain.readCalls.count == reads)
        }
    }

    static func removeIgnoresItemNotFound() throws {
        try withTempDirectory { dir in
            let url = dir.appendingPathComponent("connections.json")
            let keychain = FakeKeychain()
            let env = keychain.environment(fileURL: url)
            try SavedConnections.writeStored("saved-key", to: "vast", environment: env)

            try SavedConnections.removeLocked("vast", environment: env)
            let absent = try SavedConnections.readStored("vast", as: String.self, environment: env)
            precondition(absent == nil)

            // Removing an already absent connection succeeds when Keychain reports itemNotFound.
            try SavedConnections.removeLocked("vast", environment: env)
            try SavedConnections.removeLocked("vitals", environment: env)
        }
    }

    static func removeRetriesNoninteractiveNotAllowed() throws {
        try withTempDirectory { dir in
            let url = dir.appendingPathComponent("connections.json")
            let keychain = FakeKeychain()
            let env = keychain.environment(fileURL: url)
            try SavedConnections.writeStored("saved-key", to: "vast", environment: env)
            keychain.items[v2Service] = ["vast": try encoded("legacy-copy")]
            keychain.requiresInteractionForDelete = true

            try SavedConnections.removeLocked("vast", environment: env)
            precondition(keychain.items[v2Service]?["vast"] == nil)
            let absent = try SavedConnections.readStored("vast", as: String.self, environment: env)
            precondition(absent == nil)
            precondition(keychain.interactionAllowed, "interaction setting was not restored")
        }
    }

    static func migrationCleanupFailureDoesNotResurrect() throws {
        try withTempDirectory { dir in
            let url = dir.appendingPathComponent("connections.json")
            let keychain = FakeKeychain()
            let env = keychain.environment(fileURL: url)
            keychain.items[v2Service] = ["vast": try encoded("legacy-key")]
            keychain.forcedDeleteStatus["\(v2Service)|vast"] = errSecAuthFailed

            let value = try SavedConnections.readStored("vast", as: String.self, environment: env)
            precondition(value == "legacy-key")
            precondition(keychain.items[v2Service]?["vast"] != nil, "fixture should keep legacy copy")
            let reads = keychain.readCalls.count
            try FileManager.default.removeItem(at: url)
            let absent = try SavedConnections.readStored("vast", as: String.self, environment: env)
            precondition(absent == nil)
            precondition(keychain.readCalls.count == reads)
        }
    }
}
