import CryptoKit
import DeviceCheck
import Security
import Foundation

/// Agent One's own Claude: a Cloudflare worker (`cloud/`) that holds our Anthropic key and answers only this app. Every
/// model request is signed with App Attest, so the worker can tell the genuine app on a real iPhone from anything else.
enum AgentOneCloud {
    static let url = URL(string: Bundle.main.object(forInfoDictionaryKey: "AgentOneCloudURL") as? String ?? "https://agent-one-phone.shashank-telkhade.workers.dev")!

    /// Requests to the worker go through ``Signer``, which adds the App Attest headers.
    static let session: URLSessionConfiguration = {
        let configuration = URLSessionConfiguration.default
        configuration.protocolClasses = [Signer.self] + (configuration.protocolClasses ?? [])
        return configuration
    }()

    /// Whether this install can sign requests: the owner key, App Attest on a real iPhone, or the dev token in
    /// development builds.
    static var canSign: Bool {
        if Owner.key != nil { return true }
        #if DEBUG
        if ProcessInfo.processInfo.environment["AGENTONE_DEV_TOKEN"] != nil { return true }
        #endif
        return DCAppAttestService.shared.isSupported
    }

    /// The owner's key, kept in the Keychain: it unlocks the owner's own Claude plan on the worker, with no App Attest
    /// and no daily cap. Only the owner has it; nobody else's install ever sends it.
    enum Owner {
        nonisolated(unsafe) private static let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                                   kSecAttrService as String: "com.agent1ai.app.owner",
                                                   kSecAttrAccount as String: "owner"]

        static var key: String? {
            #if DEBUG
            if let key = ProcessInfo.processInfo.environment["AGENTONE_OWNER_KEY"] { return key }
            #endif
            var item: CFTypeRef?
            guard SecItemCopyMatching(query.merging([kSecReturnData as String: true]) { $1 } as CFDictionary, &item) == errSecSuccess,
                  let data = item as? Data else { return nil }
            return String(data: data, encoding: .utf8)
        }

        static func set(_ key: String?) {
            SecItemDelete(query as CFDictionary)
            guard let key, !key.isEmpty else { return }
            SecItemAdd(query.merging([kSecValueData as String: Data(key.utf8),
                                      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { $1 } as CFDictionary, nil)
        }
    }

    struct Unverified: LocalizedError {
        var errorDescription: String? { "This iPhone could not verify Agent One with Apple, so the free Claude is off. Add your own Claude in Settings." }
    }

    /// This install's App Attest key: made and registered with the worker once, then used to sign every request.
    actor Attestation {
        static let shared = Attestation()
        private let keyIdKey = "agentone.attestKey"

        func headers(for body: Data) async throws -> [String: String] {
            if let owner = Owner.key { return ["x-agentone-owner": owner] }
            #if DEBUG
            // The simulator has no App Attest; development builds pass the worker's DEV_TOKEN in the launch environment.
            if let dev = ProcessInfo.processInfo.environment["AGENTONE_DEV_TOKEN"] { return ["x-agentone-dev": dev] }
            #endif
            guard DCAppAttestService.shared.isSupported else { throw Unverified() }
            let keyId = try await registeredKey()
            do {
                let assertion = try await DCAppAttestService.shared.generateAssertion(keyId, clientDataHash: Data(SHA256.hash(data: body)))
                return ["x-agentone-key": keyId, "x-agentone-assertion": assertion.base64EncodedString()]
            } catch let error as DCError where error.code == .invalidKey {
                // The key is gone (restored backup, reinstall): make a new one next time.
                UserDefaults.standard.removeObject(forKey: keyIdKey)
                throw Unverified()
            }
        }

        private func registeredKey() async throws -> String {
            if let keyId = UserDefaults.standard.string(forKey: keyIdKey) { return keyId }
            let keyId = try await DCAppAttestService.shared.generateKey()
            let challenge = try await post("attest/challenge", ["keyId": keyId])["challenge"].flatMap { Data(base64Encoded: $0) }
            guard let challenge else { throw Unverified() }
            let attestation = try await DCAppAttestService.shared.attestKey(keyId, clientDataHash: Data(SHA256.hash(data: challenge)))
            _ = try await post("attest/register", ["keyId": keyId, "attestation": attestation.base64EncodedString()])
            UserDefaults.standard.set(keyId, forKey: keyIdKey)
            return keyId
        }

        private func post(_ path: String, _ body: [String: String]) async throws -> [String: String] {
            var request = URLRequest(url: AgentOneCloud.url.appendingPathComponent(path))
            request.httpMethod = "POST"
            request.httpBody = try JSONEncoder().encode(body)
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Unverified() }
            return (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?.compactMapValues { $0 as? String } ?? [:]
        }
    }

    /// Adds the App Attest headers to model requests for the worker, then streams the reply back unchanged.
    final class Signer: URLProtocol, URLSessionDataDelegate, @unchecked Sendable {
        private static let signed = "agentone.signed"
        private var session: URLSession?

        override class func canInit(with request: URLRequest) -> Bool {
            request.url?.host == AgentOneCloud.url.host && request.url?.path.hasSuffix("/v1/messages") == true
                && URLProtocol.property(forKey: signed, in: request) == nil
        }

        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            let original = request
            Task {
                do {
                    let body = original.httpBody ?? Self.read(original.httpBodyStream)
                    var signed = original
                    signed.httpBody = body   // replaces the body stream, which has been read
                    for (name, value) in try await Attestation.shared.headers(for: body) { signed.setValue(value, forHTTPHeaderField: name) }
                    let mutable = (signed as NSURLRequest).mutableCopy() as! NSMutableURLRequest
                    URLProtocol.setProperty(true, forKey: Self.signed, in: mutable)
                    let session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
                    self.session = session
                    session.dataTask(with: mutable as URLRequest).resume()
                } catch {
                    client?.urlProtocol(self, didFailWithError: error)
                }
            }
        }

        override func stopLoading() { session?.invalidateAndCancel() }

        private static func read(_ stream: InputStream?) -> Data {
            guard let stream else { return Data() }
            stream.open()
            defer { stream.close() }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 64 * 1024)
            while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { data.append(buffer, count: count) }
            return data
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            client?.urlProtocol(self, didLoad: data)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let error { client?.urlProtocol(self, didFailWithError: error) } else { client?.urlProtocolDidFinishLoading(self) }
            session.finishTasksAndInvalidate()
        }
    }
}
