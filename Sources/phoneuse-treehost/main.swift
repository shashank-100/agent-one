// Serves the remote-phone protocol for a booted iOS simulator, read through its accessibility tree and driven with
// hardware events: no XCTest, no test runner. The app's tree mode and phoneuse-run both drive it.
// Usage: swift run phoneuse-treehost [udid|booted] [port] ; token from PHONEUSE_TOKEN or generated.
import Foundation
import PhoneUseCore

let arguments = CommandLine.arguments
let developerDir = ProcessInfo.processInfo.environment["DEVELOPER_DIR"] ?? "/Applications/Xcode.app/Contents/Developer"
var udid = arguments.count > 1 ? arguments[1] : "booted"
if udid == "booted" {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
    process.arguments = ["simctl", "list", "devices", "booted", "-j"]
    let out = Pipe()
    process.standardOutput = out
    try process.run()
    let json = try JSONSerialization.jsonObject(with: out.fileHandleForReading.readDataToEndOfFile()) as? [String: [String: [[String: Any]]]]
    guard let first = json?["devices"]?.values.flatMap({ $0 }).first?["udid"] as? String else {
        print("no booted simulator")
        exit(1)
    }
    udid = first
}

let device = try SimulatorDevice(udid: udid, developerDir: developerDir)
let token = ProcessInfo.processInfo.environment["PHONEUSE_TOKEN"] ?? UUID().uuidString
let server = try HarnessServer(host: HarnessHost(device: device), token: token,
                               port: arguments.count > 2 ? UInt16(arguments[2]) ?? 8791 : 8791)
let port = try await server.start()
setvbuf(stdout, nil, _IOLBF, 0)
print("simulator \(udid) on http://127.0.0.1:\(port)  token \(token)")
while true { try await Task.sleep(for: .seconds(3600)) }
