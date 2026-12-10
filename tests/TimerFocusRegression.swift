// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 dhruvv620

import Foundation

@main
struct TimerFocusRegression {
    static func main() throws {
        func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
            if !condition() { throw NSError(domain: "TimerFocusRegression", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
        }
        let origin = Date(timeIntervalSince1970: 2_000_000)

        // MARK: Named timers: parsing
        func parsed(_ text: String) -> String {
            guard let result = TimerStackPolicy.parse(text) else { return "nil" }
            return "\(result.name)|\(Int(result.seconds))"
        }
        try require(parsed("pasta 9m") == "pasta|540", "pasta 9m")
        try require(parsed("laundry 45") == "laundry|2700", "bare number is minutes")
        try require(parsed("deploy check 1h30m") == "deploy check|5400", "1h30m")
        try require(parsed("tea 4:30") == "tea|270", "m:ss")
        try require(parsed("eggs 7 min") == "eggs|420", "number then unit")
        try require(parsed("bread 1 h 15 min") == "bread|4500", "two unit pairs")
        try require(parsed("10m") == "|600", "time only")
        try require(parsed("90s") == "|90", "seconds")
        try require(parsed("Room 101 5m") == "Room 101|300", "only the last bare number is a time")
        try require(parsed("pasta") == "nil" && parsed("") == "nil" && parsed("0m") == "nil", "no time")
        try require(parsed("forever 48h") == "nil", "over a day is refused")

        // MARK: Named timers: state and order
        var pasta = NamedTimer(name: "Pasta", duration: 540, start: origin)
        try require(pasta.remaining(at: origin.addingTimeInterval(40)) == 500, "running remaining")
        pasta.pause(at: origin.addingTimeInterval(40))
        try require(pasta.isPaused && pasta.remaining(at: origin.addingTimeInterval(4000)) == 500, "paused keeps time")
        pasta.resume(at: origin.addingTimeInterval(100))
        try require(pasta.remaining(at: origin.addingTimeInterval(150)) == 450, "resume keeps remainder")
        try require(pasta.isDone(at: origin.addingTimeInterval(600)), "done after deadline")

        let laundry = NamedTimer(name: "Laundry", duration: 2700, start: origin)
        let tea = NamedTimer(name: "Tea", duration: 240, start: origin)
        var paused = NamedTimer(name: "Paused", duration: 60, start: origin)
        paused.pause(at: origin)
        let now = origin.addingTimeInterval(10)
        let order = TimerStackPolicy.ordered([laundry, paused, tea], now: now).map(\.name)
        try require(order == ["Tea", "Laundry", "Paused"], "soonest first, paused last: \(order)")
        let gone = NamedTimer(name: "Gone", duration: 5, start: origin)
        try require(TimerStackPolicy.ordered([laundry, gone, tea], now: now).first?.name == "Gone", "a timer that went off comes first")

        // Soonest in front, others peek in turn.
        let list = [laundry, tea, NamedTimer(name: "Bread", duration: 3600, start: origin)]
        try require(TimerStackPolicy.displayed(list, now: origin.addingTimeInterval(1), origin: origin)?.name == "Tea", "soonest in front")
        try require(TimerStackPolicy.displayed(list, now: origin.addingTimeInterval(7), origin: origin)?.name == "Laundry", "first peek")
        try require(TimerStackPolicy.displayed(list, now: origin.addingTimeInterval(16), origin: origin)?.name == "Bread", "second peek")
        try require(TimerStackPolicy.displayed(list, now: origin.addingTimeInterval(19), origin: origin)?.name == "Tea", "back to soonest")
        try require(TimerStackPolicy.displayed(list, now: origin.addingTimeInterval(187), origin: origin)?.name == "Tea", "last minute stays in front")
        try require(TimerStackPolicy.displayed([], now: now, origin: origin) == nil, "nothing to show")

        try require(TimerStackPolicy.label(65) == "1:05" && TimerStackPolicy.label(3729) == "1:02:09", "labels")
        try require(TimerStackPolicy.label(0.4) == "0:01", "rounds up while counting down")
        try require(TimerStackPolicy.label(-12.7) == "+0:12", "overdue label")
        try require(TimerStackPolicy.displayName("  ", index: 0) == "Timer" && TimerStackPolicy.displayName("", index: 2) == "Timer 3", "unnamed")

        // MARK: Flow mode
        let settings = FlowSettings(aimMinutes: 25, maximumMinutes: 90, breakRatio: 5)
        func samples(from start: Date, count: Int, step: TimeInterval = 5, idle: TimeInterval = 2,
                     offTrack: Bool = false, apps: [String] = ["code"]) -> [FlowSample] {
            (0..<count).map { index in
                FlowSample(at: start.addingTimeInterval(Double(index) * step), idle: idle, offTrack: offTrack, app: apps[index % apps.count])
            }
        }
        let focused = samples(from: origin, count: 60)
        let end = origin.addingTimeInterval(295)
        try require(FlowModePolicy.score(Array(focused.prefix(5)), now: origin.addingTimeInterval(20)) == nil, "no score before a minute")
        try require(FlowModePolicy.score(focused, now: end) == 1, "steady work scores 1")
        try require(FlowModePolicy.state(workSeconds: 10 * 60, samples: focused, settings: settings, now: end) == .warmingUp, "warming up before aim")
        try require(FlowModePolicy.state(workSeconds: 30 * 60, samples: focused, settings: settings, now: end) == .deep, "deep after aim")

        let idleish = samples(from: origin, count: 60, idle: 90)
        try require(FlowModePolicy.state(workSeconds: 30 * 60, samples: idleish, settings: settings, now: end) == .fading, "idle stretches fade")
        let distracted = samples(from: origin, count: 60, offTrack: true)
        try require(FlowModePolicy.state(workSeconds: 30 * 60, samples: distracted, settings: settings, now: end) == .fading, "distractions fade")
        let hopping = samples(from: origin, count: 60, apps: ["a", "b"])
        let hopScore = FlowModePolicy.score(hopping, now: end) ?? 1
        try require(hopScore < 0.75, "switching apps every sample lowers the score: \(hopScore)")
        let twoApps = samples(from: origin, count: 60, apps: Array(repeating: "editor", count: 20) + Array(repeating: "terminal", count: 20))
        try require((FlowModePolicy.score(twoApps, now: end) ?? 0) == 1, "an occasional switch is fine")

        var away = focused
        away.append(FlowSample(at: end, idle: 400, offTrack: false, app: "code"))
        try require(FlowModePolicy.state(workSeconds: 30 * 60, samples: away, settings: settings, now: end) == .away, "away")
        try require(FlowModePolicy.workIncrement(from: origin, to: FlowSample(at: origin.addingTimeInterval(5), idle: 400, offTrack: false, app: "")) == 0, "away is not work")
        try require(FlowModePolicy.workIncrement(from: origin, to: FlowSample(at: origin.addingTimeInterval(5), idle: 1, offTrack: false, app: "")) == 5, "work counts")
        try require(FlowModePolicy.workIncrement(from: origin, to: FlowSample(at: origin.addingTimeInterval(3600), idle: 1, offTrack: false, app: "")) == 15, "sleep gap is capped")
        try require(FlowModePolicy.workIncrement(from: nil, to: focused[0]) == 0, "first sample adds nothing")

        try require(!FlowModePolicy.shouldSuggestBreak(state: .fading, workSeconds: 10 * 60, settings: settings, snoozedUntil: nil, now: end), "never before aim")
        try require(FlowModePolicy.shouldSuggestBreak(state: .fading, workSeconds: 30 * 60, settings: settings, snoozedUntil: nil, now: end), "fading after aim")
        try require(!FlowModePolicy.shouldSuggestBreak(state: .deep, workSeconds: 60 * 60, settings: settings, snoozedUntil: nil, now: end), "deep flow runs on")
        try require(FlowModePolicy.shouldSuggestBreak(state: .deep, workSeconds: 90 * 60, settings: settings, snoozedUntil: nil, now: end), "maximum always suggests")
        try require(!FlowModePolicy.shouldSuggestBreak(state: .fading, workSeconds: 95 * 60, settings: settings, snoozedUntil: end.addingTimeInterval(60), now: end), "snoozed")

        try require(FlowModePolicy.earnedBreak(workSeconds: 50 * 60, settings: settings) == 10 * 60, "50 min earns 10")
        try require(FlowModePolicy.earnedBreak(workSeconds: 5 * 60, settings: settings) == 3 * 60, "minimum break")
        try require(FlowModePolicy.earnedBreak(workSeconds: 400 * 60, settings: settings) == 30 * 60, "maximum break")
        let odd = FlowSettings(aimMinutes: .nan, maximumMinutes: 1, breakRatio: 100)
        try require(odd.aimMinutes == 25 && odd.maximumMinutes == 30 && odd.breakRatio == 10, "settings are bounded")
        try require(FlowModePolicy.durationLabel(65 * 60) == "1 h 05 min" && FlowModePolicy.durationLabel(32 * 60) == "32 min", "duration label")

        // MARK: Intentions
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let day = Date(timeIntervalSince1970: 1_800_000_000) // a fixed day
        func entry(_ text: String, _ outcome: FocusOutcome?, hoursAgo: Double = 1, minutes: Double = 25) -> FocusLogEntry {
            FocusLogEntry(intention: text, kind: .pomodoro, startedAt: day.addingTimeInterval(-hoursAgo * 3600 - minutes * 60),
                          endedAt: day.addingTimeInterval(-hoursAgo * 3600), minutes: minutes, outcome: outcome)
        }
        let log = [entry("Pricing", .done), entry("Emails", .partly), entry("Deck", .notDone), entry("Bugs", nil),
                   entry("Old", .done, hoursAgo: 72)]
        let today = FocusIntentionPolicy.summary(of: log, on: day, calendar: calendar)
        try require(today.planned == 4 && today.done == 1 && today.partly == 1 && today.notDone == 1, "today summary")
        try require(today.hitRate == 0.5, "done counts fully, partly half: \(String(describing: today.hitRate))")
        try require(FocusIntentionPolicy.dayLabel(today) == "1 of 4 done · 1 partly", "day label")
        try require(FocusIntentionPolicy.dayLabel(FocusDaySummary()) == "Nothing planned yet", "empty label")
        try require(FocusIntentionPolicy.weekSummary(of: log, now: day, calendar: calendar).planned == 5, "week includes three days ago")
        try require(FocusIntentionPolicy.carriesOver(.partly) && FocusIntentionPolicy.carriesOver(.notDone) && !FocusIntentionPolicy.carriesOver(.done), "carry over")
        try require(FocusIntentionPolicy.recapVisible(endedAt: day, now: day.addingTimeInterval(60)), "asks right after")
        try require(!FocusIntentionPolicy.recapVisible(endedAt: day, now: day.addingTimeInterval(3600)), "stops asking later")
        try require(FocusIntentionPolicy.cleaned("  Finish\nthe deck  ") == "Finish the deck", "cleaned")
        try require(FocusIntentionPolicy.cleaned(String(repeating: "x", count: 500)).count == FocusIntentionPolicy.maximumIntentionLength, "length bounded")

        var big: [FocusLogEntry] = []
        for index in 0..<(FocusIntentionPolicy.maximumEntries + 20) {
            big = FocusIntentionPolicy.appending(entry("Task \(index)", .done, hoursAgo: 0), to: big, now: day)
        }
        try require(big.count == FocusIntentionPolicy.maximumEntries && big.last?.intention == "Task \(FocusIntentionPolicy.maximumEntries + 19)", "log bounded")
        let pruned = FocusIntentionPolicy.appending(entry("New", nil, hoursAgo: 0), to: [entry("Ancient", .done, hoursAgo: 24 * 120)], now: day)
        try require(pruned.map(\.intention) == ["New"], "old entries pruned")

        let prompt = FocusIntentionPolicy.recapPrompt(entries: log, on: day, calendar: calendar)
        try require(prompt.contains("\"Pricing\" -> Done") && prompt.contains("\"Bugs\" -> not answered") && !prompt.contains("Old"), "recap prompt has only today")

        print("Named timers, Flow mode and intention checks passed")
    }
}
