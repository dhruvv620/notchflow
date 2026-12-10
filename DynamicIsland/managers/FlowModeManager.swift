// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 dhruvv620

import AppKit
import CoreGraphics
import Defaults
import Foundation
import SwiftUI

extension Defaults.Keys {
    /// Flow mode: no break is suggested before this many minutes.
    static let flowAimMinutes = Key<Double>("flowAimMinutes", default: 25)
    /// Flow mode: a break is suggested here even in deep flow.
    static let flowMaximumMinutes = Key<Double>("flowMaximumMinutes", default: 90)
    /// Flow mode: minutes of work that earn one minute of break.
    static let flowBreakRatio = Key<Double>("flowBreakRatio", default: 5)
}

/// Flow mode: a focus block with no fixed length. It counts the time you
/// actually work (not time away), reads how focused you are from idle time,
/// app hopping and Focus Guard's distraction list, lets deep flow run on, and
/// suggests a break when focus fades. The break is earned from the work.
@MainActor
final class FlowModeManager: ObservableObject {
    static let shared = FlowModeManager()

    @Published private(set) var isWorking = false
    @Published private(set) var startedAt: Date?
    @Published private(set) var workSeconds: TimeInterval = 0
    @Published private(set) var state: FlowState = .warmingUp
    @Published private(set) var suggestsBreak = false
    /// 0 to 1, how focused the last five minutes looked; nil until there is a minute to judge.
    @Published private(set) var score: Double?
    /// Last block's work, for "Start next flow" after the break.
    @Published private(set) var lastBlockSeconds: TimeInterval = 0
    /// The break timer in the Timer list, while it runs.
    @Published private(set) var breakTimerID: UUID?

    private var samples: [FlowSample] = []
    private var lastSampleAt: Date?
    private var snoozedUntil: Date?
    private var ticker: Timer?
    private var wakeObserver: NSObjectProtocol?

    private init() {}

    var settings: FlowSettings {
        FlowSettings(aimMinutes: Defaults[.flowAimMinutes], maximumMinutes: Defaults[.flowMaximumMinutes],
                     breakRatio: Defaults[.flowBreakRatio])
    }

    /// Work time for a clock that moves every second between samples.
    func liveWork(at now: Date) -> TimeInterval {
        guard isWorking, state != .away, let lastSampleAt else { return workSeconds }
        return workSeconds + min(max(0, now.timeIntervalSince(lastSampleAt)), FlowModePolicy.maximumStep)
    }

    var earnedBreak: TimeInterval { FlowModePolicy.earnedBreak(workSeconds: workSeconds, settings: settings) }

    /// The break timer, while it is still in the Timer list.
    var breakTimer: NamedTimer? {
        guard let breakTimerID else { return nil }
        return TimerStack.shared.timers.first { $0.id == breakTimerID }
    }

    // MARK: Actions

    func start() {
        guard !isWorking else { return }
        // One focus mode at a time.
        if TimerModesManager.shared.pomodoro.isActive { TimerModesManager.shared.stopPomodoro() }
        if let breakTimerID { TimerStack.shared.remove(breakTimerID) }
        breakTimerID = nil
        samples = []
        lastSampleAt = nil
        snoozedUntil = nil
        workSeconds = 0
        state = .warmingUp
        suggestsBreak = false
        score = nil
        startedAt = Date()
        withAnimation(.smooth(duration: 0.25)) { isWorking = true }
        sample(at: Date())
        startTicker()
        FocusHistory.shared.flowChanged(working: true)
    }

    /// Ends the block and starts the earned break in the Timer list.
    func takeBreak() {
        guard isWorking else { return }
        let length = earnedBreak
        finishBlock()
        breakTimerID = TimerStack.shared.add(name: "Break", seconds: length)?.id
    }

    /// Not yet: no break suggestion for a while.
    func keepGoing() {
        snoozedUntil = Date().addingTimeInterval(FlowModePolicy.snooze)
        withAnimation(.smooth(duration: 0.25)) { suggestsBreak = false }
    }

    func end() {
        guard isWorking else { return }
        finishBlock()
    }

    private func finishBlock() {
        stopTicker()
        let minutes = workSeconds / 60
        let began = startedAt ?? Date().addingTimeInterval(-workSeconds)
        lastBlockSeconds = workSeconds
        if minutes >= 1 { FocusHistory.shared.recordFocus(minutes: minutes) }
        FocusIntentions.shared.blockEnded(kind: .flow, startedAt: began, minutes: minutes)
        withAnimation(.smooth(duration: 0.25)) {
            isWorking = false
            suggestsBreak = false
        }
        startedAt = nil
        samples = []
        lastSampleAt = nil
        FocusHistory.shared.flowChanged(working: false)
    }

    // MARK: Sampling

    private func sample(at now: Date) {
        guard isWorking else { return }
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        // Time spent in NotchFlow itself (this tab) is not app hopping.
        let app = front == Bundle.main.bundleIdentifier ? (samples.last?.app ?? front) : front
        let offTrack = Defaults[.enableFocusGuard] && FocusGuardManager.shared.isOffTrack
        let next = FlowSample(at: now, idle: idle.isFinite ? idle : 0, offTrack: offTrack, app: app)
        workSeconds += FlowModePolicy.workIncrement(from: lastSampleAt, to: next)
        lastSampleAt = now
        samples = FlowModePolicy.trimmed(samples + [next], now: now)
        let nextScore = FlowModePolicy.score(samples, now: now)
        if score != nextScore { score = nextScore }
        let current = FlowModePolicy.state(workSeconds: workSeconds, samples: samples, settings: settings, now: now)
        if state != current { withAnimation(.smooth(duration: 0.3)) { state = current } }
        let suggest = FlowModePolicy.shouldSuggestBreak(state: current, workSeconds: workSeconds, settings: settings,
                                                        snoozedUntil: snoozedUntil, now: now)
        if suggest != suggestsBreak {
            withAnimation(.smooth(duration: 0.3)) { suggestsBreak = suggest }
            if suggest { NSSound(named: NSSound.Name("Glass"))?.play() }
        }
    }

    private func startTicker() {
        guard ticker == nil else { return }
        let ticker = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.sample(at: Date()) }
        }
        ticker.tolerance = 1
        RunLoop.main.add(ticker, forMode: .common)
        self.ticker = ticker
        // After sleep, the gap is capped, so sleeping never counts as work.
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in Task { @MainActor in self?.lastSampleAt = Date() } }
    }

    private func stopTicker() {
        ticker?.invalidate()
        ticker = nil
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        wakeObserver = nil
    }
}
