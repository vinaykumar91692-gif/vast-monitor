import SwiftUI

/// GPU power limits and fan control live on the Controls page (same page on every app).
extension Dashboard {
    var directAgent: DirectAgent? {
        if case let .direct(agent, _) = vitalsSource { return agent }
        return nil
    }

    var controlsSourceKey: String { vitalsSource.map { $0.label + $0.address } ?? "" }

    private func nextControlsRevision() -> UInt64 {
        controlsRevision &+= 1
        return controlsRevision
    }

    private func beginControlsChange(_ row: String) -> UInt64 {
        let revision = nextControlsRevision()
        controlsBusyKey = row
        return revision
    }

    private func endControlsChange(_ revision: UInt64) {
        if controlsRevision == revision { controlsBusyKey = "" }
    }

    func loadControls() async {
        guard let source = vitalsSource, controlsBusyKey.isEmpty, !controlsDragging else { return }
        let revision = nextControlsRevision()
        switch source {
        case .demo:
            if powerState == nil || fansState == nil {
                powerState = DemoData.powerState
                fansState = DemoData.fansState
            }
            controlsError = ""
        case .beszel:
            powerState = nil
            fansState = nil
            controlsError = ""
        case let .direct(agent, _):
            do {
                async let power = agent.power()
                async let fans = agent.fans()
                let (powerState, fansState) = try await (power, fans)
                guard controlsRevision == revision, !Task.isCancelled, !controlsDragging else { return }
                controlsRefreshError = ""
                self.powerState = powerState
                self.fansState = fansState
            } catch is CancellationError {
                return
            } catch {
                guard controlsRevision == revision, !Task.isCancelled, !controlsDragging else { return }
                controlsRefreshError = error.localizedDescription
            }
        }
    }

    func applyPower(index: Int, watts: Double) async -> Bool {
        await changePower(["index": index, "watts": watts.rounded()], key: "power\(index)")
    }

    func resetPower(index: Int) async -> Bool {
        await changePower(["index": index, "default": true], key: "power\(index)")
    }

    private func changePower(_ body: Row, key: String) async -> Bool {
        guard controlsBusyKey.isEmpty else { return false }
        if case .demo = vitalsSource, var state = powerState {
            let index = integer(body["index"]) ?? -1
            if let position = state.gpus.firstIndex(where: { $0.index == index }) {
                let gpu = state.gpus[position]
                let limit = (body["default"] as? Bool == true) ? gpu.defaultLimit : (number(body["watts"]) ?? gpu.limit)
                state.gpus[position] = PowerGPU(index: gpu.index, name: gpu.name, limit: limit,
                                                defaultLimit: gpu.defaultLimit, min: gpu.min, max: gpu.max, draw: gpu.draw)
                powerState = state
                return true
            }
            return false
        }
        guard let agent = directAgent else { return false }
        let revision = beginControlsChange(key)
        defer { endControlsChange(revision) }
        do {
            let state = try await agent.setPower(body)
            guard controlsRevision == revision else { return false }
            powerState = state
            controlsError = ""
            return true
        } catch {
            if controlsRevision == revision { controlsError = error.localizedDescription }
            return false
        }
    }

    /// One slider per GPU drives every fan of that GPU; the agent applies the speed to all of them.
    func setGpuFans(gpu: Int, mode: String, percent: Double? = nil) async {
        var body: Row = ["gpu": gpu, "mode": mode]
        if let percent { body["percent"] = percent.rounded() }
        await changeFans(body, key: "gpu\(gpu)")
    }

