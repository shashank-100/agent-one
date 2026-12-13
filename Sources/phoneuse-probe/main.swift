// Sends one saved screenshot and a task to the model and prints the action it chooses.
// Usage: swift run phoneuse-probe <screenshot.png|jpg> "task"
// The model is Claude Code behind the local bridge (AGENTONE_BRIDGE_URL, default http://127.0.0.1:8766).
import Foundation
import PhoneUseCore

let arguments = CommandLine.arguments
guard arguments.count == 3 else {
    print("usage: phoneuse-probe <screenshot> \"task\"")
    exit(2)
}
guard let device = StillDevice(file: arguments[1]) else {
    print("Could not read an image from \(arguments[1])")
    exit(2)
}
let environment = ProcessInfo.processInfo.environment

/// Nobody is at the phone: approvals are allowed, hand-overs stop, questions go unanswered.
struct ConsoleUser: UserInteraction {
    func approve(action summary: String, target: String) async -> Bool { print("(approval asked: \(target))"); return true }
    func handOver(reason: String) async -> Bool { print("(hand-over: \(reason))"); return false }
    func ask(question: String) async -> String? { print("(question: \(question))"); return nil }
}

var config = AgentConfig()
config.maxSteps = 1
config.coordinates = environment["PHONEUSE_COORDS"].flatMap(CoordinateSpace.init(rawValue:))
config.settle = .zero
let agent = Agent(
    device: device, model: LocalModelClient(base: URL(string: environment["AGENTONE_BRIDGE_URL"] ?? "http://127.0.0.1:8766")!),
    user: ConsoleUser(), config: config, onProgress: { print("step \($0.step): \($0.summary)") })
let result = await agent.run(task: arguments[2])
print("outcome: \(result.outcome)")
print("tokens: \(result.usage.input) in, \(result.usage.output) out, \(result.usage.cacheRead) cached")
print("estimated cost $\(String(format: "%.4f", result.usage.estimatedCost(.opus55)))")
