// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 dhruvv620

import AppKit
import Combine
import Defaults
import Foundation

extension Defaults.Keys {
    /// The Timer tab's named timers, so they survive a relaunch.
    static let namedTimersData = Key<Data>("namedTimersData", default: Data())
}

/// Several named timers at once (pasta, laundry, a deploy check). The one in
/// front is mirrored into `TimerManager`, so the closed notch, the lock
/// screen and the sounds work as for any timer. A Pomodoro or a Clock timer
/// keeps the notch while it runs; these timers carry on and show again after.
@MainActor
final class TimerStack: ObservableObject {
    static let shared = TimerStack()

    @Published private(set) var timers: [NamedTimer] = []
    /// The timer the closed notch shows right now.
    @Published private(set) var displayedID: UUID?

    private let timer = TimerManager.shared
    private var ownedSessionID: UUID?
    /// The timer last written into TimerManager; controls in the closed notch act on it.
    private var mirroredID: UUID?
    private var mirroredPaused = false
    /// How many times each gone-off timer has rung (up to three, 20 s apart).
    private var rings: [UUID: Int] = [:]
    private var ticker: Timer?
    private var wakeObserver: NSObjectProtocol?
    private var subscriptions = Set<AnyCancellable>()
    private let cycleOrigin = Date()

    private init() {
        timers = (try? JSONDecoder().decode([NamedTimer].self, from: Defaults[.namedTimersData])) ?? []
        // Timers that went off while NotchFlow was closed are already late.
        for item in timers where item.isDone(at: Date()) { rings[item.id] = 3 }
        Publishers.Merge(timer.$activeSessionID.map { _ in true }, timer.$isPaused.map { _ in true })
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.reconcile() }
            .store(in: &subscriptions)
        if !timers.isEmpty {
            Task { @MainActor [weak self] in self?.refresh() }
        }
    }

    var ordered: [NamedTimer] { TimerStackPolicy.ordered(timers, now: Date()) }
    var hasTimers: Bool { !timers.isEmpty }

    /// Called at launch so timers saved before a quit ring and show again.
    func start() {}

    /// True while the notch's timer display is one of these timers.
    var ownsDisplayedTimer: Bool {
        ownedSessionID != nil && timer.isTimerActive && timer.activeSessionID == ownedSessionID
    }

    // MARK: Actions

    @discardableResult
    func add(name: String, seconds: TimeInterval) -> NamedTimer? {
        let duration = min(max(1, seconds), TimerStackPolicy.maximumDuration)
        var list = timers
        if list.count >= TimerStackPolicy.maximumTimers, let oldest = TimerStackPolicy.ordered(list, now: Date()).last {
            list.removeAll { $0.id == oldest.id }
        }
        let new = NamedTimer(name: name.trimmingCharacters(in: .whitespacesAndNewlines), duration: duration, start: Date())
        list.append(new)
        timers = list
        DynamicIslandViewCoordinator.shared.timerLiveActivityEnabled = true
        refresh()
        return new
    }

    func togglePause(_ id: UUID) {
        guard let index = timers.firstIndex(where: { $0.id == id }) else { return }
        var item = timers[index]
        if item.isPaused { item.resume(at: Date()) } else if !item.isDone(at: Date()) { item.pause(at: Date()) }
        timers[index] = item
        refresh()
    }

    func remove(_ id: UUID) {
        timers.removeAll { $0.id == id }
        rings[id] = nil
        refresh()
    }

    func removeAll() {
        timers = []
        rings = [:]
        refresh()
    }

    /// Adds a minute to a timer, or restarts one that went off with one minute.
    func addMinute(_ id: UUID) {
        guard let index = timers.firstIndex(where: { $0.id == id }) else { return }
        var item = timers[index]
        let now = Date()
        if item.isDone(at: now) {
            item.deadline = now.addingTimeInterval(60)
            item.duration = 60
            rings[id] = nil
        } else if let deadline = item.deadline {
            item.deadline = deadline.addingTimeInterval(60)
            item.duration += 60
        } else {
            item.pausedRemaining = (item.pausedRemaining ?? 0) + 60
            item.duration += 60
        }
        timers[index] = item
        refresh()
    }

    // MARK: Clock

    private func refresh() {
        let now = Date()
        // Clear timers that went off long ago.
        let stale = timers.filter { $0.isDone(at: now) && -$0.remaining(at: now) > TimerStackPolicy.doneLingers }
        if !stale.isEmpty {
            timers.removeAll { item in stale.contains { $0.id == item.id } }
            stale.forEach { rings[$0.id] = nil }
        }
        save()
        // A timer that goes off rings three times, 20 seconds apart, unless dismissed.
        var shouldRing = false
        for item in timers where item.isDone(at: now) {
            let count = rings[item.id] ?? 0
            if count < 3, -item.remaining(at: now) >= Double(count) * 20 {
                rings[item.id] = count + 1
                shouldRing = true
            }
        }
        if shouldRing { timer.playManagedPhaseSound() }
        let shown = TimerStackPolicy.displayed(timers, now: now, origin: cycleOrigin)
        if displayedID != shown?.id { displayedID = shown?.id }
        mirror(shown, now: now)
        updateTicker()
    }

    private func mirror(_ shown: NamedTimer?, now: Date) {
        guard let shown else {
            if ownsDisplayedTimer { timer.forceStopTimer() }
            ownedSessionID = nil
            mirroredID = nil
            return
        }
        // Never take the display from a Pomodoro, a Clock timer or a preset timer.
        if !ownsDisplayedTimer {
            guard !timer.isTimerActive else { return }
            timer.startManagedTimer(duration: shown.duration, name: name(of: shown))
            ownedSessionID = timer.activeSessionID
        }
        let remaining = shown.remaining(at: now)
        let others = timers.count - 1
        let title = others > 0 ? "\(name(of: shown)) +\(others)" : name(of: shown)
        mirroredID = shown.id
        mirroredPaused = shown.isPaused
        timer.updateManagedTimer(remaining: remaining, duration: shown.duration, paused: shown.isPaused,
                                 name: title, overtime: remaining <= 0 ? -remaining : 0)
    }

    private func name(of item: NamedTimer) -> String {
        let index = TimerStackPolicy.ordered(timers, now: Date()).firstIndex { $0.id == item.id } ?? 0
        return TimerStackPolicy.displayName(item.name, index: index)
    }

    /// The closed notch, lock screen or control window paused or stopped the timer shown.
    private func reconcile() {
        guard let owned = ownedSessionID, let mirroredID else { return }
        if timer.activeSessionID != owned {
            ownedSessionID = nil
            // Stopped from the notch: remove that timer. Replaced by another timer: keep ours.
            if !timer.isTimerActive { remove(mirroredID) }
            return
        }
        if timer.isPaused != mirroredPaused {
            mirroredPaused = timer.isPaused
            if let item = timers.first(where: { $0.id == mirroredID }), item.isPaused != timer.isPaused {
                togglePause(mirroredID)
            }
        }
    }

    private func updateTicker() {
        let needsTicking = !timers.isEmpty
        if needsTicking, ticker == nil {
            let ticker = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
            RunLoop.main.add(ticker, forMode: .common)
            self.ticker = ticker
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
            ) { [weak self] _ in Task { @MainActor in self?.refresh() } }
        } else if !needsTicking, let ticker {
            ticker.invalidate()
            self.ticker = nil
            if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
            wakeObserver = nil
        }
    }

    private var lastSaved = Data()
    private func save() {
        guard let data = try? JSONEncoder().encode(timers), data != lastSaved else { return }
        lastSaved = data
        Defaults[.namedTimersData] = data
    }
}
