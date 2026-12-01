// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 dhruvv620
import AVFoundation
import AppKit
import CoreAudio
import Defaults
import ShazamKit

extension Defaults.Keys {
    /// Where song recognition listens by default.
    static let songRecognitionSource = Key<String>("songRecognitionSource", default: SongRecognitionPolicy.Source.automatic.rawValue)
    /// Recent finds, newest first (JSON).
    static let songRecognitionHistory = Key<Data>("songRecognitionHistory", default: Data())
}

/// "What's this song?" in the notch. Listens to what this Mac is playing (a
/// Core Audio tap, headphones included) or to the microphone, and asks
/// ShazamKit. Only an audio fingerprint leaves the Mac. When ShazamKit isn't
/// enabled for this app, it runs the "NotchFlow Recognize Music" Shortcut
/// (Apple's Recognize Music action, microphone only) instead.
@MainActor
final class SongRecognizer: NSObject, ObservableObject {
    static let shared = SongRecognizer()

    enum State: Equatable {
        case idle
        case listening(SongRecognitionPolicy.Source)
        case found(SongRecognitionPolicy.Match)
        case notFound
        case failed(String)
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var history: [SongRecognitionPolicy.Match] = []

    private var session: SHSession?
    private var engine: AVAudioEngine?
    private var macTap: MacAudioTap?
    private var timeout: Task<Void, Never>?
    /// ShazamKit answered with an error (not enabled for this app ID): use the Shortcut from now on.
    private var shazamKitUnavailable = false

    var isActive: Bool { state != .idle }

    private override init() {
        super.init()
        history = (try? JSONDecoder().decode([SongRecognitionPolicy.Match].self, from: Defaults[.songRecognitionHistory])) ?? []
    }

    // MARK: Listening

    func start(_ requested: SongRecognitionPolicy.Source? = nil) {
        stopListening()
        let chosen = requested ?? SongRecognitionPolicy.Source(rawValue: Defaults[.songRecognitionSource]) ?? .automatic
        let source = SongRecognitionPolicy.resolve(chosen, macIsPlaying: Self.macIsPlaying())
        if shazamKitUnavailable {
            Task { await runShortcut() }
            return
        }
        state = .listening(source)

        let session = SHSession()
        session.delegate = self
        self.session = session
        do {
            switch source {
            case .mac: try startMacAudio(session)
            default: try startMicrophone(session)
            }
        } catch {
            stopListening()
            state = .failed(source == .mac
                ? "Couldn't listen to this Mac: allow NotchFlow in System Settings › Privacy & Security › Screen & System Audio Recording."
                : "Couldn't use the microphone: allow NotchFlow in System Settings › Privacy & Security › Microphone.")
            return
        }
        timeout = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(SongRecognitionPolicy.listenSeconds * 1_000_000_000))
            guard !Task.isCancelled, let self, case .listening = self.state else { return }
            self.stopListening()
            self.state = .notFound
        }
    }

    func cancel() {
        stopListening()
        state = .idle
    }

    func dismiss() { cancel() }

    private func stopListening() {
        timeout?.cancel()
        timeout = nil
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        macTap?.stop()
        macTap = nil
        session = nil
    }

    private func startMicrophone(_ session: SHSession) throws {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw RecognitionError.noInput }
        let feeder = BufferFeeder(session: session, inputFormat: format)
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in feeder.feed(buffer) }
        engine.prepare()
        try engine.start()
        self.engine = engine
    }

    private func startMacAudio(_ session: SHSession) throws {
        let tap = MacAudioTap()
        try tap.start { format in BufferFeeder(session: session, inputFormat: format) }
        macTap = tap
    }

    /// Whether anything is coming out of the Mac's speakers or headphones.
    private static func macIsPlaying() -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr,
              device != 0 else { return false }
        var running: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        address.mSelector = kAudioDevicePropertyDeviceIsRunningSomewhere
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &running) == noErr && running != 0
    }

    // MARK: Results

    fileprivate func found(_ item: SHMatchedMediaItem) {
        guard case .listening = state else { return }
        stopListening()
        let match = SongRecognitionPolicy.Match(title: item.title ?? "Unknown song", artist: item.artist ?? "",
                                                artworkURL: item.artworkURL, appleMusicURL: item.appleMusicURL,
                                                webURL: item.webURL, foundAt: Date())
        record(match)
    }

    private func record(_ match: SongRecognitionPolicy.Match) {
        state = .found(match)
        history = SongRecognitionPolicy.adding(match, to: history)
        if let data = try? JSONEncoder().encode(history) { Defaults[.songRecognitionHistory] = data }
    }

    fileprivate func failed(_ error: Error) {
        guard case .listening = state else { return }
        stopListening()
        // ShazamKit not enabled for this app (or not reachable): the Shortcut instead.
        let nsError = error as NSError
        if nsError.domain == SHErrorDomain {
            shazamKitUnavailable = true
        }
        Task { await runShortcut() }
    }

    func clearHistory() {
        history = []
        Defaults[.songRecognitionHistory] = Data()
    }

    /// Plays a find on the player chosen in the Music tab's search.
    func play(_ match: SongRecognitionPolicy.Match) {
        let result = MusicSearchResult(id: match.id.hashValue, title: match.title, artist: match.artist, album: "",
                                       artworkURL: match.artworkURL, storeURL: match.appleMusicURL)
        MusicSearchService.shared.play(result)
    }

    // MARK: The Shortcut fallback

    private func runShortcut() async {
        state = .listening(.microphone)
        let output: String? = await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("notchflow-song-\(UUID().uuidString).txt")
            process.arguments = ["run", SongRecognitionPolicy.shortcutName, "--output-path", file.path]
            process.standardOutput = Pipe()
            process.standardError = Pipe()
            do { try process.run() } catch { return nil }
            process.waitUntilExit()
            defer { try? FileManager.default.removeItem(at: file) }
            guard process.terminationStatus == 0 else { return nil }
            return try? String(contentsOf: file, encoding: .utf8)
        }.value
        guard case .listening = state else { return }
        if let output, let match = SongRecognitionPolicy.match(fromShortcutOutput: output, at: Date()) {
            record(match)
        } else if output == nil {
            state = .failed("ShazamKit isn't enabled for NotchFlow. Turn it on for the app's ID in your Apple Developer account, or make a Shortcut named \"\(SongRecognitionPolicy.shortcutName)\" with the Recognize Music action.")
        } else {
            state = .notFound
        }
    }

    enum RecognitionError: Error { case noInput, tapFailed(OSStatus) }
}

