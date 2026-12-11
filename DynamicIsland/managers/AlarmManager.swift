// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 dhruvv620

import AppKit
import AVFoundation
import Defaults
import Foundation

extension Defaults.Keys {
    /// The Timer tab's alarms.
    static let alarmsData = Key<Data>("alarmsData", default: Data())
    /// When the alarms were last checked, so an alarm slept through shows as missed.
    static let alarmsLastChecked = Key<Double>("alarmsLastChecked", default: 0)
    /// A snoozed alarm and when it rings again, so a relaunch keeps it.
    static let alarmSnoozeData = Key<Data>("alarmSnoozeData", default: Data())
}

/// A snoozed alarm and when it rings again.
struct AlarmSnooze: Codable, Equatable {
    let alarm: Alarm
    let until: Date
}

/// Alarms in the Timer tab. One timer is set for the next thing that can
/// happen (an alarm, a snooze ending, the coming-up hour starting), and the
/// alarms are checked again on wake and when the clock or day changes. A Mac
/// that is asleep can't ring: the alarm shows as missed when it wakes.
@MainActor
final class AlarmManager: ObservableObject {
    static let shared = AlarmManager()

    @Published private(set) var alarms: [Alarm] = []
    /// The alarm ringing now.
    @Published private(set) var ringing: Alarm?
    @Published private(set) var ringingSince: Date?
    @Published private(set) var snooze: AlarmSnooze?
    @Published private(set) var missed: MissedAlarm?
    /// The next alarm, when it rings within the hour (for the closed notch).
    @Published private(set) var comingUp: (alarm: Alarm, at: Date)?

    private var wakeTimer: Timer?
    private var ringTicker: Timer?
    private var player: AVAudioPlayer?
    private var observers: [NSObjectProtocol] = []
    private var started = false
    private let suppressionToken = UUID()

    private init() {
        alarms = (try? JSONDecoder().decode([Alarm].self, from: Defaults[.alarmsData])) ?? []
        snooze = try? JSONDecoder().decode(AlarmSnooze.self, from: Defaults[.alarmSnoozeData])
    }

