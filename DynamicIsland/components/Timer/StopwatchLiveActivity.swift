// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 dhruvv620

import SwiftUI

/// A running (or paused) stopwatch in the closed notch. Clicking opens the
/// Timer tab on the Stopwatch section.
struct StopwatchLiveActivity: View {
    @ObservedObject private var modes = TimerModesManager.shared
    let isHovering: Bool

    static let tint = Color(red: 0.35, green: 0.85, blue: 0.55)

    var body: some View {
        let running = modes.stopwatch.isRunning
        ClosedNotchWings(isHovering: isHovering) {
            Image(systemName: running ? "stopwatch.fill" : "pause.circle.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(running ? Self.tint : .white.opacity(0.6))
                .contentTransition(.symbolEffect(.replace))
            Text(running ? "Stopwatch" : "Paused")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(1)
        } trailing: {
            // Ticks once a second only while running; a paused stopwatch costs nothing.
            TimelineView(.animation(minimumInterval: 1, paused: !running)) { context in
                Text(StopwatchLifecycle.compactLabel(modes.stopwatch.elapsed(at: context.date)))
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(running ? Self.tint : .white.opacity(0.6))
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(running ? "Stopwatch running" : "Stopwatch paused")
    }
}
