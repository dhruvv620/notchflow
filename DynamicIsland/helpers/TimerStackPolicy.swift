// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 dhruvv620

import Foundation

/// One named countdown ("Pasta", 9 min). Running timers keep a deadline;
/// paused ones keep what was left. Nothing here counts ticks.
struct NamedTimer: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var name: String
    var duration: TimeInterval
    /// When it reaches zero, while running.
    var deadline: Date?
    /// Time left, while paused.
    var pausedRemaining: TimeInterval?
    var createdAt: Date

    init(id: UUID = UUID(), name: String, duration: TimeInterval, start: Date) {
        self.id = id
        self.name = name
        self.duration = duration
        self.deadline = start.addingTimeInterval(duration)
        self.pausedRemaining = nil
        self.createdAt = start
    }

    var isPaused: Bool { deadline == nil }

    /// Time left; negative once it has gone off.
    func remaining(at now: Date) -> TimeInterval {
        if let deadline { return deadline.timeIntervalSince(now) }
        return pausedRemaining ?? 0
    }

    func isDone(at now: Date) -> Bool { !isPaused && remaining(at: now) <= 0 }

    mutating func pause(at now: Date) {
        guard let deadline else { return }
        pausedRemaining = max(0, deadline.timeIntervalSince(now))
        self.deadline = nil
    }

    mutating func resume(at now: Date) {
        guard deadline == nil else { return }
        deadline = now.addingTimeInterval(max(0, pausedRemaining ?? 0))
        pausedRemaining = nil
    }
}

enum TimerStackPolicy {
    static let maximumTimers = 12
    static let maximumDuration: TimeInterval = 24 * 3600

    /// Reads "pasta 9m", "laundry 45", "deploy 1h30m", "tea 4:30", "eggs 7 min",
    /// or just "10m". A bare number means minutes. Returns nil without a time.
    static func parse(_ input: String) -> (name: String, seconds: TimeInterval)? {
        let words = input.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return nil }
        // Take time words from the end: "1h 30m", "4:30", "7 min".
        var index = words.count
        var total: TimeInterval = 0
        var found = false
        while index > 0 {
            let word = words[index - 1].lowercased()
            if let unitSeconds = unitWord(word), index >= 2, let value = Double(words[index - 2].replacingOccurrences(of: ",", with: ".")) {
                total += value * unitSeconds
                index -= 2
                found = true
            } else if found, Double(word.replacingOccurrences(of: ",", with: ".")) != nil {
                // "Room 101 5m": only the last word may be a bare number.
                break
            } else if let seconds = timeWord(word) {
                total += seconds
                index -= 1
                found = true
            } else {
                break
            }
        }
        guard found, total >= 1, total <= maximumDuration else { return nil }
        let name = words[..<index].joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return (name, total.rounded())
    }

    private static func unitWord(_ word: String) -> TimeInterval? {
        switch word {
        case "s", "sec", "secs", "second", "seconds": return 1
        case "m", "min", "mins", "minute", "minutes": return 60
        case "h", "hr", "hrs", "hour", "hours": return 3600
        default: return nil
        }
    }

    /// "9m", "1h30m", "90s", "4:30", "1:02:00", or a bare number of minutes.
    private static func timeWord(_ word: String) -> TimeInterval? {
        if word.contains(":") {
            let parts = word.split(separator: ":", omittingEmptySubsequences: false).map { Int($0) }
            guard parts.count >= 2, parts.count <= 3, parts.allSatisfy({ $0 != nil && $0! >= 0 }) else { return nil }
            let values = parts.map { $0! }
            return values.count == 2 ? TimeInterval(values[0] * 60 + values[1])
                : TimeInterval(values[0] * 3600 + values[1] * 60 + values[2])
        }
        if let minutes = Double(word.replacingOccurrences(of: ",", with: ".")) { return minutes * 60 }
        var total: TimeInterval = 0
        var number = ""
        var sawUnit = false
        for character in word {
            if character.isNumber || character == "." {
                number.append(character)
            } else {
                guard let value = Double(number) else { return nil }
                switch character {
                case "h": total += value * 3600
                case "m": total += value * 60
                case "s": total += value
                default: return nil
                }
                number = ""
                sawUnit = true
            }
        }
        guard sawUnit, number.isEmpty else { return nil }
        return total
    }

    /// Soonest first: gone-off timers, then running by time left, then paused.
    static func ordered(_ timers: [NamedTimer], now: Date) -> [NamedTimer] {
        timers.sorted { lhs, rhs in
            let left = rank(lhs, now: now), right = rank(rhs, now: now)
            if left.0 != right.0 { return left.0 < right.0 }
            if left.1 != right.1 { return left.1 < right.1 }
            return lhs.createdAt < rhs.createdAt
        }
    }

    private static func rank(_ timer: NamedTimer, now: Date) -> (Int, TimeInterval) {
        if timer.isDone(at: now) { return (0, timer.remaining(at: now)) }
        if !timer.isPaused { return (1, timer.remaining(at: now)) }
        return (2, timer.remaining(at: now))
    }

    /// Which timer the closed notch shows. The soonest stays in front; every
    /// `cycle` seconds the next one shows for `peek` seconds, in turn. A timer
    /// that went off, or one in its last minute, stays in front.
    static func displayed(_ timers: [NamedTimer], now: Date, origin: Date,
                          cycle: TimeInterval = 9, peek: TimeInterval = 3) -> NamedTimer? {
        let sorted = ordered(timers, now: now)
        guard let first = sorted.first else { return nil }
        guard sorted.count > 1, !first.isDone(at: now), first.isPaused || first.remaining(at: now) > 60 else { return first }
        let elapsed = max(0, now.timeIntervalSince(origin))
        guard cycle > 0, peek > 0, peek < cycle else { return first }
        let slot = Int(elapsed / cycle)
        let into = elapsed - Double(slot) * cycle
        guard into >= cycle - peek else { return first }
        let others = Array(sorted.dropFirst())
        return others[slot % others.count]
    }

    /// Name shown for a timer with no name.
    static func displayName(_ name: String, index: Int) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        return index == 0 ? "Timer" : "Timer \(index + 1)"
    }

    /// "9:05", "1:02:09", or "+0:12" once it went off.
    static func label(_ remaining: TimeInterval) -> String {
        let overdue = remaining <= 0
        let seconds = remaining.isFinite ? Int(overdue ? (-remaining).rounded(.down) : remaining.rounded(.up)) : 0
        let base = seconds >= 3600
            ? String(format: "%d:%02d:%02d", seconds / 3600, (seconds / 60) % 60, seconds % 60)
            : String(format: "%d:%02d", seconds / 60, seconds % 60)
        return overdue ? "+" + base : base
    }

    /// A timer that went off is cleared after this long if nobody dismisses it.
    static let doneLingers: TimeInterval = 10 * 60
}
