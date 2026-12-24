import SwiftUI

private let cpuColor = Color(red: 0.39, green: 0.65, blue: 0.96)
private let memoryColor = Color(red: 0.31, green: 0.71, blue: 0.58)
private let gpuColor = Color(red: 0.66, green: 0.57, blue: 0.96)
private let diskColor = Color(red: 0.35, green: 0.68, blue: 0.77)
private let dockerColor = Color(red: 0.95, green: 0.60, blue: 0.37)
private let fanColor = Color(red: 0.54, green: 0.68, blue: 0.79)
private let gpuColors = [gpuColor, cpuColor, memoryColor, dockerColor, .pink, .teal, .yellow, .indigo]

private let vitalsColumns = [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)]

private enum ContainerTableMetrics {
    static let horizontalSpacing: CGFloat = 16
    static let verticalSpacing: CGFloat = 8
    static let name: CGFloat = 140
    static let cpu: CGFloat = 60
    static let memory: CGFloat = 88
    static let net: CGFloat = 96
    static let health: CGFloat = 72
    static let image: CGFloat = 150
    static let status: CGFloat = 140
    static let updated: CGFloat = 84
}

private enum GPUTableMetrics {
    static let horizontalSpacing: CGFloat = 20
    static let verticalSpacing: CGFloat = 10
    static let device: CGFloat = 220
    static let utilization: CGFloat = 88
    static let vram: CGFloat = 116
    static let temperature: CGFloat = 92
    static let hotspot: CGFloat = 76
    static let memoryTemperature: CGFloat = 96
    static let delta: CGFloat = 60
    static let power: CGFloat = 72
}

private func gpuHeader(_ title: String, minWidth: CGFloat) -> some View {
    Text(title).lineLimit(1).frame(minWidth: minWidth, maxWidth: .infinity, alignment: .trailing)
}

private func gpuValue(_ value: String, minWidth: CGFloat) -> some View {
    Text(value).lineLimit(1).frame(minWidth: minWidth, maxWidth: .infinity, minHeight: 20, alignment: .trailing)
}

@MainActor struct VitalPanel: View {
    @ObservedObject var store: Dashboard
    @Binding var range: VitalsRange
    let connect: () -> Void

    @State private var container: String?
    @State private var containerQuery = ""
    @State private var gpu: String?
    @State private var temperature: String?
    @State private var fan: String?

    private var live: Bool { range.live && !store.ticks.isEmpty }
    private var displayedRange: VitalsRange { range.live && !live ? .hour : range }
    private var points: [Reading] {
        if live { return store.ticks }
        return historyPoints(store.archivedReadings + store.history, date: \.date)
    }
    private var sample: Reading? { points.last }
    private var latest: Reading? { store.reading ?? store.archivedReadings.last }
    private var dockerPoints: [ContainerReading] {
        if live { return store.ticks.compactMap(\.containers) }
        return historyPoints(store.archivedContainers + store.containerHistory, date: \.date)
    }
    private var window: VitalsWindow {
        VitalsWindow(end: live ? sample?.date ?? Date() : Date(), range: displayedRange)
    }