extension SongRecognizer: SHSessionDelegate {
    nonisolated func session(_ session: SHSession, didFind match: SHMatch) {
        guard let item = match.mediaItems.first else { return }
        Task { @MainActor in SongRecognizer.shared.found(item) }
    }

    nonisolated func session(_ session: SHSession, didNotFindMatchFor signature: SHSignature, error: Error?) {
        // Without an error this just means "not yet": keep listening until the timeout.
        guard let error else { return }
        Task { @MainActor in SongRecognizer.shared.failed(error) }
    }
}

/// Turns any PCM buffer into mono float and hands it to ShazamKit, off the main thread.
private final class BufferFeeder: @unchecked Sendable {
    private let session: SHSession
    private let converter: AVAudioConverter?
    private let outputFormat: AVAudioFormat

    init(session: SHSession, inputFormat: AVAudioFormat) {
        self.session = session
        let rate = [16_000.0, 32_000, 44_100, 48_000].contains(inputFormat.sampleRate) ? inputFormat.sampleRate : 48_000
        outputFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)!
        converter = AVAudioConverter(from: inputFormat, to: outputFormat)
    }

    func feed(_ buffer: AVAudioPCMBuffer) {
        guard let converter else { session.matchStreamingBuffer(buffer, at: nil); return }
        let ratio = outputFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 16
        guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else { return }
        var supplied = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if supplied { status.pointee = .noDataNow; return nil }
            supplied = true
            status.pointee = .haveData
            return buffer
        }
        if error == nil, output.frameLength > 0 { session.matchStreamingBuffer(output, at: nil) }
    }
}

/// Captures what this Mac is playing with a Core Audio process tap (macOS 14.2+).
private final class MacAudioTap: @unchecked Sendable {
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private let queue = DispatchQueue(label: "com.dhruvv620.NotchFlow.song-recognition", qos: .userInitiated)

    func start(makeFeeder: (AVAudioFormat) -> BufferFeeder) throws {
        guard #available(macOS 14.2, *) else { throw SongRecognizer.RecognitionError.tapFailed(-1) }
        let description = CATapDescription(monoGlobalTapButExcludeProcesses: [])
        description.uuid = UUID()
        description.isPrivate = true
        description.muteBehavior = .unmuted
        var status = AudioHardwareCreateProcessTap(description, &tapID)
        guard status == noErr else { throw SongRecognizer.RecognitionError.tapFailed(status) }

        var streamFormat = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        status = AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, &streamFormat)
        guard status == noErr, let format = AVAudioFormat(streamDescription: &streamFormat) else {
            stop(); throw SongRecognizer.RecognitionError.tapFailed(status)
        }

        let outputUID = Self.defaultOutputUID() ?? ""
        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "NotchFlow Song Recognition",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true,
                                               kAudioSubTapUIDKey: description.uuid.uuidString]],
        ]
        status = AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID)
        guard status == noErr else { stop(); throw SongRecognizer.RecognitionError.tapFailed(status) }

        let feeder = makeFeeder(format)
        status = AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, queue) { _, inputData, _, _, _ in
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: inputData, deallocator: nil) else { return }
            feeder.feed(buffer)
        }
        guard status == noErr, let procID else { stop(); throw SongRecognizer.RecognitionError.tapFailed(status) }
        status = AudioDeviceStart(aggregateID, procID)
        guard status == noErr else { stop(); throw SongRecognizer.RecognitionError.tapFailed(status) }
    }

    func stop() {
        if aggregateID != kAudioObjectUnknown {
            if let procID {
                AudioDeviceStop(aggregateID, procID)
                AudioDeviceDestroyIOProcID(aggregateID, procID)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        procID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        if tapID != kAudioObjectUnknown, #available(macOS 14.2, *) {
            AudioHardwareDestroyProcessTap(tapID)
        }
        tapID = AudioObjectID(kAudioObjectUnknown)
    }

    private static func defaultOutputUID() -> String? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr else { return nil }
        address.mSelector = kAudioDevicePropertyDeviceUID
        var uid: Unmanaged<CFString>?
        size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &uid) == noErr, let uid else { return nil }
        return uid.takeRetainedValue() as String
    }
}
