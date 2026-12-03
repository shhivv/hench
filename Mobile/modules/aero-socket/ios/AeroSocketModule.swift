import CryptoKit
import ExpoModulesCore
import Foundation
import Security

/// Connections to the Mac, two kinds with the same events:
/// - `connect`: a WebSocket over TLS that trusts exactly one certificate: the one whose SHA-256 (of its DER, base64url
///   without padding) equals the fingerprint it was given. No certificate authority is consulted; any other
///   certificate, and any other kind of authentication challenge, is refused before anything is sent.
/// - `connectRelay`: through the relay, end-to-end encrypted to the Mac's pinned key (RelayChannel.swift).
public class AeroSocketModule: Module {
  private var sockets: [String: AeroSocketChannel] = [:]
  private let lock = NSLock()

  public func definition() -> ModuleDefinition {
    Name("AeroSocket")

    Events("onOpen", "onMessage", "onClose", "onError")

    Function("connect") { (id: String, url: String, fingerprint: String) throws in
      guard let target = URL(string: url), target.scheme == "wss" else {
        throw InvalidSocketURLException(url)
      }
      weak var made: PinnedSocket?
      let socket = PinnedSocket(
        id: id,
        url: target,
        fingerprint: fingerprint,
        emit: { [weak self] name, body in self?.sendEvent(name, body) },
        finished: { [weak self] id in if let made { self?.forget(id, made) } }
      )
      made = socket
      let previous = self.store(socket, for: id)
      previous?.close(code: .goingAway, emitClose: false)
      socket.start()
    }

    /// Opens a connection through the relay at `url` (its base, wss://) to the Mac `macId`, whose X25519 public key is
    /// `macKey` (base64url). Authorized with `credential` (from the Mac's pair or hello result) or, to pair,
    /// `pairingCode` (from the QR code).
    Function("connectRelay") {
      (id: String, url: String, macId: String, macKey: String, credential: String?, pairingCode: String?) throws in
      guard let relay = URL(string: url), relay.scheme == "wss" || relay.scheme == "ws" else {
        throw InvalidSocketURLException(url)
      }
      guard let key = RelayE2E.base64urlDecode(macKey), key.count == 32 else {
        throw InvalidRelayKeyException(macKey)
      }
      let authorization: RelayChannel.Authorization
      if let credential, !credential.isEmpty {
        authorization = .credential(credential)
      } else if let pairingCode, !pairingCode.isEmpty {
        authorization = .pairingCode(pairingCode)
      } else {
        throw InvalidRelayKeyException("no credential")
      }
      weak var made: RelayChannel?
      let events = RelayChannel.Events(
        open: { [weak self] in self?.sendEvent("onOpen", ["id": id]) },
        message: { [weak self] text in self?.sendEvent("onMessage", ["id": id, "text": text]) },
        error: { [weak self] kind, message, status in
          var body: [String: Any] = ["id": id, "kind": kind, "message": message]
          if let status { body["status"] = status }
          self?.sendEvent("onError", body)
        },
        close: { [weak self] code, reason, byClient in
          self?.sendEvent("onClose", ["id": id, "code": code, "reason": reason, "byClient": byClient])
          if let made { self?.forget(id, made) }
        }
      )
      let channel = try RelayChannel(relay: relay, macID: macId, macKey: key, authorization: authorization, events: events)
      made = channel
      let previous = self.store(channel, for: id)
      previous?.close(code: .goingAway, emitClose: false)
      channel.start()
    }

    Function("send") { (id: String, text: String) throws in
      guard let socket = self.socket(id) else {
        throw SocketNotOpenException(id)
      }
      socket.send(text)
    }

    Function("close") { (id: String) in
      self.socket(id)?.close(code: .normalClosure, emitClose: true)
    }

    OnDestroy {
      self.lock.lock()
      let all = Array(self.sockets.values)
      self.sockets.removeAll()
      self.lock.unlock()
      all.forEach { $0.close(code: .goingAway, emitClose: false) }
    }
  }

  private func store(_ socket: AeroSocketChannel, for id: String) -> AeroSocketChannel? {
    lock.lock()
    defer { lock.unlock() }
    let previous = sockets[id]
    sockets[id] = socket
    return previous
  }

  private func socket(_ id: String) -> AeroSocketChannel? {
    lock.lock()
    defer { lock.unlock() }
    return sockets[id]
  }

  /// Forgets `socket`, unless another connection has taken its id since.
  private func forget(_ id: String, _ socket: AeroSocketChannel) {
    lock.lock()
    if sockets[id] === socket { sockets.removeValue(forKey: id) }
    lock.unlock()
  }
}

/// What the module asks of a connection, of either kind.
protocol AeroSocketChannel: AnyObject {
  func send(_ text: String)
  func close(code: URLSessionWebSocketTask.CloseCode, emitClose: Bool)
}

extension PinnedSocket: AeroSocketChannel {}
extension RelayChannel: AeroSocketChannel {}

final class InvalidRelayKeyException: GenericException<String> {
  override var reason: String { "Not a Mac key (32 bytes, base64url): \(param)" }
}

final class InvalidSocketURLException: GenericException<String> {
  override var reason: String { "Not a wss:// URL: \(param)" }
}

final class SocketNotOpenException: GenericException<String> {
  override var reason: String { "No open connection with id \(param)" }
}

/// One connection. Lives until it closes; then it tells the module to forget it.
final class PinnedSocket: NSObject, URLSessionWebSocketDelegate {
  static let maximumMessageSize = 32 * 1024 * 1024

