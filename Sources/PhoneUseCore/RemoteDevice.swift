import Foundation

/// A phone reached over Phone Harness's remote-phone protocol (`GET /ops`, `POST /op`): the MobileGym
/// bridge today, the iPhone app later. Coordinates are pixels of the phone's screenshot.
public struct RemoteDevice: DeviceController {
    public let baseURL: URL
    public let token: String
    public var session: URLSession

    public init(baseURL: URL, token: String, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.token = token
        self.session = session
    }

    public struct RemoteError: Error, CustomStringConvertible {
        public let description: String
    }

    func op(_ name: String, _ kw: JSONValue = [:], timeout: TimeInterval = 60) async throws -> JSONValue {
        var request = URLRequest(url: baseURL.appendingPathComponent("op"))
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(JSONValue.object(["op": .string(name), "kw": kw]))
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONDecoder().decode(JSONValue.self, from: data)) ?? .null
        guard status == 200 else {
            let message = json["error"]?.stringValue ?? "HTTP \(status)"
            if json["unsupported"] == true { throw DeviceUnsupported(message) }
            throw RemoteError(description: message)
        }
        return json["result"] ?? .null
    }

    public func screenshot() async throws -> Screenshot {
        let result = try await op("screen.capture")
        // The protocol carries PNG; the agent works on JPEG.
        guard let b64 = result["png_b64"]?.stringValue, let png = Data(base64Encoded: b64),
              let shot = Screenshot(image: png) else { throw RemoteError(description: "the phone sent no readable screenshot") }
        return shot
    }

    public func tap(x: Int, y: Int) async throws { _ = try await op("input.tap", ["x": .int(x), "y": .int(y)]) }

    public func longPress(x: Int, y: Int, seconds: Double) async throws {
        _ = try await op("input.press", ["x": .int(x), "y": .int(y), "duration": .double(seconds)])
    }

    public func swipe(fromX: Int, fromY: Int, toX: Int, toY: Int, seconds: Double) async throws {
        _ = try await op("input.drag", ["x1": .int(fromX), "y1": .int(fromY), "x2": .int(toX), "y2": .int(toY),
                                        "duration": .double(seconds), "steps": 14])
    }

    public func typeText(_ text: String) async throws {
        _ = try await op("input.text", ["s": .string(text), "delay": .double(0.03), "keystrokes": false])
    }

    public func pressEnter() async throws { _ = try await op("input.keys", ["combo": "enter"]) }
    public func clearText() async throws { _ = try await op("input.text", ["s": "", "clear": true]) }
    public func pressHome() async throws { _ = try await op("nav.home") }
    public func pressBack() async throws { _ = try await op("nav.back") }

    public func openApp(named name: String) async throws -> Bool {
        do {
            _ = try await op("apps.launch", ["name": .string(name)], timeout: 90)
            return true
        } catch let error as RemoteError where error.description.contains("no installed app") {
            return false
        }
    }
}

/// Phones that read their accessibility tree (a UI-test runner serving the protocol) list and tap by element.
/// An empty list means this phone cannot read one, and the agent falls back to its screenshot path.
extension RemoteDevice: ElementReader, ElementTapper, ValueSetter {
    public func elements() async -> [ScreenElement] {
        guard case .array(let items) = (try? await op("screen.elements")) ?? .null else { return [] }
        return items.compactMap(HarnessHost.element)
    }

    public func tap(_ element: ScreenElement) async throws {
        _ = try await op("element.tap", ["element": HarnessHost.json(element)])
    }

    public func setValue(_ value: String, on element: ScreenElement) async throws {
        _ = try await op("element.set_value", ["element": HarnessHost.json(element), "value": .string(value)])
    }
}
