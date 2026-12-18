import SwiftUI

enum Change: String {
    case listing = "Save listing", unlist = "Unlist machine"
    case schedule = "Schedule maintenance", cancel = "Cancel maintenance"

    var effect: String {
        switch self {
        case .listing: return "A later offer expiration may extend active contracts."
        case .unlist: return "Vast.ai will remove the machine’s rental offers. Existing contracts keep their terms."
        case .schedule: return "Vast.ai will notify affected renters."
        case .cancel: return "Vast.ai will cancel all scheduled maintenance windows for this machine."
        }
    }

    var changesFleet: Bool { self == .listing || self == .unlist }
}

struct Review {
    let action: Change
    let account, machine, path: String
    let terms: ListingTerms
    let payload: Row?
    let details: [String]
    let expires = Date().addingTimeInterval(120)

    func send(_ client: Vast) async throws {
        guard Date() < expires else { throw Problem("Review expired. Check the change again.") }
        for field in ["sdate", "end_date"] {
            if let when = number(payload?[field]), when <= Date().timeIntervalSince1970 {
                throw Problem("Choose a new future time.")
            }
        }
        let response = try await Transport.shared.send(
            "https://console.vast.ai/api/v0/" + path, auth: "Bearer " + client.key,
            method: action == .unlist ? "DELETE" : "PUT", body: payload
        )
        guard response["success"] as? Bool == true else { throw Problem("Vast.ai didn’t confirm the change.") }
    }
}

enum OfferTiming: String, CaseIterable {
    case current = "Keep current", expiration = "Expiration date", rolling = "Constant duration"
}

enum VolumeOffer: String, CaseIterable {
    case current = "Keep current", enabled = "Enabled", disabled = "Disabled"
}

struct Draft {
    var price = "", bid = "", upload = "", download = "", storage = "", discount = "", group = ""
    var expiration = Date().addingTimeInterval(30 * 86400)
    var timing = OfferTiming.current
    var days = ""
    var volume = VolumeOffer.current
    var volumeSize = "", volumePrice = ""
    var start = Date().addingTimeInterval(86400)
    var hours = "1", category = "gpu"

    init(_ host: Machine) {
        let terms = host.listing
        let format = FloatingPointFormatStyle<Double>(locale: Locale(identifier: "en_US_POSIX"))
            .grouping(.never).precision(.fractionLength(0...8))
        func display(_ value: Double?) -> String { value?.formatted(format) ?? "" }
        price = display(terms.price)
        bid = display(terms.bid)
        upload = display(terms.uploadPerTB)
        download = display(terms.downloadPerTB)
        storage = display(terms.storage)
        discount = display(terms.discount.map { $0 * 100 })
        group = terms.minGPUs.map(String.init) ?? ""
        volumeSize = terms.volumeSize.flatMap { $0 > 0 ? String($0) : nil } ?? ""
        volumePrice = display(terms.volumePrice)
        if let date = terms.expiration { expiration = date }
        if let duration = terms.duration {
            days = display(Double(duration) / 86400)
            timing = .rolling
        } else if terms.expiration != nil {
            timing = .expiration
        }
        if let size = terms.volumeSize { volume = size > 0 ? .enabled : .disabled }
    }

