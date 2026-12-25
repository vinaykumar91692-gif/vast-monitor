import CommonCrypto
import CryptoKit
import Foundation
import Network
import Security

struct AgentEndpoint: Sendable {
    static func address(_ ip: String, _ port: String) throws -> Int {
        let pieces = ip.components(separatedBy: ".")
        let octets = pieces.compactMap { UInt8($0) }
        guard octets.count == 4, octets.map({ String($0) }) == pieces,
              octets[0] == 10 || octets[0] == 127 ||
              (octets[0] == 192 && octets[1] == 168) ||
              (octets[0] == 172 && (16...31).contains(octets[1])),
              let p = Int(port), (1...65535).contains(p) else {
            throw Problem("Enter a private IPv4 address and a port between 1 and 65535.")
        }
        return p
    }
    let ip: String
    let port: Int
    var address: String { "\(ip):\(port)" }

    init(ip: String, port: String) throws {
        self.ip = ip.trimmingCharacters(in: .whitespacesAndNewlines)
        self.port = try AgentEndpoint.address(self.ip, port.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    func discover() async throws -> AgentIdentity {
        let fingerprint = try await AgentDiscovery(endpoint: self).run()
        return AgentIdentity(endpoint: self, fingerprint: fingerprint)
    }
}

struct AgentIdentity: Sendable {
    let endpoint: AgentEndpoint
    let fingerprint: String
    private var storageKey: String { "agentCertificate." + endpoint.address }

    @MainActor var isTrusted: Bool { UserDefaults.standard.string(forKey: storageKey) == fingerprint }
    @MainActor var hasChanged: Bool { UserDefaults.standard.string(forKey: storageKey).map { $0 != fingerprint } ?? false }
    @MainActor func remember() { UserDefaults.standard.set(fingerprint, forKey: storageKey) }
    @MainActor static func forget(endpoint: AgentEndpoint) {
        UserDefaults.standard.removeObject(forKey: "agentCertificate." + endpoint.address)
    }

    var identificationCode: String {
        let digits = Array(fingerprint.prefix(20).uppercased())
        return stride(from: 0, to: digits.count, by: 4)
            .map { String(digits[$0..<min($0 + 4, digits.count)]) }
            .joined(separator: "-")
    }

    static func isHexDigest(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    func authenticate(password: String) async throws -> String {
        let normalized = password.precomposedStringWithCanonicalMapping
        guard (1...1024).contains(normalized.utf8.count) else { throw Problem("Enter the agent password.") }
        let trust = AgentTrust(host: endpoint.ip, expectedFingerprint: fingerprint)
        let session = makeAgentSession(trust)
        defer { session.invalidateAndCancel() }
        let response = try await agentRequest("auth", endpoint: endpoint, session: session, trust: trust,
                                              method: "POST", body: ["password": normalized])
        let salt = text(response["salt"])
        guard Self.isHexDigest(salt) else { throw Problem("Invalid authentication parameters.") }
        return try await Task.detached(priority: .userInitiated) {
            try Self.deriveToken(password: normalized, salt: salt)
        }.value
    }

    static func deriveToken(password: String, salt: String) throws -> String {
        let bytes = Array(password.precomposedStringWithCanonicalMapping.utf8)
        guard (1...1024).contains(bytes.count) else { throw Problem("Enter the agent password.") }
        guard Self.isHexDigest(salt) else { throw Problem("Invalid authentication parameters.") }
        let digits = Array(salt.utf8)
        func nibble(_ digit: UInt8) -> UInt8 { digit <= 57 ? digit - 48 : digit - 87 }
        let saltBytes = stride(from: 0, to: digits.count, by: 2).map { offset in
            16 * nibble(digits[offset]) + nibble(digits[offset + 1])
        }
        var derived = [UInt8](repeating: 0, count: 32)
        let status = bytes.withUnsafeBytes { input in
            CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                                 input.bindMemory(to: CChar.self).baseAddress, bytes.count,
                                 saltBytes, saltBytes.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                                 600_000, &derived, 32)
        }
        guard status == kCCSuccess else { throw Problem("Couldn’t prepare the agent password.") }
        return derived.map { String(format: "%02x", $0) }.joined()
    }
}

// Establish TLS only: discovery sends no HTTP request and no credentials.
private final class AgentDiscovery: @unchecked Sendable {
    private let endpoint: AgentEndpoint
    private let queue = DispatchQueue(label: "agent.certificate.discovery")
    private var connection: NWConnection?
    private var continuation: CheckedContinuation<String, Error>?
    private var fingerprint: String?

    init(endpoint: AgentEndpoint) { self.endpoint = endpoint }

    func run() async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                self.continuation = continuation
                let tls = NWProtocolTLS.Options()
                sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
                sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, secTrust, complete in
                    let trust = sec_trust_copy_ref(secTrust).takeRetainedValue()
                    guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
                          let certificate = chain.first,
                          SecTrustSetAnchorCertificates(trust, [certificate] as CFArray) == errSecSuccess,
                          SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess,
                          SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, self.endpoint.ip as CFString)) == errSecSuccess,
                          SecTrustEvaluateWithError(trust, nil) else { complete(false); return }
                    self.fingerprint = SHA256.hash(data: SecCertificateCopyData(certificate) as Data)
                        .map { String(format: "%02x", $0) }.joined()
                    complete(true)
                }, self.queue)
                let parameters = NWParameters(tls: tls)
                let connection = NWConnection(host: NWEndpoint.Host(self.endpoint.ip),
                                              port: NWEndpoint.Port(rawValue: UInt16(self.endpoint.port))!,
                                              using: parameters)
                self.connection = connection
                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        if let fingerprint = self.fingerprint { self.finish(.success(fingerprint)) }
                        else { self.finish(.failure(Problem("The host did not provide a certificate."))) }
                    case .failed(let error): self.finish(.failure(error))
                    default: break
                    }
                }
                connection.start(queue: self.queue)
                self.queue.asyncAfter(deadline: .now() + 8) {
                    self.finish(.failure(Problem("Timed out checking the agent certificate.")))
                }
            }
        }
    }

    private func finish(_ result: Result<String, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        connection?.cancel()
        connection = nil
        continuation.resume(with: result)
    }
}

