import SwiftUI
import AppKit
import UniformTypeIdentifiers

enum Page: String, CaseIterable, Identifiable {
    case overview = "Overview", machines = "Machines", vitals = "Vitals", controls = "Controls", earnings = "Earnings", alerts = "Alerts", settings = "Settings"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .overview: return "square.grid.2x2"
        case .machines: return "server.rack"
        case .vitals: return "waveform.path.ecg"
        case .controls: return "slider.horizontal.3"
        case .earnings: return "chart.bar"
        case .alerts: return "bell"
        case .settings: return "gearshape"
        }
    }
}

@MainActor final class Dashboard: ObservableObject {
    @Published var page = Page.overview
    @Published var snapshot = Snapshot()
    @Published var busy = false
    @Published var connecting = false
    @Published private(set) var restoringVast = false
    @Published private var checkedVast = false
    @Published private var checkedVitals = false
    @Published private(set) var vastNeedsApproval = false
    @Published private(set) var vitalsNeedsApproval = false
    var loadingAccount: Bool { !checkedVast || restoringVast }
    var loadingHost: Bool { !checkedVitals || (connecting && vitalsSource == nil) }
    @Published private(set) var savedVast = false
    @Published private var hostProfiles = SavedHosts()
    var savedVitals: Bool { hostProfiles.active != nil || !restoreWarning.isEmpty }
    var savedHosts: [SavedHost] { hostProfiles.hosts }
    var selectedHost: String? { hostProfiles.selected }
    @Published private(set) var restoreWarning = ""
    @Published private(set) var streamError = ""
    @Published var warning = ""
    @Published var vitalsWarning = ""
    @Published var containerWarning = ""
    @Published var receipt = ""
    @Published var span = 30
    @Published var moneyUnit = UserDefaults.standard.string(forKey:"currency") ?? "INR" {
        didSet {
            UserDefaults.standard.set(moneyUnit,forKey:"currency")
            if connected { WidgetPublishing.account(snapshot, currency: moneyUnit, rate: rate, force: true) }
            publishWidgetSource()
        }
    }
    @Published var rate = 92.09
    @Published var rateDate = "17 Dec 2026 · saved"
    @Published private(set) var vitalsSource: VitalsSource?
    @Published var powerState: PowerState?
    @Published var fansState: FansState?
    @Published var controlsError = ""
    @Published var controlsRefreshError = ""
    var controlsDragging = false
    @Published var controlsBusyKey = ""
    var controlsRevision: UInt64 = 0
    var controlsBusy: Bool { !controlsBusyKey.isEmpty }
    @Published var ticks = [Reading]()
    @Published var history = [Reading]()
    @Published var containerHistory = [ContainerReading]()
    @Published private(set) var archivedReadings = [Reading]()
    @Published private(set) var archivedContainers = [ContainerReading]()
    @Published private(set) var archiveWarning = ""
    @Published var streamPaused = false
    @Published var query = ""
    @Published var statusFilter = "All"
    @Published var listingFilter = MachineListingFilter.all
    @Published var gpuFilter = ""
    @Published var verificationFilter = ""
    @Published var machineSort = MachineSort.name
    private(set) var api: Vast?
    private var feed: Task<Void,Never>?
    private var generation = UUID()
    private var historyRequest: UUID?
    private var demoTask: Task<Void, Never>?
    private var demoPhase = 0.0
    private let archive = VitalsArchive()
    private var lastArchivedLiveMinute: Int?
    var connected: Bool { api != nil }
    var reading: Reading? {
        guard let live = ticks.last else { return history.last }
        if let recorded = history.last, recorded.date > live.date { return recorded }
        return live
    }
    var machines: [Machine] {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return snapshot.machines.filter { machine in
            listingFilter.includes(machine.listing.listed) &&
            (statusFilter == "All" || machine.status == statusFilter) &&
            (gpuFilter.isEmpty || machine.gpu == gpuFilter) &&
            (verificationFilter.isEmpty || machine.verification == verificationFilter) &&
            (search.isEmpty || [machine.name, machine.displayGPU, machine.location, machine.id, machine.hardware.ip]
                .joined(separator: " ").localizedCaseInsensitiveContains(search))
        }.sorted { machineSort.precedes($0, $1, income: snapshot.hosts) }
    }
    var priceDigits: Int { moneyUnit == "INR" ? 2 : 3 }
    func convert(_ value: Double) -> Double { moneyUnit == "INR" ? value*rate : value }
    func money(_ value: Double?, digits: Int = 2, currency: String? = nil) -> String {
        guard let amount = value else { return "—" }
        let unit = currency ?? moneyUnit
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: unit == "INR" ? "en_IN" : "en_US")
        formatter.numberStyle = .currency
        formatter.currencyCode = unit
        formatter.minimumFractionDigits = digits
        formatter.maximumFractionDigits = digits
        return formatter.string(from:NSNumber(value: unit == "INR" ? amount * rate : amount)) ?? "—"
    }
    private func publishWidgetSource() {
        WidgetPublishing.source(key: api?.key, hosts: hostProfiles, currency: moneyUnit, rate: rate)
    }
    func updateRate() async {
        if let r = try? await Transport.shared.send("https://api.frankfurter.dev/v2/rate/usd/inr"),
           text(r["base"]) == "USD", text(r["quote"]) == "INR",
           let value = number(r["rate"]), value > 0, !text(r["date"]).isEmpty {
            rate = value
            rateDate = text(r["date"])
            if connected, moneyUnit == "INR" {
                WidgetPublishing.account(snapshot, currency: moneyUnit, rate: rate, force: true)
            }
            publishWidgetSource()
        }
    }
    func restoreConnections() async {
        if DemoData.enabled { loadDemo(); return }
        async let account: Void = restoreVast()
        async let host: Void = restoreVitals()
        async let cleanup: Void = pruneVitalsHistory()
        _ = await (account, host, cleanup)
    }

    func restoreVast(interactive: Bool = false) async {
        guard !busy, !connected, !restoringVast, (interactive || !vastNeedsApproval) else { return }
        restoringVast = true
        defer {
            checkedVast = true
            restoringVast = false
        }
        do {
            let key = try await SavedConnections.read("vast", as: String.self, interactive: interactive)
            try Task.checkCancellation()
            vastNeedsApproval = false
            guard let key else {
                savedVast = false
                WidgetPublishing.clear(.fleet)
                WidgetPublishing.clear(.earnings)
                WidgetPublishing.clear(.overview)
                return
            }
            savedVast = true
            try await signIn(key, remember: false)
        } catch is CancellationError {
            return
        } catch {
            savedVast = true
            vastNeedsApproval = error is KeychainAccess
            warning = error.localizedDescription
        }
    }

    func restoreVitals(interactive: Bool = false) async {
        guard !connecting, vitalsSource == nil, (interactive || !vitalsNeedsApproval) else { return }
        connecting = true
        defer {
            checkedVitals = true
            connecting = false
        }
        do {
            let stored = try await SavedConnections.read("vitals", as: SavedHosts.self, interactive: interactive)
            try Task.checkCancellation()
            vitalsNeedsApproval = false
            hostProfiles = stored ?? SavedHosts()
            publishWidgetSource()
            restoreWarning = ""
            guard let profile = hostProfiles.active else { WidgetPublishing.clear(.vitals); return }
            let session = generation
            await loadArchive(host: profile.id, session: session)
            try Task.checkCancellation()
            switch profile.source {
            case .agent:
                let endpoint = try AgentEndpoint(ip: profile.ip, port: profile.port)
                let agent = try DirectAgent(endpoint: endpoint, fingerprint: profile.fingerprint, token: profile.secret)
                try await connectAgent(agent, profile: nil)
            case .beszel:
                let hub = try await Hub.connect(ip: profile.ip, port: profile.port, name: profile.name,
                                                email: profile.email, password: profile.email.isEmpty ? "" : profile.secret,
                                                token: profile.email.isEmpty ? profile.secret : "")
                try await connectHub(hub, profile: nil)
            }
        } catch is CancellationError {
            return
        } catch {
            vitalsNeedsApproval = error is KeychainAccess
            restoreWarning = error.localizedDescription
        }
    }

    func signIn(_ key: String, remember: Bool = true) async throws {
        let clean = key.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !busy, (8...1024).contains(clean.utf8.count), clean.utf8.allSatisfy({ (33...126).contains($0) })
            else { throw Problem("Enter a valid Vast.ai API key.") }
        busy = true
        defer { busy = false }
        let client = Vast(key:clean)
        let result = try await client.snapshot(span:span)
        try Task.checkCancellation()
        if remember { try await SavedConnections.write(clean, to: "vast") }
        vastNeedsApproval = false
        savedVast = true
        api = client
        publishWidgetSource()
        if !snapshot.account.isEmpty && snapshot.account != result.account {
            WidgetPublishing.clear(.fleet)
            WidgetPublishing.clear(.earnings)
            WidgetPublishing.clear(.overview)
        }
        snapshot = result
        AnomalyNotifier.shared.evaluate(machines: result.machines, reading: reading, host: vitalsSource?.name)
        WidgetPublishing.account(result, currency: moneyUnit, rate: rate, force: true)
        warning = ""
        receipt = ""
        query = ""
        statusFilter = "All"
        listingFilter = .all
        gpuFilter = ""
        verificationFilter = ""
    }
    func signOut() async throws {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        try await SavedConnections.remove("vast")
        vastNeedsApproval = false
        savedVast = false
        api = nil
        publishWidgetSource()
        snapshot = Snapshot(span:span)
        WidgetPublishing.clear(.fleet)
        WidgetPublishing.clear(.earnings)
        WidgetPublishing.clear(.overview)
        receipt = ""
        warning = ""
    }
    func refreshCurrentPage() async {
        if page == .settings { return }
        if page == .controls {
            if vitalsSource == nil { await restoreVitals() } else { await loadControls() }
        } else if page == .vitals {
            if vitalsSource == nil { await restoreVitals() } else { await updateHistory() }
        } else if connected {
            if page == .machines { await refreshMachines() }
            else { await refresh(forcePayout: true) }
        } else {
            await restoreVast()
        }
    }

    func refreshMachines() async {
        guard !DemoData.enabled else { return }
        guard !busy, let client = api else { return }
        let account = snapshot.account
        busy = true
        defer { busy = false }
        do {
            let fleet = try await client.machines(account)
            try Task.checkCancellation()
            var updated = snapshot
            updated.machines = fleet
            updated.machinesDate = Date()
            updated.errors.removeAll { $0.hasPrefix("Machines · ") }
            snapshot = updated
            AnomalyNotifier.shared.evaluate(machines: updated.machines, reading: reading, host: vitalsSource?.name)
            WidgetPublishing.account(updated, currency: moneyUnit, rate: rate)
            warning = ""
        } catch is CancellationError {
            return
        } catch {
            warning = "Couldn’t refresh machines. " + error.localizedDescription
        }
    }

    private func loadDemo() {
        checkedVast = true
        checkedVitals = true
        savedVast = true
        api = Vast(key: "demo")
        snapshot = DemoData.snapshot()
        history = DemoData.history()
        ticks = Array(history.suffix(1))
        containerHistory = history.compactMap(\.containers)
        vitalsSource = .demo(name: DemoData.hostName)
        warning = ""
        restoreWarning = ""
        // Keep the sample host ticking so the vitals panel reads "Live".
        demoPhase = Double(30) * 0.35
        demoTask?.cancel()
        demoTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self, !Task.isCancelled else { return }
                let point = DemoData.reading(at: Date(), phase: self.demoPhase)
                self.demoPhase += 0.35
                self.ticks = [point]
            }
        }
    }

    func refresh(forcePayout: Bool = false) async {
        guard !DemoData.enabled else { return }
        guard !busy, let client = api else { return }
        busy = true
        defer { busy = false }
        do {
            snapshot = try await client.snapshot(span: span, cachedPayout: forcePayout ? nil : snapshot)
            AnomalyNotifier.shared.evaluate(machines: snapshot.machines, reading: reading, host: vitalsSource?.name)
            WidgetPublishing.account(snapshot, currency: moneyUnit, rate: rate)
            warning = ""
        } catch {
            warning = "Showing the previous snapshot. "+error.localizedDescription
            span = snapshot.span
        }
    }
    func disconnectVitals() async {
        guard !connecting else { return }
        connecting = true
        do {
            var profiles = hostProfiles
            let removed = profiles.selected
            profiles.hosts.removeAll { $0.id == removed }
            profiles.selected = profiles.hosts.first?.id
            if profiles.hosts.isEmpty {
                try await SavedConnections.remove("vitals")
                hostProfiles = profiles
            } else {
                try await saveHosts(profiles)
            }
            vitalsNeedsApproval = false
            restoreWarning = ""
            stopVitals()
            if let removed {
                do { try await archive.remove(host: removed) }
                catch { archiveWarning = "Couldn’t remove this host’s cached readings." }
            }
            connecting = false
            if profiles.selected != nil { await restoreVitals() }
        } catch {
            restoreWarning = error.localizedDescription
            connecting = false
        }
    }

    func selectHost(_ id: String) async {
        guard !connecting, hostProfiles.selected != id, hostProfiles.hosts.contains(where: { $0.id == id }) else { return }
        connecting = true
        var profiles = hostProfiles
        profiles.selected = id
        do {
            try await saveHosts(profiles)
            stopVitals()
            connecting = false
            await restoreVitals()
        } catch {
            restoreWarning = error.localizedDescription
            connecting = false
        }
    }

    private func saveHosts(_ profiles: SavedHosts) async throws {
        try await SavedConnections.write(profiles, to: "vitals")
        hostProfiles = profiles
        publishWidgetSource()
    }

    private func saveHost(_ profile: SavedHost) async throws {
        var updated = hostProfiles
        updated.save(profile)
        try await saveHosts(updated)
    }

    func pruneVitalsHistory() async {
        do { try await archive.prune() }
        catch { archiveWarning = "Couldn’t clean up expired Vitals history." }
    }

    private func loadArchive(host: String, session: UUID) async {
        do {
            let entries = try await archive.load(host: host)
            applyArchive(entries, host: host, session: session)
        } catch {
            if generation == session { archiveWarning = "Couldn’t load cached Vitals history." }
        }
    }

    private func saveHistory(_ readings: [Reading], containers: [ContainerReading], session: UUID) async {
        guard generation == session, let host = selectedHost else { return }
        let system = readings.compactMap { point -> ArchivedVital? in
            guard let data = try? JSONSerialization.data(withJSONObject: point.values) else { return nil }
            return ArchivedVital(date: point.date, kind: .system, data: data)
        }
        let docker = containers.compactMap { point -> ArchivedVital? in
            guard let data = try? JSONEncoder().encode(point) else { return nil }
            return ArchivedVital(date: point.date, kind: .containers, data: data)
        }
        do {
            let entries = try await archive.update(system + docker, host: host)
            applyArchive(entries, host: host, session: session)
        } catch {
            if generation == session { archiveWarning = "Couldn’t save local Vitals history." }
        }
    }

    private func applyArchive(_ entries: [ArchivedVital], host: String, session: UUID) {
        guard generation == session, selectedHost == host else { return }
        archivedReadings = entries.compactMap { entry in
            guard entry.kind == .system, let values = try? parseRow(entry.data) else { return nil }
            return Reading(date: entry.date, values: values)
        }
        archivedContainers = entries.compactMap { entry in
            guard entry.kind == .containers else { return nil }
            return try? JSONDecoder().decode(ContainerReading.self, from: entry.data)
        }
        archiveWarning = ""
    }

    private func stopVitals() {
        generation = UUID()
        feed?.cancel()
        feed = nil
        historyRequest = nil
        vitalsSource = nil
        WidgetPublishing.clear(.vitals)
        ticks = []
        history = []
        containerHistory = []
        archivedReadings = []
        archivedContainers = []
        lastArchivedLiveMinute = nil
        streamPaused = false
        streamError = ""
        vitalsWarning = ""
        containerWarning = ""
        powerState = nil
        fansState = nil
        controlsError = ""
        controlsRefreshError = ""
        controlsDragging = false
        controlsRevision &+= 1
        controlsBusyKey = ""
    }
    func signInHub(ip: String, port: String, name: String, email: String, password: String, token: String) async throws {
        guard !connecting else { throw Problem("A host connection is already in progress.") }
        connecting = true
        defer { connecting = false }
        let address = ip.trimmingCharacters(in: .whitespacesAndNewlines)
        let user = token.isEmpty ? email.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        let target = try await Hub.connect(ip: address, port: port, name: name, email: user, password: password, token: token)
        let profile = SavedHost(source: .beszel, ip: target.ip, port: String(target.port), name: target.name,
                                email: user, secret: token.isEmpty ? password : token)
        try await connectHub(target, profile: profile)
        let defaults = UserDefaults.standard
        defaults.set(target.ip, forKey: "hubIP")
        defaults.set(profile.port, forKey: "hubPort")
        defaults.set(target.name, forKey: "hubName")
        defaults.set(false, forKey: "useDirectAgent")
    }

    private func connectHub(_ target: Hub, profile: SavedHost?) async throws {
        let initial = try await target.history()
        try Task.checkCancellation()
        if let profile { try await saveHost(profile) }
        startVitals(.beszel(target), history: initial)
        let session = generation
        Task { [weak self] in await self?.updateContainers(target, session: session) }
        await saveHistory(initial, containers: [], session: session)
    }

    func signInAgent(identity: AgentIdentity, password: String) async throws {
        guard !connecting else { throw Problem("A host connection is already in progress.") }
        connecting = true
        defer { connecting = false }
        let token = try await Task.detached(priority: .userInitiated) {
            try identity.deriveToken(password: password)
        }.value
        let target = try DirectAgent(endpoint: identity.endpoint, fingerprint: identity.fingerprint, token: token)
        let profile = SavedHost(source: .agent, ip: target.ip, port: String(target.port),
                                secret: token, fingerprint: identity.fingerprint)
        try await connectAgent(target, profile: profile)
        identity.remember()
        let defaults = UserDefaults.standard
        defaults.set(target.ip, forKey: "agentIP")
        defaults.set(profile.port, forKey: "agentPort")
        defaults.set(true, forKey: "useDirectAgent")
    }

    private func connectAgent(_ target: DirectAgent, profile: SavedHost?) async throws {
        async let latest = target.latest()
        async let initial = target.history()
        let (sample, points) = try await (latest, initial)
        try Task.checkCancellation()
        if var profile {
            profile.name = sample.name
            try await saveHost(profile)
        }
        startVitals(.direct(target, name: sample.name), history: points, latest: sample.reading)
        containerHistory = points.compactMap(\.containers)
        await saveHistory(points + [sample.reading], containers: containerHistory + [sample.reading.containers].compactMap { $0 },
                          session: generation)
    }

    private func startVitals(_ target: VitalsSource, history initial: [Reading], latest: Reading? = nil) {
        stopVitals()
        restoreWarning = ""
        vitalsNeedsApproval = false
        vitalsSource = target
        history = initial
        if let latest { ticks = [latest] }
        if let reading { WidgetPublishing.vitals(reading, host: vitalsSource?.name, force: true) }
        let session = generation
        feed = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await target.listen { [weak self] point in
                        guard let self = self, self.generation == session else { return }
                        if self.streamPaused {
                            self.streamPaused = false
                            self.streamError = ""
                        }
                        if let last = self.ticks.last, point.date <= last.date { return }
                        let cutoff = point.date.addingTimeInterval(-60)
                        self.ticks = Array((self.ticks + [point]).filter { $0.date >= cutoff }.suffix(240))
                        let minute = Int(floor(point.date.timeIntervalSince1970 / 60))
                        if self.lastArchivedLiveMinute != minute {
                            self.lastArchivedLiveMinute = minute
                            WidgetPublishing.vitals(point, host: self.vitalsSource?.name)
                            AnomalyNotifier.shared.evaluate(machines: self.snapshot.machines, reading: point, host: self.vitalsSource?.name)
                            let recent = self.ticks.last { $0.date < Date(timeIntervalSince1970: Double(minute) * 60) }
                            let points = [recent, point].compactMap { $0 }
                            Task { [weak self] in
                                await self?.saveHistory(points, containers: points.compactMap(\.containers), session: session)
                            }
                        }
                    }
                } catch {
                    guard !Task.isCancelled, let self, self.generation == session else { return }
                    self.streamError = error.localizedDescription
                }
                guard !Task.isCancelled, let self, self.generation == session else { return }
                self.streamPaused = true
                try? await Task.sleep(nanoseconds:15_000_000_000)
            }
        }
    }
    func updateHistory() async {
        guard !DemoData.enabled else { return }
        guard let target = vitalsSource, !connecting, historyRequest == nil else { return }
        let session = generation
        historyRequest = session
        defer { if historyRequest == session { historyRequest = nil } }
        switch target {
        case let .direct(agent, _):
            do {
                let points = try await agent.history()
                if generation == session {
                    history = points
                    if let reading { WidgetPublishing.vitals(reading, host: vitalsSource?.name) }
                    containerHistory = points.compactMap(\.containers)
                    vitalsWarning = ""
                    await saveHistory(points, containers: containerHistory, session: session)
                }
            } catch {
                if generation == session { vitalsWarning = "Agent history · " + error.localizedDescription }
            }
        case let .beszel(hub):
            await updateBeszelHistory(hub, session: session)
        case .demo:
            return
        }
    }

    private func updateBeszelHistory(_ target: Hub, session: UUID) async {
        async let docker: Void = updateContainers(target, session: session)
        do {
            let points = try await target.history()
            if generation == session {
                history = points
                if let reading { WidgetPublishing.vitals(reading, host: vitalsSource?.name) }
                vitalsWarning = ""
                await saveHistory(points, containers: [], session: session)
            }
        } catch {
            if generation == session { vitalsWarning = "Beszel history · " + error.localizedDescription }
        }
        await docker
    }

    private func updateContainers(_ target: Hub, session: UUID) async {
        do {
            let points = try await target.containerHistory()
            if generation == session {
                containerHistory = points
                containerWarning = ""
                await saveHistory([], containers: points, session: session)
            }
        } catch {
            if generation == session { containerWarning = "Docker history is unavailable." }
        }
    }
    func export() {
        guard page != .settings, page != .vitals, page != .controls else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "Vast-\(page.rawValue)-\(moneyUnit).csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        var rows = [[String]]()
        if page == .earnings {
            rows.append(["Date UTC","GPU \(moneyUnit)","Storage","Bandwidth","Total"])
            for day in snapshot.first...snapshot.last {
                let x = snapshot.days[day]
                rows.append([utcDate(Date(timeIntervalSince1970:Double(day)*86400)),money(x?.gpu),money(x?.storage),money(x?.network),money(x?.total)])
            }
        } else if page == .alerts {
            rows.append(["Machine","Alert"])
            for m in snapshot.machines { for w in m.warnings { rows.append([m.name,w]) } }
        } else {
            rows.append(["ID","Name","GPU","Status","Rented","Total","Rate \(moneyUnit)","Earnings \(moneyUnit)"])
            let list = page == .machines ? machines : snapshot.machines
            for m in list {
                rows.append([m.id,m.name,m.gpu,m.status,text(m.rented),text(m.count),money(m.price,digits:4),money(snapshot.hosts[m.id]?.total)])
            }
        }
        func field(_ s: String) -> String {
            let first = s.trimmingCharacters(in:.whitespacesAndNewlines).first
            let prefix = first.map { "=+-@".contains($0) } == true ? "'" : ""
            return "\"" + prefix + s.replacingOccurrences(of:"\"",with:"\"\"") + "\""
        }
        let csv = "\u{feff}"+rows.map { $0.map(field).joined(separator:",") }.joined(separator:"\r\n")
        do { try csv.write(to:url,atomically:true,encoding:.utf8) }
        catch { warning = error.localizedDescription }
    }
}