    /// Called at launch: checks what happened while NotchFlow was closed and
    /// sets the first timer.
    func start() {
        guard !started else { return }
        started = true
        if Defaults[.alarmsLastChecked] == 0 { Defaults[.alarmsLastChecked] = Date().timeIntervalSince1970 }
        let workspace = NSWorkspace.shared.notificationCenter
        observers.append(workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.evaluate() }
        })
        for name in [Notification.Name.NSSystemClockDidChange, .NSCalendarDayChanged, .NSSystemTimeZoneDidChange] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.evaluate() }
            })
        }
        evaluate()
    }

    // MARK: Reading

    var sorted: [Alarm] { AlarmPolicy.sorted(alarms) }
    var next: (alarm: Alarm, at: Date)? { AlarmPolicy.next(alarms, after: Date()) }
    var isRinging: Bool { ringing != nil }

    // MARK: Editing

    func add(_ alarm: Alarm) {
        var list = alarms
        if list.count >= AlarmPolicy.maximumAlarms, let oldestOff = list.firstIndex(where: { !$0.enabled }) {
            list.remove(at: oldestOff)
        }
        guard list.count < AlarmPolicy.maximumAlarms else { return }
        var new = alarm
        new.label = AlarmPolicy.cleaned(alarm.label)
        list.append(new)
        alarms = list
        changed()
    }

    func update(_ alarm: Alarm) {
        guard let index = alarms.firstIndex(where: { $0.id == alarm.id }) else { return add(alarm) }
        var copy = alarm
        copy.label = AlarmPolicy.cleaned(alarm.label)
        copy.enabled = true
        alarms[index] = copy
        if snooze?.alarm.id == alarm.id { setSnooze(nil) }
        changed()
    }

    func setEnabled(_ id: UUID, _ enabled: Bool) {
        guard let index = alarms.firstIndex(where: { $0.id == id }) else { return }
        alarms[index].enabled = enabled
        if !enabled, snooze?.alarm.id == id { setSnooze(nil) }
        changed()
    }

    func delete(_ id: UUID) {
        alarms.removeAll { $0.id == id }
        if snooze?.alarm.id == id { setSnooze(nil) }
        if ringing?.id == id { stop() }
        changed()
    }

    private func changed() {
        save()
        schedule()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(alarms) { Defaults[.alarmsData] = data }
    }

    private func setSnooze(_ value: AlarmSnooze?) {
        snooze = value
        Defaults[.alarmSnoozeData] = value.flatMap { try? JSONEncoder().encode($0) } ?? Data()
    }

    // MARK: Ringing

    func snoozeRinging() {
        guard let alarm = ringing else { return }
        silence()
        setSnooze(AlarmSnooze(alarm: alarm, until: Date().addingTimeInterval(Double(alarm.snoozeMinutes) * 60)))
        schedule()
    }

    /// Stops the alarm. With `startFlow`, a Flow block starts right away.
    func stop(startFlow: Bool = false) {
        guard ringing != nil else { return }
        silence()
        schedule()
        if startFlow { FlowModeManager.shared.start() }
    }

    func cancelSnooze() {
        setSnooze(nil)
        schedule()
    }

    func dismissMissed() {
        missed = nil
        schedule()
    }

    private func silence() {
        player?.stop()
        player = nil
        ringTicker?.invalidate()
        ringTicker = nil
        ringing = nil
        ringingSince = nil
        AppDelegate.shared?.vm.setAutoCloseSuppression(false, token: suppressionToken)
    }

    private func ring(_ alarm: Alarm) {
        if ringing != nil { silence() }
        missed = nil
        ringing = alarm
        ringingSince = Date()
        playSound(alarm.sound)
        ringTicker?.invalidate()
        let ticker = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.ringTick() }
        }
        RunLoop.main.add(ticker, forMode: .common)
        ringTicker = ticker
        // Open the notch on the alarm and keep it open until it's answered.
        UserDefaults.standard.set("Alarm", forKey: "notchflowTimerSection")
        DynamicIslandViewCoordinator.shared.currentView = .timer
        if let vm = AppDelegate.shared?.vm {
            vm.open()
            vm.setAutoCloseSuppression(true, token: suppressionToken)
        }
    }

    private func ringTick() {
        guard let alarm = ringing, let since = ringingSince else { return }
        let elapsed = Date().timeIntervalSince(since)
        player?.volume = AlarmPolicy.volume(alarm.sound, elapsed: elapsed)
        if elapsed >= AlarmPolicy.ringsFor {
            // Nobody answered: stop and leave a "missed" note.
            silence()
            missed = MissedAlarm(alarm: alarm, at: since)
            schedule()
        }
    }

    private func playSound(_ sound: AlarmSound) {
        let url: URL?
        if let name = sound.systemSoundName {
            url = ["aiff", "caf", "wav"].lazy
                .map { URL(fileURLWithPath: "/System/Library/Sounds/\(name).\($0)") }
                .first { FileManager.default.fileExists(atPath: $0.path) }
        } else {
            url = Bundle.main.url(forResource: "timer", withExtension: "mp3")
        }
        guard let url, let player = try? AVAudioPlayer(contentsOf: url) else {
            NSSound.beep()
            return
        }
        player.numberOfLoops = -1
        player.volume = AlarmPolicy.volume(sound, elapsed: 0)
        player.prepareToPlay()
        player.play()
        self.player = player
    }

    /// Plays a sound for a moment, so you can hear it before choosing it.
    func preview(_ sound: AlarmSound) {
        guard ringing == nil else { return }
        playSound(sound)
        player?.numberOfLoops = 0
        player?.volume = 0.6
    }

    // MARK: Clock

    /// Rings, records a miss, or ends a snooze, then sets the next timer.
    func evaluate() {
        let now = Date()
        let last = Date(timeIntervalSince1970: Defaults[.alarmsLastChecked])
        let from = min(last, now)
        if let outcome = AlarmPolicy.due(alarms, from: from, to: now) {
            let fired = AlarmPolicy.firedIDs(alarms, from: from, to: now)
            alarms = AlarmPolicy.afterFiring(alarms, firedIDs: fired)
            save()
            switch outcome {
            case .ring(let alarm, _):
                if snooze?.alarm.id == alarm.id { setSnooze(nil) }
                ring(alarm)
            case .missed(let alarm, let at):
                if ringing == nil { missed = MissedAlarm(alarm: alarm, at: at) }
            }
        }
        if let current = snooze, current.until <= now {
            setSnooze(nil)
            if now.timeIntervalSince(current.until) <= AlarmPolicy.ringGrace {
                ring(current.alarm)
            } else if ringing == nil {
                missed = MissedAlarm(alarm: current.alarm, at: current.until)
            }
        }
        if let missed, now.timeIntervalSince(missed.notedAt) > AlarmPolicy.missedLingers {
            self.missed = nil
        }
        Defaults[.alarmsLastChecked] = now.timeIntervalSince1970
        schedule()
    }

    /// Sets one timer for the next moment something changes.
    private func schedule() {
        wakeTimer?.invalidate()
        wakeTimer = nil
        let now = Date()
        let upcoming = next
        if let upcoming, upcoming.at.timeIntervalSince(now) <= AlarmPolicy.comingUpWindow, ringing == nil {
            if comingUp?.alarm != upcoming.alarm || comingUp?.at != upcoming.at { comingUp = upcoming }
        } else if comingUp != nil {
            comingUp = nil
        }
        var moments: [Date] = []
        if let upcoming {
            moments.append(upcoming.at)
            let windowStart = upcoming.at.addingTimeInterval(-AlarmPolicy.comingUpWindow)
            if windowStart > now { moments.append(windowStart) }
        }
        if let snooze { moments.append(snooze.until) }
        if let missed { moments.append(missed.notedAt.addingTimeInterval(AlarmPolicy.missedLingers + 1)) }
        guard let soonest = moments.filter({ $0 > now }).min() else { return }
        let timer = Timer(fire: soonest, interval: 0, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.evaluate() }
        }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        wakeTimer = timer
    }
}
