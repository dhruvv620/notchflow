// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 dhruvv620

import AppKit
import Combine
import Foundation
import SwiftUI

/// One active Pomodoro clock, mirrored into the existing timer/live-activity UI.
/// Stopwatch elapsed time is derived from dates and needs no background ticker.
@MainActor
final class TimerModesManager: ObservableObject {
    static let shared = TimerModesManager()
    @Published private(set) var pomodoro = PomodoroLifecycle()
    @Published private(set) var stopwatch = StopwatchLifecycle()
    private var ownedSessionID: UUID?
    /// When the current focus phase began, for the intention log.
    private var focusStartedAt: Date?
    private var ticker: Timer?
    private var subscriptions = Set<AnyCancellable>()
    private var wakeObserver: NSObjectProtocol?
    private let timer = TimerManager.shared

    private init() {
        Publishers.Merge3(
            timer.$activeSessionID.map { _ in true },
            timer.$isTimerActive.map { _ in true },
            timer.$isPaused.map { _ in true }
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] _ in self?.reconcileTimerControls() }
        .store(in: &subscriptions)
    }

    var ownsDisplayedTimer: Bool {
        pomodoro.isActive && timer.isTimerActive && ownedSessionID != nil && ownedSessionID == timer.activeSessionID
    }

    func startPomodoro(configuration: PomodoroConfiguration) {
        // One focus mode at a time.
        if FlowModeManager.shared.isWorking { FlowModeManager.shared.end() }
        stopTicker()
        var next = PomodoroLifecycle(configuration: configuration)
        next.start(at: Date())
        pomodoro = next
        focusStartedAt = Date()
        mirrorNewPhase(at: Date())
        startTicker()
        FocusHistory.shared.pomodoroEntered(pomodoro.phase)
    }

    func pausePomodoro() {
        guard ownsDisplayedTimer else { return }
        var next = pomodoro
        next.pause(at: Date())
        pomodoro = next
        timer.pauseTimer()
        syncMirror(at: Date())
        stopTicker()
    }

    func resumePomodoro() {
        guard ownsDisplayedTimer else { return }
        var next = pomodoro
        next.resume(at: Date())
        pomodoro = next
        timer.resumeTimer()
        syncMirror(at: Date())
        startTicker()
    }

    func stopPomodoro(stopDisplayedTimer: Bool = true) {
        let shouldStopTimer = stopDisplayedTimer && ownsDisplayedTimer
        // Ending mid-focus after five minutes still asks how it went.
        if pomodoro.isActive, pomodoro.phase == .focus {
            let now = Date()
            let worked = pomodoro.phaseDuration - pomodoro.remaining(at: now)
            if worked >= 5 * 60 {
                FocusIntentions.shared.blockEnded(kind: .pomodoro, startedAt: focusStartedAt ?? now.addingTimeInterval(-worked),
                                                  endedAt: now, minutes: worked / 60)
            }
        }
        focusStartedAt = nil
        ownedSessionID = nil
        stopTicker()
        var next = pomodoro
        next.reset()
        pomodoro = next
        if shouldStopTimer { timer.forceStopTimer() }
        FocusHistory.shared.pomodoroEntered(nil)
    }

    /// Adds a timer to the Timer tab's list; several can run at once.
    func startNormalTimer(duration: TimeInterval, name: String = "") {
        TimerStack.shared.add(name: name, seconds: duration)
    }

    func startStopwatch() {
        var next = stopwatch
        next.start(at: Date())
        stopwatch = next
    }
    func pauseStopwatch() {
        var next = stopwatch
        next.pause(at: Date())
        stopwatch = next
    }
    func resetStopwatch() {
        var next = stopwatch
        next.reset()
        stopwatch = next
    }

    private func startTicker() {
        guard ticker == nil, pomodoro.isActive, !pomodoro.isPaused else { return }
        let ticker = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick(at: Date()) }
        }
        RunLoop.main.add(ticker, forMode: .common)
        self.ticker = ticker
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in Task { @MainActor in self?.tick(at: Date()) } }
    }
    private func stopTicker() {
        ticker?.invalidate()
        ticker = nil
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        wakeObserver = nil
    }

    private func tick(at now: Date) {
        // Compact live-activity controls publish their pause state asynchronously.
        // Apply it before mirroring, so a simultaneous tick cannot undo that tap.
        reconcileTimerControls()
        guard ownsDisplayedTimer else {
            if pomodoro.isActive { stopPomodoro(stopDisplayedTimer: false) }
            return
        }
        guard !pomodoro.isPaused else { return }
        var next = pomodoro
        let completedBefore = next.completedFocusSessions
        let changed = next.update(at: now)
        pomodoro = next
        // Count focus sessions that finished, even several after a long sleep.
        let finished = min(8, max(0, next.completedFocusSessions - completedBefore))
        if finished > 0 {
            FocusHistory.shared.recordFocus(minutes: Double(finished) * next.configuration.focusDuration / 60, at: now)
            let minutes = next.configuration.focusDuration / 60
            FocusIntentions.shared.blockEnded(kind: .pomodoro,
                                              startedAt: focusStartedAt ?? now.addingTimeInterval(-next.configuration.focusDuration),
                                              endedAt: now, minutes: minutes)
        }
        if changed && next.phase == .focus { focusStartedAt = now }
        if changed { FocusHistory.shared.pomodoroEntered(next.phase) }
        if changed {
            mirrorNewPhase(at: now)
            timer.playManagedPhaseSound()
        } else { syncMirror(at: now) }
    }

    private func mirrorNewPhase(at now: Date) {
        timer.startManagedTimer(duration: pomodoro.phaseDuration, name: "Pomodoro · \(pomodoro.phase.title)")
        ownedSessionID = timer.activeSessionID
        syncMirror(at: now)
    }
    private func syncMirror(at now: Date) {
        guard ownsDisplayedTimer else { return }
        timer.updateManagedTimer(remaining: pomodoro.remaining(at: now), duration: pomodoro.phaseDuration,
                                 paused: pomodoro.isPaused, name: "Pomodoro · \(pomodoro.phase.title)")
    }
    private func reconcileTimerControls() {
        guard pomodoro.isActive else { return }
        guard ownsDisplayedTimer && timer.isTimerActive else {
            stopPomodoro(stopDisplayedTimer: false)
            return
        }
        if timer.isPaused && !pomodoro.isPaused { pausePomodoro() }
        else if !timer.isPaused && pomodoro.isPaused { resumePomodoro() }
    }
}
