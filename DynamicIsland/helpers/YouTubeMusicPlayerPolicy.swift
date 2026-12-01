// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 dhruvv620
import Foundation

/// The built-in YouTube Music player's page side: what the page reports, and
/// the scripts that drive it. Pure, so it's tested by Build.command.
enum YouTubeMusicPlayerPolicy {
    /// Where a song picked in the notch plays on YouTube Music.
    enum Destination: String, CaseIterable, Identifiable, Sendable {
        /// NotchFlow's own hidden player (default): plays at once, no windows.
        case builtIn
        /// The YouTube Music desktop app (th-ch), through its API Server plugin.
        case desktopApp
        /// A YouTube Music window of your browser, kept out of sight.
        case browser
        var id: String { rawValue }
        var title: String {
            switch self {
            case .builtIn: return "NotchFlow"
            case .desktopApp: return "YouTube Music app"
            case .browser: return "Browser"
            }
        }
    }

    /// One report from the page, about once a second.
    struct Snapshot: Decodable, Equatable, Sendable {
        struct Artwork: Decodable, Equatable, Sendable {
            let src: String
            let sizes: String
        }
        var title: String = ""
        var artist: String = ""
        var album: String = ""
        var artwork: [Artwork] = []
        var currentTime: Double = 0
        var duration: Double = 0
        var playing: Bool = false
        var videoID: String = ""
        var shuffle: Bool = false
        var repeatMode: String = "NONE"
        var hasPlayer: Bool = false

        enum CodingKeys: String, CodingKey {
            case title, artist, album, artwork, currentTime, duration, playing, videoID, shuffle, hasPlayer
            case repeatMode = "repeat"
        }

        init() {}
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            title = (try? c.decode(String.self, forKey: .title)) ?? ""
            artist = (try? c.decode(String.self, forKey: .artist)) ?? ""
            album = (try? c.decode(String.self, forKey: .album)) ?? ""
            artwork = (try? c.decode([Artwork].self, forKey: .artwork)) ?? []
            currentTime = (try? c.decode(Double.self, forKey: .currentTime)) ?? 0
            duration = (try? c.decode(Double.self, forKey: .duration)) ?? 0
            playing = (try? c.decode(Bool.self, forKey: .playing)) ?? false
            videoID = (try? c.decode(String.self, forKey: .videoID)) ?? ""
            shuffle = (try? c.decode(Bool.self, forKey: .shuffle)) ?? false
            repeatMode = (try? c.decode(String.self, forKey: .repeatMode)) ?? "NONE"
            hasPlayer = (try? c.decode(Bool.self, forKey: .hasPlayer)) ?? false
        }

