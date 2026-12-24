import Foundation

/// Generic sample account for previews and README screenshots (`VastMonitor --demo`).
/// Nothing here comes from a real account, machine or host.
enum DemoData {
    static var enabled: Bool {
        CommandLine.arguments.contains("--demo") || ProcessInfo.processInfo.environment["VAST_DEMO"] == "1"
    }
    static let hostName = "sample-host"

    static func snapshot(now: Date = Date()) -> Snapshot {
        let day = Int(now.timeIntervalSince1970 / 86400)
        var s = Snapshot()
        s.account = "100001"
        s.date = now
        s.span = 30
        s.balance = 128.45
        s.machinesDate = now
        s.machines = [
            machine(id: 100001, name: "sample-host", gpu: "RTX 4090", count: 2, rented: 2, rate: 0.39, bid: 0.27,
                    temp: 68, reliability: 0.994, location: "Frankfurt, DE", cpu: "AMD EPYC 7443 24-Core Processor",
                    cores: 24, threads: 48, cuda: 12.4, flops: 330.6, vram: 24564, vramBW: 1008, memory: 131072,
                    diskName: "Samsung SSD 980 PRO 2TB", diskTotal: 1907.7, diskSpeed: 1280, pciGen: 4, lanes: 16,
                    pciBW: 31.5, vms: true, ports: 64, ip: "203.0.113.10", mobo: "Sample X12 Mainboard",
                    disk: 980, up: 920, down: 940, endDate: now.addingTimeInterval(18 * 86400), avgHour: 0.78, avgDay: 18.72),
            machine(id: 100002, name: "sample-rig-2", gpu: "RTX 3090", count: 4, rented: 2, rate: 0.13, bid: 0.09,
                    temp: 71, reliability: 0.991, location: "Amsterdam, NL", cpu: "AMD Ryzen 9 5950X 16-Core Processor",
                    cores: 16, threads: 32, cuda: 12.8, flops: 142.6, vram: 24576, vramBW: 936, memory: 65536,
                    diskName: "Crucial MX500 2TB", diskTotal: 1907.7, diskSpeed: 540, pciGen: 4, lanes: 8,
                    pciBW: 12.8, vms: false, ports: 101, ip: "198.51.100.24", mobo: "Sample B550 Mainboard",
                    disk: 640, up: 480, down: 500, endDate: now.addingTimeInterval(9 * 86400), avgHour: 0.21, avgDay: 5.9),
        ]
        var days = [Int: Income]()
        for d in (day - 29)...day {
            let base = 13.2 + 2.4 * sin(Double(d) * 1.3) + 1.8 * sin(Double(d) * 0.37)
            let gpu = max(0, (base * 100).rounded() / 100)
            days[d] = Income(gpu: gpu, storage: (gpu * 0.095 * 100).rounded() / 100,
                             upload: (gpu * 0.031 * 100).rounded() / 100, download: (gpu * 0.022 * 100).rounded() / 100)
        }
        s.days = days
        let total = days.values.reduce(Income(), +)
        s.summary = total
        s.hosts = [s.machines[0].id: total,
                   s.machines[1].id: Income(gpu: total.gpu * 0.45, storage: total.storage * 0.45,
                                            upload: total.upload * 0.45, download: total.download * 0.45)]
        s.nextPayout = PendingPayout(date: now.addingTimeInterval(2 * 86400), method: "Wise", amount: 96.80)
        s.payouts = [
            PayoutRecord(id: "INV-2041", date: now.addingTimeInterval(-12 * 86400), paid: now.addingTimeInterval(-11 * 86400), method: "Wise", amount: 96.80),
            PayoutRecord(id: "INV-1988", date: now.addingTimeInterval(-26 * 86400), paid: now.addingTimeInterval(-25 * 86400), method: "Wise", amount: 101.15),
            PayoutRecord(id: "INV-1934", date: now.addingTimeInterval(-40 * 86400), paid: now.addingTimeInterval(-39 * 86400), method: "Wise", amount: 88.40),
        ]
        s.payoutsLoaded = true
        s.payoutsCheckedAt = now
        return s
    }

