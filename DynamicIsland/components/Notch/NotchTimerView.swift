// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 dhruvv620
// Portions Copyright (C) 2024-2026 Atoll Contributors

import AppKit
import Defaults
import SwiftUI

private enum TimerSection: String, CaseIterable, Identifiable {
    case timer = "Timer", pomodoro = "Pomodoro", flow = "Flow", stopwatch = "Stopwatch", alarm = "Alarm", log = "Log"
    var id: String { rawValue }
}

/// Timers, Pomodoro, Flow mode, a stopwatch, alarms and the focus log share one tab;
/// secondary duration controls open in a popover.
struct NotchTimerView: View {
    @EnvironmentObject private var vm: DynamicIslandViewModel
    @ObservedObject private var appearance = NotchAppearanceModel.shared
    @ObservedObject private var timer = TimerManager.shared
    @ObservedObject private var modes = TimerModesManager.shared
    @ObservedObject private var stack = TimerStack.shared
    @ObservedObject private var flow = FlowModeManager.shared
    @ObservedObject private var intentions = FocusIntentions.shared
    @ObservedObject private var alarms = AlarmManager.shared
    @StateObject private var alarmDraft = AlarmDraft()
    @Default(.flowAimMinutes) private var flowAimMinutes
    @Default(.flowMaximumMinutes) private var flowMaximumMinutes
    @Default(.flowBreakRatio) private var flowBreakRatio
    @State private var newTimerText = ""
    @Default(.enableTimerFeature) private var enabled
    @Default(.timerPresets) private var presets
    @AppStorage("notchflowTimerSection") private var storedSection = TimerSection.timer.rawValue
    @AppStorage("customTimerDuration") private var timerDuration: Double = 600
    @ObservedObject private var focusHistory = FocusHistory.shared
    @Default(.pomodoroControlsFocus) private var pomodoroControlsFocus
    @Default(.pomodoroHoldsInterruptions) private var holdsInterruptions
    @Default(.pomodoroFocusOnShortcut) private var focusOnShortcut
    @Default(.pomodoroFocusOffShortcut) private var focusOffShortcut
    @AppStorage("notchflowPomodoroFocusMinutes") private var focusMinutes: Double = 25
    @AppStorage("notchflowPomodoroShortBreakMinutes") private var shortBreakMinutes: Double = 5
    @AppStorage("notchflowPomodoroLongBreakMinutes") private var longBreakMinutes: Double = 15
    @AppStorage("notchflowPomodoroSessionCount") private var sessionsBeforeLongBreak: Int = 4
    @State private var showConfiguration = false
    @State private var replacingTimer = false
    @State private var pendingStart: TimerSection = .timer
    @State private var suppressionToken = UUID()

    private var section: TimerSection { TimerSection(rawValue: storedSection) ?? .timer }
    private var configuration: PomodoroConfiguration {
        PomodoroConfiguration(focusDuration: focusMinutes * 60, shortBreakDuration: shortBreakMinutes * 60,
                              longBreakDuration: longBreakMinutes * 60, sessionsBeforeLongBreak: sessionsBeforeLongBreak)
    }