  let id: String
  private let url: URL
  private let fingerprint: String
  private let emit: (String, [String: Any]) -> Void
  private let finished: (String) -> Void

  private let queue: OperationQueue = {
    let queue = OperationQueue()
    queue.maxConcurrentOperationCount = 1
    queue.name = "AeroSocket"
    return queue
  }()
  private var session: URLSession?
  private var task: URLSessionWebSocketTask?

  private let stateLock = NSLock()
  private var ended = false
  private var pinMismatch = false

  init(
    id: String, url: URL, fingerprint: String,
    emit: @escaping (String, [String: Any]) -> Void,
    finished: @escaping (String) -> Void
  ) {
    self.id = id
    self.url = url
    self.fingerprint = fingerprint
    self.emit = emit
    self.finished = finished
    super.init()
  }

  func start() {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = 10
    configuration.waitsForConnectivity = false
    configuration.tlsMinimumSupportedProtocolVersion = .TLSv12
    configuration.urlCache = nil
    configuration.httpCookieStorage = nil
    let session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
    let task = session.webSocketTask(with: url)
    task.maximumMessageSize = PinnedSocket.maximumMessageSize
    self.session = session
    self.task = task
    task.resume()
  }

  func send(_ text: String) {
    guard let task, !isEnded else { return }
    task.send(.string(text)) { [weak self] error in
      guard let self, let error, !self.isEnded else { return }
      self.emit("onError", ["id": self.id, "kind": "send", "message": error.localizedDescription])
    }
  }

  /// Closes from this side. `emitClose` reports it to JavaScript as a normal close.
  func close(code: URLSessionWebSocketTask.CloseCode, emitClose: Bool) {
    guard markEnded() else { return }
    task?.cancel(with: code, reason: nil)
    session?.invalidateAndCancel()
    if emitClose {
      emit("onClose", ["id": id, "code": code.rawValue, "reason": "closed", "byClient": true])
    }
    finished(id)
  }

  // MARK: Receiving

  private func receive() {
    task?.receive { [weak self] result in
      guard let self, !self.isEnded else { return }
      switch result {
      case .success(.string(let text)):
        self.emit("onMessage", ["id": self.id, "text": text])
        self.receive()
      case .success(.data(let data)):
        // The protocol sends text frames only; tolerate UTF-8 in a binary frame.
        if let text = String(data: data, encoding: .utf8) {
          self.emit("onMessage", ["id": self.id, "text": text])
        }
        self.receive()
      case .success:
        self.receive()
      case .failure(let error):
        self.end(code: 1006, reason: error.localizedDescription, error: error)
      }
    }
  }

  private func end(code: Int, reason: String, error: Error?) {
    guard markEnded() else { return }
    if let error {
      let kind = pinMismatch ? "pin_mismatch" : "network"
      emit("onError", ["id": id, "kind": kind, "message": describe(error)])
    }
    emit("onClose", ["id": id, "code": code, "reason": reason, "byClient": false])
    session?.invalidateAndCancel()
    finished(id)
  }

  private func describe(_ error: Error) -> String {
    if pinMismatch {
      return "The Mac's certificate does not match the one it was paired with."
    }
    return error.localizedDescription
  }

  // MARK: URLSessionWebSocketDelegate

  func urlSession(
    _ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?
  ) {
    guard !isEnded else { return }
    emit("onOpen", ["id": id])
    receive()
  }

  func urlSession(
    _ session: URLSession, webSocketTask: URLSessionWebSocketTask,
    didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?
  ) {
    let text = reason.flatMap { String(data: $0, encoding: .utf8) } ?? ""
    end(code: closeCode.rawValue, reason: text, error: nil)
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    end(code: 1006, reason: error?.localizedDescription ?? "", error: error)
  }

  // MARK: Pinning

  func urlSession(
    _ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
  ) {
    let (disposition, credential) = evaluate(challenge)
    completionHandler(disposition, credential)
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
  ) {
    let (disposition, credential) = evaluate(challenge)
    completionHandler(disposition, credential)
  }

  private func evaluate(_ challenge: URLAuthenticationChallenge) -> (URLSession.AuthChallengeDisposition, URLCredential?) {
    guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
      let trust = challenge.protectionSpace.serverTrust,
      let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
      let leaf = chain.first
    else {
      return (.cancelAuthenticationChallenge, nil)
    }
    let der = SecCertificateCopyData(leaf) as Data
    if PinnedSocket.constantTimeEqual(PinnedSocket.fingerprint(of: der), fingerprint) {
      return (.useCredential, URLCredential(trust: trust))
    }
    stateLock.lock()
    pinMismatch = true
    stateLock.unlock()
    return (.cancelAuthenticationChallenge, nil)
  }

  /// SHA-256 of the DER, base64url without padding.
  static func fingerprint(of der: Data) -> String {
    let digest = Data(SHA256.hash(data: der))
    return digest.base64EncodedString()
      .replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
  }

  static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
    let x = Array(a.utf8)
    let y = Array(b.utf8)
    guard x.count == y.count, !x.isEmpty else { return false }
    var difference: UInt8 = 0
    for index in 0..<x.count {
      difference |= x[index] ^ y[index]
    }
    return difference == 0
  }

  // MARK: State

  private var isEnded: Bool {
    stateLock.lock()
    defer { stateLock.unlock() }
    return ended
  }

  /// Marks the connection ended; true only for the first caller.
  private func markEnded() -> Bool {
    stateLock.lock()
    defer { stateLock.unlock() }
    if ended { return false }
    ended = true
    return true
  }
}
