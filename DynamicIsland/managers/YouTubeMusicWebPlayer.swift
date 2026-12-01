// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 dhruvv620
import AppKit
import Combine
import Defaults
import WebKit

extension Defaults.Keys {
    /// Where songs picked in the notch play on YouTube Music.
    static let youtubeMusicDestination = Key<String>("youtubeMusicDestination", default: YouTubeMusicPlayerPolicy.Destination.builtIn.rawValue)
}

/// NotchFlow's own YouTube Music player: the YouTube Music website in a hidden
/// web view inside the app. Unlike a browser tab it may start playing by
/// itself, so a song picked in the notch plays at once, and the Music tab
/// shows and controls it like any other player. Sign in once (Settings ›
/// Music) for Premium and your library; it plays without signing in too.
@MainActor
final class YouTubeMusicWebPlayer: NSObject, ObservableObject {
    static let shared = YouTubeMusicWebPlayer()

    /// Whether this player is the one the Music tab shows and controls.
    @Published private(set) var isCurrent = false
    @Published private(set) var isSignedIn = false
    @Published private(set) var lastError: String?

    private let stateSubject = CurrentValueSubject<PlaybackState, Never>(PlaybackState(bundleIdentifier: Bundle.main.bundleIdentifier ?? "NotchFlow"))
    var playbackStatePublisher: AnyPublisher<PlaybackState, Never> { stateSubject.eraseToAnyPublisher() }
    var isWorking: Bool { webView != nil }

    private var webView: WKWebView?
    /// A tiny, see-through window that keeps the page "on screen" for WebKit
    /// (hidden pages may not start playing), at a level nothing covers.
    private var hostWindow: NSWindow?
    /// The normal window, shown only to sign in or pick a song.
    private var visibleWindow: NSWindow?
    private var snapshot = YouTubeMusicPlayerPolicy.Snapshot()
    private var artworkURL: URL?
    private var artworkData: Data?
    private var lastActive = Date.distantPast
    private var idleTimer: Timer?
    private var pendingAutoplay = false

    // MARK: Playing

    /// Plays a song. Returns false when the page couldn't be loaded.
    @discardableResult
    func play(videoID: String) -> Bool {
        guard let url = YouTubeMusicPlayerPolicy.watchURL(videoID: videoID) else { return false }
        let view = ensureWebView()
        lastError = nil
        pendingAutoplay = true
        view.load(URLRequest(url: url))
        becomeCurrent()
        return true
    }

    /// Plays the best match for a song: searches YouTube Music in the hidden
    /// player and plays the first song it finds. Returns false when nothing
    /// was found (then the search is shown so you can pick).
    func playBestMatch(title: String, artist: String) async -> Bool {
        let query = YouTubeMusicPlayerPolicy.searchQuery(title: title, artist: artist)
        guard let url = YouTubeMusicPlayerPolicy.searchURL(query: query) else { return false }
        let view = ensureWebView()
        lastError = nil
        pendingAutoplay = false
        becomeCurrent()
        view.load(URLRequest(url: url))
        // Wait for the search page, then read its first song.
        for _ in 0..<50 {
            try? await Task.sleep(nanoseconds: 300_000_000)
            if !view.isLoading { break }
        }
        let found = try? await view.callAsyncJavaScript(YouTubeMusicPlayerPolicy.firstSongScript,
                                                       arguments: [:], in: nil, contentWorld: .page)
        guard let videoID = found as? String, !videoID.isEmpty else {
            showWindow()
            return false
        }
        return play(videoID: videoID)
    }

    /// Shows YouTube Music's search for a song that couldn't be matched, in the visible window.
    func showSearch(_ url: URL) {
        let view = ensureWebView()
        view.load(URLRequest(url: url))
        becomeCurrent()
        showWindow()
    }

    /// The Music tab follows this player until another app's music takes over.
    private func becomeCurrent() {
        lastActive = Date()
        if !isCurrent { isCurrent = true }
        scheduleIdleCheck()
    }

