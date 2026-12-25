import Foundation

typealias Row = [String: Any]
struct Problem: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

func text(_ value: Any?) -> String {
    guard let value = value, !(value is NSNull) else { return "" }
    return String(describing: value)
}
func number(_ value: Any?) -> Double? {
    guard let v = Double(text(value)), v.isFinite else { return nil }
    return v
}
func integer(_ value: Any?) -> Int? {
    guard let v = number(value) else { return nil }
    return Int(exactly: v)
}
func idString(_ value: Any?) throws -> String {
    guard let id = integer(value), id > 0 else { throw Problem("Missing or invalid Vast.ai ID.") }
    return String(id)
}
func parseRow(_ data: Data) throws -> Row { try parseJSON(data, as: Row.self) }
private func parseJSON<T>(_ data: Data, as type: T.Type) throws -> T {
    guard data.count <= 12_000_000, let result = try JSONSerialization.jsonObject(with: data) as? T
        else { throw Problem("Unexpected response format.") }
    return result
}
/// Reads a response body while enforcing `limit` bytes. `URLSession.data(for:)` buffers the whole
/// body first, so the 12 MB check in parseJSON would run only after the memory was already used.
func boundedResponseData(_ session: URLSession, _ request: URLRequest, limit: Int,
                         delegate: (any URLSessionTaskDelegate)? = nil) async throws -> (Data, URLResponse) {
    // `bytes(for:)` does not send the server-trust challenge to the session delegate on macOS,
    // so a pinned-certificate or redirect-filtering session passes its delegate per task.
    let (bytes, response) = try await session.bytes(for: request, delegate: delegate)
    if response.expectedContentLength > Int64(limit) { throw Problem("The response was too large.") }
    var data = Data()
    if response.expectedContentLength > 0 { data.reserveCapacity(Int(min(response.expectedContentLength, Int64(limit)))) }
    var chunk: [UInt8] = []
    chunk.reserveCapacity(65_536)
    for try await byte in bytes {
        chunk.append(byte)
        if chunk.count == 65_536 {
            data.append(contentsOf: chunk)
            chunk.removeAll(keepingCapacity: true)
            if data.count > limit { throw Problem("The response was too large.") }
        }
    }
    data.append(contentsOf: chunk)
    if data.count > limit { throw Problem("The response was too large.") }
    return (data, response)
}
func jsonString(_ value: Row) throws -> String {
    String(decoding: try JSONSerialization.data(withJSONObject: value), as: UTF8.self)
}
func utcDate(_ date: Date, _ pattern: String = "d MMM yyyy") -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = TimeZone(secondsFromGMT: 0)
    f.dateFormat = pattern
    return f.string(from: date)
}
func epochDay(_ value: Any?) -> Int? {
    if let x = number(value), x >= 0 && x < 1e14 {
        return Int(x > 1e11 ? x / 86400000 : (x > 1e8 ? x / 86400 : x))
    }
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = TimeZone(secondsFromGMT: 0)
    f.dateFormat = "yyyy-MM-dd"
    return f.date(from: String(text(value).prefix(10))).map { Int($0.timeIntervalSince1970 / 86400) }
}

// No credentials in defaults, shared cookies, URL caches or redirects.
final class Transport: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    static let shared = Transport()
    private static let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCredentialStorage = nil
        cfg.urlCache = nil
        cfg.httpCookieStorage = nil
        cfg.timeoutIntervalForRequest = 18
        return URLSession(configuration: cfg, delegate: Transport.shared, delegateQueue: nil)
    }()
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
    static func check(_ response: URLResponse) throws {
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 || code == 403 { throw Problem("Access denied. Check credentials and permissions.") }
        guard (200...299).contains(code) else { throw Problem("The service returned HTTP \(code).") }
    }
    func send(_ url: String, auth: String = "", query: [String:String] = [:],
              method: String = "GET", body: Row? = nil) async throws -> Row {
        let data = try await request(url, auth: auth, query: query, method: method, body: body)
        if data.isEmpty && method == "POST" { return [:] }
        let result = try parseRow(data)
        if result["success"] as? Bool == false { throw Problem("The service declined the request.") }
        return result
    }
    func list(_ url: String, auth: String, query: [String:String] = [:]) async throws -> [Row] {
        let data = try await request(url, auth: auth, query: query, method: "GET", body: nil)
        return try parseJSON(data, as: [Row].self)
    }
    private func request(_ url: String, auth: String, query: [String:String],
                         method: String, body: Row?) async throws -> Data {
        guard var parts = URLComponents(string: url) else { throw Problem("Invalid service address.") }
        if !query.isEmpty { parts.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) } }
        guard let endpoint = parts.url else { throw Problem("Invalid service address.") }
        var request = URLRequest(url: endpoint)
        request.httpMethod = method
        if !auth.isEmpty { request.setValue(auth, forHTTPHeaderField: "Authorization") }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body = body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await boundedResponseData(Self.session, request, limit: 12_000_000, delegate: Self.shared)
        try Self.check(response)
        return data
    }
    func stream(_ endpoint: URL) async throws -> URLSession.AsyncBytes {
        var request = URLRequest(url: endpoint)
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await Self.session.bytes(for: request)
        try Self.check(response)
        return bytes
    }
}

