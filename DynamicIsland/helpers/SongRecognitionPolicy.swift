// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 dhruvv620
import Foundation

/// Song recognition ("what's this song?"): the rules, kept pure for tests.
enum SongRecognitionPolicy {
    /// Where to listen.
    enum Source: String, CaseIterable, Identifiable, Codable, Sendable {
        /// This Mac's audio when something is playing, else the microphone.
        case automatic
        /// What this Mac is playing (a video, a reel, a game), headphones included.
        case mac
        /// The microphone: music in the room.
        case microphone
        var id: String { rawValue }
        var title: String {
            switch self {
            case .automatic: return "Automatic"
            case .mac: return "Playing on this Mac"
            case .microphone: return "Around me"
            }
        }
    }

    /// The source to use now: automatic picks the Mac's audio while it's playing.
    static func resolve(_ source: Source, macIsPlaying: Bool) -> Source {
        guard source == .automatic else { return source }
        return macIsPlaying ? .mac : .microphone
    }

    /// A song that was recognized.
    struct Match: Codable, Equatable, Identifiable, Sendable {
        var id: String { "\(title)|\(artist)" }
        let title: String
        let artist: String
        var artworkURL: URL?
        var appleMusicURL: URL?
        var webURL: URL?
        var foundAt: Date
    }

    /// How long to listen before giving up.
    static let listenSeconds: Double = 15

    /// The name of the macOS Shortcut used when ShazamKit isn't available.
    static let shortcutName = "NotchFlow Recognize Music"

    /// Reads the shortcut's text output: "Title - Artist", "Title — Artist",
    /// "Title by Artist", or the title and artist on two lines.
    static func match(fromShortcutOutput output: String, at date: Date) -> Match? {
        let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if lines.count >= 2, !lines[0].contains(" - "), !lines[0].contains(" — ") {
            return Match(title: lines[0], artist: lines[1], foundAt: date)
        }
        let line = lines.first ?? text
        for separator in [" — ", " – ", " - ", " by "] {
            if let range = line.range(of: separator) {
                let title = line[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
                let artist = line[range.upperBound...].trimmingCharacters(in: .whitespaces)
                if !title.isEmpty && !artist.isEmpty { return Match(title: title, artist: artist, foundAt: date) }
            }
        }
        let lower = line.lowercased()
        if lower.contains("no music") || lower.contains("couldn't") || lower.contains("not recognized") { return nil }
        return Match(title: line, artist: "", foundAt: date)
    }

    /// Adds a find to the history: newest first, no repeats, at most `limit`.
    static func adding(_ match: Match, to history: [Match], limit: Int = 30) -> [Match] {
        Array(([match] + history.filter { $0.id != match.id }).prefix(limit))
    }
}
