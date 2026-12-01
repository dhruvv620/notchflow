// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 dhruvv620
import Foundation

@main
struct SongRecognitionRegression {
    static func main() throws {
        func check(_ value: @autoclosure () -> Bool, _ message: String) throws {
            if !value() { throw NSError(domain: "SongRecognitionRegression", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
        }
        typealias P = SongRecognitionPolicy
        let now = Date(timeIntervalSince1970: 1_000)
        try check(P.resolve(.automatic, macIsPlaying: true) == .mac && P.resolve(.automatic, macIsPlaying: false) == .microphone,
                  "Automatic didn't pick the Mac's audio while it plays")
        try check(P.resolve(.microphone, macIsPlaying: true) == .microphone, "An explicit choice was overridden")
        let dash = P.match(fromShortcutOutput: "Tum Tak - A.R. Rahman\n", at: now)
        try check(dash?.title == "Tum Tak" && dash?.artist == "A.R. Rahman", "\"Title - Artist\" not read")
        let em = P.match(fromShortcutOutput: "Blinding Lights — The Weeknd", at: now)
        try check(em?.title == "Blinding Lights" && em?.artist == "The Weeknd", "Em dash output not read")
        let lines = P.match(fromShortcutOutput: "Kesariya\nArijit Singh", at: now)
        try check(lines?.title == "Kesariya" && lines?.artist == "Arijit Singh", "Two-line output not read")
        try check(P.match(fromShortcutOutput: "  ", at: now) == nil && P.match(fromShortcutOutput: "No music recognized", at: now) == nil,
                  "An empty or failed shortcut counted as a song")
        let a = P.Match(title: "A", artist: "X", foundAt: now)
        let b = P.Match(title: "B", artist: "Y", foundAt: now)
        let history = P.adding(a, to: P.adding(b, to: []))
        try check(history.map(\.title) == ["A", "B"], "History not newest first")
        try check(P.adding(b, to: history).map(\.title) == ["B", "A"], "A repeat find was duplicated")
        try check(P.adding(a, to: (0..<40).map { P.Match(title: "\($0)", artist: "", foundAt: now) }).count == 30, "History not capped")
        print("Song recognition checks passed")
    }
}