struct Income {
    var gpu = 0.0, storage = 0.0, upload = 0.0, download = 0.0
    var network: Double { upload + download }
    var total: Double { gpu + storage + network }
    static func + (a: Income, b: Income) -> Income {
        Income(gpu: a.gpu+b.gpu, storage: a.storage+b.storage, upload: a.upload+b.upload, download: a.download+b.download)
    }
    static func read(_ r: Row, summary: Bool = false) -> Income? {
        let keys = summary ? ["total_gpu","total_stor","total_bwu","total_bwd"] : ["gpu_earn","sto_earn","bwu_earn","bwd_earn"]
        let v = keys.map { number(r[$0]) }
        guard v.contains(where: { $0 != nil }) else { return nil }
        return Income(gpu: v[0] ?? 0, storage: v[1] ?? 0, upload: v[2] ?? 0, download: v[3] ?? 0)
    }
}

struct PayoutRecord: Identifiable, Equatable {
    let id: String
    let date: Date
    let paid: Date?
    let method: String
    let amount: Double
}

struct PendingPayout {
    let date: Date
    let method: String
    let amount: Double

    static func read(_ row: Row) throws -> PendingPayout? {
        guard text(row["type"]).lowercased() == "payout", text(row["end"]).isEmpty else { return nil }
        guard let start = number(row["start"]), start > 0, let amount = number(row["amount"]) else {
            throw Problem("Invalid pending payout data.")
        }
        let meta = row["metadata"] as? Row ?? [:]
        let source = text(meta["service"] ?? row["source"]).components(separatedBy: "_")[0].lowercased()
        let method = source == "paypal" ? "PayPal" : (source.isEmpty ? "Vast.ai" : source.capitalized)
        return PendingPayout(date: Date(timeIntervalSince1970: start), method: method, amount: amount)
    }
}

struct Snapshot {
    var account = ""
    var date = Date()
    var span = 30
    var balance: Double?
    var machinesDate: Date?
    var machines = [Machine]()
    var days = [Int:Income]()
    var hosts = [String:Income]()
    var summary: Income?
    var nextPayout: PendingPayout?
    var payouts = [PayoutRecord]()
    var payoutsLoaded = false
    var payoutsCheckedAt: Date?
    var errors = [String]()
    var last: Int { Int(date.timeIntervalSince1970/86400) }
    var first: Int { last-span+1 }
}

struct Vast {
    let key: String
    func get(_ path: String, _ query: [String:String] = [:]) async throws -> Row {
        let version = path == "invoices" ? "v1" : "v0"
        return try await Transport.shared.send("https://console.vast.ai/api/\(version)/\(path)/",
                                               auth:"Bearer "+key, query:query)
    }
    func machines(_ account: String) async throws -> [Machine] {
        let result = try await get("machines", ["owner":"me","user_id":account])
        guard let fleet = result["machines"] as? [Row] else { throw Problem("Machine list unavailable.") }
        return try fleet.map { try Machine($0) }
    }
    func nextPendingPayout(at date: Date) async throws -> PendingPayout? {
        let now = Int(date.timeIntervalSince1970)
        let filters = try jsonString(["when": ["gte": 0, "lte": now]])
        var query = ["select_filters": filters, "latest_first": "false", "limit": "100"]
        var tokens = Set<String>()
        for _ in 0..<30 {
            try Task.checkCancellation()
            let page = try await get("invoices", query)
            guard let rows = page["results"] as? [Row] else { throw Problem("Check billing_read access.") }
            if let pending = try rows.compactMap(PendingPayout.read).min(by: { $0.date < $1.date }) {
                return pending
            }
            let next = text(page["next_token"])
            if next.isEmpty { return nil }
            guard tokens.insert(next).inserted else { break }
            query["after_token"] = next
        }
        throw Problem("Vast.ai returned an incomplete invoice list.")
    }

