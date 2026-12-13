import Foundation
import PiDurableKit

/// Where the agent's model runs. As in Pelican, the phone talks straight to the person's own AI, with no server of ours
/// in between: Claude signed in with their Claude plan or an API key (kept in the Keychain), or Claude Code on their Mac.
enum AI {
    enum Source: String { case claude, mac }

    static let sourceKey = "phoneuse.ai"
    static var source: Source { UserDefaults.standard.string(forKey: sourceKey).flatMap(Source.init) ?? .claude }

    static let models = Models(credentials: .keychain(service: "com.agent1ai.app.ai"))

    private static let mac: ProviderID = "agentone"

    struct NotConnected: LocalizedError {
        var errorDescription: String? { "Connect Claude in Settings first: sign in with your Claude plan or add an API key." }
    }

    static func isClaudeConnected() async -> Bool { (try? await models.isConfigured(.anthropic)) ?? false }

    /// The model to run on, for the source picked in Settings.
    static func model() async throws -> ModelRef {
        switch source {
        case .mac:
            // The Mac's bridge speaks the OpenAI chat API and runs Claude Code with the person's own subscription.
            try? await models.unregister(mac)
            try await models.register(CustomProvider(
                id: mac, name: "Claude Code on your Mac", baseURL: Bridge.url.appendingPathComponent("v1"),
                api: .openAICompletions, apiKey: "none",
                models: [.init(id: "agent-one", input: ["text", "image"], contextWindow: 128_000, maxTokens: 4096,
                               compat: ["supportsDeveloperRole": false, "supportsStore": false])]))
            return ModelRef(provider: mac, modelId: "agent-one")
        case .claude:
            guard await isClaudeConnected() else { throw NotConnected() }
            _ = try? await models.refresh(providers: [.anthropic])
            let ids = try await models.models(for: .anthropic).map(\.modelId)
            return .anthropic(ids.contains("claude-opus-5-5") ? "claude-opus-5-5" : ids.filter { $0.hasPrefix("claude-opus") }.max() ?? "claude-opus-4-8")
        }
    }
}
