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
    let image, status, health: String?

    init?(_ row: Row) {
        name = text(row["n"])
        guard !name.isEmpty else { return nil }
        cpu = number(row["c"])
        memory = number(row["m"]).map { $0 / 1024 }
        // The direct agent uses an explicit null while counters have no prior sample.
        sent = row["b"] is NSNull ? nil : bytesPerSecond(row, index: 0, legacy: "ns") ?? 0
        received = row["b"] is NSNull ? nil : bytesPerSecond(row, index: 1, legacy: "nr") ?? 0
        image = text(row["i"]).isEmpty ? nil : text(row["i"])
        status = text(row["s"]).isEmpty ? nil : text(row["s"])
        health = text(row["h"]).isEmpty ? nil : text(row["h"])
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
    var cacheUsed: Double? { number(values["mc"]).map { $0 / gibibyte } }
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
