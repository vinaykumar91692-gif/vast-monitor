import SwiftUI

/// GPU power limits and fan control — shared logic for the Vitals page (same cards on every app).
extension Dashboard {
    var directAgent: DirectAgent? {
        if case let .direct(agent, _) = vitalsSource { return agent }
        return nil
    }

    var controlsSourceKey: String { vitalsSource.map { $0.label + $0.address } ?? "" }

    func loadControls() async {
        guard let source = vitalsSource else { return }
        let key = controlsSourceKey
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
                guard controlsSourceKey == key else { return }
                self.powerState = powerState
                self.fansState = fansState
                controlsError = ""
            } catch is CancellationError {
                return
            } catch {
                guard controlsSourceKey == key else { return }
                powerState = nil
                fansState = nil
                controlsError = error.localizedDescription
            }
        }
    }

    func applyPower(index: Int, watts: Double) async {
        await changePower(["index": index, "watts": watts.rounded()])
    }

    func resetPower(index: Int) async {
        await changePower(["index": index, "default": true])
    }

    private func changePower(_ body: Row) async {
        guard !controlsBusy else { return }
        if case .demo = vitalsSource, var state = powerState {
            let index = integer(body["index"]) ?? -1
            if let position = state.gpus.firstIndex(where: { $0.index == index }) {
                let gpu = state.gpus[position]
                let limit = (body["default"] as? Bool == true) ? gpu.defaultLimit : (number(body["watts"]) ?? gpu.limit)
                state.gpus[position] = PowerGPU(index: gpu.index, name: gpu.name, limit: limit,
                                                defaultLimit: gpu.defaultLimit, min: gpu.min, max: gpu.max, draw: gpu.draw)
                powerState = state
            }
            return
        }
        guard let agent = directAgent else { return }
        let key = controlsSourceKey
        controlsBusy = true
        defer { controlsBusy = false }
        do {
            let state = try await agent.setPower(body)
            guard controlsSourceKey == key else { return }
            powerState = state
            controlsError = ""
        } catch {
            controlsError = error.localizedDescription
        }
    }

    func setFan(id: String, mode: String, percent: Double? = nil) async {
        guard !controlsBusy else { return }
        if case .demo = vitalsSource, var state = fansState {
            if let position = state.fans.firstIndex(where: { $0.id == id }) {
                let fan = state.fans[position]
                state.fans[position] = FanControl(id: fan.id, kind: fan.kind, title: fan.title, detail: fan.detail,
                                                  percent: mode == "manual" ? (percent ?? fan.percent) : fan.percent,
                                                  min: fan.min, max: fan.max, rpm: fan.rpm, mode: mode)
                fansState = state
            }
            return
        }
        guard let agent = directAgent else { return }
        var body: Row = ["id": id, "mode": mode]
        if let percent { body["percent"] = percent.rounded() }
        let key = controlsSourceKey
        controlsBusy = true
        defer { controlsBusy = false }
        do {
            let state = try await agent.setFan(body)
            guard controlsSourceKey == key else { return }
            fansState = state
            controlsError = ""
        } catch {
            controlsError = error.localizedDescription
        }
    }
}

private func wattsText(_ value: Double) -> String { "\(Int(value.rounded())) W" }

@MainActor struct PowerLimitsCard: View {
    @ObservedObject var store: Dashboard
    @State private var drafts: [Int: Double] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("GPU power limits").font(.headline)
                Spacer()
                if store.controlsBusy { ProgressView().controlSize(.small) }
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
                    ), in: lower...upper, step: 5) { Text("Power limit") }
                        .labelsHidden().controlSize(.small)
                    Button("Apply") {
                        let watts = drafts[gpu.index] ?? gpu.limit
                        Task {
                            await store.applyPower(index: gpu.index, watts: watts)
                            if store.controlsError.isEmpty { drafts[gpu.index] = nil }
                        }
                    }
                    .buttonStyle(.borderedProminent).controlSize(.small)
                    .disabled(!changed || store.controlsBusy)
                    Button("Reset") {
                        Task {
                            await store.resetPower(index: gpu.index)
                            if store.controlsError.isEmpty { drafts[gpu.index] = nil }
                        }
                    }
                    .buttonStyle(.bordered).controlSize(.small)
                    .disabled(atDefault || store.controlsBusy)
                }
            }
        }
    }
}

@MainActor struct FansCard: View {
    @ObservedObject var store: Dashboard
    @State private var drafts: [String: Double] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if case .beszel = store.vitalsSource {
                Text("Power and fan controls need a Direct agent host.")
                    .font(.callout).foregroundStyle(.secondary)
            } else if let state = store.fansState {
                if state.fans.isEmpty {
                    Text("No fan sensors reported.").font(.callout).foregroundStyle(.secondary)
                } else {
                    ForEach(Array(state.fans.enumerated()), id: \.element.id) { index, fan in
                        if index > 0 { Divider() }
                        row(fan, control: state.control)
                    }
                }
                if !state.control, !state.reason.isEmpty {
                    Text(state.reason).font(.caption).foregroundStyle(.secondary)
                }
                if !store.controlsError.isEmpty {
                    Text(store.controlsError).font(.caption).foregroundStyle(.orange)
                }
            } else {
                Text(store.controlsError.isEmpty ? "Reading host fans…" : store.controlsError)
                    .font(.callout).foregroundStyle(store.controlsError.isEmpty ? Color.secondary : Color.orange)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .panel()
    }

    @ViewBuilder private func row(_ fan: FanControl, control: Bool) -> some View {
        let manual = fan.mode == "manual"
        let lower = min(fan.min, fan.max)
        let upper = max(fan.min, fan.max)
        let value = drafts[fan.id] ?? fan.percent ?? lower
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(fan.title).font(.callout.weight(.medium)).lineLimit(1)
                if !fan.detail.isEmpty {
                    Text(fan.detail).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            if fan.controllable {
                if control {
                    Picker("Fan mode", selection: Binding(
                        get: { manual ? "manual" : "auto" },
                        set: { mode in
                            let current = manual ? "manual" : "auto"
                            guard mode != current else { return }
                            Task {
                                var percent: Double?
                                if mode == "manual" {
                                    percent = min(upper, max(lower, (drafts[fan.id] ?? fan.percent ?? lower).rounded()))
                                }
                                await store.setFan(id: fan.id, mode: mode, percent: percent)
                                drafts[fan.id] = nil
                            }
                        }
                    )) {
                        Text("Auto").tag("auto")
                        Text("Manual").tag("manual")
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 116)
                    Slider(value: Binding(
                        get: { drafts[fan.id] ?? fan.percent ?? lower },
                        set: { drafts[fan.id] = ($0 / 5).rounded() * 5 }
                    ), in: lower...upper, step: 5, onEditingChanged: { editing in
                        guard !editing, manual else { return }
                        let percent = (drafts[fan.id] ?? fan.percent ?? lower).rounded()
                        Task {
                            await store.setFan(id: fan.id, mode: "manual", percent: percent)
                            drafts[fan.id] = nil
                        }
                    }, label: { Text("Fan speed") })
                        .labelsHidden().frame(width: 130).controlSize(.small)
                        .disabled(!manual || store.controlsBusy)
                    Text("\(Int(value.rounded())) %").font(.callout).monospacedDigit()
                        .frame(width: 44, alignment: .trailing)
                } else {
                    Text("\(Int((fan.percent ?? lower).rounded())) %").font(.callout).monospacedDigit()
                        .frame(minWidth: 44, alignment: .trailing)
                }
            } else {
                Text("Read only").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
