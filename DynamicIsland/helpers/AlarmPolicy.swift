// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 dhruvv620

import Foundation

/// The sound an alarm plays. "Gentle rise" starts quiet and grows louder.
enum AlarmSound: String, Codable, CaseIterable, Identifiable, Sendable {
    case gentleRise, classic, chime, radar

    var id: String { rawValue }

    var title: String {
        switch self {
        case .gentleRise: return "Gentle rise"
        case .classic: return "Classic"
        case .chime: return "Chime"
        case .radar: return "Radar"
        }
    }

    /// A sound in /System/Library/Sounds, or nil for the bundled timer sound.
    var systemSoundName: String? {
        switch self {
        case .gentleRise: return "Glass"
        case .classic: return nil
        case .chime: return "Ping"
        case .radar: return "Submarine"
        }
    }

    var ramps: Bool { self == .gentleRise }
}

/// One alarm. `days` holds Calendar weekdays (1 Sunday … 7 Saturday); an
/// empty set rings once and then turns itself off.
struct Alarm: Codable, Identifiable, Equatable, Sendable {
    var id: UUID
    var hour: Int
    var minute: Int
    var label: String
    var days: Set<Int>
    var enabled: Bool
    var sound: AlarmSound
    var snoozeMinutes: Int

    init(id: UUID = UUID(), hour: Int, minute: Int, label: String = "", days: Set<Int> = [],
         enabled: Bool = true, sound: AlarmSound = .gentleRise, snoozeMinutes: Int = 9) {
        self.id = id
        self.hour = min(23, max(0, hour))
        self.minute = min(59, max(0, minute))
        self.label = label
        self.days = days.filter { (1...7).contains($0) }
        self.enabled = enabled
        self.sound = sound
        self.snoozeMinutes = AlarmPolicy.snoozeChoices.contains(snoozeMinutes) ? snoozeMinutes : 9
    }

    var repeats: Bool { !days.isEmpty }
    var title: String { AlarmPolicy.displayLabel(label) }
}

/// An alarm whose time came and went without ringing (the Mac was asleep or
/// NotchFlow was closed), or that rang until it gave up.
struct MissedAlarm: Codable, Equatable, Sendable {
    let alarm: Alarm
    let at: Date
    /// When NotchFlow noticed; the closed notch shows it for a while after.
    var notedAt = Date()
}

/// Pure alarm rules: when each alarm rings next, which are due, and labels.
enum AlarmPolicy {
    /// An alarm found this late (after sleep) is reported missed instead of ringing.
    static let ringGrace: TimeInterval = 120
    /// A ringing alarm nobody answers stops after this long and counts as missed.
    static let ringsFor: TimeInterval = 600
    /// The closed notch shows the next alarm this long before it rings.
    static let comingUpWindow: TimeInterval = 3600
    /// A missed alarm stays in the closed notch this long.
    static let missedLingers: TimeInterval = 1800
    static let maximumAlarms = 40
    static let snoozeChoices = [1, 5, 9, 10, 15, 20, 30]
    /// Weekdays in the order the day circles show them: Monday first.
    static let weekOrder = [2, 3, 4, 5, 6, 7, 1]

    // MARK: Times

    static func hour24(hour12: Int, pm: Bool) -> Int {
        let base = hour12 % 12
        return pm ? base + 12 : base
    }

    static func hour12(_ hour24: Int) -> (hour: Int, pm: Bool) {
        let hour = hour24 % 12
        return (hour == 0 ? 12 : hour, hour24 >= 12)
    }

    /// "7:00 AM".
    static func timeLabel(hour: Int, minute: Int) -> String {
        let parts = hour12(hour)
        return String(format: "%d:%02d %@", parts.hour, minute, parts.pm ? "PM" : "AM")
    }

