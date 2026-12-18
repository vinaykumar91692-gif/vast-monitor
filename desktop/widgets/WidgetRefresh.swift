import Foundation

/// Fetches fresh widget data straight from Vast.ai and the selected host, so widgets keep
/// updating while the Vast Monitor app is closed. The app leaves the credentials it needs
/// in `account.json` next to the widget files (readable through the widget's sandbox
/// exception). Anything that fails here falls back to the last data the app wrote.

struct WidgetSourceFile: Codable {
    struct Host: Codable {
        var source: String
        var ip: String
        var port: String
        var name: String
        var email: String
        var secret: String
        var fingerprint: String
    }
    var vastKey: String?
    var currency: String?
    var rate: Double?
    var host: Host?
}

struct WidgetRefreshed {
    var account: WidgetData?
    var vitals: WidgetData?
}

enum WidgetRefresh {
    static var sourceURL: URL? {
        MonitorWidget.overview.cacheURL?.deletingLastPathComponent().appendingPathComponent("account.json")
    }

    static func source() -> WidgetSourceFile? {
        guard let url = sourceURL, let data = try? Data(contentsOf: url), data.count < 16_384 else { return nil }
        return try? JSONDecoder().decode(WidgetSourceFile.self, from: data)
    }

    static func fetch(_ widget: MonitorWidget) async -> WidgetRefreshed {
        let src = source()
        var out = WidgetRefreshed()
        switch widget {
        case .vitals:
            out.vitals = await vitals(src)
        case .overview:
            out.account = await account(src, .overview)
            out.vitals = await vitals(src)
        case .fleet, .earnings:
            out.account = await account(src, widget)
        }
        return out
    }

    // MARK: - Vast.ai account (Overview, Earnings, GPU fleet)

    private static func account(_ src: WidgetSourceFile?, _ widget: MonitorWidget) async -> WidgetData? {
        guard let src, let key = src.vastKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else { return nil }
        do {
            let snapshot = try await Vast(key: key).snapshot(span: 7)
            let currency = src.currency == "INR" ? "INR" : "USD"
            let rate = src.rate ?? 0
            let factor = currency == "INR" ? (rate > 0 ? rate : 1) : 1
            let machines = snapshot.machines
            let machinesAvailable = snapshot.machinesDate != nil
            let total = machinesAvailable && machines.allSatisfy { $0.count != nil }
                ? machines.compactMap(\.count).reduce(0, +) : nil
            let rented = machinesAvailable && machines.allSatisfy { $0.rented != nil }
                ? machines.compactMap(\.rented).reduce(0, +) : nil
            let offline = machinesAvailable && machines.allSatisfy { $0.online != nil }
                ? machines.filter { $0.online == false }.count : nil
            let today = snapshot.days[snapshot.last].map { $0.total * factor }
            switch widget {
            case .fleet:
                guard let timestamp = snapshot.machinesDate else { return nil }
                return WidgetData(updated: timestamp, totalGPUs: total, rentedGPUs: rented,
                                  machines: machines.count, offline: offline)
            case .earnings:
                guard !snapshot.errors.contains(where: { $0.hasPrefix("Earnings · ") }) else { return nil }
                let days = ((snapshot.last - 6)...snapshot.last).map { day in snapshot.days[day].map { $0.total * factor } }
                let known = days.compactMap { $0 }
                return WidgetData(updated: snapshot.date, currency: currency, today: today,
                                  week: known.isEmpty ? nil : known.reduce(0, +), days: days)
            default:
                let onlyMachine = machines.count == 1 ? machines.first : nil
                return WidgetData(updated: snapshot.date, totalGPUs: total, rentedGPUs: rented,
                                  machines: machinesAvailable ? machines.count : nil, offline: offline,
                                  currency: currency, today: today,
                                  temperature: machines.compactMap(\.temperature).max(),
                                  balanceUSD: snapshot.balance,
                                  pendingPayout: snapshot.nextPayout.map { $0.amount * factor },
                                  balanceInCurrency: snapshot.balance.map { $0 * factor },
                                  payoutMethod: snapshot.nextPayout?.method,
                                  payoutChecked: snapshot.payoutsCheckedAt != nil,
                                  gpuModel: onlyMachine.flatMap { $0.gpu.isEmpty ? nil : $0.displayGPU },
                                  listingRate: onlyMachine?.price.map { $0 * factor },
                                  reliability: onlyMachine?.reliability)
            }
        } catch {
            return nil
        }
    }

    // MARK: - Host vitals (direct agent or Beszel Hub)

    private static func vitals(_ src: WidgetSourceFile?) async -> WidgetData? {
        guard let src, let host = src.host else { return nil }
        do {
            let reading: Reading
            let label: String
            if host.source == "beszel" {
                let hub = try await Hub.connect(ip: host.ip, port: host.port, name: host.name, email: host.email,
                                                password: host.email.isEmpty ? "" : host.secret,
                                                token: host.email.isEmpty ? host.secret : "")
                guard let latest = try await hub.history().last else { return nil }
                reading = latest
                label = host.name
            } else {
                let endpoint = try AgentEndpoint(ip: host.ip, port: host.port)
                let agent = try DirectAgent(endpoint: endpoint, fingerprint: host.fingerprint, token: host.secret)
                let latest = try await agent.latest()
                reading = latest.reading
                label = host.name.isEmpty ? latest.name : host.name
            }
            let name = label.trimmingCharacters(in: .whitespacesAndNewlines)
            let temperature = reading.gpus.keys.compactMap { reading.gpuTemperature($0) }.max()
            let powers = reading.gpus.values.compactMap { number($0["p"]) }
            let network = [reading.network(0), reading.network(1)].compactMap { $0 }
            let gpus = reading.gpus.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map { id in
                let card = reading.gpus[id] ?? [:]
                return WidgetGPU(id: id, u: number(card["u"]), temp: reading.gpuTemperature(id),
                                 p: number(card["p"]), mu: number(card["mu"]), mt: number(card["mt"]))
            }
            return WidgetData(updated: reading.date, temperature: temperature, gpu: reading.peakGPU,
                              cpu: reading.cpu, ram: reading.ramPercent,
                              host: name.isEmpty ? nil : name, disk: reading.diskPercent,
                              power: powers.isEmpty ? nil : powers.reduce(0, +),
                              network: network.isEmpty ? nil : network.reduce(0, +),
                              gpus: gpus.isEmpty ? nil : gpus)
        } catch {
            return nil
        }
    }
}
