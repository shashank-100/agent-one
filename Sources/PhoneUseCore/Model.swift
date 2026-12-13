import Foundation

public struct ToolCall: Sendable, Equatable {
    public let id: String
    public let name: String
    public let input: JSONValue
}

public struct TokenUsage: Codable, Sendable, Equatable {
    public var input = 0
    public var output = 0
    public var cacheRead = 0
    public var cacheWrite = 0

    public init(input: Int = 0, output: Int = 0, cacheRead: Int = 0, cacheWrite: Int = 0) {
        self.input = input
        self.output = output
        self.cacheRead = cacheRead
        self.cacheWrite = cacheWrite
    }

    public var total: Int { input + output + cacheRead + cacheWrite }

    public static func += (l: inout TokenUsage, r: TokenUsage) {
        l.input += r.input
        l.output += r.output
        l.cacheRead += r.cacheRead
        l.cacheWrite += r.cacheWrite
    }
}

/// US dollars per million tokens.
public struct Pricing: Sendable, Equatable {
    public var input: Double
    public var output: Double
    public var cacheRead: Double
    public var cacheWrite: Double

    public init(input: Double, output: Double, cacheRead: Double, cacheWrite: Double) {
        self.input = input
        self.output = output
        self.cacheRead = cacheRead
        self.cacheWrite = cacheWrite
    }

    /// Claude Opus 5.5 list prices. The cache-write rate is assumed to be 1.25× input, the usual
    /// five-minute rate; check it against the pricing page before relying on the totals.
    public static let opus55 = Pricing(input: 4, output: 20, cacheRead: 0.20, cacheWrite: 5)
}

extension TokenUsage {
    public func estimatedCost(_ pricing: Pricing) -> Double {
        (Double(input) * pricing.input + Double(output) * pricing.output
            + Double(cacheRead) * pricing.cacheRead + Double(cacheWrite) * pricing.cacheWrite) / 1_000_000
    }
}

public struct ModelReply: Sendable {
    /// The assistant content exactly as returned. It is appended to the history unchanged:
    /// thinking blocks are only valid in an unedited conversation.
    public let content: [JSONValue]
    public let stopReason: String
    public let usage: TokenUsage

    public init(content: [JSONValue], stopReason: String, usage: TokenUsage = TokenUsage()) {
        self.content = content
        self.stopReason = stopReason
        self.usage = usage
    }

    public var toolCalls: [ToolCall] {
        content.compactMap { block in
            guard block["type"]?.stringValue == "tool_use",
                  let id = block["id"]?.stringValue, let name = block["name"]?.stringValue else { return nil }
            return ToolCall(id: id, name: name, input: block["input"] ?? .object([:]))
        }
    }

    public var text: String {
        content.compactMap { $0["type"]?.stringValue == "text" ? $0["text"]?.stringValue : nil }.joined(separator: "\n")
    }
}

public protocol ModelClient: Sendable {
    /// The coordinate convention this model follows reliably.
    var coordinates: CoordinateSpace { get }
    func reply(system: String, tools: [JSONValue], messages: [JSONValue]) async throws -> ModelReply
}

extension ModelClient {
    public var coordinates: CoordinateSpace { .grid }
}

public struct ModelError: Error, CustomStringConvertible, Sendable {
    public let status: Int
    public let description: String
}
