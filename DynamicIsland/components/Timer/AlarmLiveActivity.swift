// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 dhruvv620

import SwiftUI

/// An alarm in the closed notch: ringing (pulses amber), snoozed, missed, or
/// coming up within the hour. It has no buttons: a click opens the Alarm
/// section, where Snooze and Stop are.
struct AlarmLiveActivity: View {
    enum Kind { case ringing, snoozed, missed, comingUp }

    static let amber = Color(red: 1.0, green: 0.68, blue: 0.16)

    let kind: Kind
    let isHovering: Bool
    @ObservedObject private var alarms = AlarmManager.shared
    @State private var pulse = false

    private var alarm: Alarm? {
        switch kind {
        case .ringing: return alarms.ringing
        case .snoozed: return alarms.snooze?.alarm
        case .missed: return alarms.missed?.alarm
        case .comingUp: return alarms.comingUp?.alarm
        }
    }

    private var tint: Color {
        switch kind {
        case .ringing, .snoozed: return Self.amber
        case .missed: return Color(red: 1.0, green: 0.42, blue: 0.38)
        case .comingUp: return .white.opacity(0.85)
        }
    }

    private var icon: String {
        switch kind {
        case .ringing: return "alarm.waves.left.and.right.fill"
        case .snoozed: return "zzz"
        case .missed: return "alarm"
        case .comingUp: return "alarm.fill"
        }
    }

    var body: some View {
        ClosedNotchWings(isHovering: isHovering) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(tint)
                .opacity(kind == .ringing && !pulse ? 0.5 : 1)
            Text(kind == .missed ? "Missed" : (alarm?.title ?? "Alarm"))
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(1)
        } trailing: {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                Text(trailingText(now: context.date))
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(tint)
                    .lineLimit(1)
            }
        }
        .onAppear {
            if kind == .ringing { withAnimation(EnergyState.repeating(.easeInOut(duration: 0.6))) { pulse = true } }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    private func trailingText(now: Date) -> String {
        switch kind {
        case .ringing, .missed:
            guard let alarm else { return "" }
            return AlarmPolicy.timeLabel(hour: alarm.hour, minute: alarm.minute)
        case .snoozed:
            guard let until = alarms.snooze?.until else { return "" }
            return "rings " + until.formatted(date: .omitted, time: .shortened)
        case .comingUp:
            guard let at = alarms.comingUp?.at else { return "" }
            return "in " + AlarmPolicy.ringsInLabel(at.timeIntervalSince(now))
        }
    }

    private var accessibilityText: String {
        let title = alarm?.title ?? "Alarm"
        switch kind {
        case .ringing: return "\(title) is ringing. Open the notch to snooze or stop it."
        case .snoozed: return "\(title) snoozed"
        case .missed: return "Missed alarm: \(title)"
        case .comingUp: return "\(title) rings soon"
        }
    }
}
