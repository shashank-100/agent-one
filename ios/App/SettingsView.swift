import PiDurableKit
import SwiftUI

/// The address of the Claude Code bridge on the Mac, for the "Your Mac" choice.
enum Bridge {
    static let key = "phoneuse.bridgeURL"
    static let fallback = URL(string: "http://127.0.0.1:8766")!
    static var url: URL { UserDefaults.standard.string(forKey: key).flatMap(URL.init(string:)) ?? fallback }
}

struct SettingsView: View {
    @AppStorage(AI.sourceKey) private var source = AI.Source.agentone.rawValue
    @AppStorage(Bridge.key) private var address = Bridge.fallback.absoluteString
    @State private var connected = false
    @State private var apiKey = ""
    @State private var message: String?
    @State private var ownerKey = ""
    @State private var hasOwnerKey = AgentOneCloud.Owner.key != nil

    var body: some View {
        Form {
            Section {
                Picker("AI", selection: $source) {
                    Text("Agent One").tag(AI.Source.agentone.rawValue)
                    Text("Your own Claude").tag(AI.Source.claude.rawValue)
                    #if DEBUG
                    Text("Claude Code on your Mac").tag(AI.Source.mac.rawValue)
                    #endif
                }
            } footer: {
                Text(source == AI.Source.agentone.rawValue
                     ? "Claude Opus, free with a daily limit. Screenshots pass through Agent One's server to Anthropic and are never stored."
                     : "Your messages go straight to the AI you choose.")
            }

            if source == AI.Source.agentone.rawValue {
                Section("Owner") {
                    if hasOwnerKey {
                        Label("Using your own Claude plan", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        Button("Remove owner key", role: .destructive) { AgentOneCloud.Owner.set(nil); hasOwnerKey = false }
                    } else {
                        SecureField("Owner key", text: $ownerKey)
                            .autocorrectionDisabled().textInputAutocapitalization(.never)
                        Button("Save owner key") {
                            AgentOneCloud.Owner.set(ownerKey.trimmingCharacters(in: .whitespacesAndNewlines))
                            ownerKey = ""; hasOwnerKey = AgentOneCloud.Owner.key != nil
                        }.disabled(ownerKey.isEmpty)
                    }
                    Text("Only for the person who runs Agent One's server: their key makes this iPhone use their Claude plan. Everyone else leaves this empty.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } else if source == AI.Source.claude.rawValue {
                Section("Claude") {
                    if connected {
                        Label("Connected", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        Button("Disconnect", role: .destructive) { Task { await disconnect() } }
                    } else {
                        Button("Sign in with Claude") { Task { await signIn() } }
                        SecureField("Or paste an API key (sk-ant-…)", text: $apiKey)
                            .autocorrectionDisabled().textInputAutocapitalization(.never)
                        Button("Save API key") { Task { await save() } }.disabled(apiKey.isEmpty)
                    }
                    Text("Sign in uses your Claude Pro or Max plan. An API key from console.anthropic.com is billed by Anthropic. Either one stays in this iPhone's Keychain.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } else {
                Section("Claude Code on your Mac") {
                    TextField("Bridge address", text: $address)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    Text("Run node local/claude-code.mjs on your Mac. Use http://127.0.0.1:8766 in the simulator; on an iPhone, your Mac's local network address. Restart the app after changing it.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            if let message { Section { Text(message).font(.footnote) } }
        }
        .task { connected = await AI.isClaudeConnected() }
    }

    private func signIn() async {
        do {
            try await AI.models.login(to: .anthropic, interaction: .webAuthenticationSession())
            connected = await AI.isClaudeConnected(); message = nil
        } catch { message = "Sign-in did not finish: \(error.localizedDescription)" }
    }

    private func save() async {
        do {
            try await AI.models.setAPIKey(apiKey.trimmingCharacters(in: .whitespacesAndNewlines), for: .anthropic)
            apiKey = ""; connected = await AI.isClaudeConnected(); message = nil
        } catch { message = "Could not save the key: \(error.localizedDescription)" }
    }

    private func disconnect() async {
        try? await AI.models.logout(from: .anthropic)
        try? await AI.models.setAPIKey(nil, for: .anthropic)
        connected = await AI.isClaudeConnected()
    }
}