    /// Another player took over: stop following (and pause, so two don't play at once).
    func relinquish(pause: Bool) {
        guard isCurrent else { return }
        if pause, snapshot.playing { run(.pause) }
        isCurrent = false
    }

    // MARK: Controls (the Music tab sends them here while this player is current)

    func play() async { run(.play); lastActive = Date() }
    func pause() async { run(.pause) }
    func togglePlay() async { run(snapshot.playing ? .pause : .play); lastActive = Date() }
    func nextTrack() async { run(.next); lastActive = Date() }
    func previousTrack() async { run(.previous); lastActive = Date() }
    func seek(to time: Double) async { run(.seek(time)) }
    func toggleShuffle() async { run(.shuffle) }
    func toggleRepeat() async { run(.repeatMode) }
    func isActive() -> Bool { isCurrent && webView != nil }
    func updatePlaybackInfo() async { publish() }

    private func run(_ command: YouTubeMusicPlayerPolicy.Command) {
        webView?.evaluateJavaScript(YouTubeMusicPlayerPolicy.script(for: command), completionHandler: nil)
    }

    // MARK: Signing in

    func signIn() {
        let view = ensureWebView()
        view.load(URLRequest(url: YouTubeMusicPlayerPolicy.signInURL))
        showWindow()
    }

    func signOut() {
        let store = WKWebsiteDataStore.default()
        store.fetchDataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes()) { records in
            let google = records.filter { record in
                ["google", "youtube"].contains { record.displayName.lowercased().contains($0) }
            }
            store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), for: google) {
                Task { @MainActor in
                    self.isSignedIn = false
                    self.unload()
                }
            }
        }
    }

    /// Checks for YouTube's sign-in cookie.
    func refreshSignInState() {
        WKWebsiteDataStore.default().httpCookieStore.getAllCookies { cookies in
            let signedIn = cookies.contains { $0.name == "SAPISID" && $0.domain.contains("youtube.com") }
            Task { @MainActor in self.isSignedIn = signedIn }
        }
    }

    /// Shows the player in a normal window (to sign in or pick a song).
    func showWindow() {
        let view = ensureWebView()
        let window = visibleWindow ?? makeVisibleWindow()
        visibleWindow = window
        view.removeFromSuperview()
        view.frame = window.contentView?.bounds ?? view.frame
        view.autoresizingMask = [.width, .height]
        window.contentView?.addSubview(view)
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: Setup

    private func ensureWebView() -> WKWebView {
        if let webView { return webView }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.preferences.isElementFullscreenEnabled = false
        let controller = WKUserContentController()
        controller.addUserScript(WKUserScript(source: YouTubeMusicPlayerPolicy.reporterScript,
                                              injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        controller.add(WeakMessageHandler(self), name: "notchflow")
        configuration.userContentController = controller

        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 1100, height: 760), configuration: configuration)
        view.customUserAgent = YouTubeMusicPlayerPolicy.userAgent
        view.navigationDelegate = self
        view.allowsBackForwardNavigationGestures = false
        webView = view
        park(view)
        return view
    }

    /// Puts the page back in the hidden host window.
    private func park(_ view: WKWebView) {
        let host = hostWindow ?? makeHostWindow()
        hostWindow = host
        view.removeFromSuperview()
        view.autoresizingMask = []
        view.frame = NSRect(x: 0, y: 0, width: 1100, height: 760)
        host.contentView?.addSubview(view)
        host.orderFrontRegardless()
    }

    private func makeHostWindow() -> NSWindow {
        let screen = NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let window = NSWindow(contentRect: NSRect(x: screen.minX, y: screen.minY, width: 2, height: 2),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.alphaValue = 0.01
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.level = .floating
        window.sharingType = .none
        window.isExcludedFromWindowsMenu = true
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .transient, .fullScreenAuxiliary]
        window.contentView?.wantsLayer = true
        window.contentView?.layer?.masksToBounds = true
        return window
    }

    private func makeVisibleWindow() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 720),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "YouTube Music (NotchFlow)"
        window.isReleasedWhenClosed = false
        window.delegate = self
        return window
    }

    // MARK: State

    fileprivate func receive(_ body: Any) {
        guard let json = body as? String, let next = YouTubeMusicPlayerPolicy.snapshot(from: json) else { return }
        snapshot = next
        if next.playing { lastActive = Date() }
        if let url = YouTubeMusicPlayerPolicy.bestArtwork(next.artwork), url != artworkURL {
            artworkURL = url
            artworkData = nil
            Task {
                let data = try? await URLSession.shared.data(from: url).0
                guard self.artworkURL == url else { return }
                self.artworkData = data
                self.publish()
            }
        }
        publish()
    }

    private func publish() {
        guard snapshot.hasSong else { return }
        var state = PlaybackState(bundleIdentifier: Bundle.main.bundleIdentifier ?? "NotchFlow")
        state.isPlaying = snapshot.playing
        state.title = snapshot.title
        state.artist = snapshot.artist
        state.album = snapshot.album
        state.contentIdentifier = snapshot.videoID.isEmpty ? nil : snapshot.videoID
        state.currentTime = snapshot.currentTime
        state.duration = snapshot.duration
        state.playbackRate = snapshot.playing ? 1 : 0
        state.isShuffled = snapshot.shuffle
        state.repeatMode = RepeatMode(rawValue: YouTubeMusicPlayerPolicy.repeatMode(snapshot.repeatMode)) ?? .off
        state.lastUpdated = Date()
        state.artwork = artworkData
        stateSubject.send(state)
    }

    // MARK: Memory

    /// After 15 minutes without playing, the page is unloaded to free its memory.
    private func scheduleIdleCheck() {
        guard idleTimer == nil else { return }
        idleTimer = Timer.scheduledTimer(withTimeInterval: 120, repeats: true) { _ in
            Task { @MainActor in YouTubeMusicWebPlayer.shared.unloadIfIdle() }
        }
    }

    private func unloadIfIdle() {
        guard !snapshot.playing, Date().timeIntervalSince(lastActive) > 15 * 60, visibleWindow?.isVisible != true else { return }
        unload()
    }

    private func unload() {
        idleTimer?.invalidate()
        idleTimer = nil
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "notchflow")
        webView?.removeFromSuperview()
        webView = nil
        hostWindow?.orderOut(nil)
        snapshot = YouTubeMusicPlayerPolicy.Snapshot()
        artworkURL = nil
        artworkData = nil
        isCurrent = false
    }
}

