// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 dhruvv620

import SwiftUI

/// A Flow mode block in the closed notch: how focused you are on the left,
/// the work time on the right. When focus fades it turns amber and offers the
/// earned break; clicking opens the Flow section.
struct FlowLiveActivity: View {
    @ObservedObject private var flow = FlowModeManager.shared
    let isHovering: Bool
    @State private var pulse = false

    static let amber = Color(red: 1.0, green: 0.68, blue: 0.16)

    static func color(for state: FlowState) -> Color {
        switch state {
        case .deep: return Color(red: 0.35, green: 0.85, blue: 0.55)
        case .steady, .warmingUp: return Color(red: 0.45, green: 0.72, blue: 1.0)
        case .fading: return amber
        case .away: return .white.opacity(0.5)
        }
    }

    var body: some View {
        let tint = flow.suggestsBreak ? Self.amber : Self.color(for: flow.state)
        ClosedNotchWings(isHovering: isHovering) {
            Image(systemName: flow.suggestsBreak ? "cup.and.saucer.fill" : (flow.state == .deep ? "flame.fill" : "water.waves"))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(tint)
                .opacity(flow.suggestsBreak && !pulse ? 0.55 : 1)
                .contentTransition(.symbolEffect(.replace))
            Text(flow.suggestsBreak ? "Break? \(Int(flow.earnedBreak / 60))m" : flow.state.title)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(1)
        } trailing: {
            TimelineView(.animation(minimumInterval: 1, paused: flow.state == .away)) { context in
                Text(StopwatchLifecycle.compactLabel(flow.liveWork(at: context.date)))
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(tint)
                    .lineLimit(1)
            }
        }
        .onAppear {
            if flow.suggestsBreak { withAnimation(EnergyState.repeating(.easeInOut(duration: 1.1))) { pulse = true } }
        }
        .onChange(of: flow.suggestsBreak) { _, suggests in
            if suggests {
                withAnimation(EnergyState.repeating(.easeInOut(duration: 1.1))) { pulse = true }
            } else {
                pulse = false
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(flow.suggestsBreak ? "Flow: break suggested" : "Flow: \(flow.state.title)")
    }
}

/// "Done?" in the closed notch for a few minutes after a focus block with an
/// intention. It has no buttons: a click opens the Timer tab, where they are.
struct FocusRecapLiveActivity: View {
    @ObservedObject private var intentions = FocusIntentions.shared
    let isHovering: Bool

    var body: some View {
        ClosedNotchWings(isHovering: isHovering) {
            Image(systemName: "target")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color(red: 0.35, green: 0.85, blue: 0.55))
            Text(intentions.pending?.intention ?? "")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(1)
        } trailing: {
            Text("Done?")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Color(red: 0.35, green: 0.85, blue: 0.55))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Focus block ended. Did you finish \(intentions.pending?.intention ?? "it")?")
    }
}