    func payoutHistory(span: Int, at date: Date) async throws -> (next: PendingPayout?, records: [PayoutRecord]) {
        let now = Int(date.timeIntervalSince1970)
        let start = max(0, now - span * 86400)
        let filters = try jsonString(["when": ["gte": start, "lte": now]])
        var query = ["select_filters": filters, "latest_first": "true", "limit": "100"]
        var tokens = Set<String>()
        var records = [PayoutRecord]()
        var next: PendingPayout?
        for _ in 0..<30 {
            try Task.checkCancellation()
            let page = try await get("invoices", query)
            guard let rows = page["results"] as? [Row] else { throw Problem("Check billing_read access.") }
            for row in rows where text(row["type"]).lowercased() == "payout" {
                guard let created = number(row["start"]), created > 0 else { continue }
                let amount = number(row["amount"]) ?? 0
                let meta = row["metadata"] as? Row ?? [:]
                let source = text(meta["service"] ?? row["source"]).components(separatedBy: "_")[0].lowercased()
                let method = source == "paypal" ? "PayPal" : (source.isEmpty ? "Vast.ai" : source.capitalized)
                let invoice = text(meta["invoice_id"])
                let paidValue = number(row["end"]) ?? 0
                records.append(PayoutRecord(id: invoice.isEmpty ? text(row["id"]) : invoice,
                                            date: Date(timeIntervalSince1970: created),
                                            paid: paidValue > 0 ? Date(timeIntervalSince1970: paidValue) : nil,
                                            method: method, amount: amount))
                if text(row["end"]).isEmpty, let amount = number(row["amount"]) {
                    let pending = PendingPayout(date: Date(timeIntervalSince1970: created), method: method, amount: amount)
                    if next == nil || pending.date < next!.date { next = pending }
                }
            }
            let token = text(page["next_token"])
            if token.isEmpty { break }
            guard tokens.insert(token).inserted else { break }
            query["after_token"] = token
        }
        records.sort { $0.date > $1.date }
        return (next, records)
    }

    func snapshot(span: Int, cachedPayout: Snapshot? = nil) async throws -> Snapshot {
        let user = try await get("users/current")
        var s = Snapshot(account:try idString(user["id"]), span:span)
        s.balance = number(user["balance"])
        do {
            s.machines = try await machines(s.account)
            s.machinesDate = Date()
        } catch { s.errors.append("Machines · "+error.localizedDescription) }
        do {
            let result = try await get("users/\(s.account)/machine-earnings",
                                       ["owner":"me","sday":String(s.first),"eday":String(s.last)])
            for row in result["per_day"] as? [Row] ?? [] {
                if let day = epochDay(row["day"]), (s.first...s.last).contains(day), let part = Income.read(row) {
                    s.days[day] = (s.days[day] ?? Income()) + part
                }
            }
            for row in result["per_machine"] as? [Row] ?? [] {
                let id = text(row["machine_id"])
                if let part = Income.read(row) { s.hosts[id] = (s.hosts[id] ?? Income()) + part }
            }
            s.summary = Income.read(result["summary"] as? Row ?? [:], summary:true)
            if s.summary == nil && !s.days.isEmpty { s.summary = s.days.values.reduce(Income(), +) }
        } catch { s.errors.append("Earnings · "+error.localizedDescription) }
        try Task.checkCancellation()
        if let cachedPayout, cachedPayout.account == s.account,
           let checked = cachedPayout.payoutsCheckedAt, s.date.timeIntervalSince(checked) < 300 {
            s.nextPayout = cachedPayout.nextPayout
            s.payoutsCheckedAt = checked
        } else {
            do {
                let history = try await payoutHistory(span: span, at: s.date)
                s.payouts = history.records
                s.payoutsLoaded = true
                s.nextPayout = history.next
                s.payoutsCheckedAt = Date()
            } catch {
                s.errors.append("Payouts · " + error.localizedDescription)
                do { s.nextPayout = try await nextPendingPayout(at: s.date) } catch {
                    s.errors.append("Payouts · " + error.localizedDescription)
                }
            }
        }
        return s
    }
}
