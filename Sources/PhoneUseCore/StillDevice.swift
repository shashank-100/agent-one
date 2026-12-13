import Foundation

/// A phone that is one still screenshot: actions are printed, not performed. For the Mac tools that test the model
/// (`phoneuse-probe`) and the remote-phone protocol (`phoneuse-host`) without a phone.
public struct StillDevice: DeviceController {
    public let shot: Screenshot

    public init(shot: Screenshot) { self.shot = shot }

    #if canImport(ImageIO)
    /// Loads a PNG or JPEG file.
    public init?(file path: String) {
        guard let data = FileManager.default.contents(atPath: path), let shot = Screenshot(image: data) else { return nil }
        self.shot = shot
    }
    #endif

    public func screenshot() async throws -> Screenshot { shot }
    public func tap(x: Int, y: Int) async throws { print("tap \(x),\(y) of \(shot.width)x\(shot.height)") }
    public func longPress(x: Int, y: Int, seconds: Double) async throws { print("hold \(x),\(y) \(seconds)s") }
    public func swipe(fromX: Int, fromY: Int, toX: Int, toY: Int, seconds: Double) async throws {
        print("swipe \(fromX),\(fromY) -> \(toX),\(toY) \(seconds)s")
    }
    public func typeText(_ text: String) async throws { print("type \"\(text)\"") }
    public func pressEnter() async throws { print("enter") }
    public func pressHome() async throws { print("home") }
    public func openApp(named name: String) async throws -> Bool {
        print("open \(name)")
        return true
    }
}
