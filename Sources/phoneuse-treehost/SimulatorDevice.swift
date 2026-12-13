import Foundation
import PhoneUseCore
import SimBridge

/// A booted iOS simulator as a phone, with no XCTest: its accessibility tree is the element list, and taps, swipes,
/// keys and Home go in as hardware events. Coordinates are screenshot pixels, as for every other phone.
actor SimulatorDevice: DeviceController, ElementReader, ElementTapper, ValueSetter {
    let udid: String
    private let bridge: SimBridge

    init(udid: String, developerDir: String) throws {
        self.udid = udid
        bridge = try SimBridge(udid: udid, developerDir: developerDir)
    }

    // MARK: - Eyes

    func screenshot() async throws -> Screenshot {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("treehost-\(udid).png")
        try simctl("io", udid, "screenshot", "--type=png", file.path)
        guard let shot = Screenshot(image: try Data(contentsOf: file)) else { throw DeviceUnsupported("unreadable screenshot") }
        return shot
    }

    func elements() async -> [ScreenElement] {
        let screen = bridge.screenSize
        var seen = Set<String>()
        return bridge.nodes().compactMap { node in
            guard let kind = Self.kind(of: node) else { return nil }
            let text = Self.text(of: node)
            let f = node.frame
            guard f.width >= 4, f.height >= 4, !text.isEmpty || kind == "field" else { return nil }
            let place: ScreenElement.Place = f.minY >= screen.height ? .below : (f.maxY <= 0 ? .above : .onScreen)
            guard seen.insert("\(kind)|\(text)|\(Int(f.midX)),\(Int(f.midY))").inserted else { return nil }
            let s = bridge.scale
            return ScreenElement(text: String(text.prefix(80)), x: Int(f.minX * s), y: Int(f.minY * s),
                                 width: Int(f.width * s), height: Int(f.height * s), tappable: kind != "text", kind: kind, place: place)
        }
    }

    static func kind(of node: SimNode) -> String? {
        if node.subrole == "AXSecureTextField" { return "field" }
        switch node.role {
        case "AXButton", "AXMenuButton", "AXPopUpButton": return "button"
        case "AXLink": return "link"
        case "AXTextField", "AXTextArea", "AXSearchField", "AXComboBox": return "field"
        case "AXCheckBox", "AXSwitch", "AXToggle": return "switch"
        case "AXSlider": return "slider"
        case "AXIncrementor", "AXPicker": return "picker"
        case "AXCell", "AXRow": return "cell"
        case "AXStaticText", "AXHeading": return node.label.count <= 80 ? "text" : nil
        default: return nil
        }
    }

    static func text(of node: SimNode) -> String {
        [node.label, node.value, node.identifier].first { !$0.isEmpty }?.replacingOccurrences(of: "\n", with: " ") ?? ""
    }

    func focusedFieldIsSecure() async -> Bool {
        bridge.nodes().contains { $0.focused && $0.subrole == "AXSecureTextField" }
    }

    // MARK: - Hands

    func tap(x: Int, y: Int) async throws { touch([(x, y)], hold: 0.05) }

    func longPress(x: Int, y: Int, seconds: Double) async throws { touch([(x, y)], hold: seconds) }

    func swipe(fromX: Int, fromY: Int, toX: Int, toY: Int, seconds: Double) async throws {
        let steps = max(4, Int(seconds / 0.017))
        touch((0...steps).map { (fromX + (toX - fromX) * $0 / steps, fromY + (toY - fromY) * $0 / steps) }, hold: 0)
    }

    private func touch(_ pixels: [(Int, Int)], hold: Double) {
        let s = bridge.scale
        bridge.touch(along: pixels.map { NSValue(point: NSPoint(x: Double($0.0) / s, y: Double($0.1) / s)) }, holdSeconds: hold)
    }

    /// Plain ASCII is typed key by key; anything else goes through the pasteboard and Command-V.
    func typeText(_ text: String) async throws {
        guard text.allSatisfy({ Self.keys[$0] != nil }) else {
            try simctl("pbcopy", udid, input: Data(text.utf8))
            bridge.key(0x19, modifier: 0xE3)
            return
        }
        for character in text {
            let (usage, shift) = Self.keys[character]!
            bridge.key(usage, modifier: shift ? 0xE1 : 0)
        }
    }

    func pressEnter() async throws { bridge.key(0x28, modifier: 0) }

    func pressHome() async throws { bridge.pressHome() }

    func openApp(named name: String) async throws -> Bool {
        guard let id = try installedApps().first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame })?.id
            ?? installedApps().first(where: { $0.name.localizedCaseInsensitiveContains(name) })?.id else { return false }
        try simctl("launch", udid, id)
        return true
    }

    /// Presses the element itself (no point needed); falls back to a touch at its centre.
    func tap(_ element: ScreenElement) async throws {
        if let node = node(matching: element), bridge.press(node) { return }
        try await tap(x: element.center.x, y: element.center.y)
    }

    func setValue(_ value: String, on element: ScreenElement) async throws {
        guard let node = node(matching: element), bridge.setValue(value, of: node) else {
            throw DeviceUnsupported("could not set “\(element.text)”; read the screen again")
        }
    }

    private func node(matching element: ScreenElement) -> SimNode? {
        let s = bridge.scale
        let candidates = bridge.nodes().filter { Self.kind(of: $0) == element.kind && Self.text(of: $0).hasPrefix(element.text) }
        // Nearest to where the element was, for repeated labels.
        return candidates.min { a, b in
            abs(a.frame.midY * s - Double(element.center.y)) < abs(b.frame.midY * s - Double(element.center.y))
        }
    }

    // MARK: - simctl

    private func installedApps() throws -> [(name: String, id: String)] {
        let data = try simctl("listapps", udid)
        guard let apps = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: [String: Any]] else { return [] }
        return apps.map { id, info in ((info["CFBundleDisplayName"] ?? info["CFBundleName"]) as? String ?? id, id) }
    }

    @discardableResult
    private func simctl(_ arguments: String..., input: Data? = nil) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = ["simctl"] + arguments
        let out = Pipe(), stdin = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        if input != nil { process.standardInput = stdin }
        try process.run()
        if let input { stdin.fileHandleForWriting.write(input); try stdin.fileHandleForWriting.close() }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw DeviceUnsupported("simctl \(arguments.first ?? "") failed") }
        return data
    }

    /// US keyboard: character → (HID usage, Shift).
    static let keys: [Character: (Int32, Bool)] = {
        var map: [Character: (Int32, Bool)] = [" ": (0x2C, false), "\n": (0x28, false), "\t": (0x2B, false)]
        for (i, c) in "abcdefghijklmnopqrstuvwxyz".enumerated() {
            map[c] = (0x04 + Int32(i), false)
            map[Character(c.uppercased())] = (0x04 + Int32(i), true)
        }
        for (i, (plain, shifted)) in zip("1234567890", "!@#$%^&*()").enumerated() {
            map[plain] = (0x1E + Int32(i), false)
            map[shifted] = (0x1E + Int32(i), true)
        }
        for (usage, plain, shifted) in [(0x2D, "-", "_"), (0x2E, "=", "+"), (0x2F, "[", "{"), (0x30, "]", "}"), (0x31, "\\", "|"),
                                        (0x33, ";", ":"), (0x34, "'", "\""), (0x35, "`", "~"), (0x36, ",", "<"), (0x37, ".", ">"),
                                        (0x38, "/", "?")] as [(Int32, Character, Character)] {
            map[plain] = (usage, false)
            map[shifted] = (usage, true)
        }
        return map
    }()
}
