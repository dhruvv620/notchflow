// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 dhruvv620
import Foundation

@main
struct YouTubeMusicPlayerRegression {
    static func main() throws {
        func check(_ value: @autoclosure () -> Bool, _ message: String) throws {
            if !value() { throw NSError(domain: "YouTubeMusicPlayerRegression", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
        }
        typealias P = YouTubeMusicPlayerPolicy
        let json = #"{"title":"Blinding Lights","artist":"The Weeknd","album":"After Hours","artwork":[{"src":"https://lh3.example/60","sizes":"60x60"},{"src":"https://lh3.example/544","sizes":"544x544"},{"src":"https://lh3.example/120","sizes":"120x120"}],"currentTime":12.5,"duration":200.1,"playing":true,"videoID":"4NRXx6U8ABQ","shuffle":false,"repeat":"ALL","hasPlayer":true}"#
        let snapshot = P.snapshot(from: json)
        try check(snapshot?.title == "Blinding Lights" && snapshot?.playing == true && snapshot?.duration == 200.1, "Page report not read")
        try check(snapshot?.repeatMode == "ALL" && P.repeatMode("ALL") == 3 && P.repeatMode("ONE") == 2 && P.repeatMode("x") == 1, "Repeat mode wrong")
        try check(P.bestArtwork(snapshot?.artwork ?? [])?.absoluteString == "https://lh3.example/544", "Largest artwork not chosen")
        try check(P.bestArtwork([.init(src: "data:image/png;base64,xx", sizes: "")]) == nil, "Non-web artwork accepted")
        let empty = P.snapshot(from: #"{"title":"","duration":0}"#)
        try check(empty != nil && empty?.hasSong == false, "An empty page counted as a song")
        try check(P.snapshot(from: "not json") == nil, "Garbage accepted")
        try check(P.watchURL(videoID: "4NRXx6U8ABQ")?.absoluteString == "https://music.youtube.com/watch?v=4NRXx6U8ABQ", "Watch URL wrong")
        try check(P.watchURL(videoID: "a&b=c") == nil && P.watchURL(videoID: "") == nil, "Unsafe video id accepted")
        try check(P.script(for: .seek(42)).contains("p.seekTo(42.0, true)") && P.script(for: .seek(42)).contains("currentTime = 42.0")
                  && P.script(for: .seek(.nan)).contains("seekTo(0.0, true)"), "Seek script wrong")
        try check(P.script(for: .next).contains(".next-button"), "Next doesn't press the page's button")
        try check(P.searchQuery(title: "Tum Tak", artist: "A.R. Rahman, Javed Ali, Kirti Sagathia & Pooja AV") == "Tum Tak A.R. Rahman",
                  "Search query kept the whole credit list")
        try check(P.searchQuery(title: "Levitating (feat. DaBaby)", artist: "Dua Lipa") == "Levitating Dua Lipa", "Featuring not trimmed from the title")
        try check(P.searchURL(query: "Tum Tak A.R. Rahman")?.absoluteString == "https://music.youtube.com/search?q=Tum%20Tak%20A.R.%20Rahman",
                  "Search URL wrong")
        try check(P.firstSongScript.contains("ytmusic-shelf-renderer") && P.firstSongScript.contains("return ''"), "Song picker script incomplete")
        print("YouTube Music player checks passed")
    }
}