    private func changeFans(_ body: Row, key busyKey: String) async {
        guard controlsBusyKey.isEmpty else { return }
        if case .demo = vitalsSource, var state = fansState {
            let target = text(body["id"])
            let group = integer(body["gpu"])
            let mode = text(body["mode"])
            let percent = number(body["percent"])
            for position in state.fans.indices {
                let fan = state.fans[position]
                let matches = group.map { fanGPUIndex(fan) == $0 } ?? (fan.id == target)
                guard matches else { continue }
                state.fans[position] = FanControl(id: fan.id, title: fan.title, detail: fan.detail,
                                                  percent: mode == "manual" ? (percent ?? fan.percent) : fan.percent,
                                                  min: fan.min, max: fan.max, rpm: fan.rpm, mode: mode)
            }
            fansState = state
            return
        }
        guard let agent = directAgent else { return }
        let revision = beginControlsChange(busyKey)
        defer { endControlsChange(revision) }
        do {
            let state = try await agent.setFan(body)
            guard controlsRevision == revision else { return }
            fansState = state
            controlsError = ""
        } catch {
            if controlsRevision == revision { controlsError = error.localizedDescription }
        }
    }
}

private func wattsText(_ value: Double) -> String { "\(Int(value.rounded())) W" }

/// GPU index of a GPU fan ("gpu0/fan1" → 0).
func fanGPUIndex(_ fan: FanControl) -> Int? {
    guard fan.id.hasPrefix("gpu"), let head = fan.id.split(separator: "/").first else { return nil }
    return Int(head.dropFirst(3))
}