    /// When the alarm rings next, strictly after `date`.
    static func nextFire(_ alarm: Alarm, after date: Date, calendar: Calendar = .current) -> Date? {
        guard alarm.enabled else { return nil }
        let startOfDay = calendar.startOfDay(for: date)
        for offset in 0...8 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: startOfDay),
                  let candidate = calendar.date(bySettingHour: alarm.hour, minute: alarm.minute, second: 0, of: day),
                  candidate > date else { continue }
            if alarm.days.isEmpty || alarm.days.contains(calendar.component(.weekday, from: candidate)) {
                return candidate
            }
        }
        return nil
    }

    /// The alarm that rings soonest after `date`.
    static func next(_ alarms: [Alarm], after date: Date, calendar: Calendar = .current) -> (alarm: Alarm, at: Date)? {
        alarms.compactMap { alarm in nextFire(alarm, after: date, calendar: calendar).map { (alarm, $0) } }
            .min { $0.1 < $1.1 }
    }

    enum Outcome: Equatable {
        case ring(Alarm, firedAt: Date)
        case missed(Alarm, firedAt: Date)
    }

    /// What to do about alarms whose time fell in (`from`, `to`]. Only the most
    /// recent counts: it rings if found within the grace period, otherwise it
    /// was missed (the Mac slept through it).
    static func due(_ alarms: [Alarm], from: Date, to: Date, calendar: Calendar = .current) -> Outcome? {
        guard to > from else { return nil }
        var latest: (alarm: Alarm, at: Date)?
        for alarm in alarms {
            // The last fire time in the window: walk forward from `from`.
            var cursor = from
            var last: Date?
            while let fire = nextFire(alarm, after: cursor, calendar: calendar), fire <= to {
                last = fire
                cursor = fire
                if alarm.days.isEmpty { break }
            }
            if let last, latest == nil || last > latest!.at { latest = (alarm, last) }
        }
        guard let latest else { return nil }
        return to.timeIntervalSince(latest.at) <= ringGrace ? .ring(latest.alarm, firedAt: latest.at) : .missed(latest.alarm, firedAt: latest.at)
    }

    /// After an alarm fires, a one-time alarm turns off; repeating ones stay on.
    static func afterFiring(_ alarms: [Alarm], firedIDs: Set<UUID>) -> [Alarm] {
        alarms.map { alarm in
            guard firedIDs.contains(alarm.id), !alarm.repeats else { return alarm }
            var copy = alarm
            copy.enabled = false
            return copy
        }
    }

    /// The alarms with any one-time alarm whose time passed in (`from`, `to`] turned off.
    static func firedIDs(_ alarms: [Alarm], from: Date, to: Date, calendar: Calendar = .current) -> Set<UUID> {
        Set(alarms.filter { alarm in
            guard let fire = nextFire(alarm, after: from, calendar: calendar) else { return false }
            return fire <= to
        }.map(\.id))
    }

    /// Enabled first, by time of day; then the ones turned off.
    static func sorted(_ alarms: [Alarm]) -> [Alarm] {
        alarms.sorted { lhs, rhs in
            if lhs.enabled != rhs.enabled { return lhs.enabled }
            return (lhs.hour, lhs.minute, lhs.label) < (rhs.hour, rhs.minute, rhs.label)
        }
    }

    // MARK: Labels

    static func displayLabel(_ label: String) -> String {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Alarm" : trimmed
    }

    static func cleaned(_ label: String) -> String {
        String(label.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
    }

    /// "Once", "Every day", "Weekdays", "Weekends" or "Mon, Wed, Fri".
    static func repeatLabel(_ days: Set<Int>) -> String {
        let valid = days.filter { (1...7).contains($0) }
        switch valid {
        case []: return "Once"
        case Set(1...7): return "Every day"
        case [2, 3, 4, 5, 6]: return "Weekdays"
        case [1, 7]: return "Weekends"
        default:
            let names = [1: "Sun", 2: "Mon", 3: "Tue", 4: "Wed", 5: "Thu", 6: "Fri", 7: "Sat"]
            return weekOrder.filter(valid.contains).compactMap { names[$0] }.joined(separator: ", ")
        }
    }

    /// "9 h 12 min", "24 min", "under a minute", "2 d 3 h".
    static func ringsInLabel(_ interval: TimeInterval) -> String {
        let minutes = Int((max(0, interval) / 60).rounded(.up))
        if interval < 60 { return "under a minute" }
        if minutes < 60 { return "\(minutes) min" }
        let hours = minutes / 60
        if hours < 24 {
            let rest = minutes % 60
            return rest == 0 ? "\(hours) h" : "\(hours) h \(rest) min"
        }
        let days = hours / 24
        let restHours = hours % 24
        return restHours == 0 ? "\(days) d" : "\(days) d \(restHours) h"
    }

    /// The volume of a ringing alarm `elapsed` seconds in. Gentle rise climbs
    /// from quiet to full over half a minute.
    static func volume(_ sound: AlarmSound, elapsed: TimeInterval) -> Float {
        guard sound.ramps else { return 1 }
        return Float(min(1, max(0.15, 0.15 + elapsed / 30 * 0.85)))
    }
}
