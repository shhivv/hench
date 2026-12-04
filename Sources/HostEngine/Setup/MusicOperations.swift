import AppKit
import Foundation
import HostKit
import MacScripting

/// Music on this computer, in Spotify or Apple's Music app, through their scripting: what's playing, play and pause,
/// skipping, a particular song, and the volume. All in the background: the app never comes to the front, and one
/// that isn't running is started hidden. Until the person has allowed Hench to control the app (at setup, or in
/// Settings), skipping and play/pause still work on what's playing through the keyboard's media keys.
enum MusicOperations {
    static let name = "music"
    static let channel = ChannelUse(.scripting, "applescript")

    enum Player: String, CaseIterable {
        case spotify = "Spotify"
        case music = "Music"

        var bundleID: String { self == .spotify ? "com.spotify.client" : "com.apple.Music" }
        var installedURL: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) }
        var running: NSRunningApplication? { NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first }
    }

    enum Action: String, CaseIterable {
        case now, play, pause, toggle, next, previous, song, volume
    }

    static func register(_ registry: OperationRegistry, runner: AppleEventRunner = AppleEventRunner()) {
        registry.register(OperationSpec(
            name: name, title: "Music",
            description: """
            Music on their Mac, in Spotify or Apple's Music app, in the background: the app never comes to the front. \
            action: now (what's playing), play, pause, toggle (play/pause), next, previous, song (play a particular \
            one: for Spotify, song is its link from open.spotify.com or a spotify: link, found with web search; for \
            Music, words of its name or artist in their library), volume (level 0 to 100). app picks Spotify or \
            Music; otherwise the one that's playing, or running, Spotify first. Answers with what's playing after. \
            Use it for music rather than the app's window.
            """,
            inputSchema: Schema.object([
                "action": Schema.string("What to do", enum: Action.allCases.map(\.rawValue)),
                "app": Schema.string("Spotify or Music", enum: Player.allCases.map(\.rawValue)),
                "song": Schema.string("For song: a Spotify link, or words of a song in their Music library"),
                "level": Schema.integer("For volume: 0 to 100", minimum: 0, maximum: 100),
            ], required: ["action"]),
            opClass: .data, group: .data
        )) { args, context in
            let raw = try args.string("action")
            guard let action = Action(rawValue: raw) else {
                throw HostError.invalidArguments("action is one of \(Action.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            let player = try await choose(try args.optionalString("app"), runner: runner)
            try await context.authorize(PolicyRequest(op: name, opClass: .data, args: args.values,
                                                      target: PolicyTarget(bundleID: player.bundleID, name: player.rawValue)))
            var startedHere = false
            if player.running == nil {
                guard [.play, .song].contains(action) else {
                    return OperationResult(.object(["app": .string(player.rawValue), "state": "not running"]), channel: channel)
                }
                try await launchHidden(player)
                startedHere = true
            }
            let access = consent(player)
            if access != .granted, access != .unknown {
                // Without Automation, only what the media keys can do, and only to what was already playing.
                if let key = mediaKey(action), !startedHere {
                    await MediaKeys.press(key)
                    return OperationResult(.object(["app": .string(player.rawValue), "done": .string(action.rawValue), "via": "media keys",
                                                    "note": .string("Allow Hench to control \(player.rawValue) in Settings to see what's playing")]),
                                           channel: ChannelUse(.processInput, "media_keys"))
                }
                if startedHere { player.running?.terminate() }
                let why = access == .denied ? "They refused Hench control of \(player.rawValue): they can allow it in System Settings › Privacy & Security › Automation"
                    : "Hench isn't allowed to control \(player.rawValue) yet: they can allow it in Hench's Settings on their Mac"
                throw HostError(.consentRequired, why + ". Until then only next, previous and toggle work, through the media keys, on what's already playing")
            }
            let target = AETarget.bundleID(player.bundleID)
            if let command = try command(action, player: player, args: args) {
                let result = try await runner.run(command, target: target, timeout: 15)
                if result.value.stringValue == "none" {
                    throw HostError(.notFound, "No song in their Music library matches that")
                }
                // The player takes a moment to change.
                try? await Task.sleep(nanoseconds: 400_000_000)
            }
            let now = try await runner.run(nowScript(player), target: target, timeout: 10)
            return OperationResult(.object(playing(now.value, player: player)), channel: channel)
        }
    }

    // MARK: Choosing the player

    static func choose(_ named: String?, runner: AppleEventRunner) async throws -> Player {
        if let named {
            guard let player = Player.allCases.first(where: { $0.rawValue.lowercased() == named.lowercased() }) else {
                throw HostError.invalidArguments("app is Spotify or Music")
            }
            guard player.installedURL != nil else { throw HostError(.notFound, "\(player.rawValue) isn't installed on this Mac") }
            return player
        }
        let running = Player.allCases.filter { $0.running != nil }
        if running.count > 1 {
            for player in running where consent(player) == .granted {
                let now = try? await runner.run(nowScript(player), target: .bundleID(player.bundleID), timeout: 5)
                if now?.value.arrayValue?.first?.stringValue == "playing" { return player }
            }
        }
        if let first = running.first { return first }
        if let installed = Player.allCases.first(where: { $0.installedURL != nil }) { return installed }
        throw HostError(.notFound, "Neither Spotify nor Music is on this Mac")
    }

    /// Read live from the running app (`notRunning` otherwise): checking never asks.
    static func consent(_ player: Player) -> AutomationConsent.Status {
        AutomationConsent.status(for: .bundleID(player.bundleID))
    }

    /// Starts the app without showing it, and waits until it can be scripted.
    static func launchHidden(_ player: Player) async throws {
        guard let url = player.installedURL else { throw HostError(.notFound, "\(player.rawValue) isn't installed on this Mac") }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.hides = true
        configuration.addsToRecentItems = false
        let app = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        for _ in 0..<40 where !app.isFinishedLaunching {
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        // Spotify answers scripts a moment after it says it has launched.
        try? await Task.sleep(nanoseconds: 1_500_000_000)
    }

    // MARK: Scripts

    /// The script for an action that changes something, or nil for `now`.
    static func command(_ action: Action, player: Player, args: Arguments) throws -> String? {
        let body: String
        switch action {
        case .now: return nil
        case .play: body = "play"
        case .pause: body = "pause"
        case .toggle: body = "playpause"
        case .next: body = "next track"
        case .previous: body = "previous track"
        case .volume:
            guard let level = try args.optionalInt("level") else { throw HostError.invalidArguments("volume needs level, 0 to 100") }
            body = "set sound volume to \(min(max(level, 0), 100))"
        case .song:
            guard let song = try args.optionalString("song")?.trimmingCharacters(in: .whitespacesAndNewlines), !song.isEmpty else {
                throw HostError.invalidArguments("song needs song: a Spotify link, or words of a song in their Music library")
            }
            if player == .spotify {
                guard let uri = spotifyURI(song) else {
                    throw HostError.invalidArguments("For Spotify, song is the song's link (open.spotify.com/track/… or spotify:track:…): find it with web search")
                }
                body = "play track \"\(uri)\""
            } else {
                body = """
                set found to search library playlist 1 for "\(escaped(song))" only songs
                if found is {} then return "none"
                play item 1 of found
                """
            }
        }
        return "tell application id \"\(player.bundleID)\"\n\(body)\nend tell"
    }

    /// State, song, artist, album and volume.
    static func nowScript(_ player: Player) -> String {
        """
        tell application id "\(player.bundleID)"
        set s to "stopped"
        if player state is playing then
        set s to "playing"
        else if player state is paused then
        set s to "paused"
        end if
        set t to ""
        set a to ""
        set al to ""
        try
        set t to name of current track
        set a to artist of current track
        set al to album of current track
        end try
        return {s, t, a, al, sound volume}
        end tell
        """
    }

    static func playing(_ value: JSONValue, player: Player) -> [String: JSONValue] {
        let parts = value.arrayValue ?? []
        func text(_ index: Int) -> String? {
            guard index < parts.count, let value = parts[index].stringValue, !value.isEmpty else { return nil }
            return value
        }
        var result: [String: JSONValue] = ["app": .string(player.rawValue), "state": .string(text(0) ?? "stopped")]
        if let song = text(1) { result["song"] = .string(song) }
        if let artist = text(2) { result["artist"] = .string(artist) }
        if let album = text(3) { result["album"] = .string(album) }
        if parts.count > 4, let volume = parts[4].doubleValue { result["volume"] = .number(volume) }
        return result
    }

    /// `spotify:track:…` from a Spotify link (open.spotify.com, with or without a country part and ?si=…) or URI.
    static func spotifyURI(_ text: String) -> String? {
        let kinds = ["track", "album", "playlist", "artist", "episode", "show"]
        let parts: [String]
        if text.lowercased().hasPrefix("spotify:") {
            parts = Array(text.split(separator: ":").dropFirst().map(String.init))
        } else if let url = URL(string: text), url.host?.lowercased().hasSuffix("spotify.com") == true {
            parts = url.pathComponents.filter { $0 != "/" && !$0.lowercased().hasPrefix("intl-") }
        } else {
            return nil
        }
        guard parts.count >= 2, kinds.contains(parts[0].lowercased()),
              !parts[1].isEmpty, parts[1].allSatisfy({ $0.isLetter || $0.isNumber }) else { return nil }
        return "spotify:\(parts[0].lowercased()):\(parts[1])"
    }

    static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }

    static func mediaKey(_ action: Action) -> MediaKeys.Key? {
        switch action {
        case .next: .next
        case .previous: .previous
        case .toggle: .playPause
        default: nil
        }
    }
}

/// The keyboard's media keys, pressed for whatever is playing (the system sends them to the app that last played).
enum MediaKeys {
    /// NX_KEYTYPE_PLAY, NX_KEYTYPE_NEXT and NX_KEYTYPE_PREVIOUS.
    enum Key: Int {
        case playPause = 16
        case next = 17
        case previous = 18
    }

    @MainActor static func press(_ key: Key) {
        for down in [true, false] {
            let state = down ? 0xA : 0xB
            let event = NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(state << 8)),
                                           timestamp: 0, windowNumber: 0, context: nil, subtype: 8,
                                           data1: (key.rawValue << 16) | (state << 8), data2: -1)
            event?.cgEvent?.post(tap: .cghidEventTap)
        }
    }
}