    func review(_ action: Change, host: Machine, account: String) throws -> Review {
        guard let mid = Int(host.id) else { throw Problem("Invalid machine ID.") }
        let base = "machines/\(mid)/"
        var path: String
        var fields = Row()
        var details = [String]()

        func amount(_ label: String, _ raw: String, unit: String = " USD",
                    minimum: Double = 0, maximum: Double = 1_000_000) throws -> Double {
            guard raw.range(of: #"^[0-9]+(\.[0-9]{1,8})?$"#, options: .regularExpression) != nil,
                  let value = Double(raw), (minimum...maximum).contains(value) else {
                throw Problem("Enter a valid \(label.lowercased()) using up to eight decimal places.")
            }
            details.append("\(label) · \(raw)\(unit)")
            return value
        }

        func future(_ date: Date) throws -> Int {
            guard date > Date(), date.timeIntervalSince1970 < 4102444800 else {
                throw Problem("Choose a future date before 2100.")
            }
            details.append(utcDate(date, "d MMM yyyy, HH:mm") + " UTC")
            return Int(date.timeIntervalSince1970)
        }

        switch action {
        case .listing:
            path = "machines/create_asks/"
            let rate = try amount("On-demand / GPU / hour", price, minimum: 0.00000001)
            fields = ["machine": mid, "price_gpu": rate]
            if !bid.isEmpty {
                fields["price_min_bid"] = try amount("Minimum bid / GPU / hour", bid, maximum: rate)
            }
            if !upload.isEmpty { fields["price_inetu"] = try amount("Upload / TB", upload) / 1024 }
            if !download.isEmpty { fields["price_inetd"] = try amount("Download / TB", download) / 1024 }
            if !storage.isEmpty { fields["price_disk"] = try amount("Storage / GB / month", storage) }
            if !discount.isEmpty {
                fields["credit_discount_max"] = try amount("Reserved discount", discount, unit: "%", maximum: 100) / 100
            }
            if !group.isEmpty {
                guard let size = Int(group), size > 0, let count = host.count, size <= count, count % size == 0 else {
                    throw Problem("Minimum GPUs must divide the machine’s GPU count.")
                }
                fields["min_chunk"] = size
                details.append("Minimum GPUs per instance · \(size)")
            }
            switch timing {
            case .current: break
            case .expiration: fields["end_date"] = try future(expiration)
            case .rolling:
                let duration = try amount("Constant duration", days, unit: " days", minimum: 1.0 / 1440, maximum: 3650)
                let seconds = Int((duration * 86400).rounded())
                fields["duration"] = host.listing.duration.flatMap { original in
                    days == Draft(host).days ? original : nil
                } ?? seconds
            }
            switch volume {
            case .current: break
            case .disabled:
                fields["vol_size"] = 0
                details.append("Volume offer · Off")
            case .enabled:
                guard let size = Int(volumeSize), (1...1_000_000).contains(size) else {
                    throw Problem("Enter a positive whole-GB volume size.")
                }
                fields["vol_size"] = size
                details.append("Volume size · \(size) GB")
                if !volumePrice.isEmpty { fields["vol_price"] = try amount("Volume / GB / month", volumePrice) }
            }
        case .unlist:
            path = base + "asks/"
        case .schedule:
            path = base + "dnotify/"
            guard let duration = Double(hours), duration > 0, duration <= 8760 else {
                throw Problem("Enter a duration between 0 and 8760 hours.")
            }
            fields = ["client_id": "me", "sdate": try future(start), "duration": duration, "maintenance_category": category]
            details.append("\(hours) hours · \(category.capitalized)")
        case .cancel:
            path = base + "cancel_maint/"
            fields = ["client_id": "me", "machine_id": mid]
        }
        return Review(action: action, account: account, machine: host.id, path: path,
                      terms: host.listing, payload: action == .unlist ? nil : fields, details: details)
    }
}

@MainActor struct ManageView: View {
    private enum Section: String, CaseIterable {
        case listing = "Listing", maintenance = "Maintenance", reports = "Problem reports"
    }

    @ObservedObject var store: Dashboard
    let host: Machine
    @Environment(\.dismiss) private var dismiss
    @State private var section = Section.listing
    @State private var draft: Draft
    @State private var review: Review?
    @State private var working = false
    @State private var error = ""
    @State private var detailError = ""
    @State private var maintenance: [MachineMaintenance]?
    @State private var reports: [MachineReport]?
    @State private var revision = 0
    private let categories = ["gpu", "power", "internet", "disk", "software", "other"]

