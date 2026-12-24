import SwiftUI

/// One row of the Overview "Hosts" panel (every saved host, selected or not).
struct HostRow: Identifiable {
    enum State: Equatable { case live, stale, unreachable, connecting }

    let id: String
    let name: String
    let address: String
    let selected: Bool
    let reading: Reading?
    let error: String

    static let liveWindow: TimeInterval = 45

    var state: State {
        if let reading {
            if -reading.date.timeIntervalSinceNow <= Self.liveWindow { return .live }
            return error.isEmpty ? .stale : .unreachable
        }
        return error.isEmpty ? .connecting : .unreachable
    }

    var statusLabel: String {
        switch state {
        case .live: return "Live"
        case .stale: return "Stale"
        case .unreachable: return "Unreachable"
        case .connecting: return "Connecting"
        }
    }

    var statusColor: Color {
        switch state {
        case .live: return .moss
        case .stale, .connecting: return .orange
        case .unreachable: return .red
        }
    }
}

/// Polls the latest reading of every saved host except the selected one (which has its own live feed),
/// so the Overview and the alerts cover all hosts. Read-only; uses the same pinned, authenticated agent API.
@MainActor final class HostFleet: ObservableObject {
    struct Entry {
        var name: String
        var reading: Reading?
        var error = ""
    }

    @Published private(set) var entries = [String: Entry]()
    private var task: Task<Void, Never>?
    private var signature = ""

    static let interval: UInt64 = 15_000_000_000