@MainActor struct ControlsPage: View {
    @ObservedObject var store: Dashboard
    let connect: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 19) {
            header
            if !store.restoreWarning.isEmpty {
                Text(store.restoreWarning).font(.callout).foregroundStyle(.orange)
            }
            if store.vitalsSource != nil {
                if !store.controlsRefreshError.isEmpty {
                    Text("Could not refresh controls. \(store.controlsRefreshError)")
                        .font(.callout).foregroundStyle(.orange)
                }
                PowerLimitsCard(store: store).id(store.controlsSourceKey)
                FansCard(store: store).id(store.controlsSourceKey)
            } else if store.loadingHost {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Restoring saved host connection…").foregroundStyle(.secondary)
                }.panel()
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Connect a host to control GPU power limits and fan speeds.")
                        .font(.callout).foregroundStyle(.secondary)
                    Text("Controls work with a Direct agent host that has the control helper enabled.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .panel()
            }
        }
        .onDisappear { store.controlsDragging = false }
        .task(id: store.controlsSourceKey) {
            guard store.vitalsSource != nil else { return }
            await store.loadControls()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                if Task.isCancelled { return }
                await store.loadControls()
            }
        }
    }

    private var header: some View {
        HStack(spacing: 13) {
            Image(systemName: "server.rack")
                .font(.title3.weight(.medium)).frame(width: 42, height: 42)
                .background(Color.secondary.opacity(0.16), in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 4) {
                Text(store.vitalsSource?.name ?? store.savedHosts.first { $0.id == store.selectedHost }?.name ?? "Host controls")
                    .font(.title3.weight(.semibold))
                if let source = store.vitalsSource {
                    HStack(spacing: 7) {
                        Text("\(source.label) · \(source.address)")
                        if let sample = store.reading ?? store.archivedReadings.last {
                            Text("·").accessibilityHidden(true)
                            Text(sample.date, format: .dateTime.hour().minute().second())
                                .monospacedDigit()
                        }
                    }.font(.caption).foregroundStyle(.secondary)
                } else {
                    Text(store.loadingHost ? "Restoring saved host connection…" :
                         store.vitalsNeedsApproval ? "Keychain approval required" :
                         store.savedVitals ? "Last selected host" : "Connect a host to control GPU power limits and fan speeds.")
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
            if store.vitalsSource != nil {
                let status = controlsStatus(store)
                ControlsStatusChip(label: status.label, color: status.color)
                Menu {
                    Button("Add or update host", action: connect)
                    Button("Forget this host", role: .destructive) { Task { await store.disconnectVitals() } }
                } label: {
                    Label("Host connection", systemImage: "ellipsis.circle")
                        .labelStyle(.iconOnly)
                }
                .menuIndicator(.hidden)
                .help("Host connection")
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
}

@MainActor private func controlsStatus(_ store: Dashboard) -> (label: String, color: Color) {
    if let last = store.ticks.last, last.date.timeIntervalSinceNow >= -15 { return ("Live", .moss) }
    if let last = store.ticks.last ?? store.history.last {
        return last.date.timeIntervalSinceNow >= -180 ? ("1 min samples", .secondary) : ("Stale", .orange)
    }
    return ("Waiting for readings", .orange)
}

private struct ControlsStatusChip: View {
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

@MainActor struct PowerLimitsCard: View {
    @ObservedObject var store: Dashboard
    @State private var drafts: [Int: Double] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("GPU power limits").font(.headline)
                Spacer()
            }
            if case .beszel = store.vitalsSource {
                Text("Power and fan controls need a Direct agent host.")
                    .font(.callout).foregroundStyle(.secondary)
            } else if let state = store.powerState {
                if state.gpus.isEmpty {
                    Text("No GPU power limits reported.").font(.callout).foregroundStyle(.secondary)
                } else {
                    ForEach(Array(state.gpus.enumerated()), id: \.element.id) { index, gpu in
                        if index > 0 { Divider() }
                        row(gpu, control: state.control)
                    }
                }
                if !state.control, !state.reason.isEmpty {
                    Text(state.reason).font(.caption).foregroundStyle(.secondary)
                }
                if !store.controlsError.isEmpty {
                    Text(store.controlsError).font(.caption).foregroundStyle(.orange)
                }
            } else {
                Text(store.controlsError.isEmpty ? "Reading GPU power limits…" : store.controlsError)
                    .font(.callout).foregroundStyle(store.controlsError.isEmpty ? Color.secondary : Color.orange)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .panel()
    }

    @ViewBuilder private func row(_ gpu: PowerGPU, control: Bool) -> some View {
        let busy = store.controlsBusy
        let value = drafts[gpu.index] ?? gpu.limit
        let changed = abs(value - gpu.limit) >= 0.5
        let atDefault = abs(gpu.limit - gpu.defaultLimit) < 0.5
        let lower = min(gpu.min, gpu.max)
        let upper = max(gpu.min, gpu.max)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("GPU \(gpu.index) · \(gpu.name)").font(.callout.weight(.medium)).lineLimit(1)
                    Text("Limit \(wattsText(gpu.limit)) · Default \(wattsText(gpu.defaultLimit)) · Range \(Int(gpu.min.rounded()))–\(Int(gpu.max.rounded())) W")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Text(wattsText(value)).font(.callout.weight(.semibold)).monospacedDigit()
            }
            if control {
                HStack(spacing: 10) {
                    Slider(value: Binding(
                        get: { drafts[gpu.index] ?? gpu.limit },
                        set: { drafts[gpu.index] = ($0 / 5).rounded() * 5 }
                    ), in: lower...upper, onEditingChanged: { store.controlsDragging = $0 }) { Text("Power limit") }
                        .labelsHidden().controlSize(.small).disabled(busy)
                    Button("Apply") {
                        let watts = drafts[gpu.index] ?? gpu.limit
                        Task {
                            if await store.applyPower(index: gpu.index, watts: watts) { drafts[gpu.index] = nil }
                        }
                    }
                    .buttonStyle(.borderedProminent).controlSize(.small)
                    .disabled(!changed || busy)
                    Button("Reset") {
                        Task {
                            if await store.resetPower(index: gpu.index) { drafts[gpu.index] = nil }
                        }
                    }
                    .buttonStyle(.bordered).controlSize(.small)
                    .disabled(atDefault || busy)
                }
            }
        }
    }
}

@MainActor struct FansCard: View {
    @ObservedObject var store: Dashboard
    @Environment(\.monitorTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("controls.showRpm") private var showRpm = true

    private var accent: Color { theme.colors(dark: colorScheme == .dark).accent }
    @State private var drafts: [String: Double] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("GPU fans").font(.headline)
                Spacer()
                Text("Show RPM").font(.caption).foregroundStyle(.secondary)
                Button(showRpm ? "On" : "Off") { showRpm.toggle() }
                    .buttonStyle(.borderedProminent).controlSize(.small)
                    .tint(showRpm ? accent : Color.secondary.opacity(0.55))
                    .accessibilityLabel("Show RPM")
            }
            if case .beszel = store.vitalsSource {
                Text("Power and fan controls need a Direct agent host.")
                    .font(.callout).foregroundStyle(.secondary)
            } else if let state = store.fansState {
                let grouped = Dictionary(grouping: state.fans) { fanGPUIndex($0) ?? 0 }
                let gpuKeys = grouped.keys.sorted()
                if state.fans.isEmpty {
                    Text("No GPU fans reported.").font(.callout).foregroundStyle(.secondary)
                } else {
                    ForEach(Array(gpuKeys.enumerated()), id: \.element) { position, key in
                        if position > 0 { Divider() }
                        gpuRow(key, grouped[key] ?? [], control: state.control)
                    }
                }
                if !state.control, !state.reason.isEmpty {
                    Text(state.reason).font(.caption).foregroundStyle(.secondary)
                }
                if !store.controlsError.isEmpty {
                    Text(store.controlsError).font(.caption).foregroundStyle(.orange)
                }
            } else {
                Text(store.controlsError.isEmpty ? "Reading GPU fans…" : store.controlsError)
                    .font(.callout).foregroundStyle(store.controlsError.isEmpty ? Color.secondary : Color.orange)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .panel()
    }

    @ViewBuilder private func gpuRow(_ index: Int, _ fans: [FanControl], control: Bool) -> some View {
        let busy = store.controlsBusy
        let manual = fans.contains { $0.mode == "manual" }
        let lower = min(fans.compactMap(\.min).max() ?? 0, fans.compactMap(\.max).min() ?? 100)
        let upper = max(fans.compactMap(\.min).max() ?? 0, fans.compactMap(\.max).min() ?? 100)
        let percents = fans.compactMap(\.percent)
        let mean = percents.isEmpty ? lower : percents.reduce(0, +) / Double(percents.count)
        let draftKey = "gpu\(index)"
        let value = min(upper, max(lower, drafts[draftKey] ?? mean))
        let model = fans.first?.detail ?? ""
        let rpms = fans.compactMap(\.rpm)
        let rpmText = rpms.isEmpty ? nil : "\(Int((rpms.reduce(0, +) / Double(rpms.count)).rounded())) RPM"
        HStack(spacing: 10) {
            Text(model.isEmpty ? "GPU \(index)" : "GPU \(index) · \(model)").font(.callout.weight(.medium)).lineLimit(1)
            Spacer(minLength: 8)
            if control {
            Picker("GPU fan mode", selection: Binding(
                get: { manual ? "manual" : "auto" },
                set: { mode in
                    guard mode != (manual ? "manual" : "auto") else { return }
                    Task {
                        var percent: Double?
                        if mode == "manual" { percent = min(upper, max(lower, (drafts[draftKey] ?? mean).rounded())) }
                        await store.setGpuFans(gpu: index, mode: mode, percent: percent)
                        drafts[draftKey] = nil
                    }
                }
            )) {
                Text("Auto").tag("auto")
                Text("Manual").tag("manual")
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 116).disabled(busy)
            Slider(value: Binding(
                get: { min(upper, max(lower, drafts[draftKey] ?? mean)) },
                set: { drafts[draftKey] = ($0 / 5).rounded() * 5 }
            ), in: lower...upper, onEditingChanged: { editing in
                store.controlsDragging = editing
                guard !editing, manual else { return }
                let percent = min(upper, max(lower, (drafts[draftKey] ?? mean).rounded()))
                Task {
                    await store.setGpuFans(gpu: index, mode: "manual", percent: percent)
                    drafts[draftKey] = nil
                }
            }, label: { Text("GPU fan speed") })
                .labelsHidden().frame(width: 130).controlSize(.small)
                .disabled(!manual || busy)
            }
            Text("\(Int(value.rounded())) %").font(.callout).monospacedDigit()
                .frame(minWidth: 42, alignment: .trailing)
            if showRpm {
                Text(verbatim: rpmText ?? "—").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    .frame(minWidth: 62, alignment: .trailing)
            }
        }
    }
}
