import Foundation

private let gibibyte = 1_073_741_824.0
private let mebibyte = 1_048_576.0

private func element(_ value: Any?, _ index: Int) -> Double? {
    guard let values = value as? [Any], values.indices.contains(index) else { return nil }
    return number(values[index])
}

private func bytesPerSecond(_ row: Row, index: Int, key: String = "b", legacy: String) -> Double? {
    if let value = element(row[key], index) { return value }
    return number(row[legacy]).map { $0 * mebibyte }
}

struct ContainerCounter: Codable, Sendable {
    let name: String
    let cpu, memory, sent, received: Double?

    init?(_ row: Row) {
        name = text(row["n"])
        guard !name.isEmpty else { return nil }
        cpu = number(row["c"])
        memory = number(row["m"]).map { $0 / 1024 }
        // Beszel omits the optional bandwidth fields when both directions are idle.
        // The direct agent uses an explicit null while counters have no prior sample.
        sent = row["b"] is NSNull ? nil : bytesPerSecond(row, index: 0, legacy: "ns") ?? 0
        received = row["b"] is NSNull ? nil : bytesPerSecond(row, index: 1, legacy: "nr") ?? 0
    }
}

struct ContainerReading: Codable, Sendable {
    let date: Date
    let items: [ContainerCounter]

    init?(date: Date, payload: Any?) {
        guard let rows = payload as? [Row] else { return nil }
        self.date = date
        items = rows.compactMap(ContainerCounter.init)
    }

    func total(_ key: KeyPath<ContainerCounter, Double?>, name: String?) -> Double? {
        let values = items.filter { name == nil || $0.name == name }.compactMap { $0[keyPath: key] }
        if values.isEmpty { return name == nil && items.isEmpty ? 0 : nil }
        return values.reduce(0, +)
    }
}

struct GPUThermalAlert {
    enum Sensor: String { case hotspot, memory }

    let gpuID: String
    let sensor: Sensor
    let temperature: Double
    var key: String { "host:gpu:\(gpuID):\(sensor.rawValue)" }
}

struct Reading {
    let date: Date
    let values: Row
    var containers: ContainerReading? = nil

    var gpus: [String:Row] { values["g"] as? [String:Row] ?? [:] }
    var cpu: Double? { number(values["cpu"]) }
    var ramPercent: Double? { number(values["mp"]) }
    var ramUsed: Double? { capacity("mem", 1, legacy: "mu") }
    var ramTotal: Double? { capacity("mem", 0, legacy: "m") }
    var swapUsed: Double? { capacity("swap", 1, legacy: "su") }
    var swapTotal: Double? { capacity("swap", 0, legacy: "s") }
    var diskUsed: Double? { number(values["du"]) }
    var diskTotal: Double? { number(values["d"]) }
    var diskPercent: Double? { number(values["dp"]) }
    var temperatures: [String: Double] { (values["t"] as? Row ?? [:]).compactMapValues { number($0) } }
    var fans: [String: Double] { (values["f"] as? Row ?? [:]).compactMapValues { number($0) } }
    var peakGPU: Double? { gpus.values.compactMap { number($0["u"]) }.max() }

    private func capacity(_ key: String, _ index: Int, legacy: String) -> Double? {
        element(values[key], index).map { $0 / gibibyte } ?? number(values[legacy])
    }

    func load(_ index: Int) -> Double? { element(values["la"], index) }

    func vram(_ id: String) -> Double? {
        guard let card = gpus[id], let total = number(card["mt"]), total > 0,
              let used = number(card["mu"]) else { return nil }
        return 100 * used / total
    }

    func gpuTemperature(_ id: String) -> Double? {
        guard let card = gpus[id] else { return nil }
        if let temperature = number(card["temp"]) { return temperature }
        let name = text(card["n"])
        // Older agents report temperatures by GPU name. A shared model name is ambiguous.
        if let indexed = temperatures["GPU " + id] { return indexed }
        guard !name.isEmpty, gpus.values.filter({ text($0["n"]) == name }).count == 1 else { return nil }
        return temperatures[name]
    }

    func gpuHotspot(_ id: String) -> Double? { number(gpus[id]?["hotspot_temp"]) }
    func gpuMemoryTemperature(_ id: String) -> Double? { number(gpus[id]?["memory_temp"]) }
    func gpuHotspotDelta(_ id: String) -> Double? {
        guard let hotspot = gpuHotspot(id), let core = gpuTemperature(id) else { return nil }
        return hotspot - core
    }

