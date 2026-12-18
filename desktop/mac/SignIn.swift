import SwiftUI

@MainActor struct SignInView: View {
    @ObservedObject var store: Dashboard
    let kind: Login
    @Environment(\.dismiss) private var dismiss
    @State private var ip = UserDefaults.standard.string(forKey: "hubIP") ?? ""
    @State private var port = UserDefaults.standard.string(forKey:"hubPort") ?? "30333"
    @State private var hubName = UserDefaults.standard.string(forKey: "hubName") ?? ""
    @State private var agentIP = UserDefaults.standard.string(forKey: "agentIP") ?? ""
    @State private var agentPort = UserDefaults.standard.string(forKey: "agentPort") ?? "9455"
    @State private var direct = UserDefaults.standard.object(forKey: "useDirectAgent") as? Bool ?? true
    @State private var email = ""
    @State private var secret = ""
    @State private var useToken = false
    @State private var error = ""
    @State private var submitting = false
    @State private var identity: AgentIdentity?
    @State private var showingCertificate = false
    var body: some View {
        VStack(alignment:.leading,spacing:17) {
            Text(kind == .vast ? "Vast.ai account" : "Vitals connection").font(.title2.bold())
            if kind == .vast {
                if store.connected {
                    HStack {
                        Text("Account #"+store.snapshot.account)
                        Spacer()
                        Button("Disconnect") { store.signOut(); dismiss() }.disabled(store.busy)
                    }
                }
                Text("Use a key with account, machine and earnings read access. Payouts need billing_read. Confirmed changes require machine_write.")
                SecureField("Vast.ai API key",text:$secret)
                Link("Manage API keys ↗",destination:URL(string:"https://cloud.vast.ai/manage-keys/")!)
            } else {
                Picker("Source", selection: $direct) {
                    Text("Direct agent").tag(true)
                    Text("Beszel").tag(false)
                }
                .pickerStyle(.segmented)
                .onChange(of: direct) { _, _ in
                    secret = ""
                    error = ""
                }
                HStack {
                    VStack(alignment:.leading) {
                        Text(direct ? "Host IP address" : "Hub IP address").font(.caption)
                        TextField("Private IPv4 address", text: direct ? $agentIP : $ip)
                    }
                    VStack(alignment:.leading) {
                        Text("Port").font(.caption)
                        TextField(direct ? "9455" : "30333", text: direct ? $agentPort : $port)
                    }.frame(width:112)
                }
                if direct {
                    SecureField("Agent password", text: $secret)
                } else {
                    TextField("Beszel system name", text: $hubName)
                    Text("HTTP sends credentials unencrypted. Use a trusted network and an account that can read this system.")
                        .foregroundStyle(.orange)
                    Picker("Sign in with",selection:$useToken) {
                        Text("Email and password").tag(false)
                        Text("User token").tag(true)
                    }.onChange(of:useToken) { _,_ in secret = "" }
                    if !useToken { TextField("Beszel email",text:$email) }
                    SecureField(useToken ? "Beszel user token" : "Beszel password",text:$secret)
                }
            }
            Text("Credentials stay in memory. Disconnect or quit to clear the session.").foregroundStyle(.secondary)
            if !error.isEmpty { Text(error).foregroundStyle(.orange) }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if submitting { ProgressView().controlSize(.small) }
                Button("Connect") { connect() }.keyboardShortcut(.defaultAction)
                    .disabled(secret.isEmpty || (kind == .vast && store.busy))
            }
        }.controlSize(.large).textFieldStyle(.roundedBorder).padding(25).frame(width:450)
        .disabled(submitting).interactiveDismissDisabled(submitting)
        .alert(identity?.hasChanged == true ? "Agent certificate changed" : "Verify agent certificate",
               isPresented: $showingCertificate, presenting: identity) { identity in
            Button("Cancel", role: .cancel) { self.identity = nil }
            Button("Trust certificate") {
                self.identity = nil
                connect(approved: identity)
            }
        } message: { identity in
            Text("Compare this fingerprint with the one printed on the host. Trust it only if they match.\n\n" +
                 identity.displayedFingerprint)
        }
    }
    private func connect(approved: AgentIdentity? = nil) {
        guard !submitting else { return }
        submitting = true
        let value = secret
        if kind == .vast || !direct { secret = "" }
        error = ""
        Task { @MainActor in
            defer { submitting = false }
            do {
                if kind == .vast {
                    try await store.signIn(value)
                } else if direct {
                    let host: AgentIdentity
                    if let approved {
                        host = approved
                    } else {
                        host = try await AgentEndpoint(ip: agentIP, port: agentPort).discover()
                        guard host.isTrusted else {
                            identity = host
                            showingCertificate = true
                            return
                        }
                    }
                    try await store.signInAgent(identity: host, password: value)
                } else {
                    try await store.signInHub(ip: ip, port: port, name: hubName, email: email,
                                              password: useToken ? "" : value, token: useToken ? value : "")
                }
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
