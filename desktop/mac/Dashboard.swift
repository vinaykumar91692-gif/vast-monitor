import SwiftUI
import AppKit
import UniformTypeIdentifiers

enum Page: String, CaseIterable, Identifiable {
    case overview = "Overview", machines = "Machines", vitals = "Vitals", earnings = "Earnings", alerts = "Alerts"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .overview: return "square.grid.2x2"
        case .machines: return "server.rack"
        case .vitals: return "waveform.path.ecg"
        case .earnings: return "chart.bar"
        case .alerts: return "bell"
        }
    }
}

@MainActor final class Dashboard: ObservableObject {
    @Published var page = Page.overview
    @Published var snapshot = Snapshot()
    @Published var busy = false
    @Published var connecting = false
    @Published private(set) var restoringVast = false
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
        didSet { UserDefaults.standard.set(moneyUnit,forKey:"currency") }
    }
    @Published var rate = 92.09
    @Published var rateDate = "17 Dec 2026 · saved"
    @Published private(set) var vitalsSource: VitalsSource?
    @Published var ticks = [Reading]()
    @Published var history = [Reading]()
    @Published var containerHistory = [ContainerReading]()
    @Published var streamPaused = false
    @Published var query = ""
    @Published var statusFilter = "All"
    private(set) var api: Vast?
    private var feed: Task<Void,Never>?
    private var generation = UUID()
    private var historyRequest: UUID?
    var connected: Bool { api != nil }
    var reading: Reading? {
        guard let live = ticks.last else { return history.last }
        if let recorded = history.last, recorded.date > live.date { return recorded }
        return live
    }
    var machines: [Machine] {
        snapshot.machines.filter { machine in
            (statusFilter == "All" || machine.status == statusFilter) &&
            (query.isEmpty || [machine.name, machine.gpu, machine.location, machine.id].joined(separator:" ").localizedCaseInsensitiveContains(query))
        }
    }
    func convert(_ value: Double) -> Double { moneyUnit == "INR" ? value*rate : value }
    func money(_ value: Double?, digits: Int = 2) -> String {
        guard let amount = value else { return "—" }
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: moneyUnit == "INR" ? "en_IN" : "en_US")
        formatter.numberStyle = .currency
        formatter.currencyCode = moneyUnit
        formatter.minimumFractionDigits = digits
        formatter.maximumFractionDigits = digits
        return formatter.string(from:NSNumber(value:convert(amount))) ?? "—"
    }
    func updateRate() async {
        if let r = try? await Transport.shared.send("https://api.frankfurter.dev/v2/rate/usd/inr"),
           text(r["base"]) == "USD", text(r["quote"]) == "INR",
           let value = number(r["rate"]), value > 0, !text(r["date"]).isEmpty {
            rate = value
            rateDate = text(r["date"])
        }
    }
    func restoreConnections() async {
        async let account: Void = restoreVast()
        async let host: Void = restoreVitals()
        _ = await (account, host)
    }

    func restoreVast() async {
        guard !busy, !connected, !restoringVast else { return }
        restoringVast = true
        defer { restoringVast = false }
        do {
            guard let key = try SavedConnections.read("vast", as: String.self) else { return }
            savedVast = true
            try await signIn(key, remember: false)
        } catch {
            savedVast = true
            warning = "Couldn’t reconnect to Vast.ai. " + error.localizedDescription
        }
    }

    func restoreVitals() async {
        guard !connecting, vitalsSource == nil else { return }
        connecting = true
        defer { connecting = false }
        do {
            hostProfiles = try SavedConnections.read("vitals", as: SavedHosts.self) ?? SavedHosts()
            guard let profile = hostProfiles.active else { return }
            restoreWarning = ""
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
        } catch {
            restoreWarning = "Couldn’t reconnect to the saved host. " + error.localizedDescription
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
        if remember { try SavedConnections.write(clean, to: "vast") }
        savedVast = true
        api = client
        snapshot = result
        warning = ""
        receipt = ""
        query = ""
        statusFilter = "All"
    }
    func signOut() throws {
        guard !busy else { return }
        try SavedConnections.remove("vast")
        savedVast = false
        api = nil
        snapshot = Snapshot(span:span)
        receipt = ""
        warning = ""
    }
    func refreshCurrentPage() async {
        if page == .vitals {
            if vitalsSource == nil { await restoreVitals() } else { await updateHistory() }
        } else if connected {
            await refresh()
        } else {
            await restoreVast()
        }
    }

    func refresh() async {
        guard !busy, let client = api else { return }
        busy = true
        defer { busy = false }
        do {
            snapshot = try await client.snapshot(span:span)
            warning = ""
        } catch {
            warning = "Showing the previous snapshot. "+error.localizedDescription
            span = snapshot.span
        }
    }
    func disconnectVitals() {
        guard !connecting else { return }
        do {
            var profiles = hostProfiles
            profiles.hosts.removeAll { $0.id == profiles.selected }
            profiles.selected = profiles.hosts.first?.id
            if profiles.hosts.isEmpty {
                try SavedConnections.remove("vitals")
                hostProfiles = profiles
            } else {
                try saveHosts(profiles)
            }
            restoreWarning = ""
            stopVitals()
            if profiles.selected != nil { Task { await restoreVitals() } }
        } catch {
            restoreWarning = error.localizedDescription
        }
    }

    func selectHost(_ id: String) async {
        guard !connecting, hostProfiles.selected != id, hostProfiles.hosts.contains(where: { $0.id == id }) else { return }
        var profiles = hostProfiles
        profiles.selected = id
        do {
            try saveHosts(profiles)
            stopVitals()
            await restoreVitals()
        } catch {
            restoreWarning = error.localizedDescription
        }
    }

    private func saveHosts(_ profiles: SavedHosts) throws {
        try SavedConnections.write(profiles, to: "vitals")
        hostProfiles = profiles
    }

    private func saveHost(_ profile: SavedHost) throws {
        var updated = hostProfiles
        updated.save(profile)
        try saveHosts(updated)
    }

    private func stopVitals() {
        generation = UUID()
        feed?.cancel()
        feed = nil
        historyRequest = nil
        vitalsSource = nil
        ticks = []
        history = []
        containerHistory = []
        streamPaused = false
        streamError = ""
        vitalsWarning = ""
        containerWarning = ""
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
        if let profile { try saveHost(profile) }
        startVitals(.beszel(target), history: initial)
        let session = generation
        Task { [weak self] in await self?.updateContainers(target, session: session) }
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
            try saveHost(profile)
        }
        startVitals(.direct(target, name: sample.name), history: points, latest: sample.reading)
        containerHistory = points.compactMap(\.containers)
    }

    private func startVitals(_ target: VitalsSource, history initial: [Reading], latest: Reading? = nil) {
        stopVitals()
        restoreWarning = ""
        vitalsSource = target
        history = initial
        if let latest { ticks = [latest] }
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
                    containerHistory = points.compactMap(\.containers)
                    vitalsWarning = ""
                }
            } catch {
                if generation == session { vitalsWarning = "Agent history · " + error.localizedDescription }
            }
        case let .beszel(hub):
            await updateBeszelHistory(hub, session: session)
        }
    }

    private func updateBeszelHistory(_ target: Hub, session: UUID) async {
        async let docker: Void = updateContainers(target, session: session)
        do {
            let points = try await target.history()
            if generation == session {
                history = points
                vitalsWarning = ""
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
            }
        } catch {
            if generation == session { containerWarning = "Docker history is unavailable." }
        }
    }
    func export() {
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
