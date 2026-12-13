// Serves the remote-phone protocol from this Mac with a still screenshot standing in for the iPhone, so a
// protocol client (Hermes) can be tested without a phone. Taps and typing are printed, not performed.
// Usage: swift run phoneuse-host <screenshot.png|jpg> [port] ; token from PHONEUSE_TOKEN or generated.
import Foundation
import PhoneUseCore

let arguments = CommandLine.arguments
guard arguments.count >= 2, let device = StillDevice(file: arguments[1]) else {
    print("usage: phoneuse-host <screenshot> [port]")
    exit(2)
}
let token = ProcessInfo.processInfo.environment["PHONEUSE_TOKEN"] ?? UUID().uuidString
let server = try HarnessServer(host: HarnessHost(device: device), token: token,
                               port: arguments.count > 2 ? UInt16(arguments[2]) ?? 0 : 0)
let port = try await server.start()
print("listening on http://127.0.0.1:\(port)  token \(token)")
setvbuf(stdout, nil, _IOLBF, 0)
while true { try await Task.sleep(for: .seconds(3600)) }