    var body: some View {
        Group {
            if enabled || alarms.isRinging {
                VStack(spacing: 4) {
                    header
                    navigation
                    Group {
                        if let ringing = alarms.ringing {
                            // A ringing alarm comes first, whichever section is open.
                            AlarmRingingCard(alarm: ringing)
                        } else if let pending = intentions.pending {
                            // "Done?" comes first, whichever section is open.
                            recapCard(pending)
                        } else {
                            switch section {
                            case .timer: countdownContent
                            case .pomodoro: pomodoroContent
                            case .flow: flowContent
                            case .stopwatch: stopwatchContent
                            case .alarm: AlarmSectionView(draft: alarmDraft)
                            case .log: logContent
                            }
                        }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
                .padding(.horizontal, 16).padding(.vertical, 4)
            } else {
                ContentUnavailableView("Timers are off", systemImage: "timer", description: Text("Enable Timer in Settings to use these tools."))
            }
        }
        .environment(\.colorScheme, .dark)
        .popover(isPresented: $showConfiguration, arrowEdge: .bottom) { configurationPopover }
        .confirmationDialog("Replace the timer shown in the notch?", isPresented: $replacingTimer) {
            Button("Replace timer") { begin(pendingStart) }
        } message: {
            Text(timer.isExternalTimerActive ? "This changes the notch display. A timer in Clock keeps running until you stop it there." : "The current timer will be stopped and replaced.")
        }
        .onChange(of: showConfiguration) { _, shown in
            vm.isTimerPopoverActive = shown || replacingTimer
            vm.setAutoCloseSuppression(shown || replacingTimer, token: suppressionToken)
        }
        .onChange(of: replacingTimer) { _, shown in
            vm.isTimerPopoverActive = shown || showConfiguration
            vm.setAutoCloseSuppression(shown || showConfiguration, token: suppressionToken)
        }
        .onDisappear {
            vm.isTimerPopoverActive = false
            vm.setAutoCloseSuppression(false, token: suppressionToken)
            vm.setScrollGestureSuppression(false, token: suppressionToken)
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("Timers").font(.system(size: 13, weight: .semibold))
            Spacer(minLength: 8)
            Text(statusLabel).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            if section == .timer || section == .pomodoro || section == .flow {
                Button { showConfiguration = true } label: { Image(systemName: "slider.horizontal.3") }
                    .buttonStyle(.plain).font(.system(size: 12)).help("Duration and session settings")
            }
            if section == .alarm && !alarms.isRinging {
                if alarmDraft.isEditing {
                    Button("Cancel") { alarmDraft.cancelEdit() }
                        .buttonStyle(.plain).font(.caption).foregroundStyle(.secondary)
                }
                Button { alarmDraft.showsAll.toggle() } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "list.bullet")
                        Text("All alarms")
                        if !alarms.alarms.isEmpty {
                            Text("\(alarms.alarms.count)").monospacedDigit()
                                .padding(.horizontal, 5).background(Color.white.opacity(0.12), in: Capsule())
                        }
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(alarmDraft.showsAll ? appearance.accentColor : Color.white.opacity(0.8))
                }
                .buttonStyle(.plain).help("Your saved alarms")
            }
            primaryAction
        }
    }

