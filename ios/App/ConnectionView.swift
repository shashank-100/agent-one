import PhoneUseCore
import SwiftUI

/// A phone served over the remote-phone protocol (for example the tree host) for the agent to drive.
@MainActor
@Observable
final class ConnectionModel {
    var remoteURL: String = UserDefaults.standard.string(forKey: "remoteURL") ?? "" {
        didSet { UserDefaults.standard.set(remoteURL, forKey: "remoteURL") }
    }
    /// `-remoteToken` on launch, with `-remoteURL`, points a run at a phone served over the protocol (the tree host).
    var remoteToken: String = UserDefaults.standard.string(forKey: "remoteToken") ?? ""

    func remoteDevice() -> RemoteDevice? {
        guard let url = URL(string: remoteURL), url.scheme != nil, !remoteToken.isEmpty else { return nil }
        return RemoteDevice(baseURL: url, token: remoteToken)
    }
}

struct ConnectionView: View {
    @Bindable var connection: ConnectionModel

    var body: some View {
        NavigationStack {
            Form {
                Section("Phone to drive") {
                    TextField("https://…", text: $connection.remoteURL)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                    SecureField("Token", text: $connection.remoteToken)
                    Text("The agent drives the phone at this address over the remote-phone protocol, for example the hosted test phone's bridge.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Connection")
        }
    }
}
