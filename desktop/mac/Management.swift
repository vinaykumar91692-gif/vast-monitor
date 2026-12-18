import SwiftUI

enum Change: String, CaseIterable, Identifiable {
    case price = "Update GPU price", bid = "Change minimum bid", list = "Publish or update listing"
    case unlist = "Unlist machine", schedule = "Schedule maintenance", cancel = "Cancel maintenance"
    var id: String { rawValue }
    var effect: String {
        switch self {
        case .price: return "Vast.ai may publish an offer when the GPU price changes."
        case .bid: return "Changes the minimum price for interruptible jobs."
        case .list: return "Publishing rental terms may extend existing contracts."
        case .unlist: return "Removes every rental offer for this machine."
        case .schedule: return "Vast.ai will notify affected renters. Perform the maintenance yourself."
        case .cancel: return "Cancels all scheduled maintenance windows for this machine."
        }
    }
}

struct Review {
    let action: Change
    let account, machine, path, method: String
    let payload: Row?
    let details: [String]
    let expires = Date().addingTimeInterval(120)
    func send(_ client: Vast) async throws {
        guard Date() < expires else { throw Problem("Review expired. Check the change again.") }
        for field in ["sdate","end_date"] {
            if let when = number(payload?[field]), when <= Date().timeIntervalSince1970 {
                throw Problem("Choose a new future time.")
            }
        }
        let response = try await Transport.shared.send("https://console.vast.ai/api/v0/"+path,
            auth:"Bearer "+client.key, method:method, body:payload)
        guard response["success"] as? Bool == true else { throw Problem("Unconfirmed change.") }
    }
}

