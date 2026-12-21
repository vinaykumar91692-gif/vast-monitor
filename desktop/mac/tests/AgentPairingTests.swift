import Foundation

@main struct AgentPairingTests {
    static func main() async throws {
        let args = CommandLine.arguments
        let endpoint = try AgentEndpoint(ip: "127.0.0.1", port: args[1])
        let identity = try await endpoint.discover()
        precondition(identity.fingerprint == args[2])
        let wrong = AgentIdentity(endpoint: endpoint, fingerprint: String(repeating: "0", count: 64))
        do { _ = try await wrong.authenticate(password: "cafe\u{301}"); fatalError("wrong pin accepted") } catch { }
        do { _ = try await identity.authenticate(password: "wrong"); fatalError("wrong password accepted") } catch { }
        do { _ = try await identity.authenticate(password: "bad-salt"); fatalError("bad salt accepted") } catch { }
        do { _ = try await identity.authenticate(password: "bad-version"); fatalError("bad version accepted") } catch { }
        let token = try await identity.authenticate(password: "cafe\u{301}")
        precondition(token == args[3], "token mismatch")
        let wrongToken = try DirectAgent(endpoint: endpoint, fingerprint: identity.fingerprint, token: String(repeating: "0", count: 64))
        do { _ = try await wrongToken.history(); fatalError("wrong bearer accepted") } catch { }
        let wrongPin = try DirectAgent(endpoint: endpoint, fingerprint: wrong.fingerprint, token: token)
        do { _ = try await wrongPin.history(); fatalError("wrong pin accepted for bearer") } catch { }
        let agent = try DirectAgent(endpoint: endpoint, fingerprint: identity.fingerprint, token: token)
        _ = try await agent.history()
        let saved = WidgetSourceFile.Host(source: "agent", ip: "127.0.0.1", port: args[1], name: "fixture",
                                          email: "", secret: token, fingerprint: identity.fingerprint)
        let widget = await WidgetRefresh.vitals(WidgetSourceFile(host: saved))
        precondition(widget?.host == "fixture", "widget did not use saved bearer")
        print("pairing passed")
    }
}
