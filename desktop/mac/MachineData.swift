import Foundation

private extension Dictionary where Key == String, Value == Any {
    func first(_ keys: String...) -> Any? {
        for key in keys {
            if let value = self[key], !(value is NSNull) { return value }
        }
        return nil
    }
}

private func flag(_ value: Any?) -> Bool? {
    switch text(value).lowercased() {
    case "1", "true", "online", "connected", "active", "listed": return true
    case "0", "false", "offline", "disconnected", "inactive", "unlisted": return false
    default: return nil
    }
}

private func machineDate(_ value: Any?) -> Date? {
    if let epoch = number(value), epoch > 0 {
        return Date(timeIntervalSince1970: epoch > 100_000_000_000 ? epoch / 1000 : epoch)
    }
    let iso = ISO8601DateFormatter()
    if let date = iso.date(from: text(value)) { return date }
    iso.formatOptions.insert(.withFractionalSeconds)
    return iso.date(from: text(value))
}

struct MachineHardware {
    let cpu, diskModel, motherboard, ip, hostType: String
    let vm: Bool?
    let ports, cores, threads, lanes: Int?
    let cuda, flops, vramPerGPU, vramBandwidth, memory, diskSpeed, diskTotal, pciGen, pciBandwidth: Double?

    init(_ row: Row) {
        cpu = text(row["cpu_name"])
        diskModel = text(row["disk_name"])
        motherboard = text(row["mobo_name"])
        ip = text(row["public_ipaddr"])
        hostType = text(row["hosting_type"])
        vm = flag(row.first("vms_enabled", "vm_enabled"))
        ports = integer(row["direct_port_count"])
        cores = integer(row.first("cpu_cores_effective", "cpu_cores_physical"))
        threads = integer(row["cpu_cores"])
        lanes = integer(row["gpu_lanes"])
        cuda = number(row["cuda_max_good"])
        flops = number(row["total_flops"])
        vramPerGPU = number(row["gpu_ram"]).map { $0 / 1000 }
        vramBandwidth = number(row["gpu_mem_bw"])
        memory = number(row["cpu_ram"]).map { $0 / 1000 }
        diskSpeed = number(row["disk_bw"])
        diskTotal = number(row.first("disk_total", "disk_total_space", "disk_space_total"))
        pciGen = number(row["pci_gen"])
        pciBandwidth = number(row["pcie_bw"])
    }
}

struct ListingTerms: Equatable {
    let listed: Bool?
    let price, bid, uploadPerTB, downloadPerTB, storage, discount, volumePrice: Double?
    let minGPUs, volumeSize, duration: Int?
    let expiration: Date?

    init(_ row: Row) {
        price = number(row["listed_gpu_cost"])
        bid = number(row["min_bid_price"])
        listed = flag(row.first("is_listed", "listed")) ?? price.map { $0 > 0 }
        uploadPerTB = number(row["listed_inet_up_cost"]).map { $0 * 1024 }
        downloadPerTB = number(row["listed_inet_down_cost"]).map { $0 * 1024 }
        storage = number(row.first("listed_storage_cost", "listed_disk_cost", "storage_cost"))
        discount = number(row["credit_discount_max"])
        minGPUs = integer(row.first("listed_min_gpu_count", "min_chunk"))
        volumeSize = integer(row.first("listed_vol_size", "listed_volume_size", "vol_size", "avail_vol_size"))
        volumePrice = number(row.first("listed_vol_price", "listed_volume_cost", "vol_price"))
        duration = integer(row.first("listed_duration", "ask_duration")).flatMap { $0 > 0 ? $0 : nil }
        expiration = machineDate(row.first("listed_end_date", "ask_end_date", "end_date"))
    }
}

struct Machine: Identifiable {
    let id: String
    let name: String
    let gpu: String
    let count, rented: Int?
    let online: Bool?
    let reliability, temperature: Double?
    let hardware: MachineHardware
    let listing: ListingTerms
    let occupancy: String
    let clientEnd: Date?
    let hourlyAverage, dailyAverage: Double?
    var price: Double? { listing.price }
    var bid: Double? { listing.bid }
    var displayGPU: String {
        let model = gpu.isEmpty ? "GPU model unavailable" : gpu.replacingOccurrences(of: "_", with: " ")
        return count.map { "\($0) × " + model } ?? model
    }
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
        let mid = try idString(r.first("id", "machine_id"))
        id = mid
        let host = text(r.first("hostname","name","label"))
        name = host.isEmpty ? "Machine \(mid)" : host
        gpu = text(r["gpu_name"])
        let n: Int? = integer(r["num_gpus"]).flatMap { (1...1024).contains($0) ? $0 : nil }
        count = n
        var used = integer(r.first("num_gpus_rented","rented_gpus","gpu_rented_count"))
        if let n = n, used == nil {
            let code = text(r["gpu_occupancy"]).uppercased().filter { !$0.isWhitespace && !",|".contains($0) }
            if code.count == n && code.allSatisfy({ "DIR_.-".contains($0) }) {
                used = code.filter { "DIR".contains($0) }.count
            } else if code.hasSuffix("/\(n)") {
                used = Int(code.prefix(while: { $0.isNumber }))
            } else if let free = integer(r["num_gpus_available"]), (0...n).contains(free) { used = n-free }
        }
        rented = used.flatMap { (0...(n ?? 0)).contains($0) && n != nil ? $0 : nil }
        online = flag(r.first("online","is_online","connected","status")) ?? flag(r["offline"]).map { !$0 }
        reliability = number(r.first("reliability2","reliability")).map { (0...1).contains($0) ? $0*100 : $0 }
        let raw = r.first("gpu_max_cur_temp", "gpu_temp", "gpu_temps", "gpu_temperature", "gpu_temp_max")
        let values = (raw as? [Any])?.compactMap { number($0) } ??
            text(raw).split(whereSeparator: { $0.isWhitespace || $0 == "," }).compactMap { Double($0) }
        temperature = values.filter { $0 > 0 && $0 < 160 }.max()
        hardware = MachineHardware(r)
        listing = ListingTerms(r)
        occupancy = text(r["gpu_occupancy"])
        clientEnd = machineDate(r.first("client_end_date", "contract_end_date", "max_client_end_date"))
        hourlyAverage = number(r.first("avg_earn_hour", "avg_earnings_hour", "earn_hour"))
        dailyAverage = number(r.first("avg_earn_day", "avg_earnings_day", "earn_day"))
        reports = integer(r["num_reports"]) ?? 0
        verification = text(r["verification"])
        location = text(r["geolocation"])
        driver = text(r["driver_version"])
        disk = number(r["disk_space"])
        upload = number(r["inet_up"])
        download = number(r["inet_down"])
    }
}