    private var navigation: some View {
        HStack(spacing: 14) {
            ForEach(TimerSection.allCases) { value in
                let selected = section == value
                Button { storedSection = value.rawValue } label: {
                    VStack(spacing: 3) {
                        Text(value.rawValue).font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(selected ? Color.white : Color.secondary)
                        Capsule().fill(selected ? appearance.accentColor : .clear).frame(height: 2)
                    }.fixedSize(horizontal: true, vertical: false)
                }
                .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
    }

    private var statusLabel: String {
        switch section {
        case .timer: return stack.timers.isEmpty ? "New timer" : (stack.timers.count == 1 ? "1 timer" : "\(stack.timers.count) timers")
        case .pomodoro: return modes.pomodoro.isActive ? "\(modes.pomodoro.completedFocusSessions) completed" : "New pomodoro"
        case .flow: return flow.isWorking ? flow.state.title : (flow.breakTimer != nil ? "On a break" : "No fixed length")
        case .stopwatch: return modes.stopwatch.isRunning ? "Running" : (modes.stopwatch.hasStarted ? "Paused" : "Ready")
        case .log: return FocusIntentionPolicy.dayLabel(intentions.today)
        case .alarm:
            if let confirmation = alarmDraft.confirmation { return confirmation }
            if alarmDraft.isEditing { return "Changing \(AlarmPolicy.displayLabel(alarmDraft.label))" }
            guard let next = alarms.next else { return alarms.alarms.isEmpty ? "No alarms" : "All alarms off" }
            return "Next: \(next.alarm.title) in \(AlarmPolicy.ringsInLabel(next.at.timeIntervalSinceNow))"
        }
    }

    @ViewBuilder private var primaryAction: some View {
        switch section {
        case .timer:
            actionPill(stack.timers.isEmpty ? "Start" : "Add", icon: stack.timers.isEmpty ? "play.fill" : "plus") { addTimer() }
                .disabled(timerDuration <= 0 && TimerStackPolicy.parse(newTimerText) == nil)
        case .pomodoro:
            if modes.ownsDisplayedTimer {
                actionPill(modes.pomodoro.isPaused ? "Resume" : "Pause", icon: modes.pomodoro.isPaused ? "play.fill" : "pause.fill") {
                    modes.pomodoro.isPaused ? modes.resumePomodoro() : modes.pausePomodoro()
                }
            } else { actionPill("Start", icon: "play.fill") { requestStart(.pomodoro) } }
        case .flow:
            if flow.isWorking {
                actionPill("Break · \(Int(flow.earnedBreak / 60))m", icon: "cup.and.saucer.fill") { flow.takeBreak() }
            } else {
                actionPill(flow.breakTimer != nil ? "Start next flow" : "Start", icon: "play.fill") { requestStart(.flow) }
            }
        case .log:
            EmptyView()
        case .alarm:
            if !alarms.isRinging {
                actionPill(alarmDraft.isEditing ? "Save" : "Add alarm", icon: alarmDraft.isEditing ? "checkmark" : "plus") { alarmDraft.save() }
            }
        case .stopwatch:
            actionPill(modes.stopwatch.isRunning ? "Pause" : (modes.stopwatch.hasStarted ? "Resume" : "Start"),
                       icon: modes.stopwatch.isRunning ? "pause.fill" : "play.fill") {
                modes.stopwatch.isRunning ? modes.pauseStopwatch() : modes.startStopwatch()
            }
        }
    }

    private func actionPill(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).font(.system(size: 11, weight: .semibold))
                .padding(.horizontal, 12).padding(.vertical, 5)
                .foregroundStyle(appearance.accentColor)
                .background {
                    NotchElementSurface(cornerRadius: 20)
                        .overlay(appearance.accentColor.opacity(0.12))
                        .clipShape(Capsule())
                }
                .overlay { Capsule().stroke(appearance.accentColor.opacity(0.35), lineWidth: 1) }
        }.buttonStyle(.plain)
    }

