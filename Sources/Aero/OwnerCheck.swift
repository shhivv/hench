import LocalAuthentication

/// Before Hench may buy or delete something, the person at the computer proves it's them: Touch ID, or the computer's
/// password. The same rule as Face ID on the iPhone, so an approval that spends money or loses data never rests on a
/// click alone.
@MainActor
enum OwnerCheck {
    /// The risks that need it.
    static let risks: Set<String> = ["purchase", "delete"]

    static func needed(_ risks: [String]) -> Bool {
        risks.contains(where: Self.risks.contains)
    }

    /// True once they prove it's them; false if they cancel, it fails, or this computer can't ask.
    static func confirm(_ action: String) async -> Bool {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            Log.info("Touch ID and password unavailable for an approval: \(error?.localizedDescription ?? "unknown")")
            return false
        }
        // macOS shows it as "Hench is trying to allow …".
        let reason = "allow \(action.trimmingCharacters(in: CharacterSet(charactersIn: "?. ")))"
        do {
            return try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
        } catch {
            return false
        }
    }
}
