import Foundation

@main struct RestoreHistoryTests {
    @MainActor static func main() async throws {
        let args = CommandLine.arguments
        let host = SavedHost(source: .agent, ip: "127.0.0.1", port: args[1], secret: args[3], fingerprint: args[2])
        var profiles = SavedHosts(); profiles.save(host)
        try await SavedConnections.write(profiles, to: "vitals")
        let dashboard = Dashboard()
        await dashboard.restoreVitals()
        precondition(dashboard.vitalsSource != nil && dashboard.reading != nil, "history failure blocked restored latest")
        for _ in 0..<100 {
            if !dashboard.history.isEmpty { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        precondition(!dashboard.history.isEmpty, "history did not recover automatically")
        precondition(dashboard.vitalsWarning.isEmpty, "history warning not cleared")
        await dashboard.disconnectVitals()

        let retryHost = SavedHost(source: .agent, ip: "127.0.0.1", port: args[1], secret: String(repeating: "c", count: 64), fingerprint: args[2])
        profiles = SavedHosts(); profiles.save(retryHost)
        try await SavedConnections.write(profiles, to: "vitals")
        let retry = Dashboard(); await retry.restoreVitals()
        precondition(retry.vitalsSource == nil && !retry.restoreWarning.isEmpty, "initial failure not reported")
        for _ in 0..<100 {
            if retry.vitalsSource != nil { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        precondition(retry.vitalsSource != nil, "initial failure did not recover in background")
        await retry.disconnectVitals()

        let badToken = SavedHost(source: .agent, ip: "127.0.0.1", port: args[1], secret: String(repeating: "0", count: 64), fingerprint: args[2])
        profiles = SavedHosts(); profiles.save(badToken)
        try await SavedConnections.write(profiles, to: "vitals")
        let rejected = Dashboard(); await rejected.restoreVitals()
        precondition(rejected.vitalsSource == nil && !rejected.restoreWarning.isEmpty, "bad bearer restored")

        let badPin = SavedHost(source: .agent, ip: "127.0.0.1", port: args[1], secret: args[3], fingerprint: String(repeating: "0", count: 64))
        profiles = SavedHosts(); profiles.save(badPin)
        try await SavedConnections.write(profiles, to: "vitals")
        let untrusted = Dashboard(); await untrusted.restoreVitals()
        precondition(untrusted.vitalsSource == nil && !untrusted.restoreWarning.isEmpty, "bad pin restored")

        let pending = SavedHost(source: .agent, ip: "127.0.0.1", port: args[1], secret: String(repeating: "b", count: 64), fingerprint: args[2])
        profiles = SavedHosts(); profiles.save(pending)
        try await SavedConnections.write(profiles, to: "vitals")
        let disconnected = Dashboard(); await disconnected.restoreVitals()
        for _ in 0..<100 {
            if !disconnected.vitalsWarning.isEmpty { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        precondition(!disconnected.vitalsWarning.isEmpty, "failed history was not reported")
        await disconnected.disconnectVitals()
        try await Task.sleep(for: .milliseconds(500))
        precondition(disconnected.vitalsSource == nil && disconnected.history.isEmpty && disconnected.vitalsWarning.isEmpty,
                     "history retry survived disconnect")
        print("restore history regression passed")
    }
}
