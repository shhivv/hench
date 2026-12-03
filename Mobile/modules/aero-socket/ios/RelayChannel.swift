import CryptoKit
import Foundation

/// The phone's end of a connection to its Mac through the relay (docs/aero-relay.md): a WebSocket to the relay,
/// authorized with a credential the Mac issued (or, to pair, a ticket derived from the pairing code); then the Noise NK
/// handshake with the Mac's static key, pinned from the pairing code; then the same JSON messages as on the local
/// network, encrypted end to end. The relay sees only ciphertext.
///
/// It reports what `PinnedSocket` reports, so JavaScript treats both alike: open (once the handshake is done), each
/// message, errors, and the close. Foundation and CryptoKit only: the Mac's tests compile this same file to talk to a
/// real Mac through a local relay.
final class RelayChannel: NSObject, URLSessionWebSocketDelegate {
  enum Authorization {
    /// The credential from the Mac's `pair` or `hello` result.
    case credential(String)
    /// The pairing code from the QR code, to pair through the relay. The relay sees only a ticket derived from it.
    case pairingCode(String)
  }

  struct Events {
    var open: () -> Void
    var message: (String) -> Void
    /// `kind`: `pin_mismatch` (the Mac did not prove the pinned key), `relay` (the relay refused; `status` is its HTTP
    /// status), `network`, or `send`.
    var error: (_ kind: String, _ message: String, _ status: Int?) -> Void
    var close: (_ code: Int, _ reason: String, _ byClient: Bool) -> Void
  }

  /// The longest message accepted from the Mac, as on the local network.
  static let maxMessage = 32 * 1024 * 1024
  static let handshakeTimeout: TimeInterval = 10

  private let url: URL
  private let macID: String
  private let macKey: Curve25519.KeyAgreement.PublicKey
  private let authorization: Authorization
  private let events: Events

  private let queue: OperationQueue = {
    let queue = OperationQueue()
    queue.maxConcurrentOperationCount = 1
    queue.name = "AeroRelayChannel"
    return queue
  }()
  private var session: URLSession?
  private var task: URLSessionWebSocketTask?

  private let lock = NSLock()
  private var initiator: NoiseInitiator?
  private var channel: RelayE2EChannel?
  private var ended = false