        /// Whether a song is loaded (not an empty or sign-in page).
        var hasSong: Bool { !title.isEmpty || duration > 0 }
    }

    static func snapshot(from json: String) -> Snapshot? {
        guard let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(Snapshot.self, from: data)
    }

    /// The largest artwork ("544x544" beats "60x60"); the last one when sizes are missing.
    static func bestArtwork(_ artwork: [Snapshot.Artwork]) -> URL? {
        func area(_ sizes: String) -> Int {
            let parts = sizes.lowercased().split(separator: " ").first?.split(separator: "x") ?? []
            guard parts.count == 2, let w = Int(parts[0]), let h = Int(parts[1]) else { return 0 }
            return w * h
        }
        let best = artwork.max { area($0.sizes) < area($1.sizes) } ?? artwork.last
        guard let src = best?.src, let url = URL(string: src), url.scheme?.hasPrefix("http") == true else { return nil }
        return url
    }

    /// YouTube Music's repeat attribute: "NONE", "ALL", "ONE".
    static func repeatMode(_ value: String) -> Int {
        switch value.uppercased() {
        case "ONE": return 2
        case "ALL": return 3
        default: return 1
        }
    }

    /// The page YouTube Music plays a song on.
    static func watchURL(videoID: String) -> URL? {
        guard !videoID.isEmpty, videoID.count <= 20,
              videoID.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else { return nil }
        return URL(string: "https://music.youtube.com/watch?v=\(videoID)")
    }

    /// What to search YouTube Music for: the title and the first artist
    /// ("A.R. Rahman, Javed Ali & Pooja AV" -> "A.R. Rahman"), so long credit
    /// lists don't drown the match.
    static func searchQuery(title: String, artist: String) -> String {
        var first = artist
        for separator in [",", " & ", " and ", " feat", " ft.", " x ", " · "] {
            if let range = first.range(of: separator, options: .caseInsensitive) { first = String(first[..<range.lowerBound]) }
        }
        let cleanTitle = title.replacingOccurrences(of: #"\s*\((feat|ft|from|with)[^)]*\)"#, with: "",
                                                   options: [.regularExpression, .caseInsensitive])
        return "\(cleanTitle) \(first)".trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func searchURL(query: String) -> URL? {
        var components = URLComponents(string: "https://music.youtube.com/search")
        components?.queryItems = [URLQueryItem(name: "q", value: query)]
        return components?.url
    }

    /// On a YouTube Music search page: the first song's video id, from the
    /// "Songs" results first, then the top result, then any result (waits up
    /// to ~12 s for them to appear). Runs with callAsyncJavaScript.
    static let firstSongScript = #"""
    function idFrom(a) {
      try { return new URL(a.getAttribute('href'), location.href).searchParams.get('v') || ''; } catch (e) { return ''; }
    }
    var deadline = Date.now() + 12000;
    while (Date.now() < deadline) {
      var shelves = document.querySelectorAll('ytmusic-shelf-renderer');
      for (var i = 0; i < shelves.length; i++) {
        var heading = shelves[i].querySelector('.title, h2');
        if (heading && /^\s*songs\s*$/i.test(heading.textContent || '')) {
          var song = shelves[i].querySelector('a[href*="watch?v="]');
          if (song && idFrom(song)) { return idFrom(song); }
        }
      }
      var top = document.querySelector('ytmusic-card-shelf-renderer a[href*="watch?v="]');
      if (top && idFrom(top)) { return idFrom(top); }
      var any = document.querySelector('ytmusic-section-list-renderer a[href*="watch?v="]');
      if (any && idFrom(any)) { return idFrom(any); }
      await new Promise(function (resolve) { setTimeout(resolve, 300); });
    }
    return '';
    """#

    static let signInURL = URL(string: "https://accounts.google.com/ServiceLogin?service=youtube&continue=https%3A%2F%2Fmusic.youtube.com%2F")!

    /// Safari's own user agent, so YouTube Music serves its full site and Google allows signing in.
    static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    /// Reports the player's state to NotchFlow about once a second.
    static let reporterScript = #"""
    (function () {
      if (window.__notchflowPlayer) { return; }
      window.__notchflowPlayer = true;
      function report() {
        try {
          var video = document.querySelector('video');
          var meta = navigator.mediaSession ? navigator.mediaSession.metadata : null;
          var artwork = [];
          if (meta && meta.artwork) {
            for (var i = 0; i < meta.artwork.length; i++) {
              artwork.push({ src: meta.artwork[i].src || '', sizes: meta.artwork[i].sizes || '' });
            }
          }
          var bar = document.querySelector('ytmusic-player-bar');
          var repeat = bar ? (bar.getAttribute('repeat-mode') || bar.getAttribute('repeat-mode_') || 'NONE') : 'NONE';
          var shuffle = bar ? (bar.hasAttribute('shuffle-on') || bar.hasAttribute('shuffle-on_')) : false;
          var id = new URLSearchParams(location.search).get('v') || '';
          window.webkit.messageHandlers.notchflow.postMessage(JSON.stringify({
            title: meta ? (meta.title || '') : '',
            artist: meta ? (meta.artist || '') : '',
            album: meta ? (meta.album || '') : '',
            artwork: artwork,
            currentTime: video ? (video.currentTime || 0) : 0,
            duration: video && isFinite(video.duration) ? video.duration : 0,
            playing: video ? (!video.paused && !video.ended) : false,
            videoID: id, shuffle: shuffle, repeat: repeat, hasPlayer: !!bar
          }));
        } catch (e) {}
      }
      setInterval(report, 1000);
      document.addEventListener('play', report, true);
      document.addEventListener('pause', report, true);
      document.addEventListener('loadedmetadata', report, true);
    })();
    """#

    /// Starts playback once the song's video is ready (up to ~12 s).
    static let autoplayScript = #"""
    (function () {
      var tries = 0;
      var timer = setInterval(function () {
        tries += 1;
        var video = document.querySelector('video');
        if (video && video.readyState >= 2) {
          if (video.paused) { video.play(); }
          if (!video.paused || tries > 40) { clearInterval(timer); }
        } else if (tries > 40) {
          clearInterval(timer);
        }
      }, 300);
    })();
    """#

    enum Command: Sendable { case play, pause, next, previous, shuffle, repeatMode, seek(Double) }

    /// The script for a player command: YouTube's own player API on
    /// `#movie_player` (what its buttons use), then the page's buttons and
    /// keyboard shortcuts as fallbacks.
    static func script(for command: Command) -> String {
        func click(_ selector: String, key: String, code: String, keyCode: Int) -> String {
            """
            var b = document.querySelector('\(selector)');
            if (b) { b.click(); return true; }
            var e = new KeyboardEvent('keydown', { key: '\(key)', code: '\(code)', keyCode: \(keyCode), which: \(keyCode), bubbles: true });
            document.body.dispatchEvent(e);
            return false;
            """
        }
        func wrap(_ body: String) -> String {
            "(function () { var p = document.getElementById('movie_player'); var v = document.querySelector('video'); \(body) })();"
        }
        switch command {
        case .play:
            return wrap("if (p && p.playVideo) { p.playVideo(); return true; } if (v) { v.play(); return true; } return false;")
        case .pause:
            return wrap("if (p && p.pauseVideo) { p.pauseVideo(); return true; } if (v) { v.pause(); return true; } return false;")
        case .next:
            return wrap("if (p && p.nextVideo) { p.nextVideo(); return true; } " + click("ytmusic-player-bar .next-button", key: "k", code: "KeyK", keyCode: 75))
        case .previous:
            return wrap("if (p && p.previousVideo) { p.previousVideo(); return true; } " + click("ytmusic-player-bar .previous-button", key: "j", code: "KeyJ", keyCode: 74))
        case .shuffle:
            return wrap(click("ytmusic-player-bar .shuffle", key: "s", code: "KeyS", keyCode: 83))
        case .repeatMode:
            return wrap(click("ytmusic-player-bar .repeat", key: "r", code: "KeyR", keyCode: 82))
        case .seek(let seconds):
            let time = seconds.isFinite ? max(0, seconds) : 0
            return wrap("if (p && p.seekTo) { p.seekTo(\(time), true); return true; } if (v) { v.currentTime = \(time); return true; } return false;")
        }
    }
}