    private var countdownContent: some View {
        VStack(spacing: 4) {
            HStack(spacing: 6) {
                TextField(stack.timers.isEmpty ? "Name it, or type \"pasta 9m\"" : "Add another: \"laundry 45m\"", text: $newTimerText)
                    .textFieldStyle(.plain).font(.system(size: 12))
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
                    .onSubmit { addTimer() }
                if let parsed = TimerStackPolicy.parse(newTimerText) {
                    Text(format(parsed.seconds)).font(.caption).monospacedDigit().foregroundStyle(appearance.accentColor)
                } else {
                    Menu(format(timerDuration)) {
                        ForEach([1, 3, 5, 10, 15, 25, 30, 45, 60], id: \.self) { minutes in
                            Button("\(minutes) min") { timerDuration = Double(minutes) * 60 }
                        }
                        if !presets.isEmpty {
                            Divider()
                            ForEach(presets) { preset in
                                Button(preset.name) {
                                    timerDuration = preset.duration
                                    if newTimerText.trimmingCharacters(in: .whitespaces).isEmpty { newTimerText = preset.name }
                                }
                            }
                        }
                    }
                    .font(.caption).menuStyle(.borderlessButton).fixedSize()
                    .help("Duration for a timer without a time in its name")
                }
            }
            if timer.isTimerActive && !stack.ownsDisplayedTimer && !modes.ownsDisplayedTimer {
                // A timer started elsewhere (Clock, the timer menu) is in the notch.
                HStack(spacing: 8) {
                    Image(systemName: "timer").font(.system(size: 10)).foregroundStyle(appearance.accentColor)
                    Text(timer.timerName).font(.system(size: 12)).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(timer.formattedRemainingTime()).font(.system(size: 12, weight: .semibold, design: .rounded)).monospacedDigit()
                        .foregroundStyle(timer.isOvertime ? Color.red : Color.white)
                    if timer.allowsManualInteraction {
                        Button { timer.isPaused ? timer.resumeTimer() : timer.pauseTimer() } label: {
                            Image(systemName: timer.isPaused ? "play.fill" : "pause.fill")
                        }.buttonStyle(.plain).font(.system(size: 10))
                        Button { timer.forceStopTimer() } label: { Image(systemName: "xmark") }
                            .buttonStyle(.plain).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                    } else {
                        Text("Clock").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
            }
            if stack.timers.isEmpty {
                CompactDurationRuler(minutes: Binding(get: { timerDuration / 60 }, set: { timerDuration = $0 * 60 }), accent: appearance.accentColor)
                Text("Run several at once: pasta, laundry, a deploy check. The soonest shows in the notch.")
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
            } else {
                TimelineView(.animation(minimumInterval: 1, paused: false)) { context in
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(spacing: 3) {
                            ForEach(Array(TimerStackPolicy.ordered(stack.timers, now: context.date).enumerated()), id: \.element.id) { index, item in
                                timerRow(item, index: index, now: context.date)
                            }
                        }
                    }
                }
            }
        }
    }

    private func timerRow(_ item: NamedTimer, index: Int, now: Date) -> some View {
        let remaining = item.remaining(at: now)
        let done = item.isDone(at: now)
        let progress = item.duration > 0 ? min(1, max(0, 1 - remaining / item.duration)) : 1
        let inFront = stack.displayedID == item.id
        return HStack(spacing: 8) {
            ZStack {
                Circle().stroke(Color.white.opacity(0.15), lineWidth: 2)
                Circle().trim(from: 0, to: progress).stroke(done ? Color.red : appearance.accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 13, height: 13)
            Text(TimerStackPolicy.displayName(item.name, index: index))
                .font(.system(size: 12, weight: inFront ? .semibold : .regular)).lineLimit(1)
            if item.isPaused { Text("Paused").font(.caption2).foregroundStyle(.secondary) }
            Spacer(minLength: 4)
            Text(done ? "Done " + TimerStackPolicy.label(remaining) : TimerStackPolicy.label(remaining))
                .font(.system(size: 12, weight: .semibold, design: .rounded)).monospacedDigit()
                .foregroundStyle(done ? Color.red : (item.isPaused ? Color.secondary : Color.white))
            Button { stack.addMinute(item.id) } label: { Text("+1m").font(.system(size: 10, weight: .semibold)) }
                .buttonStyle(.plain).foregroundStyle(.secondary).help("Add a minute")
            if !done {
                Button { stack.togglePause(item.id) } label: { Image(systemName: item.isPaused ? "play.fill" : "pause.fill") }
                    .buttonStyle(.plain).font(.system(size: 10)).help(item.isPaused ? "Resume" : "Pause")
            }
            Button { stack.remove(item.id) } label: { Image(systemName: done ? "checkmark" : "xmark") }
                .buttonStyle(.plain).font(.system(size: 10, weight: .semibold)).foregroundStyle(done ? Color.red : Color.secondary)
                .help(done ? "Dismiss" : "Remove")
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(Color.white.opacity(inFront ? 0.1 : 0.05), in: RoundedRectangle(cornerRadius: 7))
    }

    private func addTimer() {
        let text = newTimerText.trimmingCharacters(in: .whitespacesAndNewlines)
        if let parsed = TimerStackPolicy.parse(text) {
            modes.startNormalTimer(duration: parsed.seconds, name: parsed.name)
        } else {
            guard timerDuration > 0 else { return }
            modes.startNormalTimer(duration: timerDuration, name: text)
        }
        newTimerText = ""
    }

    /// One line before a focus block: what you mean to finish.
    private var intentionField: some View {
        HStack(spacing: 6) {
            Image(systemName: "target").font(.system(size: 10)).foregroundStyle(appearance.accentColor)
            TextField("What will you finish? (optional)", text: $intentions.draft)
                .textFieldStyle(.plain).font(.system(size: 12))
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
    }

    private var pomodoroContent: some View {
        VStack(spacing: 4) {
            intentionField
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(modes.pomodoro.isActive ? format(modes.pomodoro.remaining(at: Date())) : format(focusMinutes * 60))
                    .font(.system(size: 30, weight: .semibold, design: .rounded)).monospacedDigit()
                Text(modes.pomodoro.isActive ? modes.pomodoro.phase.title.lowercased() : "of focus")
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(appearance.accentColor)
                Spacer()
                if modes.pomodoro.isActive {
                    Button("Reset", role: .destructive) { modes.stopPomodoro() }.font(.caption).buttonStyle(.plain)
                }
            }
            if modes.pomodoro.isActive {
                ProgressView(value: min(1, max(0, 1 - modes.pomodoro.remaining(at: Date()) / modes.pomodoro.phaseDuration)))
                    .tint(appearance.accentColor)
                Text(modes.pomodoro.isPaused ? "Paused" : "Next session starts automatically")
                    .font(.caption2).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                FocusWeekStrip()
            } else {
                CompactDurationRuler(minutes: $focusMinutes, accent: appearance.accentColor)
            }
            if !modes.pomodoro.isActive && focusHistory.weekMinutes > 0 {
                FocusWeekStrip()
            } else {
                Text("\(Int(shortBreakMinutes))m break · \(Int(longBreakMinutes))m long break after every \(sessionsBeforeLongBreak) sessions · no session limit")
                    .font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.85)
            }
        }
    }

    private var flowContent: some View {
        VStack(spacing: 5) {
            if flow.isWorking {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    TimelineView(.animation(minimumInterval: 1, paused: false)) { context in
                        Text(StopwatchLifecycle.compactLabel(flow.liveWork(at: context.date)))
                            .font(.system(size: 30, weight: .semibold, design: .rounded)).monospacedDigit()
                    }
                    HStack(spacing: 4) {
                        Circle().fill(FlowLiveActivity.color(for: flow.state)).frame(width: 7, height: 7)
                        Text(flow.state.title.lowercased()).font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(FlowLiveActivity.color(for: flow.state))
                    }
                    Spacer()
                    Button("End", role: .destructive) { flow.end() }.font(.caption).buttonStyle(.plain)
                }
                if flow.suggestsBreak {
                    HStack(spacing: 8) {
                        Image(systemName: "cup.and.saucer.fill").foregroundStyle(FlowLiveActivity.amber)
                        Text(flow.workSeconds >= flow.settings.maximumMinutes * 60
                             ? "\(FlowModePolicy.durationLabel(flow.workSeconds)) in. Time for a real break."
                             : "Your focus is fading. You've earned \(Int(flow.earnedBreak / 60)) min.")
                            .font(.system(size: 11)).lineLimit(2)
                        Spacer(minLength: 4)
                        Button("Keep going") { flow.keepGoing() }.font(.caption).buttonStyle(.plain).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(FlowLiveActivity.amber.opacity(0.14), in: RoundedRectangle(cornerRadius: 7))
                } else {
                    focusMeter
                }
                intentionField
            } else if let breakTimer = flow.breakTimer {
                TimelineView(.animation(minimumInterval: 1, paused: false)) { context in
                    let remaining = breakTimer.remaining(at: context.date)
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(TimerStackPolicy.label(remaining))
                            .font(.system(size: 30, weight: .semibold, design: .rounded)).monospacedDigit()
                            .foregroundStyle(remaining <= 0 ? Color.red : Color.white)
                        Text(remaining <= 0 ? "break's over" : "of break").font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(appearance.accentColor)
                        Spacer()
                    }
                }
                Text("You worked \(FlowModePolicy.durationLabel(flow.lastBlockSeconds)). Stand up, look away, drink some water.")
                    .font(.caption2).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                intentionField
            } else {
                intentionField
                Text("No fixed length. Work until your focus fades: after \(Int(flowAimMinutes)) min, Flow suggests a break when you start drifting (idle, hopping between apps, distracting sites), and lets deep focus run on up to \(Int(flowMaximumMinutes)) min. Every \(Int(flowBreakRatio)) min of work earns 1 min of break.")
                    .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if focusHistory.weekMinutes > 0 { FocusWeekStrip() }
            }
            Spacer(minLength: 0)
        }
    }

    private var focusMeter: some View {
        HStack(spacing: 8) {
            Text("Focus").font(.caption2).foregroundStyle(.secondary)
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.1))
                    Capsule().fill(FlowLiveActivity.color(for: flow.state))
                        .frame(width: proxy.size.width * (flow.score ?? 0))
                }
            }
            .frame(height: 4)
            Text(flow.score.map { "\(Int(($0 * 100).rounded()))%" } ?? "reading…")
                .font(.caption2).monospacedDigit().foregroundStyle(.secondary)
                .frame(width: 48, alignment: .trailing)
        }
        .help("How focused the last five minutes looked: time active at the keyboard and mouse, fewer app switches, no distracting sites")
    }

    private var logContent: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Today: " + FocusIntentionPolicy.dayLabel(intentions.today)).font(.system(size: 11, weight: .semibold))
                    if let rate = intentions.week.hitRate {
                        Text("Last 7 days: \(Int((rate * 100).rounded()))% of what you planned got done")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if intentions.canWriteRecap {
                    Button { intentions.writeRecap() } label: {
                        Label(intentions.isWritingRecap ? "Writing…" : "Recap my day", systemImage: "sparkles")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .buttonStyle(.plain).foregroundStyle(appearance.accentColor).disabled(intentions.isWritingRecap)
                    .help("A short AI recap of today's blocks, from your AI provider in Settings › Smart Tools")
                }
            }
            if let recap = intentions.aiRecap {
                Text(recap).font(.system(size: 11)).foregroundStyle(.white.opacity(0.9))
                    .padding(6).frame(maxWidth: .infinity, alignment: .leading)
                    .background(appearance.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 7))
                    .textSelection(.enabled)
            } else if let error = intentions.aiRecapError {
                Text(error).font(.caption2).foregroundStyle(.red).lineLimit(2)
            }
            if intentions.entries.isEmpty {
                Text("Type what you'll finish before a Pomodoro or Flow block. When it ends, the notch asks \"Done?\" and it lands here, so you can see what you planned and what you finished.")
                    .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 3) {
                        ForEach(intentions.recent) { entry in logRow(entry) }
                    }
                }
            }
        }
    }

    private func logRow(_ entry: FocusLogEntry) -> some View {
        HStack(spacing: 7) {
            if let outcome = entry.outcome {
                Image(systemName: outcome.symbol).font(.system(size: 11))
                    .foregroundStyle(outcome == .done ? Color.green : (outcome == .partly ? Color.orange : Color.secondary))
            } else {
                Image(systemName: "questionmark.circle").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(entry.intention).font(.system(size: 11)).lineLimit(1)
                Text("\(Int(entry.minutes.rounded())) min · \(entry.kind.title) · \(entry.startedAt.formatted(date: Calendar.current.isDateInToday(entry.startedAt) ? .omitted : .abbreviated, time: .shortened))")
                    .font(.system(size: 9)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if entry.outcome == nil {
                ForEach(FocusOutcome.allCases, id: \.self) { outcome in
                    Button { intentions.answer(outcome, for: entry.id) } label: { Image(systemName: outcome.symbol) }
                        .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(.secondary).help(outcome.title)
                }
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
        .contextMenu {
            ForEach(FocusOutcome.allCases, id: \.self) { outcome in
                Button(outcome.title) { intentions.answer(outcome, for: entry.id) }
            }
            Divider()
            Button("Delete", role: .destructive) { intentions.delete(entry.id) }
        }
    }

    private func recapCard(_ entry: FocusLogEntry) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: "target").foregroundStyle(appearance.accentColor)
                Text("Done?").font(.system(size: 13, weight: .semibold))
                Text("\(Int(entry.minutes.rounded())) min \(entry.kind.title)").font(.caption2).foregroundStyle(.secondary)
                Spacer()
                Button("Not now") { intentions.skipRecap() }.font(.caption).buttonStyle(.plain).foregroundStyle(.secondary)
            }
            Text(entry.intention).font(.system(size: 14, weight: .medium)).lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) {
                ForEach(FocusOutcome.allCases, id: \.self) { outcome in
                    Button { intentions.answer(outcome) } label: {
                        Label(outcome == .done ? "Yes" : outcome.title, systemImage: outcome.symbol)
                            .font(.system(size: 12, weight: .semibold))
                            .frame(maxWidth: .infinity).padding(.vertical, 6)
                            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(outcome == .done ? Color.green : (outcome == .partly ? Color.orange : Color.white.opacity(0.75)))
                }
            }
            Text("Partly or No keeps this line for your next block.").font(.caption2).foregroundStyle(.secondary)
        }
    }

    private var stopwatchContent: some View {
        VStack(spacing: 9) {
            TimelineView(.animation(minimumInterval: 0.1, paused: !modes.stopwatch.isRunning)) { context in
                Text(formatStopwatch(modes.stopwatch.elapsed(at: context.date)))
                    .font(.system(size: 34, weight: .semibold, design: .rounded)).monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Text("Counts elapsed time, including while hidden").font(.caption2).foregroundStyle(.secondary)
                Spacer()
                Button("Reset", role: .destructive) { modes.resetStopwatch() }
                    .font(.caption).buttonStyle(.plain).disabled(!modes.stopwatch.hasStarted)
            }
            Spacer(minLength: 0)
        }
    }

    private var configurationPopover: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(section == .pomodoro ? "Pomodoro settings" : (section == .flow ? "Flow settings" : "Timer duration")).font(.headline)
            if section == .flow {
                Stepper("No break before \(Int(flowAimMinutes)) min", value: $flowAimMinutes, in: 5...120, step: 5)
                Stepper("Always suggest a break at \(Int(flowMaximumMinutes)) min", value: $flowMaximumMinutes, in: 30...240, step: 15)
                Stepper("1 min of break per \(Int(flowBreakRatio)) min of work", value: $flowBreakRatio, in: 2...10, step: 1)
                Text("Flow reads focus from keyboard and mouse activity and how often you switch apps. Turn on the Distraction meter (Settings › Smart Tools) to count distracting sites too. \"Don't disturb me during focus\" in Pomodoro settings also holds pop-ups during Flow.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if section == .pomodoro {
                Group {
                    Stepper("Focus: \(Int(focusMinutes)) min", value: $focusMinutes, in: 1...90)
                    Stepper("Short break: \(Int(shortBreakMinutes)) min", value: $shortBreakMinutes, in: 1...60)
                    Stepper("Long break: \(Int(longBreakMinutes)) min", value: $longBreakMinutes, in: 1...120)
                    Stepper("Long break every \(sessionsBeforeLongBreak) sessions", value: $sessionsBeforeLongBreak, in: 1...12)
                }
                .disabled(modes.pomodoro.isActive)
                if modes.pomodoro.isActive { Text("End the current Pomodoro to change its durations.").font(.caption).foregroundStyle(.secondary) }
                Divider()
                Defaults.Toggle(key: .pomodoroHoldsInterruptions) { Text("Don't disturb me during focus") }
                if holdsInterruptions {
                    Defaults.Toggle(key: .pomodoroAllowsCalls) { Text("Let calls through") }
                    Text("Notifications, messages and other pop-ups wait in their tabs until the break.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Defaults.Toggle(key: .pomodoroControlsFocus) { Text("Also silence macOS (Focus)") }
                if pomodoroControlsFocus {
                    TextField("Shortcut for focus", text: $focusOnShortcut)
                    TextField("Shortcut for breaks", text: $focusOffShortcut)
                    Text("In the Shortcuts app, make two shortcuts with Set Focus (on, and off) and enter their names here.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                HStack {
                    durationField("Hours", unit: 3600, maximum: 23)
                    durationField("Minutes", unit: 60, maximum: 59)
                    durationField("Seconds", unit: 1, maximum: 59)
                }
            }
        }
        .font(.system(size: 12))
        .padding(16).frame(width: 280)
        .tint(appearance.accentColor)
    }

    private func durationField(_ title: String, unit: Int, maximum: Int) -> some View {
        VStack(spacing: 4) {
            Text(title).font(.caption)
            TextField("0", value: Binding(get: {
                (Int(timerDuration) / unit) % (unit == 3600 ? 24 : 60)
            }, set: { value in
                let current = Int(timerDuration)
                let old = (current / unit) % (unit == 3600 ? 24 : 60)
                timerDuration = Double(max(0, current + (min(max(value, 0), maximum) - old) * unit))
            }), format: .number)
            .textFieldStyle(.roundedBorder).multilineTextAlignment(.center)
        }
    }

    private func requestStart(_ section: TimerSection) {
        pendingStart = section
        // Flow and the timer list never replace what the notch shows; a Pomodoro
        // asks first unless the notch is showing one of the list's timers.
        if section == .pomodoro && timer.isTimerActive && !stack.ownsDisplayedTimer { replacingTimer = true } else { begin(section) }
    }
    private func begin(_ section: TimerSection) {
        showConfiguration = false
        DynamicIslandViewCoordinator.shared.timerLiveActivityEnabled = true
        switch section {
        case .pomodoro: modes.startPomodoro(configuration: configuration)
        case .flow: flow.start()
        default: addTimer()
        }
    }
    private func format(_ interval: TimeInterval) -> String {
        let total = max(0, Int(ceil(interval)))
        if total >= 3600 { return String(format: "%d:%02d:%02d", total / 3600, (total / 60) % 60, total % 60) }
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
    private func formatStopwatch(_ interval: TimeInterval) -> String {
        let tenths = max(0, Int(interval * 10))
        let seconds = tenths / 10
        let base = seconds >= 3600 ? String(format: "%d:%02d:%02d", seconds / 3600, (seconds / 60) % 60, seconds % 60)
            : String(format: "%02d:%02d", seconds / 60, seconds % 60)
        return "\(base).\(tenths % 10)"
    }
}

private struct CompactDurationRuler: View {
    @EnvironmentObject private var vm: DynamicIslandViewModel
    @Binding var minutes: Double
    let accent: Color
    @State private var dragStart: Double?
    @State private var token = UUID()
    private let spacing: CGFloat = 9

    var body: some View {
        Canvas { context, size in
            let center = size.width / 2
            let selected = min(90, max(1, minutes))
            let span = Int(ceil(size.width / (2 * spacing))) + 2
            let lower = max(1, Int(selected) - span), upper = min(90, Int(selected) + span)
            for minute in lower...max(lower, upper) {
                let x = center + CGFloat(Double(minute) - selected) * spacing
                let major = minute % 5 == 0
                let height: CGFloat = major ? 15 : 8
                let path = Path(roundedRect: CGRect(x: x, y: 19 - height, width: minute == Int(selected.rounded()) ? 3 : 1.5, height: height), cornerRadius: 1)
                context.fill(path, with: .color(accent.opacity(minute == Int(selected.rounded()) ? 1 : 0.45)))
                if major {
                    context.draw(Text("\(minute)").font(.system(size: 9)).foregroundStyle(.secondary),
                                 at: CGPoint(x: x, y: 29))
                }
            }
            context.stroke(Path { path in path.move(to: CGPoint(x: 0, y: 20)); path.addLine(to: CGPoint(x: size.width, y: 20)) }, with: .color(accent.opacity(0.25)), lineWidth: 1)
            context.fill(Path(roundedRect: CGRect(x: center - 1.5, y: 0, width: 3, height: 21), cornerRadius: 1), with: .color(accent))
        }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 3).onChanged { value in
            if dragStart == nil {
                dragStart = minutes
                vm.setAutoCloseSuppression(true, token: token)
            }
            minutes = min(90, max(1, ((dragStart ?? minutes) - Double(value.translation.width / spacing)).rounded()))
        }.onEnded { _ in
            dragStart = nil
            vm.setAutoCloseSuppression(false, token: token)
        })
        .onHover { vm.setScrollGestureSuppression($0, token: token) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Duration in minutes")
        .accessibilityValue("\(Int(minutes))")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: minutes = min(90, minutes + 1)
            case .decrement: minutes = max(1, minutes - 1)
            @unknown default: break
            }
        }
        .frame(height: 37)
        .onDisappear {
            vm.setScrollGestureSuppression(false, token: token)
            vm.setAutoCloseSuppression(false, token: token)
        }
    }
}