    func start(hosts: [SavedHost], excluding selected: String?) {
        let targets = hosts.filter { $0.id != selected }
        let next = targets.map { $0.id + "|" + $0.fingerprint }.joined(separator: ",")
        guard next != signature || task == nil else { return }
        stop()
        signature = next
        entries = entries.filter { id, _ in targets.contains { $0.id == id } }
        guard !targets.isEmpty else { return }
        task = Task { [weak self] in
            var agents = [String: DirectAgent]()
            for host in targets {
                if let endpoint = try? AgentEndpoint(ip: host.ip, port: host.port),
                   let agent = try? DirectAgent(endpoint: endpoint, fingerprint: host.fingerprint, token: host.secret) {
                    agents[host.id] = agent
                }
            }
            while !Task.isCancelled {
                await withTaskGroup(of: (SavedHost, Result<(name: String, reading: Reading), Error>).self) { group in
                    for host in targets {
                        guard let agent = agents[host.id] else {
                            self?.apply(host, .failure(Problem("Invalid saved connection for this host.")))
                            continue
                        }
                        group.addTask {
                            do { return (host, .success(try await agent.latest())) }
                            catch { return (host, .failure(error)) }
                        }
                    }
                    for await (host, result) in group {
                        guard !Task.isCancelled else { return }
                        self?.apply(host, result)
                    }
                }
                self?.evaluateAlerts(targets)
                try? await Task.sleep(nanoseconds: Self.interval)
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        signature = ""
    }

    private func apply(_ host: SavedHost, _ result: Result<(name: String, reading: Reading), Error>) {
        var entry = entries[host.id] ?? Entry(name: host.name.isEmpty ? host.address : host.name)
        switch result {
        case let .success(sample):
            entry.name = sample.name
            entry.reading = sample.reading
            entry.error = ""
        case let .failure(error):
            entry.error = error.localizedDescription
        }
        entries[host.id] = entry
    }

    private func evaluateAlerts(_ targets: [SavedHost]) {
        let live = targets.compactMap { host -> (id: String, name: String, reading: Reading)? in
            guard let entry = entries[host.id], let reading = entry.reading,
                  -reading.date.timeIntervalSinceNow <= HostRow.liveWindow else { return nil }
            return (host.id, entry.name, reading)
        }
        AnomalyNotifier.shared.evaluateFleet(live)
    }

    /// Alerts for every polled host with a fresh reading (shown on the Alerts page).
    func alerts(rules: AlertRules) -> [HostAlert] {
        entries.sorted { $0.key < $1.key }.flatMap { id, entry -> [HostAlert] in
            guard let reading = entry.reading, -reading.date.timeIntervalSinceNow <= HostRow.liveWindow else { return [] }
            return reading.hostAlerts(rules: rules, prefix: "fleet.\(id).").map {
                HostAlert(key: $0.key, host: entry.name, message: $0.message)
            }
        }
    }
}

struct HostAlert {
    let key: String
    let host: String
    let message: String
}

extension Reading {
    /// Host-level threshold alerts shared by the notifier and the Alerts page (messages carry no host name).
    func hostAlerts(rules: AlertRules, prefix: String) -> [(key: String, message: String)] {
        var found = [(key: String, message: String)]()
        let hottest = gpus.keys.compactMap { gpuTemperature($0) }.max()
        if let hottest, hottest >= rules.gpuTemperature {
            found.append((prefix + "gpu.temperature", "GPU at \(String(format: "%.0f", hottest))°C"))
        }
        for alert in gpuThermalAlerts(hotspotThreshold: rules.gpuHotspot, memoryThreshold: rules.gpuMemoryTemperature) {
            found.append((prefix + "gpu.\(alert.gpuID).\(alert.sensor.rawValue)",
                          "GPU \(alert.gpuID) \(alert.sensor.rawValue) at \(String(format: "%.1f", alert.temperature))°C"))
        }
        if let cpu, cpu >= rules.cpu { found.append((prefix + "cpu", "CPU at \(String(format: "%.0f", cpu))%")) }
        if let ramPercent, ramPercent >= rules.memory {
            found.append((prefix + "ram", "RAM at \(String(format: "%.0f", ramPercent))%"))
        }
        if let diskPercent, diskPercent >= rules.disk {
            found.append((prefix + "disk", "root disk at \(String(format: "%.0f", diskPercent))%"))
        }
        return found
    }
}

/// Overview panel: one row per saved host with the headline vitals. Shown when two or more hosts are saved.
@MainActor struct HostsPanel: View {
    @ObservedObject var store: Dashboard
    let open: (HostRow) -> Void

    private enum Column {
        static let host: CGFloat = 190, status: CGFloat = 104, value: CGFloat = 78, updated: CGFloat = 86
    }

    var body: some View {
        let rows = store.hostRows
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Label("Hosts", systemImage: "server.rack").font(.headline)
                Text("\(rows.count) saved").font(.subheadline).foregroundStyle(.secondary)
                Spacer()
            }
            ScrollView(.horizontal) {
                VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 16) {
                        Text("Host").frame(minWidth: Column.host, maxWidth: .infinity, alignment: .leading)
                        Text("Status").frame(width: Column.status, alignment: .leading)
                        header("CPU"); header("RAM"); header("GPU"); header("GPU temp"); header("Power"); header("Root disk")
                        Text("Updated").frame(width: Column.updated, alignment: .trailing)
                    }.font(.caption).foregroundStyle(.secondary)
                    Divider()
                    ForEach(rows) { row in
                        Button { open(row) } label: { line(row) }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(row.name), \(row.statusLabel). Open vitals")
                        if row.id != rows.last?.id { Divider() }
                    }
                }
                .containerRelativeFrame(.horizontal) { width, _ in max(width, 820) }
            }
        }
        .panel()
    }

    private func header(_ title: String) -> some View {
        Text(title).lineLimit(1).frame(width: Column.value, alignment: .trailing)
    }

    private func cell(_ value: String) -> some View {
        Text(value).lineLimit(1).monospacedDigit().frame(width: Column.value, alignment: .trailing)
    }

    private func line(_ row: HostRow) -> some View {
        let reading = row.reading
        let powers = reading?.gpus.values.compactMap { number($0["p"]) } ?? []
        let hottest = reading.flatMap { sample in sample.gpus.keys.compactMap { sample.gpuTemperature($0) }.max() }
        return HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(row.name).font(.callout.weight(.semibold)).lineLimit(1)
                    if row.selected { Image(systemName: "checkmark.circle.fill").font(.caption).foregroundStyle(Color.moss) }
                }
                Text(row.address).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }.frame(minWidth: Column.host, maxWidth: .infinity, alignment: .leading)
            VitalsStatus(label: row.statusLabel, color: row.statusColor)
                .frame(width: Column.status, alignment: .leading)
                .help(row.error)
            cell(VitalsUnit.percent.format(reading?.cpu))
            cell(VitalsUnit.percent.format(reading?.ramPercent))
            cell(VitalsUnit.percent.format(reading?.peakGPU))
            cell(VitalsUnit.temperature.format(hottest))
            cell(VitalsUnit.watts.format(powers.isEmpty ? nil : powers.reduce(0, +)))
            cell(VitalsUnit.percent.format(reading?.diskPercent))
            Text(reading.map { $0.date.formatted(date: .omitted, time: .shortened) } ?? "—")
                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                .frame(width: Column.updated, alignment: .trailing)
        }
        .font(.callout)
        .contentShape(Rectangle())
    }
}