struct Draft {
    var action: Change = .price
    var price = "", bid = "", upload = "", download = "", disk = ""
    var group = 1
    var when = Date().addingTimeInterval(86400)
    var hours = "1", category = "gpu"
    func review(_ host: Machine, account: String) throws -> Review {
        guard let mid = Int(host.id) else { throw Problem("Invalid machine ID.") }
        let base = "machines/\(mid)/"
        var path = ""
        var fields = Row()
        var details = [String]()
        func amount(_ label: String, _ raw: String, positive: Bool = false) throws -> Double {
            guard raw.range(of:#"^[0-9]+(\.[0-9]{1,8})?$"#,options:.regularExpression) != nil,
                  let x = Double(raw), x <= 1_000_000, !positive || x > 0 else {
                throw Problem("Check \(label). Enter USD with up to eight decimal places.")
            }
            details.append("\(label)  ·  $\(raw) USD")
            return x
        }
        func future() throws -> Int {
            guard when > Date(), when.timeIntervalSince1970 < 4102444800 else {
                throw Problem("Choose a future date before 2100.")
            }
            details.append(utcDate(when,"d MMM yyyy, HH:mm")+" UTC")
            return Int(when.timeIntervalSince1970)
        }
        switch action {
        case .price, .list:
            if action == .price && host.price == nil { throw Problem("Set the listing terms first.") }
            path = "machines/create_asks/"
            let rate = try amount("GPU / hour",price,positive:true)
            fields = ["machine":mid,"price_gpu":rate]
            if action == .list {
                let minimum = try amount("Minimum bid",bid)
                guard minimum <= rate, let n = host.count, group > 0, group <= n, n % group == 0
                    else { throw Problem("Check the minimum bid and GPU group size.") }
                fields["price_min_bid"] = minimum
                fields["price_inetu"] = try amount("Upload / GB",upload)
                fields["price_inetd"] = try amount("Download / GB",download)
                fields["price_disk"] = try amount("Disk / GB / month",disk)
                fields["min_chunk"] = group
                details.append("Minimum GPUs  ·  \(group)")
                fields["end_date"] = try future()
            }
        case .bid:
            path = base+"minbid/"
            fields = ["client_id":"me","price":try amount("Minimum bid / GPU / hour",bid)]
        case .unlist:
            path = base+"asks/"
        case .cancel:
            path = base+"cancel_maint/"
            fields = ["client_id":"me","machine_id":mid]
        case .schedule:
            path = base+"dnotify/"
            guard let duration = Double(hours), duration > 0, duration <= 8760 else {
                throw Problem("Enter a positive duration of at most 8760 hours.")
            }
            fields = ["client_id":"me","sdate":try future(),"duration":duration,"maintenance_category":category]
            details.append("\(hours) hours  ·  \(category)")
        }
        return Review(action:action,account:account,machine:host.id,path:path,
                      method:action == .unlist ? "DELETE" : "PUT",
                      payload:action == .unlist ? nil : fields,details:details)
    }
}

@MainActor struct ManageView: View {
    @ObservedObject var store: Dashboard
    let host: Machine
    @Environment(\.dismiss) private var dismiss
    @State private var draft = Draft()
    @State private var review: Review?
    @State private var working = false
    @State private var error = ""

    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            HStack {
                Text(host.name).font(.title2.bold())
                Spacer()
                Text("#"+host.id).foregroundStyle(.secondary)
            }
            Text(host.gpu+"  ·  "+host.status+"  ·  "+host.verification)
            if let pending = review {
                Text(pending.action.rawValue).font(.headline)
                Text("Account #"+pending.account+"  ·  Machine #"+pending.machine)
                ForEach(pending.details,id:\.self) { detail in Text(detail).monospacedDigit() }
                Text(pending.action.effect).foregroundStyle(.orange)
            } else {
                Form {
                    LabeledContent("Current hourly price",value:store.money(host.price,digits:4))
                    LabeledContent("Minimum bid",value:store.money(host.bid,digits:4))
                    if !host.location.isEmpty { LabeledContent("Location",value:host.location) }
                    if !host.driver.isEmpty { LabeledContent("Driver",value:host.driver) }
                    LabeledContent("Disk",value:measure(host.disk," GB"))
                    LabeledContent("Upload / download",value:measure(host.upload,"")+" / "+measure(host.download," Mbps"))
                    Picker("Action",selection:$draft.action) {
                        ForEach(Change.allCases) { Text($0.rawValue).tag($0) }
                    }
                    if draft.action == .price || draft.action == .list {
                        TextField("GPU / hour (USD)",text:$draft.price)
                    }
                    if draft.action == .bid || draft.action == .list {
                        TextField("Minimum bid / hour (USD)",text:$draft.bid)
                    }
                    if draft.action == .list {
                        TextField("Upload / GB (USD)",text:$draft.upload)
                        TextField("Download / GB (USD)",text:$draft.download)
                        TextField("Disk / GB / month (USD)",text:$draft.disk)
                        Stepper("Minimum GPUs  ·  \(draft.group)",value:$draft.group,in:1...(host.count ?? 1))
                        DatePicker("Available until",selection:$draft.when)
                    }
                    if draft.action == .schedule {
                        DatePicker("Start",selection:$draft.when)
                        TextField("Duration in hours",text:$draft.hours)
                        Picker("Category",selection:$draft.category) {
                            ForEach(["gpu","power","internet","disk","software","other"],id:\.self) { Text($0).tag($0) }
                        }
                    }
                }.formStyle(.grouped)
                Text(draft.action.effect).font(.callout)
            }
            if !error.isEmpty { Text(error).foregroundStyle(.orange) }
            HStack {
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if working { ProgressView().controlSize(.small) }
                if let pending = review {
                    Button("Back") { review = nil }
                    Button("Confirm change",role:.destructive) { submit(pending) }
                } else {
                    Button("Review change") { prepare() }.buttonStyle(.borderedProminent)
                }
            }
        }.padding(24).frame(width:500,height:review == nil ? 650 : 470)
        .disabled(working).interactiveDismissDisabled(working)
        .onAppear {
            draft.price = host.price.map { String(format:"%.8f",$0) } ?? ""
            draft.bid = host.bid.map { String(format:"%.8f",$0) } ?? ""
        }
    }
    private func prepare() {
        guard !working, let api = store.api else { return }
        working = true
        error = ""
        Task { @MainActor in
            defer { working = false }
            do {
                let user = try await api.get("users/current")
                let account = try idString(user["id"])
                let fleet = try await api.machines(account)
                guard account == store.snapshot.account, let current = fleet.first(where: { $0.id == host.id })
                    else { throw Problem("Account or machine changed. Refresh the dashboard.") }
                guard current.price == host.price, current.bid == host.bid else {
                    throw Problem("Pricing changed. Refresh and review the latest amounts.")
                }
                review = try draft.review(current,account:account)
            } catch { self.error = error.localizedDescription }
        }
    }
    private func submit(_ pending: Review) {
        guard !working, let api = store.api, pending.account == store.snapshot.account else { return }
        working = true
        Task { @MainActor in
            defer { working = false }
            do {
                try await pending.send(api)
                store.receipt = "Confirmed · "+pending.action.rawValue+" · "+host.name
                dismiss()
                await store.refresh()
            } catch {
                review = nil
                self.error = error.localizedDescription+" Check Vast.ai before retrying."
            }
        }
    }
}
