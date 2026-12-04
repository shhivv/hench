import Foundation
import Security
import XCTest
@testable import HenchLink

/// A phone's side of the link, as the iPhone app does it: a WebSocket over TLS that trusts one certificate, by
/// fingerprint, and nothing else.
final class PinnedClient: NSObject, URLSessionDelegate {
    let fingerprint: String
    private(set) var session: URLSession!
    private(set) var task: URLSessionWebSocketTask!
    private(set) var rejectedServer = false

    init(port: UInt16, fingerprint: String) {
        self.fingerprint = fingerprint
        super.init()
        session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
        task = session.webSocketTask(with: URL(string: "wss://127.0.0.1:\(port)/v1")!)
        task.resume()
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust, let trust = challenge.protectionSpace.serverTrust,
              let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        if LinkIdentity.fingerprint(of: SecCertificateCopyData(leaf) as Data) == fingerprint {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            rejectedServer = true
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }

    func send(_ message: [String: Any]) async throws {
        let data = try JSONSerialization.data(withJSONObject: message)
        try await task.send(.string(String(decoding: data, as: UTF8.self)))
    }

    func receive() async throws -> [String: Any] {
        guard case .string(let text) = try await task.receive(),
              let object = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { throw URLError(.cannotParseResponse) }
        return object
    }

    /// The next message that is not a status push.
    func result() async throws -> [String: Any] {
        while true {
            let message = try await receive()
            if message["type"] as? String == "result" { return message }
        }
    }

    func close() {
        task.cancel(with: .goingAway, reason: nil)
        session.invalidateAndCancel()
    }
}

enum LinkTestSupport {
    /// An identity with its key in memory only, so the test leaves nothing in any keychain.
    static func ephemeralIdentity() throws -> LinkIdentity {
        typealias Create = @convention(c) (CFAllocator?, SecCertificate, SecKey) -> Unmanaged<SecIdentity>?
        guard let handle = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_NOW),
              let symbol = dlsym(handle, "SecIdentityCreate") else { throw XCTSkip("SecIdentityCreate is not available") }
        let create = unsafeBitCast(symbol, to: Create.self)
        let attributes: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeySizeInBits: 256]
        let key = try XCTUnwrap(SecKeyCreateRandomKey(attributes as CFDictionary, nil))
        let der = try SelfSignedCertificate.make(key: key, commonName: "Hench Link")
        let certificate = try XCTUnwrap(SecCertificateCreateWithData(nil, der as CFData))
        let identity = try XCTUnwrap(create(nil, certificate, key)?.takeRetainedValue())
        return LinkIdentity(identity: identity, certificate: der)
    }

}