/// Compact glass capsule host-picker trigger + searchable vertical popover (scales to many hosts).
@MainActor struct HostSwitcherPicker: View {
    @ObservedObject var store: Dashboard
    @State private var open = false
    @State private var query = ""
    @Environment(\.monitorTheme) private var theme
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let rows = store.hostRows
        if rows.count > 1, let active = rows.first(where: \.selected) ?? rows.first {
            let dark = scheme == .dark
            Button {
                query = ""
                open.toggle()
            } label: {
                HStack(spacing: 7) {
                    Circle()
                        .fill(active.statusColor)
                        .frame(width: 7, height: 7)
                    Text(active.name)
                        .font(.system(size: 12.5, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: 160, alignment: .leading)
                    Text("\(rows.count)")
                        .font(.system(size: 10.5, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.secondary.opacity(dark ? 0.22 : 0.16), in: Capsule())
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 11)
                .frame(height: 30)
                .background(Color.secondary.opacity(dark ? 0.16 : 0.11), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.secondary.opacity(dark ? 0.26 : 0.18), lineWidth: 1))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(store.connecting)
            .help("Switch host (\(rows.count) saved)")
            .accessibilityLabel("Switch host, \(active.name), \(rows.count) saved")
            .popover(isPresented: $open, arrowEdge: .bottom) {
                popoverContent(rows: rows)
            }
        }
    }

    @ViewBuilder
    private func popoverContent(rows: [HostRow]) -> some View {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = needle.isEmpty ? rows : rows.filter {
            $0.name.lowercased().contains(needle) || $0.address.lowercased().contains(needle)
        }
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("Search hosts…", text: $query)
                    .textFieldStyle(.plain)
                    .font(.callout)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
            Divider()
            if filtered.isEmpty {
                Text("No hosts match this filter.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 16)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(filtered) { host in
                            Button {
                                open = false
                                Task { await store.selectHost(host.id) }
                            } label: {
                                HStack(spacing: 9) {
                                    Circle()
                                        .fill(host.statusColor)
                                        .frame(width: 7, height: 7)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(host.name)
                                            .font(.callout.weight(host.selected ? .semibold : .medium))
                                            .lineLimit(1)
                                        Text(host.address)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 8)
                                    if let detail = summary(for: host) {
                                        Text(detail)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .monospacedDigit()
                                            .lineLimit(1)
                                    }
                                    if host.selected {
                                        Image(systemName: "checkmark")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(Color.moss)
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(host.selected ? Color.secondary.opacity(0.14) : Color.clear,
                                            in: RoundedRectangle(cornerRadius: 9))
                                .contentShape(RoundedRectangle(cornerRadius: 9))
                            }
                            .buttonStyle(.plain)
                            .help(host.error.isEmpty ? "\(host.address) · \(host.statusLabel)" : host.error)
                        }
                    }
                }
                .frame(maxHeight: 280)
            }
        }
        .padding(12)
        .frame(width: 330)
    }

    private func summary(for host: HostRow) -> String? {
        guard let reading = host.reading else { return host.statusLabel }
        if !reading.gpus.isEmpty {
            let hottest = reading.gpus.keys.compactMap { reading.gpuTemperature($0) }.max()
            let count = reading.gpus.count
            let gpus = "\(count) GPU\(count == 1 ? "" : "s")"
            return hottest.map { "\(gpus) · \(Int($0.rounded()))°C" } ?? gpus
        }
        return reading.cpu.map { "CPU \(Int($0.rounded()))%" }
    }
}