    init(store: Dashboard, host: Machine) {
        self.store = store
        self.host = host
        _draft = State(initialValue: Draft(host))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(host.displayGPU).font(.title2.bold())
                    Text("\(host.name) · Machine #\(host.id)").foregroundStyle(.secondary)
                }
                Spacer()
                if working { ProgressView().controlSize(.small) }
            }
            if let pending = review {
                confirmation(pending)
            } else {
                Picker("Machine settings", selection: $section) {
                    ForEach(Section.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden()
                .onChange(of: section) { error = ""; detailError = "" }
                ScrollView {
                    VStack(alignment: .leading, spacing: 15) {
                        switch section {
                        case .listing: listing
                        case .maintenance: maintenancePane
                        case .reports: reportsPane
                        }
                    }
                    .padding(.vertical, 4)
                    .padding(.trailing, 5)
                }
                HStack {
                    Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                    Spacer()
                    if section == .listing {
                        if host.listing.listed == true {
                            Button("Unlist…", role: .destructive) { prepare(.unlist) }
                        }
                        Button(host.listing.listed == true ? "Review listing changes…" : "Review listing…") {
                            prepare(.listing)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }
            if !error.isEmpty { Text(error).font(.callout).foregroundStyle(.orange) }
        }
        .padding(22)
        .frame(width: 650, height: 580)
        .disabled(working)
        .interactiveDismissDisabled(working)
        .task(id: "\(section.rawValue)-\(revision)") { await loadDetail(section) }
    }

    private var listing: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Text("Rental terms").font(.headline)
                Spacer()
                Button("Reset edits") { draft = Draft(host) }
            }
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 12) {
                GridRow {
                    field("On-demand · USD / GPU / hour", $draft.price)
                    field("Minimum bid · USD / GPU / hour", $draft.bid)
                }
                GridRow {
                    field("Upload · USD / TB", $draft.upload)
                    field("Download · USD / TB", $draft.download)
                }
                GridRow {
                    field("Storage · USD / GB / month", $draft.storage)
                    field("Minimum GPUs per instance", $draft.group)
                }
                GridRow {
                    field("Reserved instance discount (%)", $draft.discount)
                }
            }
            Divider()
            Picker("Volume disk offer", selection: $draft.volume) {
                ForEach(VolumeOffer.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            if draft.volume == .enabled {
                HStack(spacing: 18) {
                    field("Size (GB)", $draft.volumeSize)
                    field("Volume price · USD / GB / month", $draft.volumePrice)
                }
            }
            Divider()
            Picker("Offer expiration", selection: $draft.timing) {
                ForEach(OfferTiming.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            if draft.timing == .expiration {
                DatePicker("Available until", selection: $draft.expiration)
            }
            if draft.timing == .rolling {
                field("Duration (days)", $draft.days)
            }
        }
    }

    private var maintenancePane: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Schedule maintenance").font(.headline)
            Text("Vast.ai will notify affected renters when you schedule a window.").foregroundStyle(.secondary)
            DatePicker("Start", selection: $draft.start)
            HStack(alignment: .bottom, spacing: 12) {
                field("Duration (hours)", $draft.hours).frame(width: 140)
                Picker("Reason", selection: $draft.category) {
                    ForEach(categories, id: \.self) { Text($0.capitalized).tag($0) }
                }
                Spacer()
                Button("Review schedule…") { prepare(.schedule) }.buttonStyle(.borderedProminent)
            }
            Divider()
            HStack {
                Text("Maintenance windows").font(.headline)
                Spacer()
                if maintenance?.contains(where: { $0.status == "Scheduled" || $0.status == "In progress" }) == true {
                    Button("Cancel all…", role: .destructive) { prepare(.cancel) }
                }
            }
            if let maintenance {
                if maintenance.isEmpty { Text("No maintenance windows.").foregroundStyle(.secondary) }
                ForEach(maintenance.indices, id: \.self) { index in
                    let item = maintenance[index]
                    HStack {
                        Text(machineDateLabel(item.start))
                        Spacer()
                        Text(measure(item.duration, " hr"))
                        Text(item.reason)
                        Text(item.status).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                    Divider()
                }
            } else { detailStatus("maintenance windows") }
        }
    }

    private var reportsPane: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Reports from renters").font(.headline)
            if let reports {
                if reports.isEmpty { Text("No problem reports.").foregroundStyle(.secondary) }
                ForEach(reports.indices, id: \.self) { index in
                    let item = reports[index]
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(item.reason.isEmpty ? "Report" : item.reason).fontWeight(.medium)
                            Spacer()
                            Text(machineDateLabel(item.date)).foregroundStyle(.secondary)
                        }
                        if !item.details.isEmpty { Text(item.details).textSelection(.enabled) }
                    }
                    Divider()
                }
            } else { detailStatus("problem reports") }
        }
    }

    private func field(_ label: String, _ value: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            TextField(label, text: value, prompt: Text("—")).labelsHidden().textFieldStyle(.roundedBorder)
        }
    }

    @ViewBuilder private func detailStatus(_ list: String) -> some View {
        if detailError.isEmpty {
            ProgressView().controlSize(.small).accessibilityLabel("Loading " + list)
        } else {
            HStack {
                Text("Couldn’t load \(list). " + detailError).foregroundStyle(.orange)
                Spacer()
                Button("Retry") { revision += 1 }
            }
        }
    }

    private func confirmation(_ pending: Review) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(pending.action.rawValue).font(.headline)
            Text(pending.action.effect).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(pending.details, id: \.self) { Text($0).monospacedDigit() }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Button("Back") { review = nil }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Confirm", role: pending.action == .unlist || pending.action == .cancel ? .destructive : nil) {
                    submit(pending)
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private func loadDetail(_ target: Section) async {
        guard target != .listing, let api = store.api else { return }
        detailError = ""
        do {
            switch target {
            case .listing: break
            case .maintenance:
                let loaded = try await api.maintenances(for: host.id)
                try Task.checkCancellation()
                maintenance = loaded
            case .reports:
                let loaded = try await api.reports(for: host.id)
                try Task.checkCancellation()
                reports = loaded
            }
        } catch {
            guard !Task.isCancelled else { return }
            if target == .maintenance { maintenance = nil }
            if target == .reports { reports = nil }
            detailError = error.localizedDescription
        }
    }

    private func prepare(_ action: Change) {
        guard let api = store.api, !working else { return }
        let account = store.snapshot.account
        working = true
        error = ""
        Task { @MainActor in
            defer { working = false }
            do {
                let current = try await currentHost(api, account: account)
                guard !action.changesFleet || current.listing == host.listing else {
                    throw Problem("Listing terms changed. Close settings and refresh Machines.")
                }
                review = try draft.review(action, host: current, account: account)
            } catch { self.error = error.localizedDescription }
        }
    }

    private func currentHost(_ api: Vast, account: String) async throws -> Machine {
        let user = try await api.get("users/current")
        guard try idString(user["id"]) == account, account == store.snapshot.account,
              store.api?.key == api.key else { throw Problem("The connected account changed.") }
        let fleet = try await api.machines(account)
        guard let current = fleet.first(where: { $0.id == host.id }) else {
            throw Problem("Machine unavailable. Refresh Machines.")
        }
        return current
    }

    private func submit(_ pending: Review) {
        guard let api = store.api, !working else { return }
        working = true
        error = ""
        Task { @MainActor in
            defer { working = false }
            do {
                let current = try await currentHost(api, account: pending.account)
                guard !pending.action.changesFleet || current.listing == pending.terms else {
                    throw Problem("Listing terms changed. Close settings and refresh Machines.")
                }
                try await pending.send(api)
                store.receipt = "Confirmed · " + pending.action.rawValue + " · " + host.name
                review = nil
                if pending.action.changesFleet {
                    await store.refreshMachines()
                    dismiss()
                } else {
                    maintenance = nil
                    revision += 1
                }
            } catch {
                review = nil
                self.error = error.localizedDescription
            }
        }
    }
}