private final class AgentTrust: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let host: String
    let expectedFingerprint: String

    init(host: String, expectedFingerprint: String) {
        self.host = host
        self.expectedFingerprint = expectedFingerprint
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        evaluate(challenge, completionHandler: completionHandler)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        evaluate(challenge, completionHandler: completionHandler)
    }

    private func evaluate(_ challenge: URLAuthenticationChallenge,
                          completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        guard space.host == host, space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = space.serverTrust, let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let certificate = chain.first else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        let hash = SHA256.hash(data: SecCertificateCopyData(certificate) as Data)
            .map { String(format: "%02x", $0) }.joined()
        guard hash == expectedFingerprint,
              SecTrustSetAnchorCertificates(trust, [certificate] as CFArray) == errSecSuccess,
              SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess,
              SecTrustEvaluateWithError(trust, nil) else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private func makeAgentSession(_ trust: AgentTrust) -> URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = 8
    config.timeoutIntervalForResource = 12
    config.urlCredentialStorage = nil
    config.urlCache = nil
    config.httpCookieStorage = nil
    config.tlsMinimumSupportedProtocolVersion = .TLSv12
    return URLSession(configuration: config, delegate: trust, delegateQueue: nil)
}

struct AgentNotReady: LocalizedError {
    var errorDescription: String? { "The agent is waiting for its first reading. Try again in a few seconds." }
}

