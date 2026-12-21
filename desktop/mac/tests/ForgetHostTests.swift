import Foundation

@main struct ForgetHostTests {
    @MainActor static func main() async throws {
        let endpoint = try AgentEndpoint(ip: "127.0.0.1", port: "9455")
        let identity = AgentIdentity(endpoint: endpoint, fingerprint: String(repeating: "a", count: 64))
        let otherIdentity = AgentIdentity(endpoint: try AgentEndpoint(ip: "127.0.0.1", port: "9456"), fingerprint: String(repeating: "b", count: 64))
        let host = SavedHost(source: .agent, ip: endpoint.ip, port: String(endpoint.port), secret: "forgotten-bearer", fingerprint: "invalid-fixture-pin")
        let other = SavedHost(source: .agent, ip: otherIdentity.endpoint.ip, port: String(otherIdentity.endpoint.port), secret: "remaining-bearer", fingerprint: "invalid-fixture-pin")
        var profiles = SavedHosts(); profiles.save(other); profiles.save(host)
        try await SavedConnections.write(profiles, to: "vitals")
        identity.remember(); otherIdentity.remember()
        let dashboard = Dashboard()
        await dashboard.restoreVitals()
        await dashboard.disconnectVitals()
        precondition(!identity.isTrusted, "forgotten host still trusted")
        precondition(otherIdentity.isTrusted, "remaining host lost trust")
        precondition(dashboard.savedHosts.count == 1 && dashboard.savedHosts[0].id == other.id)
        let widgetURL = MonitorWidget.overview.cacheURL!.deletingLastPathComponent().appendingPathComponent("account.json")
        var widget = try String(contentsOf: widgetURL, encoding: .utf8)
        precondition(!widget.contains("forgotten-bearer") && widget.contains("remaining-bearer"), "wrong widget credentials after host removal")
        await dashboard.disconnectVitals()
        precondition(!otherIdentity.isTrusted, "last host still trusted; reconnect would skip confirmation")
        precondition(dashboard.savedHosts.isEmpty)
        widget = try String(contentsOf: widgetURL, encoding: .utf8)
        precondition(!widget.contains("remaining-bearer") && !widget.contains("forgotten-bearer"), "last bearer remains in widget source")
        precondition(!otherIdentity.hasChanged, "forgotten identity should be unknown")
        print("forget-host regression passed")
    }
}
