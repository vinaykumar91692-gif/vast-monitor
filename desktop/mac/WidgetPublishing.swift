import Foundation
import WidgetKit
import os

@MainActor enum WidgetPublishing {
    private static var saved: [MonitorWidget: Date] = [:]
    private static var reloaded: [MonitorWidget: Date] = [:]
    private static let logger = Logger(subsystem: "local.vastmonitor.desktop", category: "widgets")

    static func refreshCatalog() {
        guard !DemoData.enabled else { return }
        restartStaleExtension()
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// After an app update the widget extension process can still be the previous build. WidgetKit's
    /// timeline reloads then fail and the widget falls back to its placeholder until that process exits.
    /// Ask it to restart once per build so the newly installed appex takes over immediately.
    private static func restartStaleExtension() {
        let key = "widget.extension.build"
        let build = (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "0"
        guard UserDefaults.standard.string(forKey: key) != build else { return }
        UserDefaults.standard.set(build, forKey: key)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        process.arguments = ["-q", "VastMonitorWidgets"]
        try? process.run()
        process.waitUntilExit()
    }

    static func account(_ snapshot: Snapshot, currency: String, rate: Double, force: Bool = false) {
        let machines = snapshot.machines
        let machinesAvailable = snapshot.machinesDate != nil
        let total = machinesAvailable && machines.allSatisfy { $0.count != nil }
            ? machines.compactMap(\.count).reduce(0, +) : nil
        let rented = machinesAvailable && machines.allSatisfy { $0.rented != nil }
            ? machines.compactMap(\.rented).reduce(0, +) : nil
        let offline = machinesAvailable && machines.allSatisfy { $0.online != nil }
            ? machines.filter { $0.online == false }.count : nil
        let factor = currency == "INR" ? rate : 1
        let today = snapshot.days[snapshot.last].map { $0.total * factor }

        if let timestamp = snapshot.machinesDate {
            write(WidgetData(updated: timestamp, totalGPUs: total, rentedGPUs: rented,
                             machines: machines.count, offline: offline), for: .fleet, force: force)
        }
        if !snapshot.errors.contains(where: { $0.hasPrefix("Earnings · ") }) {
            let days = ((snapshot.last - 6)...snapshot.last).map { day in snapshot.days[day].map { $0.total * factor } }
            let known = days.compactMap { $0 }
            write(WidgetData(updated: snapshot.date, currency: currency, today: today,
                             week: known.isEmpty ? nil : known.reduce(0, +), days: days),
                  for: .earnings, force: force)
        }

        let onlyMachine = machines.count == 1 ? machines.first : nil
        write(WidgetData(updated: snapshot.date, totalGPUs: total, rentedGPUs: rented,
                         machines: machinesAvailable ? machines.count : nil, offline: offline,
                         currency: currency, today: today, temperature: machines.compactMap(\.temperature).max(),
                         balanceUSD: snapshot.balance, pendingPayout: snapshot.nextPayout.map { $0.amount * factor },
                         balanceInCurrency: snapshot.balance.map { $0 * factor },
                         payoutMethod: snapshot.nextPayout?.method, payoutChecked: snapshot.payoutsCheckedAt != nil,
                         gpuModel: onlyMachine.flatMap { $0.gpu.isEmpty ? nil : $0.displayGPU },
                         listingRate: onlyMachine?.price.map { $0 * factor }, reliability: onlyMachine?.reliability),
              for: .overview, force: force)
    }

    static func vitals(_ reading: Reading, host: String? = nil, force: Bool = false) {
        let temperature = reading.gpus.keys.compactMap { reading.gpuTemperature($0) }.max()
        let powers = reading.gpus.values.compactMap { number($0["p"]) }
        let network = [reading.network(0), reading.network(1)].compactMap { $0 }
        let gpus = reading.gpus.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map { id in
            let card = reading.gpus[id] ?? [:]
            return WidgetGPU(id: id, u: number(card["u"]), temp: reading.gpuTemperature(id),
                             p: number(card["p"]), mu: number(card["mu"]), mt: number(card["mt"]))
        }
        let stored = write(WidgetData(updated: reading.date, temperature: temperature,
                                      gpu: reading.peakGPU, cpu: reading.cpu, ram: reading.ramPercent,
                                      host: host.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 },
                                      disk: reading.diskPercent,
                                      power: powers.isEmpty ? nil : powers.reduce(0, +),
                                      network: network.isEmpty ? nil : network.reduce(0, +),
                                      gpus: gpus.isEmpty ? nil : gpus),
                           for: .vitals, force: force)
        if stored { reload(.overview, force: force) }
    }

    static func clear(_ widget: MonitorWidget) {
        guard !DemoData.enabled, let url = widget.cacheURL else { return }
        saved[widget] = nil
        reloaded[widget] = nil
        do {
            try FileManager.default.removeItem(at: url)
            WidgetCenter.shared.reloadTimelines(ofKind: widget.kind)
            if widget == .vitals { reload(.overview, force: true) }
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            return
        } catch {
            logger.error("Unable to remove widget data for \(widget.rawValue, privacy: .public)")
        }
    }

    @discardableResult
    private static func write(_ data: WidgetData, for widget: MonitorWidget, force: Bool) -> Bool {
        guard !DemoData.enabled, let url = widget.cacheURL,
              force || data.updated.timeIntervalSince(saved[widget] ?? .distantPast) >= 59 else { return false }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(data).write(to: url, options: .atomic)
            saved[widget] = data.updated
            reload(widget, force: force)
            return true
        } catch {
            logger.error("Unable to write widget data for \(widget.rawValue, privacy: .public)")
            return false
        }
    }

    /// Credentials the widget extension uses to fetch fresh data on its own timeline schedule.
    /// Written beside the widget files (0600); the sandboxed widget reads it through its
    /// Widgets-folder read exception. Contains the Vast.ai key and the selected host secret.
    struct SourceFile: Codable {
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

    static func source(key: String?, hosts: SavedHosts, currency: String, rate: Double) {
        // Demo fixtures must never replace the live widgets’ data or credentials.
        guard !DemoData.enabled, let folder = MonitorWidget.overview.cacheURL?.deletingLastPathComponent() else { return }
        let host = hosts.active.map {
            SourceFile.Host(source: $0.source.rawValue, ip: $0.ip, port: $0.port, name: $0.name, email: $0.email,
                            secret: $0.secret, fingerprint: $0.fingerprint)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(SourceFile(vastKey: key, currency: currency, rate: rate, host: host)) else { return }
        let url = folder.appendingPathComponent("account.json")
        if (try? Data(contentsOf: url)) == data { return }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try data.write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            logger.error("Unable to write the widget source file")
        }
    }

    private static func reload(_ widget: MonitorWidget, force: Bool) {
        guard force || Date().timeIntervalSince(reloaded[widget] ?? .distantPast) >= 900 else { return }
        reloaded[widget] = Date()
        WidgetCenter.shared.reloadTimelines(ofKind: widget.kind)
    }
}
