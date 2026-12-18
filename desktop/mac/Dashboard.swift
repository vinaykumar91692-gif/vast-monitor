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
    func signIn(_ key: String) async throws {
        let clean = key.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !busy, (8...1024).contains(clean.utf8.count), clean.utf8.allSatisfy({ (33...126).contains($0) })
            else { throw Problem("Enter a valid Vast.ai API key.") }
        busy = true
        defer { busy = false }
        let client = Vast(key:clean)
        let result = try await client.snapshot(span:span)
        api = client
        snapshot = result
        warning = ""
        receipt = ""
        query = ""
        statusFilter = "All"
    }
    func signOut() {
        guard !busy else { return }
        api = nil
        snapshot = Snapshot(span:span)
        receipt = ""
        warning = ""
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
        generation = UUID()
        feed?.cancel()
        feed = nil
        historyRequest = nil
        vitalsSource = nil
        ticks = []
        history = []
        containerHistory = []
        streamPaused = false
        vitalsWarning = ""
        containerWarning = ""
    }
    func signInHub(ip: String, port: String, name: String, email: String, password: String, token: String) async throws {
        connecting = true
        defer { connecting = false }
        let target = try await Hub.connect(ip: ip, port: port, name: name, email: email, password: password, token: token)
        let initial = try await target.history()
        UserDefaults.standard.set(ip,forKey:"hubIP")
        UserDefaults.standard.set(port,forKey:"hubPort")
        UserDefaults.standard.set(target.name, forKey: "hubName")
        UserDefaults.standard.set(false, forKey: "useDirectAgent")
        startVitals(.beszel(target), history: initial)
        let session = generation
        Task { [weak self] in await self?.updateContainers(target, session: session) }
    }

    func signInAgent(identity: AgentIdentity, password: String) async throws {
        connecting = true
        defer { connecting = false }
        let target = try await Task.detached(priority: .userInitiated) {
            try DirectAgent(identity: identity, password: password)
        }.value
        let latest = try await target.latest()
        let initial = try await target.history()
        identity.remember()
        UserDefaults.standard.set(target.ip, forKey: "agentIP")
        UserDefaults.standard.set(String(target.port), forKey: "agentPort")
        UserDefaults.standard.set(true, forKey: "useDirectAgent")
        startVitals(.direct(target, name: latest.name), history: initial, latest: latest.reading)
        containerHistory = initial.compactMap(\.containers)
    }

    private func startVitals(_ target: VitalsSource, history initial: [Reading], latest: Reading? = nil) {
        disconnectVitals()
        vitalsSource = target
        history = initial
        if let latest { ticks = [latest] }
        let session = generation
        feed = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await target.listen { [weak self] point in
                        guard let self = self, self.generation == session else { return }
                        if self.streamPaused { self.streamPaused = false }
                        if let last = self.ticks.last, point.date <= last.date { return }
                        let cutoff = point.date.addingTimeInterval(-60)
                        self.ticks = Array((self.ticks + [point]).filter { $0.date >= cutoff }.suffix(240))
                    }
                } catch {
                    if Task.isCancelled { return }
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
