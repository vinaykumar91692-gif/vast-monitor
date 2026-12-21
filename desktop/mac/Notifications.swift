import Foundation
import UserNotifications
import AppKit

@MainActor final class AnomalyNotifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = AnomalyNotifier()

    private var lastSent = [String: Date]()
    private var primed = false

    override init() {
        super.init()
        UNUserNotificationCenter.current().delegate = self
    }

    func request() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// Track anomaly alerts from machine data and host vitals. New conditions are
    /// delivered as local notifications; persistent ones re-notify at most every 6 hours.
    func evaluate(machines: [Machine], reading: Reading?, host: String?) {
        let rules = AlertRules.current()
        guard rules.enabled else { return }
        var alerts = [(key: String, message: String)]()
        for machine in machines {
            let name = machine.name.isEmpty ? "Machine #\(machine.id)" : machine.name
            if rules.offline, machine.online == false {
                alerts.append(("machine.\(machine.id).offline", "\(name) is offline"))
            }
            if let temperature = machine.temperature, temperature >= rules.gpuTemperature {
                alerts.append(("machine.\(machine.id).temperature", "\(name): GPU at \(String(format: "%.0f", temperature))°C"))
            }
            if let reliability = machine.reliability, reliability < rules.reliability {
                alerts.append(("machine.\(machine.id).reliability", "\(name): reliability \(String(format: "%.1f", reliability))%"))
            }
            if rules.reports, machine.reports > 0 {
                alerts.append(("machine.\(machine.id).reports", "\(name): \(machine.reports) host report\(machine.reports == 1 ? "" : "s")"))
            }
        }
        if let reading {
            let label = host ?? "Host"
            let hottest = reading.gpus.keys.compactMap { reading.gpuTemperature($0) }.max()
            if let hottest, hottest >= rules.gpuTemperature {
                alerts.append(("host.gpu.temperature", "\(label): GPU at \(String(format: "%.0f", hottest))°C"))
            }
            for alert in reading.gpuThermalAlerts(hotspotThreshold: rules.gpuHotspot, memoryThreshold: rules.gpuMemoryTemperature) {
                alerts.append((alert.key, "\(label) GPU \(alert.gpuID) \(alert.sensor.rawValue) is at \(String(format: "%.1f", alert.temperature))°C"))
            }
            if let cpu = reading.cpu, cpu >= rules.cpu {
                alerts.append(("host.cpu", "\(label): CPU at \(String(format: "%.0f", cpu))%"))
            }
            if let memory = reading.ramPercent, memory >= rules.memory {
                alerts.append(("host.ram", "\(label): RAM at \(String(format: "%.0f", memory))%"))
            }
            if let disk = reading.diskPercent, disk >= rules.disk {
                alerts.append(("host.disk", "\(label): root disk at \(String(format: "%.0f", disk))%"))
            }
        }
        let active = Set(alerts.map { $0.key })
        guard primed else {
            for key in active { lastSent[key] = Date() }
            primed = true
            return
        }
        let now = Date()
        for alert in alerts {
            if let sent = lastSent[alert.key], now.timeIntervalSince(sent) < rules.cooldown { continue }
            lastSent[alert.key] = now
            deliver(alert.message)
        }
        for key in lastSent.keys where !active.contains(key) {
            lastSent[key] = nil
        }
    }

    private func deliver(_ message: String) {
        let content = UNMutableNotificationContent()
        content.title = "Vast Monitor"
        content.body = message
        content.sound = .default
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content,
                                            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false))
        UNUserNotificationCenter.current().add(request)
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }
}