    private static func machine(id: Int, name: String, gpu: String, count: Int, rented: Int, rate: Double, bid: Double,
                                temp: Double, reliability: Double, location: String, cpu: String, cores: Int, threads: Int,
                                cuda: Double, flops: Double, vram: Double, vramBW: Double, memory: Double, diskName: String,
                                diskTotal: Double, diskSpeed: Double, pciGen: Double, lanes: Int, pciBW: Double, vms: Bool,
                                ports: Int, ip: String, mobo: String, disk: Double, up: Double, down: Double,
                                endDate: Date, avgHour: Double, avgDay: Double) -> Machine {
        let end = endDate.timeIntervalSince1970
        let row: Row = [
            "id": id, "hostname": name, "gpu_name": gpu, "num_gpus": count, "num_gpus_rented": rented,
            "online": true, "reliability2": reliability, "gpu_max_cur_temp": temp, "num_reports": 0,
            "verification": "verified", "driver_version": "580.65.06", "disk_space": disk, "geolocation": location,
            "inet_up": up, "inet_down": down, "cpu_name": cpu, "cpu_cores_effective": cores, "cpu_cores": threads,
            "cuda_max_good": cuda, "total_flops": flops, "gpu_ram": vram, "gpu_mem_bw": vramBW, "cpu_ram": memory,
            "disk_name": diskName, "disk_total": diskTotal, "disk_bw": diskSpeed, "pci_gen": pciGen, "gpu_lanes": lanes,
            "pcie_bw": pciBW, "vms_enabled": vms, "direct_port_count": ports, "public_ipaddr": ip, "mobo_name": mobo,
            "is_listed": true, "listed_gpu_cost": rate, "min_bid_price": bid, "listed_min_gpu_count": 1, "listed_vol_size": 0,
            "listed_end_date": end, "client_end_date": end, "avg_earn_hour": avgHour, "avg_earn_day": avgDay, "listed_duration": 30,
        ]
        return try! Machine(row)
    }

    static func reading(at date: Date, phase: Double, hostID: String = "demo-1") -> Reading? {
        if hostID == "demo-3" { return nil }
        if hostID == "demo-2" {
            let specs: [(Double, Double, Double)] = [(97, 88, 342), (91, 84, 318), (88, 80, 301), (62, 71, 205)]
            var cards = Row()
            for (index, card) in specs.enumerated() {
                cards[String(index)] = ["n": "RTX 3090", "u": card.0, "mu": 9216.0, "mt": 24576.0, "p": card.2,
                                        "temp": card.1, "hotspot_temp": card.1 + 10, "memory_temp": card.1 + 6]
            }
            let values: Row = [
                "cpu": 71.0, "mp": 64.2, "dp": 58.0, "d": 1000.0, "du": 580.0,
                "mem": [68_719_476_736.0, 44_118_000_000.0], "mc": 12_000_000_000.0,
                "b": [420_000.0, 3_600_000.0], "dio": [1_100_000.0, 480_000.0], "la": [2.41, 2.15, 1.98],
                "g": cards,
            ]
            return Reading(date: date, values: values)
        }
        let cpu = 26.0 + 5.0 * sin(phase)
        let g0 = min(100, 92.0 + 6.0 * sin(phase * 1.3))
        let g1 = min(100, 84.0 + 9.0 * sin(phase * 0.9 + 1.0))
        let t0 = 66.0 + 3.0 * sin(phase)
        let t1 = 62.0 + 2.0 * sin(phase * 0.7)
        let values: Row = [
            "cpu": cpu, "mp": 38.4, "dp": 41.0, "d": 500.0, "du": 205.0,
            "mem": [68_719_476_736.0, 26_429_480_550.0],
            "mc": 18_253_611_008.0,
            "swap": [8_589_934_592.0, 429_496_730.0],
            "b": [180_000.0, 2_400_000.0],
            "dio": [820_000.0 + 300_000.0 * sin(phase * 1.7), 310_000.0 + 120_000.0 * cos(phase)],
            "la": [0.62, 0.55, 0.48],
            "g": ["0": ["n": "RTX 4090", "u": g0, "mu": 14336.0, "mt": 24576.0, "p": 310.0, "temp": t0, "hotspot_temp": t0 + 12, "memory_temp": t0 + 8],
                  "1": ["n": "RTX 4090", "u": g1, "mu": 10240.0, "mt": 24576.0, "p": 295.0, "temp": t1, "hotspot_temp": t1 + 11, "memory_temp": t1 + 9]],
            "t": ["CPU package": 55.0 + 3.0 * sin(phase), "CPU": 44.0, "Motherboard": 36.0, "NVMe": 42.0],
            "f": ["CPU fan": 1_150.0 + 80.0 * sin(phase), "Chassis fan 1": 900.0, "Chassis fan 2": 880.0],
        ]
        let payload: [Row] = [
            ["n": "jupyter", "c": 12.4, "m": 1_600.0, "b": [40_000.0, 900_000.0],
             "i": "jupyter/tensorflow-notebook:latest", "s": "Up 3 hours", "h": "healthy"],
            ["n": "nginx", "c": 0.6, "m": 64.0, "b": [12_000.0, 250_000.0],
             "i": "nginx:alpine", "s": "Up 41 minutes"],
        ]
        return Reading(date: date, values: values, containers: ContainerReading(date: date, payload: payload))
    }

