import Foundation

// From the repository root:
// xcrun swiftc -swift-version 5 -parse-as-library desktop/mac/{Services,MachineData,Beszel,DirectAgent}.swift desktop/mac/tests/ThermalAlertsTests.swift -o "$TMPDIR/thermal-alert-tests" && "$TMPDIR/thermal-alert-tests"
@main struct ThermalAlertsTests {
    static func main() {
        let reading = Reading(date: Date(), values: ["g": [
            "0000:03:00.0": ["hotspot_temp": 105.0, "memory_temp": 100.0],
            "0000:04:00.0": ["hotspot_temp": 106.0, "memory_temp": 101.0],
            "0": ["hotspot_temp": 107.0]
        ]])
        let alerts = reading.gpuThermalAlerts(hotspotThreshold: 100, memoryThreshold: 100)
        precondition(alerts.count == 5)
        precondition(Set(alerts.map(\.key)).count == 5)
        for id in ["0000:03:00.0", "0000:04:00.0", "0"] {
            let hotspot = alerts.first { $0.gpuID == id && $0.sensor == .hotspot }
            precondition(hotspot != nil && hotspot!.key == "host:gpu:\(id):hotspot")
        }
        for id in ["0000:03:00.0", "0000:04:00.0"] {
            let memory = alerts.first { $0.gpuID == id && $0.sensor == .memory }
            precondition(memory != nil && memory!.key == "host:gpu:\(id):memory")
        }
        let repeated = reading.gpuThermalAlerts(hotspotThreshold: 100, memoryThreshold: 100)
        precondition(alerts.map(\.key) == repeated.map(\.key))
        precondition(reading.gpuThermalAlerts(hotspotThreshold: 0, memoryThreshold: 0).isEmpty)
        print("Thermal alert identity tests passed")
    }
}
