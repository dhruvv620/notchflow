// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 dhruvv620

import Foundation

@main
struct AlarmRegression {
    static func main() throws {
        func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
            if !condition() { throw NSError(domain: "AlarmRegression", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        func date(_ day: Int, _ hour: Int, _ minute: Int, _ second: Int = 0) -> Date {
            // December 2026: the 7th is a Monday.
            calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute, second: second))!
        }

        // MARK: 12/24 hour
        try require(AlarmPolicy.hour24(hour12: 12, pm: false) == 0, "12 AM is midnight")
        try require(AlarmPolicy.hour24(hour12: 12, pm: true) == 12, "12 PM is noon")
        try require(AlarmPolicy.hour24(hour12: 7, pm: true) == 19, "7 PM")
        try require(AlarmPolicy.hour12(0) == (12, false) && AlarmPolicy.hour12(13) == (1, true), "back to 12 hour")
        try require(AlarmPolicy.timeLabel(hour: 7, minute: 5) == "7:05 AM", "time label")
        try require(AlarmPolicy.timeLabel(hour: 0, minute: 0) == "12:00 AM", "midnight label")

        // MARK: Next fire
        let once = Alarm(hour: 7, minute: 0, label: "Wake up")
        try require(AlarmPolicy.nextFire(once, after: date(7, 6, 0), calendar: calendar) == date(7, 7, 0), "once: later today")
        try require(AlarmPolicy.nextFire(once, after: date(7, 7, 50), calendar: calendar) == date(8, 7, 0), "once: tomorrow when today's passed")
        try require(AlarmPolicy.nextFire(once, after: date(7, 7, 0), calendar: calendar) == date(8, 7, 0), "strictly after")
        var off = once
        off.enabled = false
        try require(AlarmPolicy.nextFire(off, after: date(7, 6, 0), calendar: calendar) == nil, "off never rings")

        let mwf = Alarm(hour: 7, minute: 30, days: [2, 4, 6]) // Mon, Wed, Fri
        try require(AlarmPolicy.nextFire(mwf, after: date(7, 8, 0), calendar: calendar) == date(9, 7, 30), "Mon after: Wed")
        try require(AlarmPolicy.nextFire(mwf, after: date(11, 8, 0), calendar: calendar) == date(14, 7, 30), "Fri after: next Mon")
        let weekend = Alarm(hour: 9, minute: 0, days: [1, 7])
        try require(AlarmPolicy.nextFire(weekend, after: date(7, 10, 0), calendar: calendar) == date(12, 9, 0), "weekend: Saturday")

        let soonest = AlarmPolicy.next([mwf, weekend, once], after: date(7, 6, 0), calendar: calendar)
        try require(soonest?.alarm.id == once.id && soonest?.at == date(7, 7, 0), "soonest alarm")
        try require(AlarmPolicy.next([off], after: date(7, 6, 0), calendar: calendar) == nil, "no enabled alarms")

        // MARK: Due: ring or missed
        let rang = AlarmPolicy.due([once], from: date(7, 6, 59, 59), to: date(7, 7, 0, 1), calendar: calendar)
        try require(rang == .ring(once, firedAt: date(7, 7, 0)), "on time rings")
        let late = AlarmPolicy.due([once], from: date(7, 6, 59, 59), to: date(7, 7, 1, 30), calendar: calendar)
        try require(late == .ring(once, firedAt: date(7, 7, 0)), "90 s late still rings")
        let asleep = AlarmPolicy.due([once], from: date(7, 1, 0), to: date(7, 8, 15), calendar: calendar)
        try require(asleep == .missed(once, firedAt: date(7, 7, 0)), "slept through it: missed")
        try require(AlarmPolicy.due([once], from: date(7, 7, 1), to: date(7, 8, 0), calendar: calendar) == nil, "nothing due")
        // A week away: only the last repeat counts.
        let week = AlarmPolicy.due([mwf], from: date(1, 0, 0), to: date(11, 12, 0), calendar: calendar)
        try require(week == .missed(mwf, firedAt: date(11, 7, 30)), "latest repeat in a long gap")
        // Two due at once: the later one wins.
        let early = Alarm(hour: 6, minute: 59, label: "Early")
        let both = AlarmPolicy.due([once, early], from: date(7, 6, 58), to: date(7, 7, 0, 30), calendar: calendar)
        try require(both == .ring(once, firedAt: date(7, 7, 0)), "later of two")

        // MARK: After firing
        let fired = AlarmPolicy.firedIDs([once, mwf, early], from: date(7, 6, 58), to: date(7, 7, 31), calendar: calendar)
        try require(fired == Set([once.id, mwf.id, early.id]), "fired ids")
        let after = AlarmPolicy.afterFiring([once, mwf], firedIDs: fired)
        try require(after[0].enabled == false && after[1].enabled == true, "one-time turns off, repeating stays on")

        // MARK: Labels
        try require(AlarmPolicy.repeatLabel([]) == "Once", "once")
        try require(AlarmPolicy.repeatLabel(Set(1...7)) == "Every day", "every day")
        try require(AlarmPolicy.repeatLabel([2, 3, 4, 5, 6]) == "Weekdays", "weekdays")
        try require(AlarmPolicy.repeatLabel([1, 7]) == "Weekends", "weekends")
        try require(AlarmPolicy.repeatLabel([6, 2, 4]) == "Mon, Wed, Fri", "short names in week order")
        try require(AlarmPolicy.repeatLabel([1, 2]) == "Mon, Sun", "Sunday last")
        try require(AlarmPolicy.ringsInLabel(30) == "under a minute", "under a minute")
        try require(AlarmPolicy.ringsInLabel(24 * 60) == "24 min", "minutes")
        try require(AlarmPolicy.ringsInLabel(9 * 3600 + 12 * 60) == "9 h 12 min", "hours and minutes")
        try require(AlarmPolicy.ringsInLabel(3 * 3600) == "3 h", "whole hours")
        try require(AlarmPolicy.ringsInLabel(51 * 3600) == "2 d 3 h", "days")
        try require(AlarmPolicy.displayLabel("  ") == "Alarm" && AlarmPolicy.displayLabel(" Gym ") == "Gym", "display label")

        // MARK: Volume, sorting, bounds
        try require(AlarmPolicy.volume(.gentleRise, elapsed: 0) < 0.2, "gentle rise starts quiet")
        try require(AlarmPolicy.volume(.gentleRise, elapsed: 60) == 1, "and reaches full")
        try require(AlarmPolicy.volume(.chime, elapsed: 0) == 1, "others are full at once")
        let sorted = AlarmPolicy.sorted([weekend, off, mwf])
        try require(sorted.map(\.id) == [mwf.id, weekend.id, off.id], "enabled by time, then off")
        let odd = Alarm(hour: 30, minute: -4, days: [0, 2, 9], snoozeMinutes: 7)
        try require(odd.hour == 23 && odd.minute == 0 && odd.days == [2] && odd.snoozeMinutes == 9, "bounds")
        let data = try JSONEncoder().encode([mwf])
        let decoded = try JSONDecoder().decode([Alarm].self, from: data)
        try require(decoded == [mwf], "round trip")

        print("Alarm checks passed")
    }
}
