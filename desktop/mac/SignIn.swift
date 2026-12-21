import SwiftUI

@MainActor struct SignInView: View {
    @ObservedObject var store: Dashboard
    let kind: Login
    @Environment(\.dismiss) private var dismiss
    @State private var agentIP = UserDefaults.standard.string(forKey: "agentIP") ?? ""
    @State private var agentPort = UserDefaults.standard.string(forKey: "agentPort") ?? "9455"
    @State private var secret = ""
    @State private var error = ""
    @State private var submitting = false
    @State private var identity: AgentIdentity?
    @State private var showingIdentity = false
    var body: some View {
        VStack(alignment:.leading,spacing:17) {
            Text(kind == .vast ? "Vast.ai account" : "Vitals connection").font(.title2.bold())
            if kind == .vast {
                if store.connected || store.savedVast {
                    HStack {
                        Text(store.connected ? "Account #"+store.snapshot.account : "Saved Vast.ai account")
                        Spacer()
                        Button(store.connected ? "Disconnect" : "Forget connection", role: .destructive) {
                            Task {
                                do { try await store.signOut(); dismiss() }
                                catch { self.error = error.localizedDescription }
                            }
                        }.disabled(store.busy || store.restoringVast)
                    }
                }
                Text("Use a key with account, machine and earnings read access. Payouts need billing_read. Confirmed changes require machine_write.")
                SecureField("Vast.ai API key",text:$secret)
                Link("Manage API keys ↗",destination:URL(string:"https://cloud.vast.ai/manage-keys/")!)
            } else {
                HStack {
                    VStack(alignment:.leading) {
                        Text("Host IP address").font(.caption)
                        TextField("Private IPv4 address", text: $agentIP)
                    }
                    VStack(alignment:.leading) {
                        Text("Port").font(.caption)
                        TextField("9455", text: $agentPort)
                    }.frame(width:112)
                }
                SecureField("Agent password", text: $secret)
            }
            Text("Connections and API keys are saved locally in this app’s private container file, readable only by your user. Forget a connection to remove its saved credentials.")
                .foregroundStyle(.secondary)
            if !error.isEmpty { Text(error).foregroundStyle(.orange) }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if submitting { ProgressView().controlSize(.small) }
                Button("Connect") { connect() }.keyboardShortcut(.defaultAction)
                    .disabled(secret.isEmpty || (kind == .vast ? store.busy || store.restoringVast : store.connecting))
            }
        }.controlSize(.large).textFieldStyle(.roundedBorder).padding(25).frame(width:450)
        .disabled(submitting).interactiveDismissDisabled(submitting)
        .alert(identity?.hasChanged == true ? "Confirm the changed host" : "Identify the host",
               isPresented: $showingIdentity, presenting: identity) { host in
            Button("Cancel", role: .cancel) { identity = nil }
            Button("Code matches") { identity = nil; connect(confirmed: host) }
        } message: { host in
            Text("Host ID: " + host.identificationCode + "\nCompare this ID with the one displayed on the host.")
        }
    }

    private func connect(confirmed: AgentIdentity? = nil) {
        guard !submitting else { return }
        submitting = true
        let value = secret
        error = ""
        Task { @MainActor in
            defer { submitting = false }
            do {
                if kind == .vast {
                    try await store.signIn(value)
                } else {
                    let host: AgentIdentity
                    if let confirmed {
                        host = confirmed
                    } else {
                        host = try await AgentEndpoint(ip: agentIP, port: agentPort).discover()
                        guard host.isTrusted else {
                            identity = host
                            showingIdentity = true
                            return
                        }
                    }
                    try await store.signInAgent(identity: host, password: value)
                }
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