private func agentRequest(_ path: String, endpoint: AgentEndpoint, session: URLSession, trust: AgentTrust,
                          token: String? = nil, method: String = "GET", body: Row? = nil) async throws -> Row {
    let url = URL(string: "https://\(endpoint.address)/v1/\(path)")!
    var request = URLRequest(url: url)
    request.httpMethod = method
    if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    if let body {
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
    }
    let (data, response): (Data, URLResponse)
    do {
        (data, response) = try await boundedResponseData(session, request, limit: 12_000_000, delegate: trust)
    } catch let error as URLError where [.cancelled, .serverCertificateUntrusted, .serverCertificateHasBadDate,
                                           .serverCertificateHasUnknownRoot, .secureConnectionFailed].contains(error.code) {
        try Task.checkCancellation()
        throw Problem("Couldn’t verify the agent certificate. Check the host IP address and clock.")
    }
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    switch status {
    case 401: throw Problem("The agent did not accept this password.")
    case 404 where path == "auth": throw Problem("Update the host to the password-based agent.")
    case 503: throw AgentNotReady()
    default: break
    }
    if !(200...299).contains(status) {
        var message = ""
        if let row = try? parseRow(data) { message = text(row["error"]) }
        if status == 404 && ["power", "fans"].contains(path) {
            throw Problem("Update the agent on this host to control power and fans.")
        }
        if !message.isEmpty { throw Problem(message) }
    }
    try Transport.check(response)
    let result = try parseRow(data)
    guard integer(result["version"]) == 1 else { throw Problem("This agent uses an unsupported API version.") }
    return result
}

final class DirectAgent: @unchecked Sendable {
    let endpoint: AgentEndpoint
    var ip: String { endpoint.ip }
    var port: Int { endpoint.port }
    private let token: String
    private let session: URLSession
    private let trust: AgentTrust

    init(endpoint: AgentEndpoint, fingerprint: String, token: String) throws {
        guard AgentIdentity.isHexDigest(fingerprint), AgentIdentity.isHexDigest(token) else {
            throw Problem("Invalid agent credentials or certificate.")
        }
        self.endpoint = endpoint
        self.token = token
        let trust = AgentTrust(host: endpoint.ip, expectedFingerprint: fingerprint)
        self.trust = trust
        session = makeAgentSession(trust)
    }

    deinit { session.invalidateAndCancel() }

    private func request(_ path: String) async throws -> Row {
        try await agentRequest(path, endpoint: endpoint, session: session, trust: trust, token: token)
    }

    private func post(_ path: String, body: Row) async throws -> Row {
        try await agentRequest(path, endpoint: endpoint, session: session, trust: trust, token: token, method: "POST", body: body)
    }

    func power() async throws -> PowerState {
        guard let state = PowerState.parse(try await request("power")) else {
            throw Problem("Unexpected GPU power response from the host.")
        }
        return state
    }

    func setPower(_ body: Row) async throws -> PowerState {
        guard let state = PowerState.parse(try await post("power", body: body)) else {
            throw Problem("Unexpected GPU power response from the host.")
        }
        return state
    }

    func fans() async throws -> FansState {
        guard let state = FansState.parse(try await request("fans")) else {
            throw Problem("Unexpected fan response from the host.")
        }
        return state
    }

    func setFan(_ body: Row) async throws -> FansState {
        guard let state = FansState.parse(try await post("fans", body: body)) else {
            throw Problem("Unexpected fan response from the host.")
        }
        return state
    }

    func latest() async throws -> (name: String, reading: Reading) {
        let row = try await request("latest")
        guard let reading = Self.decodeReading(row["sample"]),
              (-60...60).contains(reading.date.timeIntervalSinceNow) else {
            throw Problem("The agent reading is missing or its clock differs from this Mac.")
        }
        let name = String(text(row["name"]).prefix(100))
        return (name.isEmpty ? ip : name, reading)
    }

