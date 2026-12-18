import SwiftUI

private func readingText(_ value: String) -> String { value.isEmpty ? "—" : value }

func machineDateLabel(_ date: Date?) -> String {
    date?.formatted(date: .abbreviated, time: .shortened) ?? "—"
}

@MainActor struct MachinesPage: View {
    @ObservedObject var store: Dashboard
    let inspect: (Machine) -> Void

    private var fleet: [Machine] { store.snapshot.machines }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 11) {
                HStack(spacing: 9) {
                    TextField("Search name, GPU, IP or ID", text: $store.query)
                        .textFieldStyle(.roundedBorder)
                    Picker("GPU model", selection: $store.gpuFilter) {
                        Text("Any GPU").tag("")
                        ForEach(choices(\.gpu), id: \.self) { Text($0.replacingOccurrences(of: "_", with: " ")).tag($0) }
                    }
                    .labelsHidden().frame(width: 128)
                    Picker("Status", selection: $store.statusFilter) {
                        Text("Any status").tag("All")
                        ForEach(["Rented", "Partial", "Idle", "Online", "Offline", "Unknown"], id: \.self) {
                            Text($0).tag($0)
                        }
                    }
                    .labelsHidden().frame(width: 104)
                    Picker("Verification", selection: $store.verificationFilter) {
                        Text("Any verification").tag("")
                        ForEach(choices(\.verification), id: \.self) { Text($0.capitalized).tag($0) }
                    }
                    .labelsHidden().frame(width: 130)
                    Picker("Sort", selection: $store.machineSort) {
                        ForEach(MachineSort.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .labelsHidden().frame(width: 135)
                }
                HStack {
                    Picker("Listings", selection: $store.listingFilter) {
                        ForEach(MachineListingFilter.allCases) { filter in
                            Text("\(filter.rawValue) (\(fleet.filter { filter.includes($0.listing.listed) }.count))").tag(filter)
                        }
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 330)
                    Spacer()
                    Text("\(store.machines.count) of \(fleet.count) machines").foregroundStyle(.secondary)
                }
            }
            .panel()
            if store.machines.isEmpty {
                Text(fleet.isEmpty ? (store.snapshot.machinesDate == nil ? "Machine data unavailable." : "No machines reported.")
                     : "No machines match these filters.")
                    .foregroundStyle(.secondary).panel()
            }
            ForEach(store.machines) { host in
                MachineCard(store: store, host: host) { inspect(host) }
            }
        }
    }

    private func choices(_ key: KeyPath<Machine, String>) -> [String] {
        let current = key == \.gpu ? store.gpuFilter : store.verificationFilter
        return Set(fleet.map { $0[keyPath: key] } + [current]).filter { !$0.isEmpty }.sorted()
    }
}

