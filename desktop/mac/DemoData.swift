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

    static func reading(at date: Date, phase: Double) -> Reading {
        let cpu = 26.0 + 5.0 * sin(phase)
        let g0 = min(100, 92.0 + 6.0 * sin(phase * 1.3))
        let g1 = min(100, 84.0 + 9.0 * sin(phase * 0.9 + 1.0))
        let t0 = 66.0 + 3.0 * sin(phase)
        let t1 = 62.0 + 2.0 * sin(phase * 0.7)
        let values: Row = [
            "cpu": cpu, "mp": 38.4, "dp": 41.0, "d": 500.0, "du": 205.0,
            "mem": [68_719_476_736.0, 26_429_480_550.0],
            "b": [180_000.0, 2_400_000.0],
            "la": [0.62, 0.55, 0.48],
            "g": ["0": ["n": "RTX 4090", "u": g0, "mu": 14336.0, "mt": 24576.0, "p": 310.0, "temp": t0],
                  "1": ["n": "RTX 4090", "u": g1, "mu": 10240.0, "mt": 24576.0, "p": 295.0, "temp": t1]],
            "t": ["CPU": 44.0],
        ]
        let payload: [Row] = [
            ["n": "jupyter", "c": 12.4, "m": 1_638_400.0, "b": [40_000.0, 900_000.0]],
            ["n": "nginx", "c": 0.6, "m": 65_536.0, "b": [12_000.0, 250_000.0]],
        ]
        return Reading(date: date, values: values, containers: ContainerReading(date: date, payload: payload))
    }

    static var powerState: PowerState {
        PowerState(control: true, reason: "", gpus: [
            PowerGPU(index: 0, name: "RTX 4090", limit: 310, defaultLimit: 450, min: 150, max: 450, draw: 310),
            PowerGPU(index: 1, name: "RTX 4090", limit: 285, defaultLimit: 450, min: 150, max: 450, draw: 295),
        ])
    }

    /// What the agent detects automatically for the sample fans ("Automatic" restores these).
    static func fanAutoRole(_ id: String) -> (role: String?, title: String) {
        switch id {
        case "hwmon6/pwm1": return ("cpu", "CPU fan")
        case "hwmon6/pwm2": return ("chassis1", "Chassis fan 1")
        case "hwmon6/pwm3": return ("chassis2", "Chassis fan 2")
        case "hwmon3/fan1": return ("chipset", "Chipset fan")
        default: return (nil, "Fan")
        }
    }

    static var fansState: FansState {
        FansState(control: true, reason: "", fans: [
            FanControl(id: "gpu0/fan0", kind: "gpu", title: "GPU 0 · Fan 1", detail: "RTX 4090", percent: 58, min: 30, max: 100, rpm: 1450, mode: "auto"),
            FanControl(id: "gpu0/fan1", kind: "gpu", title: "GPU 0 · Fan 2", detail: "RTX 4090", percent: 58, min: 30, max: 100, rpm: 1430, mode: "auto"),
            FanControl(id: "gpu1/fan0", kind: "gpu", title: "GPU 1 · Fan 1", detail: "RTX 4090", percent: 54, min: 30, max: 100, rpm: 1180, mode: "auto"),
            FanControl(id: "hwmon6/pwm1", kind: "pwm", title: "CPU fan", detail: "Nuvoton NCT6798 · PWM 1", percent: 55, min: 0, max: 100, rpm: 1120, mode: "auto", role: "cpu", roleAuto: "cpu"),
            FanControl(id: "hwmon6/pwm2", kind: "pwm", title: "Chassis fan 1", detail: "Nuvoton NCT6798 · PWM 2", percent: 50, min: 0, max: 100, rpm: 980, mode: "auto", role: "chassis1", roleAuto: "chassis1"),
            FanControl(id: "hwmon6/pwm3", kind: "pwm", title: "Chassis fan 2", detail: "Nuvoton NCT6798 · PWM 3", percent: 55, min: 0, max: 100, rpm: 1040, mode: "auto", role: "chassis2", roleAuto: "chassis2"),
            FanControl(id: "hwmon3/fan1", kind: "rpm", title: "Chipset fan", detail: "ASUS EC · Fan 1", percent: nil, min: 0, max: 100, rpm: 2210, mode: "read", role: "chipset", roleAuto: "chipset"),
        ], exclusiveFanRoles: true)
    }

    static func history(now: Date = Date(), count: Int = 30) -> [Reading] {
        (0..<count).map { i in
            let date = now.addingTimeInterval(Double(i - count + 1) * 60)
            return reading(at: date, phase: Double(i) * 0.35)
        }
    }
}
