import Darwin
import Foundation

enum MonitorWidget: String, CaseIterable {
    case overview, fleet, earnings, vitals

    var kind: String { "local.vastmonitor.widget." + rawValue }
    var url: URL { URL(string: "vastmonitor://widget/" + rawValue)! }
    var name: String {
        switch self {
        case .overview: return "Overview"
        case .fleet: return "GPU fleet"
        case .earnings: return "Earnings"
        case .vitals: return "Host vitals"
        }
    }
    var symbol: String {
        switch self {
        case .overview: return "square.grid.2x2"
        case .fleet: return "server.rack"
        case .earnings: return "chart.bar.xaxis"
        case .vitals: return "waveform.path.ecg"
        }
    }
    var description: String {
        switch self {
        case .overview: return "Today’s earnings, balance, rented GPUs, next payout, and host vitals."
        case .fleet: return "Rented GPUs and machine status."
        case .earnings: return "Today’s earnings and the last seven UTC days."
        case .vitals: return "System vitals only for the selected host: CPU, memory, GPU, temperature, power, disk and network."
        }
    }

    var cacheURL: URL? {
        guard let home = getpwuid(getuid())?.pointee.pw_dir else { return nil }
        return URL(fileURLWithPath: String(cString: home), isDirectory: true)
            .appendingPathComponent("Library/Application Support/Vast Monitor Widgets", isDirectory: true)
            .appendingPathComponent(rawValue + ".json")
    }
}

struct WidgetGPU: Codable, Equatable, Identifiable {
    var id: String
    var u: Double?
    var temp: Double?
    var p: Double?
    var mu: Double?
    var mt: Double?
}

struct WidgetData: Codable, Equatable {
    var updated: Date
    var totalGPUs, rentedGPUs, machines, offline: Int?
    var currency: String?
    var today, week: Double?
    var days: [Double?]?
    var temperature, gpu, cpu, ram: Double?
    var balanceUSD, pendingPayout, balanceInCurrency: Double?
    var payoutMethod: String?
    var payoutChecked: Bool?
    var gpuModel: String?
    var listingRate, reliability: Double?
    // Host vitals widget (vitals only, no earnings)
    var host: String?
    var disk, power, network: Double?
    var gpus: [WidgetGPU]?

    var displayedBalance: Double? {
        balanceInCurrency ?? (currency == "INR" ? nil : balanceUSD)
    }

    static func read(_ widget: MonitorWidget) -> WidgetData? {
        guard let url = widget.cacheURL, let data = try? Data(contentsOf: url),
              data.count < 8192 else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    static func example(_ widget: MonitorWidget) -> Self {
        switch widget {
        case .overview:
            return Self(updated: Date(), totalGPUs: 2, rentedGPUs: 2, machines: 1, offline: 0,
                        currency: "USD", today: 5.42, temperature: 74, balanceUSD: 38.40, pendingPayout: 36.50,
                        payoutMethod: "Wise", payoutChecked: true, gpuModel: "2 × RTX 4090",
                        listingRate: 0.13, reliability: 99.06)
        case .fleet: return Self(updated: Date(), totalGPUs: 8, rentedGPUs: 6, machines: 3, offline: 0)
        case .earnings:
            return Self(updated: Date(), currency: "USD", today: 5.42, week: 42.83,
                        days: [4.5, 7.0, 3.8, 7.11, 8.25, 6.75, 5.42])
        case .vitals:
            return Self(updated: Date(), temperature: 72, gpu: 64, cpu: 31, ram: 42, host: "sample-host",
                        disk: 48, power: 275, network: 1_600_000,
                        gpus: [WidgetGPU(id: "0", u: 99, temp: 84, p: 271, mu: 23100, mt: 24576),
                               WidgetGPU(id: "1", u: 64, temp: 72, p: 180, mu: 12300, mt: 24576)])
        }
    }
}