    private func historyPoints<Point>(_ readings: [Point], date: KeyPath<Point, Date>) -> [Point] {
        let cutoff = Date().addingTimeInterval(-displayedRange.span)
        var minutes: [Int: Point] = [:]
        for reading in readings {
            let time = reading[keyPath: date]
            guard time >= cutoff else { continue }
            let minute = Int(floor(time.timeIntervalSince1970 / 60))
            if let old = minutes[minute], old[keyPath: date] > time { continue }
            minutes[minute] = reading
        }
        return minutes.values.sorted { $0[keyPath: date] < $1[keyPath: date] }
    }
    private var containerNames: [String] {
        Set(dockerPoints.flatMap { $0.items.map(\.name) }).sorted()
    }
    private var gpuIDs: [String] {
        Set(points.flatMap { $0.gpus.keys } + (latest.map { Array($0.gpus.keys) } ?? []))
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
    private var temperatureNames: [String] { Set(points.flatMap { $0.temperatures.keys }).sorted() }
    private var fanNames: [String] { Set(points.flatMap { $0.fans.keys }).sorted() }

    var body: some View {
        VStack(alignment: .leading, spacing: 19) {
            hostHeader
            if !store.restoreWarning.isEmpty {
                Text(store.restoreWarning).font(.callout).foregroundStyle(.orange)
            }
            if store.vitalsSource != nil || !store.archivedReadings.isEmpty {
                if range.live && !live && !points.isEmpty {
                    Text("Showing 1-minute history while waiting for live readings.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if !range.live && range.span > 3600 {
                    if let oldest = points.first, oldest.date > window.domain.lowerBound.addingTimeInterval(120) {
                        Text("Saved history starts " + oldest.date.formatted(date: .abbreviated, time: .shortened) + ".")
                            .font(.caption).foregroundStyle(.secondary)
                    } else if points.isEmpty {
                        Text("The app stores up to 24 hours of readings as they arrive.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if !store.archiveWarning.isEmpty {
                    Text(store.archiveWarning).font(.caption).foregroundStyle(.orange)
                }
                if !store.streamError.isEmpty && range.live {
                    Text(store.streamError).font(.callout).foregroundStyle(.orange)
                }
                if !store.vitalsWarning.isEmpty {
                    Text(store.vitalsWarning).font(.callout).foregroundStyle(.orange)
                }
                SectionLabel(title: "System", icon: "cpu")
                LazyVGrid(columns: vitalsColumns, spacing: 14) {
                    chart("CPU usage", "cpu", .percent, [
                        hostSeries("Total CPU", cpuColor, value: \.cpu)
                    ])
                    memoryChart
                }
                gpuSection
                storageSection
                sensorsSection
                dockerSection
            }
        }
        .onChange(of: store.vitalsSource.map { $0.label + $0.address }) { _, _ in
            container = nil
            containerQuery = ""
            gpu = nil
            temperature = nil
            fan = nil
        }
    }

    private var hostHeader: some View {
        HStack(spacing: 13) {
            Image(systemName: "server.rack")
                .font(.title3.weight(.medium)).frame(width: 42, height: 42)
                .background(Color.secondary.opacity(0.16), in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 4) {
                Text(store.vitalsSource?.name ?? store.savedHosts.first { $0.id == store.selectedHost }?.name ?? "System telemetry").font(.title3.weight(.semibold))
                if let source = store.vitalsSource {
                    HStack(spacing: 7) {
                        Text("\(source.label) · \(source.address)")
                        if let sample = latest {
                            Text("·").accessibilityHidden(true)
                            Text(sample.date, format: .dateTime.hour().minute().second())
                                .monospacedDigit()
                                .accessibilityLabel("Last reading " + sample.date.formatted(date: .omitted, time: .standard))
                        }
                    }.font(.caption).foregroundStyle(.secondary)
                } else {
                    Text(store.loadingHost ? "Restoring saved host connection…" :
                         store.vitalsNeedsApproval ? "Keychain approval required" :
                         store.savedVitals ? "Last selected host" : "Connect a host to see system and container metrics.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 12)
            if store.savedHosts.count > 1 {
                Menu("Switch host") {
                    ForEach(store.savedHosts) { host in
                        Button {
                            Task { await store.selectHost(host.id) }
                        } label: {
                            if host.id == store.selectedHost {
                                Label(host.label, systemImage: "checkmark")
                            } else {
                                Text(host.label)
                            }
                        }
                    }
                }
                .disabled(store.connecting)
            }
            if store.vitalsSource != nil || !store.archivedReadings.isEmpty {
                Picker("Time range", selection: $range) {
                    ForEach(VitalsRange.allCases) { option in
                        Text(option.rawValue).tag(option)
                    }
                }
                .labelsHidden().frame(width: 118)
            }
            if store.vitalsSource != nil {
                let status = status(for: store, live: live, range: range)
                VitalsStatus(label: status.label, color: status.color)
                Menu {
                    Button("Add or update host", action: connect)
                    Button("Forget this host", role: .destructive) { Task { await store.disconnectVitals() } }
                } label: {
                    Label("Vitals connection", systemImage: "ellipsis.circle")
                        .labelStyle(.iconOnly)
                }
                .menuIndicator(.hidden)
                .help("Vitals connection")
                .disabled(store.connecting)
            } else if store.loadingHost {
                ProgressView().controlSize(.small).accessibilityLabel("Restoring saved host")
            } else if store.savedVitals {
                Button(store.vitalsNeedsApproval ? "Allow Keychain access…" : "Retry") {
                    Task { await store.restoreVitals(interactive: store.vitalsNeedsApproval) }
                }
                Menu("Connection") {
                    Button("Add or update host", action: connect)
                    Button("Forget connection", role: .destructive) { Task { await store.disconnectVitals() } }
                }
            } else {
                Button("Connect host", action: connect)
            }
        }
        .panel()
    }

    private var memoryChart: some View {
        let capacity = points.reversed().compactMap(\.ramTotal).first(where: { $0 > 0 })
        let canShowCapacity = points.contains { $0.ramUsed != nil }
        var series = [hostSeries("Used memory", memoryColor) { canShowCapacity ? $0.ramUsed : $0.ramPercent }]
        if canShowCapacity && points.contains(where: { $0.cacheUsed != nil }) {
            series.append(hostSeries("Cache / Buffers", fanColor) { $0.cacheUsed })
        }
        return chart("RAM usage", "memorychip", canShowCapacity ? .capacity : .percent, series,
                     capacity: canShowCapacity ? capacity : nil, showPrimaryReadout: true)
    }

    private var gpuSection: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                SectionLabel(title: "Graphics", icon: "gpu")
                Spacer()
                if gpuIDs.count > 1 {
                    filter("Graphics device", all: "All GPUs", choices: gpuIDs, selection: $gpu) {
                        gpuName($0)
                    }
                }
            }
            if gpuIDs.isEmpty {
                Text("No GPU metrics reported in this range.")
                    .font(.callout).foregroundStyle(.secondary).panel()
            } else {
                if let latest, !latest.gpus.isEmpty { gpuReadings(latest) }
                LazyVGrid(columns: vitalsColumns, spacing: 14) {
                    chart("GPU utilization", "gauge.with.dots.needle.67percent", .percent,
                          gpuSeries { number($0.gpus[$1]?["u"]) })
                    chart("VRAM usage", "memorychip", .percent, gpuSeries { $0.vram($1) })
                    chart("GPU power", "bolt", .watts, gpuSeries { number($0.gpus[$1]?["p"]) })
                    chart("GPU temperature", "thermometer.medium", .temperature,
                          gpuSeries { $0.gpuTemperature($1) })
                    chart("GPU hotspot", "thermometer.medium", .temperature,
                          gpuSeries { $0.gpuHotspot($1) })
                    chart("GPU memory temperature", "thermometer.medium", .temperature,
                          gpuSeries { $0.gpuMemoryTemperature($1) })
                }
            }
        }
    }

    private func gpuReadings(_ reading: Reading) -> some View {
        let ids = gpuIDs.filter { reading.gpus[$0] != nil }
        let powers = ids.compactMap { number(reading.gpus[$0]?["p"]) }
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Text("Latest GPU readings").font(.headline)
                Text(reading.date, format: .dateTime.hour().minute().second())
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                if !powers.isEmpty {
                    let label = powers.count == ids.count ? "Combined draw" : "Reported draw (\(powers.count)/\(ids.count))"
                    Text(label).foregroundStyle(.secondary)
                    Text(VitalsUnit.watts.format(powers.reduce(0, +))).fontWeight(.semibold).monospacedDigit()
                }
            }
            ScrollView(.horizontal) {
            VStack(alignment: .leading, spacing: GPUTableMetrics.verticalSpacing) {
                HStack(alignment: .center, spacing: GPUTableMetrics.horizontalSpacing) {
                    Text("Device").lineLimit(1)
                        .frame(minWidth: GPUTableMetrics.device, maxWidth: .infinity, alignment: .leading)
                    gpuHeader("Utilization", minWidth: GPUTableMetrics.utilization)
                    gpuHeader("VRAM", minWidth: GPUTableMetrics.vram)
                    gpuHeader("Temperature", minWidth: GPUTableMetrics.temperature)
                    gpuHeader("Hotspot", minWidth: GPUTableMetrics.hotspot)
                    gpuHeader("Memory temp", minWidth: GPUTableMetrics.memoryTemperature)
                    gpuHeader("Delta", minWidth: GPUTableMetrics.delta)
                        .help("GPU hotspot minus core temperature")
                    gpuHeader("Power", minWidth: GPUTableMetrics.power)
                }.font(.caption).foregroundStyle(.secondary)
                Divider()
                ForEach(ids, id: \.self) { id in
                    HStack(alignment: .center, spacing: GPUTableMetrics.horizontalSpacing) {
                        Text(gpuName(id)).lineLimit(1).help(gpuName(id))
                            .frame(minWidth: GPUTableMetrics.device, maxWidth: .infinity, alignment: .leading)
                        gpuValue(VitalsUnit.percent.format(number(reading.gpus[id]?["u"])),
                                 minWidth: GPUTableMetrics.utilization)
                        gpuValue(vramDetail(reading, id: id), minWidth: GPUTableMetrics.vram)
                        gpuValue(VitalsUnit.temperature.format(reading.gpuTemperature(id)),
                                 minWidth: GPUTableMetrics.temperature)
                        gpuValue(VitalsUnit.temperature.format(reading.gpuHotspot(id)),
                                 minWidth: GPUTableMetrics.hotspot)
                        gpuValue(VitalsUnit.temperature.format(reading.gpuMemoryTemperature(id)),
                                 minWidth: GPUTableMetrics.memoryTemperature)
                        gpuValue(VitalsUnit.temperature.format(reading.gpuHotspotDelta(id)),
                                 minWidth: GPUTableMetrics.delta)
                        gpuValue(VitalsUnit.watts.format(number(reading.gpus[id]?["p"])),
                                 minWidth: GPUTableMetrics.power)
                    }.font(.callout).monospacedDigit()
                    if id != ids.last { Divider() }
                }
            }
            .containerRelativeFrame(.horizontal) { width, _ in max(width, 800) }
            }
        }
        .panel()
    }

    private func vramDetail(_ reading: Reading, id: String) -> String {
        guard let used = number(reading.gpus[id]?["mu"]), let total = number(reading.gpus[id]?["mt"]),
              total > 0 else { return "—" }
        return measure(used / 1024, "") + " / " + VitalsUnit.capacity.format(total / 1024)
    }

    private var dockerSection: some View {
        let selected = containerNames.contains(container ?? "") ? container : nil
        let notice = (latest?.values["docker_status"] as? String).flatMap { dockerNotice($0, containers: latest?.containers) }
        return VStack(alignment: .leading, spacing: 11) {
            HStack {
                SectionLabel(title: "Docker", icon: "shippingbox")
                Spacer()
                if !containerNames.isEmpty {
                    filter("Docker container", all: "All containers", choices: containerNames, selection: $container) { $0 }
                }
            }
            if let notice {
                Text(notice).font(.callout).foregroundStyle(.secondary).panel()
            }
            if latest?.values["docker_metadata_status"] as? String == "failed" {
                Text("Docker container metadata could not be collected. Check Docker and the agent user's access.")
                    .font(.callout).foregroundStyle(.secondary).panel()
            }
            if dockerPoints.isEmpty {
                if notice == nil {
                    Text(store.containerWarning.isEmpty ? "No container metrics reported in this range."
                         : store.containerWarning)
                        .font(.callout).foregroundStyle(.secondary).panel()
                }
            } else if containerNames.isEmpty {
                if notice == nil {
                    Text("No containers reported in this range.")
                        .font(.callout).foregroundStyle(.secondary).panel()
                }
            } else {
                LazyVGrid(columns: vitalsColumns, spacing: 14) {
                    chart("Docker CPU usage", "cpu", .percent, [
                        dockerSeries("CPU", dockerColor, \.cpu, container: selected)
                    ])
                    chart("Docker RAM usage", "memorychip", .capacity, [
                        dockerSeries("Used memory", memoryColor, \.memory, container: selected)
                    ])
                    chart("Docker network I/O", "arrow.up.arrow.down", .rate, [
                        dockerSeries("Received", cpuColor, \.received, container: selected),
                        dockerSeries("Sent", dockerColor, \.sent, container: selected)
                    ])
                }
                containersTable
            }
        }
    }

    private func dockerNotice(_ status: String, containers: ContainerReading?) -> String? {
        switch status {
        case "disabled": return "Docker collection is disabled in the agent. Review the agent configuration."
        case "failed": return "Docker collection failed. Check Docker and the agent user's access."
        case "starting": return "Waiting for the first Docker reading."
        case "ok" where containers?.items.isEmpty == true: return "No running containers reported in the latest sample."
        default: return nil
        }
    }

    private func containerHeader(_ title: String, minWidth: CGFloat, leading: Bool = false) -> some View {
        Text(title).lineLimit(1)
            .frame(minWidth: minWidth, maxWidth: .infinity, alignment: leading ? .leading : .trailing)
    }

    private func containerValue(_ value: String, minWidth: CGFloat) -> some View {
        Text(value).lineLimit(1).frame(minWidth: minWidth, maxWidth: .infinity, alignment: .trailing)
    }

    private func healthText(_ value: String?) -> String {
        switch value?.lowercased() {
        case "healthy": return "Healthy"
        case "unhealthy": return "Unhealthy"
        case "starting": return "Starting"
        default: return "None"
        }
    }

    private func netText(_ item: ContainerCounter) -> String {
        let values = [item.received, item.sent].compactMap { $0 }
        return values.isEmpty ? "—" : VitalsUnit.rate.format(values.reduce(0, +))
    }

    private var containersTable: some View {
        let recent = dockerPoints.last?.items ?? []
        let items = recent.sorted { ($0.cpu ?? -1, $0.name) > ($1.cpu ?? -1, $1.name) }
        let query = containerQuery.trimmingCharacters(in: .whitespaces)
        let shown = query.isEmpty ? items : items.filter {
            $0.name.localizedCaseInsensitiveContains(query)
                || ($0.image ?? "").localizedCaseInsensitiveContains(query)
        }
        let updated = dockerPoints.last?.date ?? Date()
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Label("All Containers", systemImage: "shippingbox").font(.headline)
                    Text("Click on a container to view more information.").font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 12)
                TextField("Filter…", text: $containerQuery)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 190)
                    .accessibilityLabel("Filter containers")
            }
            if items.isEmpty {
                Text("No containers in the latest sample.").font(.callout).foregroundStyle(.secondary)
            } else if shown.isEmpty {
                Text("No containers match this filter.").font(.callout).foregroundStyle(.secondary)
            } else {
                ScrollView(.horizontal) {
                    VStack(alignment: .leading, spacing: ContainerTableMetrics.verticalSpacing) {
                        HStack(alignment: .center, spacing: ContainerTableMetrics.horizontalSpacing) {
                            Text("Name").lineLimit(1)
                                .frame(minWidth: ContainerTableMetrics.name, maxWidth: .infinity, alignment: .leading)
                            containerHeader("CPU", minWidth: ContainerTableMetrics.cpu)
                            containerHeader("Memory", minWidth: ContainerTableMetrics.memory)
                            containerHeader("Net", minWidth: ContainerTableMetrics.net)
                            containerHeader("Health", minWidth: ContainerTableMetrics.health, leading: true)
                            containerHeader("Image", minWidth: ContainerTableMetrics.image, leading: true)
                            containerHeader("Status", minWidth: ContainerTableMetrics.status, leading: true)
                            containerHeader("Updated", minWidth: ContainerTableMetrics.updated)
                        }.font(.caption).foregroundStyle(.secondary)
                        Divider()
                        ForEach(shown, id: \.name) { item in
                            Button { container = item.name } label: {
                                HStack(alignment: .center, spacing: ContainerTableMetrics.horizontalSpacing) {
                                    Text(item.name).lineLimit(1).help(item.name)
                                        .frame(minWidth: ContainerTableMetrics.name, maxWidth: .infinity, alignment: .leading)
                                    containerValue(VitalsUnit.percent.format(item.cpu), minWidth: ContainerTableMetrics.cpu)
                                    containerValue(VitalsUnit.capacity.format(item.memory), minWidth: ContainerTableMetrics.memory)
                                    containerValue(netText(item), minWidth: ContainerTableMetrics.net)
                                    Text(healthText(item.health)).lineLimit(1)
                                        .frame(minWidth: ContainerTableMetrics.health, maxWidth: .infinity, alignment: .leading)
                                    Text(item.image ?? "—").lineLimit(1).help(item.image ?? "—")
                                        .frame(minWidth: ContainerTableMetrics.image, maxWidth: .infinity, alignment: .leading)
                                    Text(item.status ?? "—").lineLimit(1).help(item.status ?? "—")
                                        .frame(minWidth: ContainerTableMetrics.status, maxWidth: .infinity, alignment: .leading)
                                    Text(updated, format: .dateTime.hour().minute().second()).lineLimit(1).monospacedDigit()
                                        .frame(minWidth: ContainerTableMetrics.updated, maxWidth: .infinity, alignment: .trailing)
                                }
                                .font(.callout)
                                .padding(.vertical, 4).padding(.horizontal, 6)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .background(container == item.name ? Color.secondary.opacity(0.12) : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 6))
                            if item.name != shown.last?.name { Divider() }
                        }
                    }
                    .containerRelativeFrame(.horizontal) { width, _ in max(width, 850) }
                }
            }
        }
        .panel()
    }

    private var storageSection: some View {
        let disk = points.reversed().compactMap(\.diskTotal).first(where: { $0 > 0 })
        let swap = points.reversed().compactMap(\.swapTotal).first(where: { $0 > 0 })
        return VStack(alignment: .leading, spacing: 11) {
            SectionLabel(title: "Storage and network", icon: "internaldrive")
            LazyVGrid(columns: vitalsColumns, spacing: 14) {
                chart("Root disk usage", "internaldrive", disk == nil ? .percent : .capacity, [
                    hostSeries("Used", diskColor) { disk == nil ? $0.diskPercent : $0.diskUsed }
                ], capacity: disk)
                chart("Root disk I/O", "arrow.left.arrow.right", .rate, [
                    hostSeries("Read", cpuColor) { $0.diskIO(0) },
                    hostSeries("Write", memoryColor) { $0.diskIO(1) }
                ])
                chart("Host network", "network", .rate, [
                    hostSeries("Received", cpuColor) { $0.network(1) },
                    hostSeries("Sent", gpuColor) { $0.network(0) }
                ])
                chart("Load average", "chart.line.uptrend.xyaxis", .load, [
                    hostSeries("1 min", cpuColor) { $0.load(0) },
                    hostSeries("5 min", gpuColor) { $0.load(1) },
                    hostSeries("15 min", memoryColor) { $0.load(2) }
                ])
                if let swap {
                    chart("Swap usage", "arrow.left.arrow.right", .capacity, [
                        hostSeries("Used swap", memoryColor) { ($0.swapTotal ?? 0) > 0 ? $0.swapUsed : nil }
                    ], capacity: swap)
                }
            }
        }
    }

    private var sensorsSection: some View {
        VStack(alignment: .leading, spacing: 11) {
            SectionLabel(title: "Sensors", icon: "sensor")
            LazyVGrid(columns: vitalsColumns, alignment: .leading, spacing: 14) {
                sensorChart("Temperature", "thermometer.medium", .temperature, dockerColor,
                            extreme: "Hottest sensor", names: temperatureNames, selection: $temperature,
                            values: \.temperatures)
                sensorChart("Fan speeds", "fan", .fan, fanColor,
                            extreme: "Fastest fan", names: fanNames, selection: $fan, values: \.fans)
            }
        }
    }

    private func sensorChart(_ title: String, _ symbol: String, _ unit: VitalsUnit, _ color: Color,
                             extreme: String, names: [String], selection: Binding<String?>,
                             values: KeyPath<Reading, [String: Double]>) -> some View {
        let selected = names.contains(selection.wrappedValue ?? "") ? selection.wrappedValue : nil
        return VStack(alignment: .trailing, spacing: 7) {
            if !names.isEmpty {
                filter(title, all: extreme, choices: names, selection: selection) { $0 }
            }
            chart(title, symbol, unit, [
                hostSeries(selected ?? extreme, color) { reading in
                    let readings = reading[keyPath: values]
                    if let selected { return readings[selected] }
                    return readings.values.max()
                }
            ])
        }
    }

    private func filter(_ title: String, all: String, choices: [String], selection: Binding<String?>,
                        label: @escaping (String) -> String) -> some View {
        let current = Binding<String?>(
            get: { choices.contains(selection.wrappedValue ?? "") ? selection.wrappedValue : nil },
            set: { selection.wrappedValue = $0 }
        )
        return Picker(title, selection: current) {
            Text(all).tag(nil as String?)
            ForEach(choices, id: \.self) { item in Text(label(item)).tag(Optional(item)) }
        }
        .labelsHidden().frame(maxWidth: 205)
        .help(title)
    }

    private func gpuName(_ id: String) -> String {
        let label = ([latest].compactMap { $0 } + points.reversed())
            .lazy.map { text($0.gpus[id]?["n"]) }.first { !$0.isEmpty }
        guard let label else { return "GPU \(id)" }
        let suffix = " " + id
        let model = label.hasSuffix(suffix) ? String(label.dropLast(suffix.count)) : label
        return "GPU \(id) · \(model)"
    }

    private func gpuSeries(_ value: (Reading, String) -> Double?) -> [VitalsSeries] {
        gpuIDs.enumerated().compactMap { index, id in
            if let gpu, gpuIDs.contains(gpu), gpu != id { return nil }
            return VitalsSeries(gpuName(id), id: id, color: gpuColors[index % gpuColors.count],
                                dash: [[], [5, 3], [2, 3]][(index / gpuColors.count) % 3],
                                records: points, date: \.date) { value($0, id) }
        }
    }

    private func hostSeries(_ title: String, _ color: Color, value: (Reading) -> Double?) -> VitalsSeries {
        VitalsSeries(title, color: color, records: points, date: \.date, value: value)
    }

    private func dockerSeries(_ title: String, _ color: Color, _ key: KeyPath<ContainerCounter, Double?>,
                              container: String?) -> VitalsSeries {
        VitalsSeries(title, color: color, records: dockerPoints, date: \.date) { $0.total(key, name: container) }
    }

    private func chart(_ title: String, _ icon: String, _ unit: VitalsUnit, _ series: [VitalsSeries],
                       capacity: Double? = nil, showPrimaryReadout: Bool = false) -> VitalsChart {
        VitalsChart(title: title, icon: icon, unit: unit, series: series, window: window, capacity: capacity,
                    reference: series.flatMap(\.samples).map(\.date).max().map { date in
                        title.hasPrefix("Docker") ? dockerPoints.last?.date ?? date : sample?.date ?? date
                    }, showPrimaryReadout: showPrimaryReadout)
    }
}