struct MachineContract: Identifiable {
    let id, type, state: String
    let gpus: Int?
    let end: Date?
    let gpuPrice, diskSize, hourlyEarnings, dailyEarnings: Double?

    init(_ row: Row) throws {
        id = try idString(row["contract_id"])
        let rental = text(row["rental_type"])
        type = rental == "ondemand" ? "On-demand" : rental.replacingOccurrences(of: "_", with: " ").capitalized
        state = text(row["state"]).replacingOccurrences(of: "_", with: " ").capitalized
        gpus = integer(row["num_gpus"])
        end = machineDate(row["end_date"])
        gpuPrice = number(row["gpu_price_dph"])
        diskSize = number(row["disk_size_gb"])
        hourlyEarnings = number(row["earn_hour"])
        dailyEarnings = number(row["earn_day"])
    }
}

struct MachineContracts {
    let contracts: [MachineContract]
    let partial: Bool

    init(_ row: Row) throws {
        guard let items = row["contracts"] as? [Row] else { throw Problem("Contract list unavailable.") }
        contracts = try items.map(MachineContract.init)
        partial = flag(row["truncated"]) == true || flag(row["billing_degraded"]) == true ||
            flag(row["aggregation_degraded"]) == true || (integer(row["omitted_count"]) ?? 0) > 0
    }
}

struct MachineMaintenance {
    let start, end: Date?
    let duration: Double?
    let reason, reportedStatus: String
    var status: String {
        if !reportedStatus.isEmpty { return reportedStatus.capitalized }
        if let end, end <= Date() { return "Ended" }
        if let start { return start > Date() ? "Scheduled" : (end == nil ? "—" : "In progress") }
        return "—"
    }

    init(_ row: Row) {
        let begins = machineDate(row["start_time"])
        let hours = number(row["duration_hours"])
        start = begins
        duration = hours
        end = machineDate(row["end_time"]) ?? begins.flatMap { date in
            hours.map { date.addingTimeInterval($0 * 3600) }
        }
        reason = text(row["maintenance_category"]).capitalized
        reportedStatus = text(row["status"])
    }
}

struct MachineReport {
    let date: Date?
    let reason, details: String

    init(_ row: Row) {
        date = machineDate(row["created_at"])
        reason = text(row["problem"])
        details = text(row["message"])
    }
}

extension Vast {
    func contracts(for machine: String) async throws -> MachineContracts {
        let id = try idString(machine)
        let response = try await get("machines/\(id)/contracts")
        return try MachineContracts(response)
    }

    func maintenances(for machine: String) async throws -> [MachineMaintenance] {
        let id = try idString(machine)
        let rows = try await Transport.shared.list(
            "https://console.vast.ai/api/v0/machines/maintenances/", auth: "Bearer " + key,
            query: ["owner": "me", "machine_ids": "[\(id)]"]
        )
        return rows.map(MachineMaintenance.init)
            .sorted { ($0.start ?? .distantPast) > ($1.start ?? .distantPast) }
    }

    func reports(for machine: String) async throws -> [MachineReport] {
        let id = try idString(machine)
        let rows = try await Transport.shared.list(
            "https://console.vast.ai/api/v0/machines/\(id)/reports/", auth: "Bearer " + key
        )
        return rows.map(MachineReport.init)
            .sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }
}

enum MachineListingFilter: String, CaseIterable, Identifiable {
    case all = "All", listed = "Listed", unlisted = "Unlisted"
    var id: Self { self }
    func includes(_ value: Bool?) -> Bool {
        switch self {
        case .all: return true
        case .listed: return value == true
        case .unlisted: return value == false
        }
    }
}

enum MachineSort: String, CaseIterable, Identifiable {
    case name = "Name", price = "Lowest price", reliability = "Highest reliability", earnings = "Highest earnings"
    var id: Self { self }
    func precedes(_ lhs: Machine, _ rhs: Machine, income: [String: Income]) -> Bool {
        switch self {
        case .name: break
        case .price:
            if lhs.price != rhs.price { return (lhs.price ?? .infinity) < (rhs.price ?? .infinity) }
        case .reliability:
            if lhs.reliability != rhs.reliability { return (lhs.reliability ?? -.infinity) > (rhs.reliability ?? -.infinity) }
        case .earnings:
            if income[lhs.id]?.total != income[rhs.id]?.total {
                return (income[lhs.id]?.total ?? -.infinity) > (income[rhs.id]?.total ?? -.infinity)
            }
        }
        let order = lhs.name.localizedStandardCompare(rhs.name)
        return order == .orderedSame ? lhs.id.localizedStandardCompare(rhs.id) == .orderedAscending : order == .orderedAscending
    }
}
