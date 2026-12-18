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
func parseRow(_ data: Data) throws -> Row {
    guard data.count <= 12_000_000, let result = try JSONSerialization.jsonObject(with: data) as? Row
        else { throw Problem("Unexpected response format.") }
    return result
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
        let (data, response) = try await Self.session.data(for: request)
        try Self.check(response)
        if data.isEmpty && method == "POST" { return [:] }
        let result = try parseRow(data)
        if result["success"] as? Bool == false { throw Problem("The service declined the request.") }
        return result
    }
    func stream(_ endpoint: URL) async throws -> URLSession.AsyncBytes {
        var request = URLRequest(url: endpoint)
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await Self.session.bytes(for: request)
        try Self.check(response)
        return bytes
    }
}

struct Machine: Identifiable {
    let id: String
    let name: String
    let gpu: String
    let count, rented: Int?
    let online: Bool?
    let reliability, temperature, price, bid: Double?
    let reports: Int
    let verification, location, driver: String
    let disk, upload, download: Double?
    var status: String {
        if online == false { return "Offline" }
        guard let used = rented else { return online == true ? "Online" : "Unknown" }
        return used == 0 ? "Idle" : (used == count ? "Rented" : "Partial")
    }
    var warnings: [String] {
        var result = [String]()
        if online == false { result.append("Machine offline") }
        if (temperature ?? 0) >= 85 { result.append("GPU temperature at least 85°C") }
        if (reliability ?? 100) < 98 { result.append("Reliability below 98%") }
        if reports > 0 { result.append("\(reports) host reports") }
        return result
    }
    init(_ r: Row) throws {
        func first(_ keys: String...) -> Any? {
            for k in keys { if let v = r[k], !(v is NSNull) { return v } }
            return nil
        }
        func flag(_ v: Any?) -> Bool? {
            let f = text(v).lowercased()
            if ["1","true","online","connected","active"].contains(f) { return true }
            if ["0","false","offline","disconnected","inactive"].contains(f) { return false }
            return nil
        }
        let mid = try idString(first("id","machine_id"))
        id = mid
        let host = text(first("hostname","name","label"))
        name = host.isEmpty ? "Machine \(mid)" : host
        gpu = text(r["gpu_name"])
        let n: Int? = integer(r["num_gpus"]).flatMap { (1...1024).contains($0) ? $0 : nil }
        count = n
        var used = integer(first("num_gpus_rented","rented_gpus","gpu_rented_count"))
        if let n = n, used == nil {
            let code = text(r["gpu_occupancy"]).uppercased().filter { !$0.isWhitespace && !",|".contains($0) }
            if code.count == n && code.allSatisfy({ "DIR_.-".contains($0) }) {
                used = code.filter { "DIR".contains($0) }.count
            } else if code.hasSuffix("/\(n)") {
                used = Int(code.prefix(while: { $0.isNumber }))
            } else if let free = integer(r["num_gpus_available"]), (0...n).contains(free) { used = n-free }
        }
        rented = used.flatMap { (0...(n ?? 0)).contains($0) && n != nil ? $0 : nil }
        online = flag(first("online","is_online","connected","status")) ?? flag(r["offline"]).map { !$0 }
        reliability = number(first("reliability2","reliability")).map { (0...1).contains($0) ? $0*100 : $0 }
        let raw = first("gpu_temp","gpu_temps","gpu_temperature","gpu_temp_max")
        let values = (raw as? [Any])?.compactMap { number($0) } ??
            text(raw).split(whereSeparator: { $0.isWhitespace || $0 == "," }).compactMap { Double($0) }
        temperature = values.filter { $0 > 0 && $0 < 160 }.max()
        price = number(r["listed_gpu_cost"])
        bid = number(r["min_bid_price"])
        reports = integer(r["num_reports"]) ?? 0
        verification = text(r["verification"])
        location = text(r["geolocation"])
        driver = text(r["driver_version"])
        disk = number(r["disk_space"])
        upload = number(r["inet_up"])
        download = number(r["inet_down"])
    }
}

struct Income {
    var gpu = 0.0, storage = 0.0, network = 0.0
    var total: Double { gpu + storage + network }
    static func + (a: Income, b: Income) -> Income {
        Income(gpu: a.gpu+b.gpu, storage: a.storage+b.storage, network: a.network+b.network)
    }
    static func read(_ r: Row, summary: Bool = false) -> Income? {
        let keys = summary ? ["total_gpu","total_stor","total_bwu","total_bwd"] : ["gpu_earn","sto_earn","bwu_earn","bwd_earn"]
        let v = keys.map { number(r[$0]) }
        guard v.contains(where: { $0 != nil }) else { return nil }
        return Income(gpu: v[0] ?? 0, storage: v[1] ?? 0, network: (v[2] ?? 0)+(v[3] ?? 0))
    }
}

struct Payout: Identifiable {
    let id = UUID()
    let date: Date
    let paid: Date?
    let method: String
    let amount: Double
}

struct Snapshot {
    var account = ""
    var date = Date()
    var span = 30
    var balance: Double?
    var machines = [Machine]()
    var days = [Int:Income]()
    var hosts = [String:Income]()
    var summary: Income?
    var payouts = [Payout]()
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
    func invoices(_ s: Snapshot) async throws -> [Payout] {
        let now = Int(s.date.timeIntervalSince1970)
        let filters = try jsonString(["when":["gte":s.first*86400, "lte":now]])
        var query = ["select_filters":filters, "latest_first":"true", "limit":"100"]
        var payments = [Payout]()
        var ids = Set<String>()
        for _ in 0..<8 {
            let page = try await get("invoices", query)
            guard let rows = page["results"] as? [Row] else { throw Problem("Check billing_read access.") }
            for r in rows where text(r["type"]).lowercased() == "payout" {
                let meta = r["metadata"] as? Row ?? [:]
                let id = text(meta["invoice_id"])
                if !id.isEmpty && !ids.insert(id).inserted { continue }
                guard let start = number(r["start"]), let amount = number(r["amount"]),
                      start >= Double(s.first*86400), start <= Double(now) else { throw Problem("Invalid payout data.") }
                let paid = number(r["end"])
                if !text(r["end"]).isEmpty && (paid ?? 0) <= 0 { throw Problem("Invalid payment date.") }
                let service = text(meta["service"] ?? r["source"]).components(separatedBy:"_")[0]
                payments.append(Payout(date:Date(timeIntervalSince1970:start),
                    paid:paid.map { Date(timeIntervalSince1970:$0) },
                    method:service.isEmpty ? "Vast.ai" : service.capitalized, amount:amount))
            }
            let next = text(page["next_token"])
            if next.isEmpty { return payments.sorted { $0.date > $1.date } }
            if query["after_token"] == next { break }
            query["after_token"] = next
        }
        throw Problem("Incomplete report. Select a shorter date range.")
    }
    func snapshot(span: Int) async throws -> Snapshot {
        let user = try await get("users/current")
        var s = Snapshot(account:try idString(user["id"]), span:span)
        s.balance = number(user["balance"])
        do { s.machines = try await machines(s.account) }
        catch { s.errors.append("Machines · "+error.localizedDescription) }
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
        do { s.payouts = try await invoices(s) }
        catch { s.errors.append("Payouts · "+error.localizedDescription) }
        return s
    }
}
