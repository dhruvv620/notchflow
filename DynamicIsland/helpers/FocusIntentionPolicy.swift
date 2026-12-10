// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 dhruvv620

import Foundation

enum FocusOutcome: String, Codable, CaseIterable, Sendable {
    case done, partly, notDone

    var title: String {
        switch self {
        case .done: return "Done"
        case .partly: return "Partly"
        case .notDone: return "No"
        }
    }

    var symbol: String {
        switch self {
        case .done: return "checkmark.circle.fill"
        case .partly: return "circle.lefthalf.filled"
        case .notDone: return "xmark.circle.fill"
        }
    }
}

enum FocusBlockKind: String, Codable, Sendable {
    case pomodoro, flow

    var title: String { self == .pomodoro ? "Pomodoro" : "Flow" }
    var symbol: String { self == .pomodoro ? "timer" : "water.waves" }
}

/// What you meant to finish in one focus block, and whether you did.
struct FocusLogEntry: Codable, Equatable, Identifiable, Sendable {
    var id: UUID = UUID()
    var intention: String
    var kind: FocusBlockKind
    var startedAt: Date
    var endedAt: Date
    var minutes: Double
    /// Nil until answered.
    var outcome: FocusOutcome?
}

struct FocusDaySummary: Equatable, Sendable {
    var planned = 0
    var done = 0
    var partly = 0
    var notDone = 0
    var minutes: Double = 0

    var answered: Int { done + partly + notDone }
    /// Done counts fully, partly half. Nil with nothing answered.
    var hitRate: Double? { answered == 0 ? nil : (Double(done) + Double(partly) * 0.5) / Double(answered) }
}

enum FocusIntentionPolicy {
    static let maximumEntries = 400
    static let keepDays: Double = 90
    /// The closed notch asks "Done?" for this long after a block ends.
    static let closedNotchAsks: TimeInterval = 10 * 60
    /// Shorter blocks are not logged.
    static let minimumMinutes: Double = 1
    static let maximumIntentionLength = 140

    static func cleaned(_ text: String) -> String {
        let single = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return String(single.prefix(maximumIntentionLength))
    }

    /// Adds an entry, dropping old ones and keeping the list bounded.
    static func appending(_ entry: FocusLogEntry, to entries: [FocusLogEntry], now: Date) -> [FocusLogEntry] {
        let cutoff = now.addingTimeInterval(-keepDays * 86_400)
        var next = entries.filter { $0.endedAt >= cutoff }
        next.append(entry)
        if next.count > maximumEntries { next.removeFirst(next.count - maximumEntries) }
        return next
    }

    static func summary(of entries: [FocusLogEntry], on day: Date, calendar: Calendar = .current) -> FocusDaySummary {
        var summary = FocusDaySummary()
        for entry in entries where calendar.isDate(entry.endedAt, inSameDayAs: day) {
            summary.planned += 1
            summary.minutes += entry.minutes
            switch entry.outcome {
            case .done: summary.done += 1
            case .partly: summary.partly += 1
            case .notDone: summary.notDone += 1
            case nil: break
            }
        }
        return summary
    }

    /// Answered entries in the last seven days, today included.
    static func weekSummary(of entries: [FocusLogEntry], now: Date, calendar: Calendar = .current) -> FocusDaySummary {
        let start = calendar.date(byAdding: .day, value: -6, to: calendar.startOfDay(for: now)) ?? now
        var summary = FocusDaySummary()
        for entry in entries where entry.endedAt >= start && entry.endedAt <= now {
            summary.planned += 1
            summary.minutes += entry.minutes
            switch entry.outcome {
            case .done: summary.done += 1
            case .partly: summary.partly += 1
            case .notDone: summary.notDone += 1
            case nil: break
            }
        }
        return summary
    }

    /// "3 of 4 done · 1 partly", or "Nothing planned yet".
    static func dayLabel(_ summary: FocusDaySummary) -> String {
        guard summary.planned > 0 else { return "Nothing planned yet" }
        var parts = ["\(summary.done) of \(summary.planned) done"]
        if summary.partly > 0 { parts.append("\(summary.partly) partly") }
        return parts.joined(separator: " · ")
    }

    /// After a "Partly" or "No", the same intention carries into the next block.
    static func carriesOver(_ outcome: FocusOutcome) -> Bool { outcome != .done }

    static func recapVisible(endedAt: Date, now: Date) -> Bool {
        let age = now.timeIntervalSince(endedAt)
        return age >= 0 && age < closedNotchAsks
    }

    /// The text sent to the AI for a short day recap. Only today's intentions,
    /// outcomes and minutes are included.
    static func recapPrompt(entries: [FocusLogEntry], on day: Date, calendar: Calendar = .current) -> String {
        let today = entries.filter { calendar.isDate($0.endedAt, inSameDayAs: day) }.sorted { $0.startedAt < $1.startedAt }
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = calendar.timeZone
        let lines = today.map { entry in
            "- \(formatter.string(from: entry.startedAt)), \(Int(entry.minutes.rounded())) min \(entry.kind.title): \"\(entry.intention)\" -> \(entry.outcome?.title ?? "not answered")"
        }
        return "My focus blocks today:\n" + lines.joined(separator: "\n")
    }

    static let recapSystemPrompt = """
    You write a short, warm end-of-day recap of someone's focus blocks. In at most three sentences: \
    what they finished, what is still open and worth carrying into tomorrow, and one honest pattern \
    you notice (for example blocks that ran long or tasks that were too big). Plain text, no lists, \
    no headings, no emoji.
    """
}