private struct SectionLabel: View {
    let title: String
    let icon: String
    var body: some View {
        Label(title, systemImage: icon)
            .font(.system(size: 16, weight: .semibold))
            .accessibilityAddTraits(.isHeader)
    }
}

@MainActor private func status(for store: Dashboard, live: Bool, range: VitalsRange) -> (label: String, color: Color) {
    if range.live && store.streamPaused { return ("Reconnecting", .orange) }
    if live, let last = store.ticks.last, last.date.timeIntervalSinceNow >= -15 { return ("Live", .moss) }
    if live { return ("Stale", .orange) }
    if let last = store.history.last, last.date.timeIntervalSinceNow >= -180 {
        return (range.live ? "History · connecting" : "1 min samples", .secondary)
    }
    return (store.history.isEmpty ? "Waiting for readings" : "Stale", .orange)
}

private struct VitalsStatus: View {
    let label: String
    let color: Color
    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(label).font(.caption.weight(.medium))
        }
        .padding(.vertical, 5).padding(.horizontal, 8)
        .background(color.opacity(0.12), in: Capsule())
        .lineLimit(1)
    }
}

@MainActor struct VitalsSummary: View {
    @ObservedObject var store: Dashboard
    let connect: () -> Void
    let openVitals: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Label("System vitals", systemImage: "waveform.path.ecg").font(.headline)
                if let source = store.vitalsSource {
                    Text(source.name).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                if store.vitalsSource != nil {
                    let status = status(for: store, live: !store.ticks.isEmpty, range: .live)
                    VitalsStatus(label: status.label, color: status.color)
                    Button("View vitals", action: openVitals)
                } else if store.loadingHost {
                    ProgressView().controlSize(.small).accessibilityLabel("Restoring saved host")
                } else if store.savedVitals {
                    Button("View vitals", action: openVitals)
                } else {
                    Button("Connect host", action: connect)
                }
            }
            if store.vitalsSource != nil {
                if let reading = store.reading {
                    metrics(reading)
                    if !reading.gpus.isEmpty { gpuTable(reading) }
                } else {
                    Text("Waiting for readings from the host.").foregroundStyle(.secondary)
                }
            } else if store.loadingHost {
                Text("Restoring saved host connection…").font(.callout).foregroundStyle(.secondary)
            } else if store.savedVitals {
                Text(store.vitalsNeedsApproval ? "Keychain approval required" : "Saved host unavailable")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                Text("See CPU, RAM, GPUs, Docker and network activity from your host.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .panel()
    }

    private func metrics(_ reading: Reading) -> some View {
        let newestContainers = reading.containers ?? store.containerHistory.last
        let received = reading.network(1), sent = reading.network(0)
        let traffic = [received, sent].compactMap { $0 }
        let powers = reading.gpus.values.compactMap { number($0["p"]) }
        let hottest = reading.gpus.keys.compactMap { reading.gpuTemperature($0) }.max()
        let gpuDetail: String? = reading.gpus.isEmpty ? nil :
            "\(reading.gpus.count) GPU\(reading.gpus.count == 1 ? "" : "s")" +
            (hottest.map { " · " + measure($0, " °C") } ?? "")
        let memory: String? = reading.ramUsed.map { used in
            if let total = reading.ramTotal, total > 0 {
                return measure(used, "") + " / " + VitalsUnit.capacity.format(total)
            }
            return VitalsUnit.capacity.format(used)
        }
        let disk: String? = reading.diskUsed.map { used in
            if let total = reading.diskTotal, total > 0 {
                return measure(used, "") + " / " + measure(total, " GiB")
            }
            return measure(used, " GiB")
        }
        let speed = [received.map { "↓ " + VitalsUnit.rate.format($0) },
                     sent.map { "↑ " + VitalsUnit.rate.format($0) }]
            .compactMap { $0 }.joined(separator: " · ")
        let tiles = Group {
            tile("CPU", "cpu", cpuColor, .percent, reading.cpu,
                 detail: reading.load(0).map { "Load " + measure($0, "", digits: 2) })
            tile("RAM", "memorychip", memoryColor, .percent, reading.ramPercent, detail: memory)
            tile("Busiest GPU", "gpu", gpuColor, .percent, reading.peakGPU, detail: gpuDetail)
            tile("GPU power", "bolt", gpuColor, .watts, powers.isEmpty ? nil : powers.reduce(0, +),
                 detail: powers.isEmpty ? nil : powers.count > 1 ? "Combined draw" : "Reported draw")
            tile("Root disk", "internaldrive", diskColor, .percent, reading.diskPercent, detail: disk)
            tile("Network", "network", cpuColor, .rate, traffic.isEmpty ? nil : traffic.reduce(0, +),
                 detail: speed.isEmpty ? nil : speed)
            tile("Docker", "shippingbox", dockerColor, .count, newestContainers.map { Double($0.items.count) },
                 detail: "reporting")
        }
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 9) { tiles }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 9), count: 4),
                      alignment: .leading, spacing: 9) { tiles }
        }
    }

    private func gpuTable(_ reading: Reading) -> some View {
        let ids = reading.gpus.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let powers = ids.compactMap { number(reading.gpus[$0]?["p"]) }
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text("Latest GPU readings").font(.subheadline.weight(.semibold))
                Text(reading.date, format: .dateTime.hour().minute().second())
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                Spacer(minLength: 8)
                if !powers.isEmpty {
                    Text(powers.count == ids.count ? "Combined draw" : "Reported draw (\(powers.count)/\(ids.count))")
                        .font(.caption).foregroundStyle(.secondary)
                    Text(VitalsUnit.watts.format(powers.reduce(0, +)))
                        .font(.caption.weight(.semibold)).monospacedDigit()
                }
            }
            ScrollView(.horizontal) {
            VStack(alignment: .leading, spacing: GPUTableMetrics.verticalSpacing) {
                HStack(alignment: .center, spacing: GPUTableMetrics.horizontalSpacing) {
                    Text("Device").lineLimit(1)
                        .frame(minWidth: GPUTableMetrics.device, maxWidth: .infinity, alignment: .leading)
                    gpuHeader("Utilization", minWidth: GPUTableMetrics.utilization)
                    gpuHeader("VRAM", minWidth: GPUTableMetrics.vram)
                    gpuHeader("Temperature", minWidth: GPUTableMetrics.temperature)
                    gpuHeader("Hotspot", minWidth: GPUTableMetrics.hotspot)
                    gpuHeader("Memory temp", minWidth: GPUTableMetrics.memoryTemperature)
                    gpuHeader("Delta", minWidth: GPUTableMetrics.delta)
                        .help("GPU hotspot minus core temperature")
                    gpuHeader("Power", minWidth: GPUTableMetrics.power)
                }.font(.caption).foregroundStyle(.secondary)
                Divider()
                ForEach(ids, id: \.self) { id in
                    HStack(alignment: .center, spacing: GPUTableMetrics.horizontalSpacing) {
                        Text(gpuTitle(id, reading)).lineLimit(1).help(gpuTitle(id, reading))
                            .frame(minWidth: GPUTableMetrics.device, maxWidth: .infinity, alignment: .leading)
                        gpuValue(VitalsUnit.percent.format(number(reading.gpus[id]?["u"])),
                                 minWidth: GPUTableMetrics.utilization)
                        gpuValue(vramDetail(reading, id), minWidth: GPUTableMetrics.vram)
                        gpuValue(VitalsUnit.temperature.format(reading.gpuTemperature(id)),
                                 minWidth: GPUTableMetrics.temperature)
                        gpuValue(VitalsUnit.temperature.format(reading.gpuHotspot(id)),
                                 minWidth: GPUTableMetrics.hotspot)
                        gpuValue(VitalsUnit.temperature.format(reading.gpuMemoryTemperature(id)),
                                 minWidth: GPUTableMetrics.memoryTemperature)
                        gpuValue(VitalsUnit.temperature.format(reading.gpuHotspotDelta(id)),
                                 minWidth: GPUTableMetrics.delta)
                        gpuValue(VitalsUnit.watts.format(number(reading.gpus[id]?["p"])),
                                 minWidth: GPUTableMetrics.power)
                    }.font(.caption).monospacedDigit()
                    if id != ids.last { Divider() }
                }
            }
            .containerRelativeFrame(.horizontal) { width, _ in max(width, 800) }
            }
        }
        .padding(.top, 2)
    }

    private func gpuTitle(_ id: String, _ reading: Reading) -> String {
        let label = text(reading.gpus[id]?["n"])
        let suffix = " " + id
        let model = label.hasSuffix(suffix) ? String(label.dropLast(suffix.count)) : label
        return model.isEmpty ? "GPU \(id)" : "GPU \(id) · \(model)"
    }

    private func vramDetail(_ reading: Reading, _ id: String) -> String {
        guard let used = number(reading.gpus[id]?["mu"]), let total = number(reading.gpus[id]?["mt"]),
              total > 0 else { return "—" }
        return measure(used / 1024, "") + " / " + VitalsUnit.capacity.format(total / 1024)
    }

    private func tile(_ title: String, _ icon: String, _ color: Color, _ unit: VitalsUnit,
                      _ value: Double?, detail: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: icon).font(.caption.weight(.medium)).foregroundStyle(color)
            Text(unit.format(value)).font(.system(.title3, design: .rounded, weight: .semibold)).monospacedDigit()
            if let detail {
                Text(detail).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .lineLimit(1).minimumScaleFactor(0.74)
        .frame(minWidth: 124, maxWidth: .infinity, minHeight: 54, alignment: .topLeading)
        .padding(10)
        .background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
    }
}