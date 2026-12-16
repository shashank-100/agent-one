import Foundation
import PiDurableKit

/// Where the agent's model runs: Agent One's own Claude (our worker, free with a daily limit, answering only this app),
/// the person's own Claude (signed in with their Claude plan or an API key, kept in the Keychain), or Claude Code on
/// their Mac (development builds).
enum AI {
    enum Source: String { case agentone, claude, mac }

    static let sourceKey = "phoneuse.ai"
    static var source: Source { UserDefaults.standard.string(forKey: sourceKey).flatMap(Source.init) ?? .agentone }

    static let models = Models(credentials: .keychain(service: "com.agent1ai.app.ai"),
                               runtime: Runtime(configuration: .init(urlSessionConfiguration: AgentOneCloud.session)))

    private static let mac: ProviderID = "agentone"
    private static let cloud: ProviderID = "agentone-cloud"

    struct NotConnected: LocalizedError {
        var errorDescription: String? { "Connect Claude in Settings first: sign in with your Claude plan or add an API key." }
    }

    static func isClaudeConnected() async -> Bool { (try? await models.isConfigured(.anthropic)) ?? false }

    /// The model to run on, for the source picked in Settings.
    static func model() async throws -> ModelRef {
        switch source {
        case .agentone:
            // The worker fixes the model and holds the key; the app's own signature is what lets it in.
            guard AgentOneCloud.canSign else { throw AgentOneCloud.Unverified() }
            try? await models.unregister(cloud)
            try await models.register(CustomProvider(
                id: cloud, name: "Agent One", baseURL: AgentOneCloud.url, api: .anthropicMessages, apiKey: "app",
                models: [.init(id: "claude-opus-5-5", input: ["text", "image"], contextWindow: 200_000, maxTokens: 8192)]))
            return ModelRef(provider: cloud, modelId: "claude-opus-5-5")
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
