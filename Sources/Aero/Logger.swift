import Foundation

enum Log {
    /// ~/Library/Logs/Aero, which needs no consent: a file in a protected folder such as Desktop would block launch
    /// on a privacy prompt. Test runs log to a temporary file so they don't mix into the app's log.
    static let directory = NSHomeDirectory() + "/Library/Logs/Aero"
    private static let path: String = {
        guard NSClassFromString("XCTestCase") == nil else { return NSTemporaryDirectory() + "aero-tests.log" }
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        return directory + "/aero.log"
    }()

    static func info(_ msg: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(msg)\n"
        if let data = line.data(using: .utf8) {
            if FileManager.default.fileExists(atPath: path) {
                if let fh = FileHandle(forWritingAtPath: path) {
                    fh.seekToEndOfFile()
                    fh.write(data)
                    fh.closeFile()
                }
            } else {
                FileManager.default.createFile(atPath: path, contents: data)
            }
        }
        print(line, terminator: "")
    }
}