    static func reading(at date: Date, phase: Double) -> Reading {
        reading(at: date, phase: phase, hostID: "demo-1")!
    }

    static func demoHostName(_ hostID: String) -> String {
        switch hostID {
        case "demo-2": return "sample-rig-2"
        case "demo-3": return "sample-edge"
        default: return hostName
        }
    }

    static func demoHostAddress(_ hostID: String) -> String {
        switch hostID {
        case "demo-2": return "192.168.1.11:9455"
        case "demo-3": return "192.168.1.12:9455"
        default: return "192.168.1.10:9455"
        }
    }

    /// Sample multi-host rows for previews: the selected sample host plus peers.
    static func hostRows(selected: Reading?, selectedID: String = "demo-1", now: Date = Date()) -> [HostRow] {
        let r1 = selectedID == "demo-1" ? selected : reading(at: now.addingTimeInterval(-2), phase: 0.5, hostID: "demo-1")
        let r2 = selectedID == "demo-2" ? selected : reading(at: now.addingTimeInterval(-4), phase: 0.5, hostID: "demo-2")
        return [
            HostRow(id: "demo-1", name: hostName, address: "192.168.1.10:9455", selected: selectedID == "demo-1", reading: r1, error: ""),
            HostRow(id: "demo-2", name: "sample-rig-2", address: "192.168.1.11:9455", selected: selectedID == "demo-2", reading: r2, error: ""),
            HostRow(id: "demo-3", name: "sample-edge", address: "192.168.1.12:9455", selected: selectedID == "demo-3", reading: nil, error: "The agent did not respond."),
        ]
    }

    static func powerState(for hostID: String = "demo-1") -> PowerState {
        if hostID == "demo-2" {
            return PowerState(control: true, reason: "", gpus: [
                PowerGPU(index: 0, name: "RTX 3090", limit: 342, defaultLimit: 350, min: 100, max: 350, draw: 342),
                PowerGPU(index: 1, name: "RTX 3090", limit: 320, defaultLimit: 350, min: 100, max: 350, draw: 318),
                PowerGPU(index: 2, name: "RTX 3090", limit: 300, defaultLimit: 350, min: 100, max: 350, draw: 301),
                PowerGPU(index: 3, name: "RTX 3090", limit: 250, defaultLimit: 350, min: 100, max: 350, draw: 205),
            ])
        }
        return PowerState(control: true, reason: "", gpus: [
            PowerGPU(index: 0, name: "RTX 4090", limit: 310, defaultLimit: 450, min: 150, max: 450, draw: 310),
            PowerGPU(index: 1, name: "RTX 4090", limit: 285, defaultLimit: 450, min: 150, max: 450, draw: 295),
        ])
    }
    static var powerState: PowerState { powerState(for: "demo-1") }

    static func fansState(for hostID: String = "demo-1") -> FansState {
        if hostID == "demo-2" {
            return FansState(control: true, reason: "", fans: [
                FanControl(id: "gpu0/fan0", title: "GPU 0 · Fan 1", detail: "RTX 3090", percent: 82, min: 30, max: 100, rpm: 2350, mode: "auto"),
                FanControl(id: "gpu1/fan0", title: "GPU 1 · Fan 1", detail: "RTX 3090", percent: 76, min: 30, max: 100, rpm: 2120, mode: "auto"),
                FanControl(id: "gpu2/fan0", title: "GPU 2 · Fan 1", detail: "RTX 3090", percent: 72, min: 30, max: 100, rpm: 1980, mode: "auto"),
                FanControl(id: "gpu3/fan0", title: "GPU 3 · Fan 1", detail: "RTX 3090", percent: 55, min: 30, max: 100, rpm: 1480, mode: "auto"),
            ])
        }
        return FansState(control: true, reason: "", fans: [
            FanControl(id: "gpu0/fan0", title: "GPU 0 · Fan 1", detail: "RTX 4090", percent: 58, min: 30, max: 100, rpm: 1450, mode: "auto"),
            FanControl(id: "gpu0/fan1", title: "GPU 0 · Fan 2", detail: "RTX 4090", percent: 58, min: 30, max: 100, rpm: 1430, mode: "auto"),
            FanControl(id: "gpu1/fan0", title: "GPU 1 · Fan 1", detail: "RTX 4090", percent: 54, min: 30, max: 100, rpm: 1180, mode: "auto"),
        ])
    }
    static var fansState: FansState { fansState(for: "demo-1") }

    static func history(now: Date = Date(), count: Int = 30, hostID: String = "demo-1") -> [Reading] {
        (0..<count).compactMap { i in
            let date = now.addingTimeInterval(Double(i - count + 1) * 60)
            return reading(at: date, phase: Double(i) * 0.35, hostID: hostID)
        }
    }
}