@MainActor private struct MachineCard: View {
    @ObservedObject var store: Dashboard
    let host: Machine
    let inspect: () -> Void
    @State private var expanded = false
    @State private var contracts: MachineContracts?
    @State private var contractError = ""
    @State private var retry = 0
    private var hw: MachineHardware { host.hardware }
    private var terms: ListingTerms { host.listing }
    private var statusColor: Color {
        switch host.status {
        case "Offline": return .orange
        case "Rented", "Partial", "Online": return .moss
        default: return .secondary
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 12) {
                Image(systemName: "server.rack")
                    .font(.title3).foregroundStyle(Color.moss)
                    .frame(width: 36, height: 36).background(Color.moss.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 4) {
                    Text(host.displayGPU).font(.title3.weight(.semibold)).lineLimit(1)
                    Text("\(host.name)  ·  #\(host.id)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 6)
                tag(host.status, color: statusColor)
                if !host.verification.isEmpty { tag(host.verification.capitalized, color: .secondary) }
                if let listed = terms.listed { tag(listed ? "Listed" : "Unlisted", color: .secondary) }
                VStack(alignment: .trailing, spacing: 3) {
                    Text(store.money(host.price, digits: store.priceDigits)).font(.headline)
                    Text("per GPU / hour").font(.caption2).foregroundStyle(.secondary)
                }
                Button("Settings", action: inspect).controlSize(.large)
            }
            Divider()
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .topLeading), count: 5),
                      alignment: .leading, spacing: 10) {
                specs("GPU", [
                    ("CUDA max", measure(hw.cuda, "", digits: 1)),
                    ("Compute", measure(hw.flops, " TFLOPS", digits: 2)),
                    ("VRAM / GPU", measure(hw.vramPerGPU, " GB")),
                    ("Memory BW", measure(hw.vramBandwidth, " GB/s")),
                    ("Driver", host.driver)
                ])
                specs("CPU & memory", [
                    ("CPU", hw.cpu),
                    (hw.cores == nil ? "Threads" : "Cores / threads",
                     hw.cores == nil ? (hw.threads.map(String.init) ?? "") : pair(hw.cores, hw.threads)),
                    ("RAM", measure(hw.memory, " GB")),
                    ("Virtual machines", hw.vm.map { $0 ? "Enabled" : "Disabled" } ?? "")
                ])
                specs("Network", [
                    ("IP", hw.ip),
                    ("Location", host.location),
                    ("Ports", text(hw.ports)),
                    ("Upload", measure(host.upload, " Mbps", digits: 0)),
                    ("Download", measure(host.download, " Mbps", digits: 0))
                ])
                specs("Storage", [
                    ("Drive", hw.diskModel),
                    ("Read speed", measure(hw.diskSpeed, " MB/s", digits: 0)),
                    ("Available", measure(host.disk, " GB")),
                    ("Total", measure(hw.diskTotal, " GB")),
                    ("Volume offer", terms.volumeSize == 0 ? "Off" : measure(terms.volumeSize.map(Double.init), " GB", digits: 0))
                ])
                specs("Motherboard", [
                    ("Model", hw.motherboard),
                    ("PCIe", measure(hw.pciGen, "") + (hw.lanes.map { " ×\($0)" } ?? "")),
                    ("Bandwidth", measure(hw.pciBandwidth, " GB/s")),
                    ("Reliability", measure(host.reliability, "%", digits: 2))
                ])
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { rentalDetails }.fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 6) { rentalDetails }
            }
            .font(.caption).foregroundStyle(.secondary)
            Divider()
            DisclosureGroup(isExpanded: $expanded) {
                contractDetails.padding(.top, 9)
            } label: {
                Text("Active contracts").font(.subheadline.weight(.semibold))
            }
            .task(id: expanded ? retry : nil) {
                guard expanded, let api = store.api else { return }
                contracts = nil
                contractError = ""
                do {
                    let loaded = try await api.contracts(for: host.id)
                    try Task.checkCancellation()
                    contracts = loaded
                } catch {
                    guard !Task.isCancelled else { return }
                    contractError = error.localizedDescription
                }
            }
        }
        .monospacedDigit()
        .panel()
    }

    @ViewBuilder private var rentalDetails: some View {
        if let count = host.count, let rented = host.rented {
            tag("\(rented) / \(count) GPUs rented", color: statusColor)
        }
        if let temperature = host.temperature { Text("GPU " + measure(temperature, " °C")) }
        if let minimum = terms.minGPUs { Text("Min. \(minimum) GPUs") }
        if let expiration = terms.expiration { Text("Offer ends " + machineDateLabel(expiration)) }
        if let end = host.clientEnd { Text("Latest contract " + machineDateLabel(end)) }
        if let daily = host.dailyAverage {
            let hourly = host.hourlyAverage.map { store.money($0) + "/hr · " } ?? ""
            Text("Avg. " + hourly + store.money(daily) + "/day")
        } else if let total = store.snapshot.hosts[host.id]?.total {
            Text("\(store.money(total)) earned in \(store.snapshot.span) days")
        }
    }

    @ViewBuilder private var contractDetails: some View {
        if let contracts {
            VStack(alignment: .leading, spacing: 8) {
                if contracts.partial { Text("Vast.ai returned partial contract details.").foregroundStyle(.orange) }
                if contracts.contracts.isEmpty && !contracts.partial {
                    Text("No active contracts.").foregroundStyle(.secondary)
                }
                ForEach(contracts.contracts) { item in
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Contract #\(item.id)").fontWeight(.semibold)
                            Text([item.type, item.state].filter { !$0.isEmpty }.joined(separator: " · "))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let gpus = item.gpus { Text("\(gpus) GPUs") }
                        if let size = item.diskSize { Text(measure(size, " GB")) }
                        if let end = item.end { Text("Ends " + machineDateLabel(end)) }
                        if let price = item.gpuPrice { Text(store.money(price, digits: store.priceDigits) + "/GPU/hr") }
                        if let amount = item.dailyEarnings { Text(store.money(amount) + "/day").fontWeight(.semibold) }
                    }
                    .padding(9).background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
                }
            }
            .font(.caption)
        } else if !contractError.isEmpty {
            HStack {
                Text("Contracts unavailable. " + contractError).foregroundStyle(.secondary)
                Spacer()
                Button("Retry") { retry += 1 }
            }
        } else {
            ProgressView().controlSize(.small).accessibilityLabel("Loading active contracts")
        }
    }

    private func tag(_ title: String, color: Color) -> some View {
        Text(title).font(.caption.weight(.medium)).lineLimit(1)
            .foregroundStyle(color).padding(.horizontal, 8).padding(.vertical, 4)
            .background(color.opacity(0.13), in: Capsule())
    }

    private func pair(_ first: Int?, _ second: Int?) -> String {
        [first, second].map { $0.map(String.init) ?? "—" }.joined(separator: " / ")
    }

    private func specs(_ title: String, _ details: [(String, String)]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.subheadline.weight(.semibold)).padding(.bottom, 2)
            ForEach(details, id: \.0) { label, value in
                let displayed = readingText(value)
                HStack(spacing: 5) {
                    Text(label).foregroundStyle(.secondary).layoutPriority(1)
                    Text(displayed).lineLimit(1).help(displayed)
                }
                .font(.caption)
                .accessibilityElement(children: .combine)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
