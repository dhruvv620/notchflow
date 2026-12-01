// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 dhruvv620
import AppKit
import SwiftUI

/// The Shazam button in the Music tab's header. Click: listen (this Mac's
/// audio when something plays, else the microphone). Right-click: choose.
struct SongRecognitionButton: View {
    @ObservedObject private var recognizer = SongRecognizer.shared

    var body: some View {
        Button {
            withAnimation(.smooth(duration: 0.2)) {
                if case .listening = recognizer.state { recognizer.cancel() } else { recognizer.start() }
            }
        } label: {
            Image(systemName: "shazam.logo.fill")
                .font(.system(size: 12, weight: .semibold))
                .symbolEffect(.pulse, isActive: isListening)
                .frame(width: 18, height: 14)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("What's this song?")
        .contextMenu {
            Button("Song Playing on This Mac") { recognizer.start(.mac) }
            Button("Song Around Me (Microphone)") { recognizer.start(.microphone) }
        }
    }

    private var isListening: Bool {
        if case .listening = recognizer.state { return true }
        return false
    }
}

/// Takes the player's place while listening and after: the song, with Play,
/// Apple Music and Copy, and the last few finds.
struct SongRecognitionCard: View {
    @ObservedObject private var recognizer = SongRecognizer.shared
    @ObservedObject private var appearance = NotchAppearanceModel.shared
    @ObservedObject private var search = MusicSearchService.shared
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch recognizer.state {
            case .listening(let source):
                listening(source)
            case .found(let match):
                found(match)
            case .notFound:
                message(symbol: "questionmark.circle", "No song recognized.", detail: "Try again a little louder, or closer to the music.")
            case .failed(let text):
                message(symbol: "exclamationmark.triangle", "Couldn't listen.", detail: text)
            case .idle:
                EmptyView()
            }
            if !recentFinds.isEmpty, recognizer.state != .idle {
                Text("Recent").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary).padding(.top, 2)
                ForEach(recentFinds) { match in
                    Button { recognizer.play(match) } label: {
                        HStack(spacing: 6) {
                            artwork(match.artworkURL, size: 20)
                            Text(match.artist.isEmpty ? match.title : "\(match.title) · \(match.artist)")
                                .font(.system(size: 11)).lineLimit(1)
                            Spacer(minLength: 0)
                            Image(systemName: "play.fill").font(.system(size: 9)).foregroundStyle(appearance.accentColor)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Play on \(search.target.title)")
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var recentFinds: [SongRecognitionPolicy.Match] {
        let current: String? = { if case .found(let match) = recognizer.state { return match.id } else { return nil } }()
        return Array(recognizer.history.filter { $0.id != current }.prefix(3))
    }

    private func listening(_ source: SongRecognitionPolicy.Source) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "shazam.logo.fill")
                .font(.system(size: 30))
                .foregroundStyle(appearance.accentColor)
                .symbolEffect(.pulse)
            VStack(alignment: .leading, spacing: 2) {
                Text("Listening…").font(.system(size: 14, weight: .semibold))
                Text(source == .mac ? "To what's playing on this Mac" : "Through the microphone")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button("Cancel") { recognizer.cancel() }.buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }

    private func found(_ match: SongRecognitionPolicy.Match) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                artwork(match.artworkURL, size: 52)
                VStack(alignment: .leading, spacing: 2) {
                    Text(match.title).font(.system(size: 14, weight: .semibold)).lineLimit(2)
                    if !match.artist.isEmpty {
                        Text(match.artist).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                Button { recognizer.dismiss() } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)) }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Close")
            }
            HStack(spacing: 8) {
                pill("Play", symbol: "play.fill", prominent: true) { recognizer.play(match) }
                    .help("Play on \(search.target.title)")
                if let url = match.appleMusicURL ?? match.webURL {
                    pill("Apple Music", symbol: "arrow.up.right") { NSWorkspace.shared.open(url) }
                }
                pill(copied ? "Copied" : "Copy", symbol: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(match.artist.isEmpty ? match.title : "\(match.title) – \(match.artist)", forType: .string)
                    copied = true
                }
                Spacer(minLength: 0)
                Button("Again") { recognizer.start() }.buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .onChange(of: match.id) { _, _ in copied = false }
    }

    private func message(symbol: String, _ title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).font(.system(size: 22)).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 12) {
                    Button("Try Again") { recognizer.start() }
                    Button("Close") { recognizer.dismiss() }
                }
                .buttonStyle(.plain).font(.system(size: 11, weight: .semibold)).foregroundStyle(appearance.accentColor)
                .padding(.top, 2)
            }
        }
    }

    private func artwork(_ url: URL?, size: CGFloat) -> some View {
        AsyncImage(url: url) { image in
            image.resizable().aspectRatio(contentMode: .fill)
        } placeholder: {
            RoundedRectangle(cornerRadius: size * 0.18).fill(Color.white.opacity(0.08))
                .overlay(Image(systemName: "music.note").font(.system(size: size * 0.4)).foregroundStyle(.secondary))
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.18, style: .continuous))
    }

    private func pill(_ title: String, symbol: String, prominent: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 11, weight: .semibold))
                .padding(.horizontal, 10).padding(.vertical, 5)
                .foregroundStyle(prominent ? Color.black : Color.primary)
                .background(Capsule().fill(prominent ? appearance.accentColor : Color.white.opacity(0.1)))
        }
        .buttonStyle(.plain)
    }
}
