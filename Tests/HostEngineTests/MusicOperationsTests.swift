import HostKit
import XCTest
@testable import HostEngine

/// The music tool's scripts and answers. Playing itself needs Spotify or Music and the person's permission, so it is
/// tried live, not here.
final class MusicOperationsTests: XCTestCase {
    func testSpotifyLinksBecomeWhatSpotifyPlays() {
        XCTAssertEqual(MusicOperations.spotifyURI("https://open.spotify.com/track/4uLU6hMCjMI75M1A2tKUQC?si=abc123"),
                       "spotify:track:4uLU6hMCjMI75M1A2tKUQC")
        XCTAssertEqual(MusicOperations.spotifyURI("https://open.spotify.com/intl-de/album/1ATL5GLyefJaxhQzSPVrLX"),
                       "spotify:album:1ATL5GLyefJaxhQzSPVrLX")
        XCTAssertEqual(MusicOperations.spotifyURI("spotify:playlist:37i9dQZF1DXcBWIGoYBM5M"), "spotify:playlist:37i9dQZF1DXcBWIGoYBM5M")
        XCTAssertNil(MusicOperations.spotifyURI("Blinding Lights"), "words aren't a link: find it with web search")
        XCTAssertNil(MusicOperations.spotifyURI("https://example.com/track/abc"))
        XCTAssertNil(MusicOperations.spotifyURI("spotify:track:abc\" & do shell script \"x"), "nothing but letters and digits in the id")
    }

    func testEachActionIsOneCommandToTheApp() throws {
        func script(_ action: MusicOperations.Action, _ player: MusicOperations.Player, _ args: [String: JSONValue] = [:]) throws -> String? {
            try MusicOperations.command(action, player: player, args: Arguments(args))
        }
        XCTAssertNil(try script(.now, .spotify))
        XCTAssertEqual(try script(.next, .spotify), "tell application id \"com.spotify.client\"\nnext track\nend tell")
        XCTAssertEqual(try script(.toggle, .music), "tell application id \"com.apple.Music\"\nplaypause\nend tell")
        XCTAssertTrue(try script(.volume, .spotify, ["level": 140])?.contains("set sound volume to 100") == true)
        XCTAssertTrue(try script(.song, .spotify, ["song": "https://open.spotify.com/track/4uLU6hMCjMI75M1A2tKUQC"])?
            .contains("play track \"spotify:track:4uLU6hMCjMI75M1A2tKUQC\"") == true)
        XCTAssertThrowsError(try script(.song, .spotify, ["song": "Blinding Lights"]))
        let search = try XCTUnwrap(try script(.song, .music, ["song": "Say \"Hi\""]))
        XCTAssertTrue(search.contains("search library playlist 1 for \"Say \\\"Hi\\\"\" only songs"), "quotes escaped")
        XCTAssertThrowsError(try script(.volume, .music), "volume needs a level")
    }

    func testWhatsPlayingIsReadFromTheScriptsAnswer() {
        let now = MusicOperations.playing(["playing", "Blinding Lights", "The Weeknd", "After Hours", 60], player: .spotify)
        XCTAssertEqual(now["app"], "Spotify")
        XCTAssertEqual(now["state"], "playing")
        XCTAssertEqual(now["song"], "Blinding Lights")
        XCTAssertEqual(now["artist"], "The Weeknd")
        XCTAssertEqual(now["volume"], 60)
        let idle = MusicOperations.playing(["stopped", "", "", "", 40], player: .music)
        XCTAssertEqual(idle["state"], "stopped")
        XCTAssertNil(idle["song"], "nothing playing, no song")
    }
}