extension YouTubeMusicWebPlayer: WKNavigationDelegate {
    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in
            self.refreshSignInState()
            if self.pendingAutoplay {
                self.pendingAutoplay = false
                webView.evaluateJavaScript(YouTubeMusicPlayerPolicy.autoplayScript, completionHandler: nil)
                self.checkStarted()
            }
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in self.lastError = "YouTube Music didn't load: \(error.localizedDescription)" }
    }

    nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in self.lastError = "YouTube Music didn't load: \(error.localizedDescription)" }
    }

    /// If nothing plays after a while (a consent page, "Are you still there?"),
    /// show the player so it can be answered.
    private func checkStarted() {
        Task {
            try? await Task.sleep(nanoseconds: 9_000_000_000)
            guard self.isCurrent, !self.snapshot.playing, self.visibleWindow?.isVisible != true else { return }
            self.lastError = "YouTube Music needs a click: showing its window."
            self.showWindow()
        }
    }
}

extension YouTubeMusicWebPlayer: NSWindowDelegate {
    nonisolated func windowWillClose(_ notification: Notification) {
        Task { @MainActor in
            guard let view = self.webView else { return }
            self.park(view)
            self.refreshSignInState()
        }
    }
}

/// Avoids a retain cycle between the web view's scripts and the player.
private final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    weak var player: YouTubeMusicWebPlayer?
    init(_ player: YouTubeMusicWebPlayer) { self.player = player }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        let body = message.body
        Task { @MainActor in self.player?.receive(body) }
    }
}
