import SwiftUI

private let cpuColor = Color(red: 0.39, green: 0.65, blue: 0.96)
private let memoryColor = Color(red: 0.31, green: 0.71, blue: 0.58)
private let gpuColor = Color(red: 0.66, green: 0.57, blue: 0.96)
private let diskColor = Color(red: 0.35, green: 0.68, blue: 0.77)
private let dockerColor = Color(red: 0.95, green: 0.60, blue: 0.37)
private let fanColor = Color(red: 0.54, green: 0.68, blue: 0.79)
private let gpuColors = [gpuColor, cpuColor, memoryColor, dockerColor, .pink, .teal, .yellow, .indigo]

private let vitalsColumns = [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)]

@MainActor struct VitalPanel: View {
    @ObservedObject var store: Dashboard
    @Binding var hour: Bool
    let connect: () -> Void

    @State private var container: String?
    @State private var gpu: String?
    @State private var temperature: String?
    @State private var fan: String?

    private var live: Bool { !hour && !store.ticks.isEmpty }
    private var points: [Reading] { live ? store.ticks : store.history }
    private var sample: Reading? { points.last }
    private var latest: Reading? { store.reading }
    private var dockerPoints: [ContainerReading] {
        live ? store.ticks.compactMap(\.containers) : store.containerHistory
    }
    private var window: VitalsWindow {
        // Anchor the domain to the samples. A stalled stream keeps the same axes and data.
        VitalsWindow(end: sample?.date ?? dockerPoints.last?.date ?? Date(), live: live)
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
            if store.vitalsSource != nil {
                if !hour && !live && !store.history.isEmpty {
                    Text("Showing 1-minute history while waiting for live readings.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if !store.streamError.isEmpty && !hour {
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
                    Text(store.savedVitals ? "Last selected host" : "Connect a host to see system and container metrics.")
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
            if let source = store.vitalsSource {
                let status = status(for: store, live: live, hour: hour)
                VitalsStatus(label: status.label, color: status.color)
                Picker("Time range", selection: $hour) {
                    Text("Live").tag(false)
                    Text("1 hour").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 132)
                Menu {
                    if let url = source.beszelPage {
                        Link("Open in Beszel", destination: url)
                    }
                    Button("Add or update host", action: connect)
                    Button("Forget this host", role: .destructive) { store.disconnectVitals() }
                } label: {
                    Label("Vitals connection", systemImage: "ellipsis.circle")
                        .labelStyle(.iconOnly)
                }
                .menuIndicator(.hidden)
                .help("Vitals connection")
                .disabled(store.connecting)
            } else if store.connecting {
                Text("Reconnecting…").foregroundStyle(.secondary)
            } else if store.savedVitals {
                Button("Retry") { Task { await store.restoreVitals() } }
                Menu("Connection") {
                    Button("Add or update host", action: connect)
                    Button("Forget connection", role: .destructive) { store.disconnectVitals() }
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
        return chart("RAM usage", "memorychip", canShowCapacity ? .capacity : .percent, [
            hostSeries("Used memory", memoryColor) { canShowCapacity ? $0.ramUsed : $0.ramPercent }
        ], capacity: canShowCapacity ? capacity : nil)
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
                }
            }
        }
    }

    private func gpuReadings(_ reading: Reading) -> some View {
        let ids = gpuIDs.filter { reading.gpus[$0] != nil }
        let powers = ids.compactMap { number(reading.gpus[$0]?["p"]) }
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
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
            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 8) {
                GridRow {
                    Text("Device").frame(maxWidth: .infinity, alignment: .leading)
                    Text("Utilization")
                    Text("VRAM")
                    Text("Temperature")
                    Text("Power")
                }.font(.caption).foregroundStyle(.secondary)
                ForEach(ids, id: \.self) { id in
                    Divider().gridCellUnsizedAxes(.horizontal)
                    GridRow {
                        Text(gpuName(id)).lineLimit(1).help(gpuName(id))
                        Text(VitalsUnit.percent.format(number(reading.gpus[id]?["u"])))
                        Text(vramDetail(reading, id: id))
                        Text(VitalsUnit.temperature.format(reading.gpuTemperature(id)))
                        Text(VitalsUnit.watts.format(number(reading.gpus[id]?["p"])))
                    }.font(.callout).monospacedDigit()
                }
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
        return VStack(alignment: .leading, spacing: 11) {
            HStack {
                SectionLabel(title: "Docker", icon: "shippingbox")
                Spacer()
                if !containerNames.isEmpty {
                    filter("Docker container", all: "All containers", choices: containerNames, selection: $container) { $0 }
                }
            }
            if dockerPoints.isEmpty {
                Text(store.containerWarning.isEmpty ? "No container metrics reported in this range."
                     : store.containerWarning)
                    .font(.callout).foregroundStyle(.secondary).panel()
            } else if containerNames.isEmpty {
                Text("No containers reported in this range.")
                    .font(.callout).foregroundStyle(.secondary).panel()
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
                    containersCard
                }
            }
        }
    }

    private var containersCard: some View {
        let recent = dockerPoints.last?.items ?? []
        let items = recent.sorted { ($0.cpu ?? -1, $0.name) > ($1.cpu ?? -1, $1.name) }
        return VStack(alignment: .leading, spacing: 10) {
            Label("Containers reporting", systemImage: "shippingbox").font(.headline)
            Text(String(items.count)).font(.system(size: 23, weight: .semibold, design: .rounded))
                .monospacedDigit()
            if items.isEmpty {
                Text("No containers in the latest sample.").font(.callout).foregroundStyle(.secondary)
            } else {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                    GridRow {
                        Text("Container").frame(maxWidth: .infinity, alignment: .leading)
                        Text("CPU")
                        Text("RAM")
                    }.font(.caption).foregroundStyle(.secondary)
                    ForEach(Array(items.prefix(4).enumerated()), id: \.offset) { _, item in
                        GridRow {
                            Button(item.name) { container = item.name }
                                .buttonStyle(.plain).lineLimit(1)
                                .help("Show charts for " + item.name)
                            Text(VitalsUnit.percent.format(item.cpu)).monospacedDigit()
                            Text(VitalsUnit.capacity.format(item.memory)).monospacedDigit()
                        }.font(.callout)
                        Divider().gridCellUnsizedAxes(.horizontal)
                    }
                }
                if items.count > 4 {
                    Text("Choose a container above to see its charts.").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(height: 217, alignment: .topLeading)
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
                       capacity: Double? = nil) -> VitalsChart {
        VitalsChart(title: title, icon: icon, unit: unit, series: series, window: window, capacity: capacity,
                    reference: series.flatMap(\.samples).map(\.date).max().map { date in
                        title.hasPrefix("Docker") ? dockerPoints.last?.date ?? date : sample?.date ?? date
                    })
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

@MainActor private func status(for store: Dashboard, live: Bool, hour: Bool) -> (label: String, color: Color) {
    if !hour && store.streamPaused { return ("Reconnecting", .orange) }
    if live, let last = store.ticks.last, last.date.timeIntervalSinceNow >= -15 { return ("Live", .moss) }
    if live { return ("Stale", .orange) }
    if let last = store.history.last, last.date.timeIntervalSinceNow >= -180 {
        return (hour ? "1 min samples" : "History · connecting", .secondary)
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
                    let status = status(for: store, live: !store.ticks.isEmpty, hour: false)
                    VitalsStatus(label: status.label, color: status.color)
                    Button("View vitals", action: openVitals)
                } else {
                    Button("Connect host", action: connect)
                }
            }
            if store.vitalsSource != nil {
                if let reading = store.reading {
                    metrics(reading)
                } else {
                    Text("Waiting for readings from the host.").foregroundStyle(.secondary)
                }
            } else {
                Text("See CPU, RAM, GPUs, Docker and network activity from your host.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .panel()
    }

    private func metrics(_ reading: Reading) -> some View {
        let newestContainers = reading.containers ?? store.containerHistory.last
        let network = [reading.network(1), reading.network(0)].compactMap { $0 }
        return HStack(alignment: .top, spacing: 9) {
            tile("CPU", "cpu", cpuColor, .percent, reading.cpu)
            tile("RAM", "memorychip", memoryColor, .percent, reading.ramPercent,
                 detail: VitalsUnit.capacity.format(reading.ramUsed))
            tile("Busiest GPU", "gpu", gpuColor, .percent, reading.peakGPU,
                 detail: reading.gpus.isEmpty ? nil : "\(reading.gpus.count) GPUs")
            tile("Root disk", "internaldrive", diskColor, .percent, reading.diskPercent)
            tile("Network", "network", cpuColor, .rate, network.isEmpty ? nil : network.reduce(0, +),
                 detail: "Receive + send")
            tile("Docker", "shippingbox", dockerColor, .count, newestContainers.map { Double($0.items.count) },
                 detail: "Reporting")
        }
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
        .frame(maxWidth: .infinity, minHeight: 54, alignment: .topLeading)
        .padding(10)
        .background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
    }
}