  /// `relay` is the relay's base URL (`wss://…`); `macKey` the Mac's X25519 public key (32 bytes).
  init(relay: URL, macID: String, macKey: Data, authorization: Authorization, events: Events) throws {
    guard let url = RelayE2E.phoneURL(relay: relay, macID: macID) else { throw NoiseError.badMessage }
    self.url = url
    self.macID = macID
    self.macKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: macKey)
    self.authorization = authorization
    self.events = events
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
    var request = URLRequest(url: url)
    switch authorization {
    case .credential(let credential):
      request.setValue(RelayE2E.authorization(credential: credential), forHTTPHeaderField: "Authorization")
    case .pairingCode(let code):
      request.setValue(RelayE2E.authorization(pairingCode: code), forHTTPHeaderField: "Authorization")
    }
    let task = session.webSocketTask(with: request)
    task.maximumMessageSize = 2 * 1024 * 1024
    lock.lock()
    self.session = session
    self.task = task
    lock.unlock()
    task.resume()
    DispatchQueue.global().asyncAfter(deadline: .now() + Self.handshakeTimeout) { [weak self] in
      guard let self else { return }
      self.lock.lock()
      let waiting = self.channel == nil && !self.ended
      self.lock.unlock()
      if waiting {
        self.end(code: 1006, reason: "handshake timed out", error: ("network", "Your Mac didn’t answer through the relay.", nil))
      }
    }
  }

  /// Sends one message (a JSON object as text), encrypted.
  func send(_ text: String) {
    lock.lock()
    guard !ended, var channel, let task else {
      lock.unlock()
      return
    }
    let frames: [Data]
    do {
      frames = try channel.seal(Data(text.utf8))
    } catch {
      lock.unlock()
      events.error("send", "The message could not be encrypted.", nil)
      return
    }
    self.channel = channel
    // Sent while holding the lock, so frames leave in the order their counters were used.
    for frame in frames {
      task.send(.data(frame)) { [weak self] error in
        guard let self, let error, !self.isEnded else { return }
        self.events.error("send", error.localizedDescription, nil)
      }
    }
    lock.unlock()
  }

  /// Closes from this side. `emitClose` reports it as a normal close.
  func close(code: URLSessionWebSocketTask.CloseCode = .normalClosure, emitClose: Bool = true) {
    guard markEnded() else { return }
    task?.cancel(with: code, reason: nil)
    session?.invalidateAndCancel()
    if emitClose { events.close(code.rawValue, "closed", true) }
  }

  // MARK: Receiving

  private func receive() {
    task?.receive { [weak self] result in
      guard let self, !self.isEnded else { return }
      switch result {
      case .success(.data(let frame)):
        if self.handle(frame) { self.receive() }
      case .success:
        self.end(code: 4400, reason: "unexpected text", error: ("network", "The relay sent something unexpected.", nil))
      case .failure(let error):
        // A close from the far end often fails the pending receive before the delegate hears of it.
        if let task = self.task, task.closeCode != .invalid {
          self.closed(code: task.closeCode, reason: task.closeReason)
        } else {
          self.end(code: 1006, reason: error.localizedDescription, error: ("network", error.localizedDescription, nil))
        }
      }
    }
  }

  /// One frame from the Mac. False when the connection ended because of it.
  private func handle(_ frame: Data) -> Bool {
    lock.lock()
    if var initiator {
      do {
        guard frame.first == RelayE2E.Kind.handshakeResponse else { throw NoiseError.badMessage }
        let (_, noise) = try initiator.readMessage2(Data(frame.dropFirst()))
        self.initiator = nil
        channel = RelayE2EChannel(noise, maxMessage: Self.maxMessage)
        lock.unlock()
        events.open()
        return true
      } catch {
        lock.unlock()
        end(code: 4400, reason: "handshake failed",
            error: ("pin_mismatch", "The Mac’s key does not match the one it was paired with. Pair this iPhone again.", nil))
        return false
      }
    }
    guard var channel, let task else {
      lock.unlock()
      return false
    }
    do {
      let incoming = try channel.open(frame)
      var ack: Data?
      if case .message(_, true) = incoming { ack = try channel.ack() }
      self.channel = channel
      if let ack { task.send(.data(ack)) { _ in } }
      lock.unlock()
      if case .message(let message, _) = incoming {
        events.message(String(decoding: message, as: UTF8.self))
      }
      return true
    } catch {
      lock.unlock()
      end(code: 4400, reason: "bad frame", error: ("network", "A message from the Mac could not be read.", nil))
      return false
    }
  }

  private func end(code: Int, reason: String, error: (kind: String, message: String, status: Int?)?) {
    guard markEnded() else { return }
    task?.cancel(with: .goingAway, reason: nil)
    session?.invalidateAndCancel()
    if let error { events.error(error.kind, error.message, error.status) }
    events.close(code, reason, false)
  }

  // MARK: URLSessionWebSocketDelegate

  func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
    lock.lock()
    guard !ended else {
      lock.unlock()
      return
    }
    var initiator = NoiseInitiator(remoteStatic: macKey, prologue: RelayE2E.prologue(macID: macID))
    let first: Data
    do {
      first = Data([RelayE2E.Kind.handshakeInitiation]) + (try initiator.writeMessage1())
    } catch {
      lock.unlock()
      end(code: 1006, reason: "handshake failed", error: ("network", "The connection could not be secured.", nil))
      return
    }
    self.initiator = initiator
    lock.unlock()
    webSocketTask.send(.data(first)) { _ in }
    receive()
  }

  func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                  didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
    closed(code: closeCode, reason: reason)
  }

  private func closed(code closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
    let text = reason.flatMap { String(data: $0, encoding: .utf8) } ?? ""
    lock.lock()
    let handshaking = channel == nil
    lock.unlock()
    // The Mac closes a handshake it cannot decrypt: the phone used a key that is not the Mac's.
    if handshaking && closeCode.rawValue == 4400 {
      end(code: closeCode.rawValue, reason: text,
          error: ("pin_mismatch", "The Mac’s key does not match the one it was paired with. Pair this iPhone again.", nil))
    } else {
      end(code: closeCode.rawValue, reason: text, error: nil)
    }
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    if let status = (task.response as? HTTPURLResponse)?.statusCode, status != 101 {
      end(code: 1006, reason: "refused (\(status))", error: ("relay", Self.describe(status: status), status))
      return
    }
    end(code: 1006, reason: error?.localizedDescription ?? "", error: error.map { ("network", $0.localizedDescription, nil) })
  }

  /// The relay's refusals, in words.
  static func describe(status: Int) -> String {
    switch status {
    case 401: return "The relay didn’t accept this iPhone for this Mac. Connect once on the same Wi-Fi as your Mac, or pair again."
    case 403: return "This iPhone was removed from the Mac. Pair it again."
    case 404: return "This Mac hasn’t connected to the relay yet."
    case 429: return "Too many attempts. Wait a minute, then try again."
    case 503: return "Your Mac isn’t connected right now. It may be asleep or offline."
    default: return "The relay refused the connection (\(status))."
    }
  }

  // MARK: State

  private var isEnded: Bool {
    lock.lock()
    defer { lock.unlock() }
    return ended
  }

  /// Marks the connection ended; true only for the first caller.
  private func markEnded() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    if ended { return false }
    ended = true
    return true
  }
}
