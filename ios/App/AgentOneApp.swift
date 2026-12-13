import SwiftUI

@main
struct AgentOneApp: App {
    private let connection = ConnectionModel()

    var body: some Scene {
        WindowGroup {
            ChatsHome(connection: connection)
                #if AGENTONE_DEVCONTROL
                // `-controlProbe YES -probeX x -probeY y` checks on launch whether this app can drive other apps.
                .task {
                    guard UserDefaults.standard.bool(forKey: "controlProbe") else { return }
                    let x = UserDefaults.standard.integer(forKey: "probeX"), y = UserDefaults.standard.integer(forKey: "probeY")
                    let report = await OnDeviceController().probe(tapAt: (x, y))
                    print("CONTROL_PROBE\n\(report)\nCONTROL_PROBE_END")
                }
                #endif
        }
    }
}