    func gpuThermalAlerts(hotspotThreshold: Double, memoryThreshold: Double) -> [GPUThermalAlert] {
        var result = [GPUThermalAlert]()
        for id in gpus.keys.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
            if hotspotThreshold > 0, let value = gpuHotspot(id), value >= hotspotThreshold {
                result.append(GPUThermalAlert(gpuID: id, sensor: .hotspot, temperature: value))
            }
            if memoryThreshold > 0, let value = gpuMemoryTemperature(id), value >= memoryThreshold {
                result.append(GPUThermalAlert(gpuID: id, sensor: .memory, temperature: value))
            }
        }
        return result
    }

    func network(_ index: Int) -> Double? {
        bytesPerSecond(values, index: index, legacy: index == 0 ? "ns" : "nr")
    }

    func diskIO(_ index: Int) -> Double? {
        bytesPerSecond(values, index: index, key: "dio", legacy: index == 0 ? "dr" : "dw")
    }
}

struct Hub {
    let ip: String, port: Int, token: String, system: String, name: String
    var url: String { "http://\(ip):\(port)/api/" }
    static func address(_ ip: String, _ port: String) throws -> Int {
        let pieces = ip.components(separatedBy:".")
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
    static func connect(ip: String, port: String, name: String, email: String, password: String,
                        token: String) async throws -> Hub {
        let p = try address(ip,port)
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...100).contains(name.count) else { throw Problem("Enter the system name shown in Beszel.") }
        let filterName = String(decoding: try JSONEncoder().encode(name), as: UTF8.self)
        let base = "http://\(ip):\(p)/api/collections/"
        var secret = token
        if secret.isEmpty {
            guard !email.isEmpty && !password.isEmpty else { throw Problem("Enter your Beszel credentials.") }
            let response = try await Transport.shared.send(base+"users/auth-with-password", method:"POST",
                                                           body:["identity":email,"password":password])
            secret = text(response["token"])
        }
        guard (8...4096).contains(secret.utf8.count), secret.utf8.allSatisfy({ (33...126).contains($0) })
            else { throw Problem("A valid Beszel token is required.") }
        let result = try await Transport.shared.send(base+"systems/records",auth:secret,
            query:["filter":"name=" + filterName,"fields":"id,name","perPage":"2"])
        guard let systems = result["items"] as? [Row], systems.count == 1,
              text(systems[0]["name"]) == name, let id = systems[0]["id"] as? String,
              id.range(of: #"^[a-zA-Z0-9_-]{1,64}$"#, options:.regularExpression) != nil
            else { throw Problem("Give this Beszel user access to exactly one system with the entered name.") }
        return Hub(ip: ip, port: p, token: secret, system: id, name: name)
    }
    func history() async throws -> [Reading] {
        try await records("system_stats").compactMap { date, payload in
            guard let stats = payload as? Row else { return nil }
            return Reading(date: date, values: stats)
        }
    }

    func containerHistory() async throws -> [ContainerReading] {
        try await records("container_stats").compactMap { date, payload in
            ContainerReading(date: date, payload: payload)
        }
    }

    private func records(_ collection: String) async throws -> [(Date, Any)] {
        let data = try await Transport.shared.send(url+"collections/\(collection)/records",auth:token,
            query:["filter":"system=\"\(system)\" && type=\"1m\"","perPage":"61","sort":"-created","fields":"created,stats","skipTotal":"true"])
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        let now = Date()
        guard let items = data["items"] as? [Row] else { throw Problem("Unexpected history response.") }
        var seen = Set<Date>()
        return items.reversed().compactMap { item -> (Date, Any)? in
            let iso = text(item["created"]).replacingOccurrences(of:" ",with:"T")
            let epoch = number(item["created"]).map { Date(timeIntervalSince1970: $0 > 10_000_000_000 ? $0 / 1000 : $0) }
            guard let date = epoch ?? format.date(from:iso) ?? plain.date(from:iso),
                  (-3660...60).contains(date.timeIntervalSince(now)),
                  let stats = item["stats"], seen.insert(date).inserted else { return nil }
            return (date, stats)
        }
    }
    func listen(_ receive: @escaping @MainActor (Reading) -> Void) async throws {
        guard let endpoint = URL(string:url+"realtime") else { throw Problem("Invalid Hub endpoint.") }
        let bytes = try await Transport.shared.stream(endpoint)
        defer { bytes.task.cancel() }
        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard line.hasPrefix("data:") else { continue }
            if line.utf8.count > 2_000_000 { throw Problem("Oversized Beszel reading.") }
            let event = try parseRow(Data(line.dropFirst(5).utf8))
            if let client = event["clientId"] as? String {
                let options = try jsonString(["query":["system":system]])
                var safe = CharacterSet.alphanumerics
                safe.insert(charactersIn:"-._~")
                guard let encoded = options.addingPercentEncoding(withAllowedCharacters:safe) else { continue }
                _ = try await Transport.shared.send(endpoint.absoluteString,auth:token,method:"POST",
                    body:["clientId":client,"subscriptions":["rt_metrics?options="+encoded]])
            } else if let stats = event["stats"] as? Row, !stats.isEmpty {
                let date = Date()
                let containers = ContainerReading(date: date, payload: event["container"])
                await receive(Reading(date: date, values: stats, containers: containers))
            }
        }
    }
}
