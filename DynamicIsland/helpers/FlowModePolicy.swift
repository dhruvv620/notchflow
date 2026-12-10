// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 dhruvv620

import Foundation

/// One look at what you are doing, taken every few seconds during a flow block.
struct FlowSample: Equatable, Sendable {
    var at: Date
    /// Seconds since the last key press, click or mouse move.
    var idle: TimeInterval
    /// A distracting site or app (Focus Guard's list) is in front.
    var offTrack: Bool
    /// The front app's bundle ID.
    var app: String
}

struct FlowSettings: Equatable, Sendable {
    /// No break is suggested before this, however focus looks.
    var aimMinutes: Double = 25
    /// A break is suggested here even in deep flow.
    var maximumMinutes: Double = 90
    /// Minutes of work per minute of break.
    var breakRatio: Double = 5
    var minimumBreakMinutes: Double = 3
    var maximumBreakMinutes: Double = 30

    init(aimMinutes: Double = 25, maximumMinutes: Double = 90, breakRatio: Double = 5) {
        self.aimMinutes = aimMinutes.isFinite ? min(max(aimMinutes, 5), 120) : 25
        self.maximumMinutes = maximumMinutes.isFinite ? min(max(maximumMinutes, self.aimMinutes + 5), 240) : 90
        self.breakRatio = breakRatio.isFinite ? min(max(breakRatio, 2), 10) : 5
    }
}

enum FlowState: String, Equatable, Sendable {
    /// Before the aim: settling in.
    case warmingUp
    /// Steady, focused work.
    case deep
    case steady
    /// Focus is slipping: idle stretches, distractions, app hopping.
    case fading
    /// Away from the Mac; this time is not counted.
    case away

    var title: String {
        switch self {
        case .warmingUp: return "Warming up"
        case .deep: return "In flow"
        case .steady: return "Steady"
        case .fading: return "Focus fading"
        case .away: return "Away"
        }
    }
}

enum FlowModePolicy {
    /// How far back the focus score looks.
    static let window: TimeInterval = 5 * 60
    /// Idle longer than this inside a sample means you are not engaged.
    static let engagedIdle: TimeInterval = 60
    /// Idle longer than this means you are away; the time stops counting.
    static let awayIdle: TimeInterval = 180
    /// The longest gap one sample may count (sleep, a stalled timer).
    static let maximumStep: TimeInterval = 15
    /// "Keep going" waits this long before suggesting a break again.
    static let snooze: TimeInterval = 15 * 60

    /// Work time a new sample adds: the gap since the last one, unless away.
    static func workIncrement(from previous: Date?, to sample: FlowSample) -> TimeInterval {
        guard let previous, sample.idle < awayIdle else { return 0 }
        let step = sample.at.timeIntervalSince(previous)
        guard step.isFinite, step > 0 else { return 0 }
        return min(step, maximumStep)
    }

    /// Drops samples older than the window.
    static func trimmed(_ samples: [FlowSample], now: Date) -> [FlowSample] {
        samples.filter { now.timeIntervalSince($0.at) <= window }
    }

    /// 0 to 1: the share of recent samples spent engaged, less a penalty for
    /// hopping between apps more than about twice a minute. Nil until there
    /// is a minute of samples to judge.
    static func score(_ samples: [FlowSample], now: Date) -> Double? {
        let recent = trimmed(samples, now: now).sorted { $0.at < $1.at }
        guard let first = recent.first, now.timeIntervalSince(first.at) >= 60, recent.count >= 6 else { return nil }
        let engaged = Double(recent.filter { $0.idle < engagedIdle && !$0.offTrack }.count) / Double(recent.count)
        var switches = 0
        for (previous, next) in zip(recent, recent.dropFirst()) where previous.app != next.app { switches += 1 }
        let minutes = max(1, now.timeIntervalSince(first.at) / 60)
        let perMinute = Double(switches) / minutes
        let penalty = min(0.4, max(0, (perMinute - 2) * 0.1))
        return min(1, max(0, engaged - penalty))
    }

    /// `samples` are in the order taken; the last one is now.
    static func state(workSeconds: TimeInterval, samples: [FlowSample], settings: FlowSettings, now: Date) -> FlowState {
        if let last = samples.last, last.idle >= awayIdle { return .away }
        guard workSeconds >= settings.aimMinutes * 60 else { return .warmingUp }
        guard let score = score(samples, now: now) else { return .steady }
        if score >= 0.75 { return .deep }
        if score >= 0.5 { return .steady }
        return .fading
    }

    /// Suggest a break once focus fades after the aim, or at the maximum.
    static func shouldSuggestBreak(state: FlowState, workSeconds: TimeInterval, settings: FlowSettings,
                                   snoozedUntil: Date?, now: Date) -> Bool {
        if let snoozedUntil, now < snoozedUntil { return false }
        if workSeconds >= settings.maximumMinutes * 60 { return true }
        return state == .fading && workSeconds >= settings.aimMinutes * 60
    }

    /// One minute of rest per `breakRatio` minutes of work, in whole minutes.
    static func earnedBreak(workSeconds: TimeInterval, settings: FlowSettings) -> TimeInterval {
        let minutes = (max(0, workSeconds) / 60 / settings.breakRatio).rounded()
        return min(max(minutes, settings.minimumBreakMinutes), settings.maximumBreakMinutes) * 60
    }

    /// "32 min", "1 h 05 min".
    static func durationLabel(_ seconds: TimeInterval) -> String {
        let minutes = max(0, Int(seconds / 60))
        return minutes >= 60 ? String(format: "%d h %02d min", minutes / 60, minutes % 60) : "\(minutes) min"
    }
}