    func history() async throws -> [Reading] {
        let row = try await request("history")
        guard let samples = row["samples"] as? [Row], samples.count <= 61 else {
            throw Problem("Unexpected agent history response.")
        }
        var dates = Set<Date>()
        return samples.compactMap { record in
            guard let reading = Self.decodeReading(record), dates.insert(reading.date).inserted,
                  (-3660...60).contains(reading.date.timeIntervalSinceNow) else { return nil }
            return reading
        }.sorted { $0.date < $1.date }
    }

    static func decodeReading(_ payload: Any?) -> Reading? {
        guard let row = payload as? Row, let timestamp = number(row["created"]),
              timestamp > 0, timestamp < 4_102_444_800,
              let values = row["stats"] as? Row, !values.isEmpty else { return nil }
        let date = Date(timeIntervalSince1970: timestamp)
        return Reading(date: date, values: values, containers: ContainerReading(date: date, payload: row["container"]))
    }

    func listen(_ receive: @escaping @MainActor (Reading) -> Void) async throws {
        while !Task.isCancelled {
            let (_, reading) = try await latest()
            await receive(reading)
            // Direct read of the Settings key so this file also compiles into the widget extension.
            let poll = max(1.0, min(30.0, (UserDefaults.standard.object(forKey: "vitals.pollSeconds") as? Double) ?? 2))
            try await Task.sleep(for: .seconds(poll))
        }
    }
}

struct PowerGPU: Identifiable, Sendable {
    let index: Int
    let name: String
    let limit: Double
    let defaultLimit: Double
    let min: Double
    let max: Double
    let draw: Double?
    var id: Int { index }
}

struct PowerState: Sendable {
    var control: Bool
    var reason: String
    var gpus: [PowerGPU]

    static func parse(_ row: Row) -> PowerState? {
        guard let items = row["gpus"] as? [Row] else { return nil }
        let gpus: [PowerGPU] = items.compactMap { item in
            guard let index = integer(item["index"]), let limit = number(item["limit"]),
                  let defaultValue = number(item["default"]), let low = number(item["min"]),
                  let high = number(item["max"]) else { return nil }
            return PowerGPU(index: index, name: text(item["name"]), limit: limit, defaultLimit: defaultValue,
                            min: low, max: high, draw: number(item["draw"]))
        }
        return PowerState(control: (row["control"] as? Bool) ?? false, reason: text(row["reason"]), gpus: gpus)
    }
}

struct FanControl: Identifiable, Sendable {
    let id: String
    let title: String
    let detail: String
    let percent: Double?
    let min: Double
    let max: Double
    let rpm: Double?
    let mode: String
}

struct FansState: Sendable {
    var control: Bool
    var reason: String
    var fans: [FanControl]

    static func parse(_ row: Row) -> FansState? {
        guard let items = row["fans"] as? [Row] else { return nil }
        let fans: [FanControl] = items.compactMap { item in
            let id = text(item["id"])
            guard !id.isEmpty else { return nil }
            return FanControl(id: id, title: text(item["title"]), detail: text(item["detail"]),
                              percent: number(item["percent"]), min: number(item["min"]) ?? 0, max: number(item["max"]) ?? 100,
                              rpm: number(item["rpm"]), mode: text(item["mode"]))
        }
        return FansState(control: (row["control"] as? Bool) ?? false, reason: text(row["reason"]), fans: fans)
    }
}

enum VitalsSource {
    case direct(DirectAgent, name: String)
    case demo(name: String)

    var name: String {
        switch self {
        case let .direct(_, name): return name
        case let .demo(name): return name
        }
    }

    var label: String {
        switch self {
        case .direct: return "Direct agent"
        case .demo: return "Sample"
        }
    }

    var address: String {
        switch self {
        case let .direct(agent, _): return "\(agent.ip):\(agent.port)"
        case .demo: return ""
        }
    }

    func listen(_ receive: @escaping @MainActor (Reading) -> Void) async throws {
        switch self {
        case let .direct(agent, _): try await agent.listen(receive)
        case .demo: while !Task.isCancelled { try await Task.sleep(for: .seconds(3600)) }
        }
    }
}