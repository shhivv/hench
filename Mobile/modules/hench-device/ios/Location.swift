import CoreLocation
import ExpoModulesCore

/// Where this iPhone is, once, when Hench asks (it never follows the person around), with the place's name. "When In
/// Use" only: Hench asks for the location while it's open.
@MainActor
final class Location: NSObject, CLLocationManagerDelegate {
  static let shared = Location()

  /// A fix this recent and this close is good enough; no need to ask the hardware again.
  private static let recentEnough: TimeInterval = 60
  private static let closeEnough: CLLocationAccuracy = 200

  private let manager = CLLocationManager()
  private var asking: [CheckedContinuation<Void, Never>] = []
  private var waiting: [CheckedContinuation<CLLocation, Error>] = []
  private var deadline: Task<Void, Never>?

  override init() {
    super.init()
    manager.delegate = self
    manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
  }

  /// `authorized`, `denied` or `notDetermined`.
  func authorization() -> String {
    switch manager.authorizationStatus {
    case .authorizedAlways, .authorizedWhenInUse: return "authorized"
    case .denied, .restricted: return "denied"
    case .notDetermined: return "notDetermined"
    @unknown default: return "notDetermined"
    }
  }

  /// Apple's prompt (iOS asks once and remembers the answer); resolves when the person has answered.
  func request() async -> String {
    guard manager.authorizationStatus == .notDetermined else { return authorization() }
    await withCheckedContinuation { continuation in
      asking.append(continuation)
      if asking.count == 1 { manager.requestWhenInUseAuthorization() }
    }
    return authorization()
  }

  /// `{latitude, longitude, accuracy_m, at, place?}`: one fix to about a hundred meters, within `timeout`.
  func current(timeout: TimeInterval) async throws -> [String: Any] {
    let location = try await fix(timeout: timeout)
    var result: [String: Any] = [
      "latitude": location.coordinate.latitude,
      "longitude": location.coordinate.longitude,
      "accuracy_m": location.horizontalAccuracy.rounded(),
      "at": ms(location.timestamp),
    ]
    if let place = await Self.place(of: location) { result["place"] = place }
    return result
  }

  private func fix(timeout: TimeInterval) async throws -> CLLocation {
    if let recent = manager.location, Self.isGood(recent, within: Self.recentEnough) { return recent }
    return try await withCheckedThrowingContinuation { continuation in
      waiting.append(continuation)
      guard waiting.count == 1 else { return }
      manager.requestLocation()
      deadline = Task { [weak self] in
        try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
        if !Task.isCancelled { self?.timedOut() }
      }
    }
  }

  private func timedOut() {
    manager.stopUpdatingLocation()
    // Not a new fix in time: one from the last few minutes still says where they are.
    if let last = manager.location, Self.isGood(last, within: 5 * 60) {
      finish(.success(last))
    } else {
      finish(.failure(DeviceException("timeout", "This iPhone couldn't tell where it is in time.")))
    }
  }

  private func finish(_ result: Result<CLLocation, Error>) {
    deadline?.cancel()
    deadline = nil
    let list = waiting
    waiting = []
    for continuation in list { continuation.resume(with: result) }
  }

  private static func isGood(_ location: CLLocation, within age: TimeInterval) -> Bool {
    location.horizontalAccuracy >= 0 && location.horizontalAccuracy <= closeEnough
      && -location.timestamp.timeIntervalSinceNow < age
  }

  /// The place's name, as a person would say it ("Valencia St, Mission District, San Francisco"), when the phone can
  /// look it up in a few seconds.
  private static func place(of location: CLLocation) async -> String? {
    let geocoder = CLGeocoder()
    let cancel = Task {
      try? await Task.sleep(nanoseconds: 4_000_000_000)
      if !Task.isCancelled { geocoder.cancelGeocode() }
    }
    defer { cancel.cancel() }
    guard let placemark = try? await geocoder.reverseGeocodeLocation(location).first else { return nil }
    var parts: [String] = []
    for part in [placemark.name, placemark.subLocality, placemark.locality] {
      if let part, !part.isEmpty, !parts.contains(part) { parts.append(part) }
    }
    return parts.isEmpty ? nil : parts.joined(separator: ", ")
  }

  // MARK: CLLocationManagerDelegate

  nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
    guard let last = locations.last else { return }
    Task { @MainActor in self.finish(.success(last)) }
  }

  nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
    let code = (error as? CLError)?.code
    Task { @MainActor in
      switch code {
      case .denied:
        self.finish(.failure(DeviceException("denied", "Hench isn't allowed to use this iPhone's location.")))
      case .locationUnknown:
        self.finish(.failure(DeviceException("unavailable", "This iPhone can't tell where it is right now.")))
      default:
        self.finish(.failure(DeviceException("failed", error.localizedDescription)))
      }
    }
  }

  nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    Task { @MainActor in
      // Called once at the start too; only an answer settles the prompt.
      guard self.manager.authorizationStatus != .notDetermined else { return }
      let list = self.asking
      self.asking = []
      for continuation in list { continuation.resume() }
    }
  }
}
