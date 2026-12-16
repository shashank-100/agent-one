import UIKit

/// Runs a shortcut through Shortcuts' x-callback-url and waits for it to come back to the app: x-success (with the
/// shortcut's output), x-error (with Shortcuts' message) or x-cancel. Each run has its own id in its callback links, so
/// a late callback from an earlier run is ignored. The app's URL handler passes agentone://shortcut links to
/// ``handle(_:)``.
@MainActor enum ShortcutCallback {
    private struct Waiting {
        let id: String
        let continuation: CheckedContinuation<URL?, Never>
        let timer: Task<Void, Never>
    }

    private static var waiting: Waiting?

    /// Opens Shortcuts to run `name` and returns its output (empty when it has none). Throws with Shortcuts' reason
    /// when it fails, and returns early when the run is stopped.
    static func run(_ name: String) async throws -> String {
        let id = UUID().uuidString
        func link(_ outcome: String) -> String { "agentone://shortcut/\(outcome)?run=\(id)" }
        var url = URLComponents(string: "shortcuts://x-callback-url/run-shortcut")!
        url.queryItems = [URLQueryItem(name: "name", value: name),
                          URLQueryItem(name: "x-success", value: link("success")),
                          URLQueryItem(name: "x-error", value: link("error")),
                          URLQueryItem(name: "x-cancel", value: link("cancel"))]
        guard let runLink = url.url, await UIApplication.shared.open(runLink) else {
            throw PhoneAgentError("Shortcuts could not be opened to run \"\(name)\".")
        }
        let result: URL? = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let timer = Task { @MainActor in
                    try? await Task.sleep(for: .seconds(90))
                    if !Task.isCancelled { finish(id: id, with: nil) }
                }
                if let earlier = waiting { finish(id: earlier.id, with: nil) }
                waiting = Waiting(id: id, continuation: continuation, timer: timer)
            }
        } onCancel: {
            Task { @MainActor in finish(id: id, with: nil) }
        }
        try Task.checkCancellation()
        guard let result else { throw PhoneAgentError("Shortcuts did not come back after running \"\(name)\".") }
        let items = URLComponents(url: result, resolvingAgainstBaseURL: false)?.queryItems ?? []
        switch result.path {
        case "/success": return items.first { $0.name == "result" }?.value ?? ""
        case "/cancel": throw PhoneAgentError("The shortcut \"\(name)\" was cancelled.")
        default:
            let reason = items.first { $0.name == "errorMessage" }?.value
            throw PhoneAgentError("The shortcut \"\(name)\" failed: \(reason ?? "Shortcuts gave no reason").")
        }
    }

    /// True when the link was a Shortcuts callback. Only a link for the run that is waiting, with a known outcome,
    /// ends that wait.
    @discardableResult static func handle(_ url: URL) -> Bool {
        guard url.scheme == "agentone", url.host == "shortcut" else { return false }
        guard ["/success", "/error", "/cancel"].contains(url.path),
              let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "run" })?.value
        else { return true }
        finish(id: id, with: url)
        return true
    }

    private static func finish(id: String, with url: URL?) {
        guard let current = waiting, current.id == id else { return }
        waiting = nil
        current.timer.cancel()
        current.continuation.resume(returning: url)
    }
}
