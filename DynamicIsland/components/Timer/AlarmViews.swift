// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 dhruvv620

import SwiftUI

/// The alarm being set in the Alarm section. The header's "Add alarm" and
/// "All alarms" act on it, so it lives outside the section's view.
@MainActor
final class AlarmDraft: ObservableObject {
    @Published var hour = 7
    @Published var minute = 0
    @Published var days: Set<Int> = []
    @Published var label = ""
    @Published var sound: AlarmSound = .gentleRise
    @Published var snoozeMinutes = 9
    /// The alarm being changed, when one was picked from All alarms.
    @Published private(set) var editingID: UUID?
    @Published var showsAll = false
    /// "Alarm set for 7:00 AM · Weekdays", for a few seconds after saving.
    @Published private(set) var confirmation: String?
    private var confirmationTask: Task<Void, Never>?

    var isEditing: Bool { editingID != nil }

    var alarm: Alarm {
        Alarm(id: editingID ?? UUID(), hour: hour, minute: minute, label: label, days: days,
              sound: sound, snoozeMinutes: snoozeMinutes)
    }

    func load(_ alarm: Alarm) {
        editingID = alarm.id
        hour = alarm.hour
        minute = alarm.minute
        days = alarm.days
        label = alarm.label
        sound = alarm.sound
        snoozeMinutes = alarm.snoozeMinutes
    }

    func save() {
        let alarm = alarm
        if isEditing { AlarmManager.shared.update(alarm) } else { AlarmManager.shared.add(alarm) }
        confirm("Alarm set for \(AlarmPolicy.timeLabel(hour: alarm.hour, minute: alarm.minute)) · \(AlarmPolicy.repeatLabel(alarm.days))")
        editingID = nil
        label = ""
    }

    func cancelEdit() {
        editingID = nil
        label = ""
    }

    private func confirm(_ text: String) {
        confirmation = text
        confirmationTask?.cancel()
        confirmationTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            self?.confirmation = nil
        }
    }
}

/// The Alarm section: iPhone-style wheels for the time, day circles below
/// the summary, and the label, sound and snooze. Saved alarms sit behind
/// "All alarms" in a drawer.
struct AlarmSectionView: View {
    @ObservedObject var draft: AlarmDraft
    @ObservedObject private var alarms = AlarmManager.shared
    @ObservedObject private var appearance = NotchAppearanceModel.shared

    private var hour12: Binding<Int> {
        Binding(get: { AlarmPolicy.hour12(draft.hour).hour },
                set: { draft.hour = AlarmPolicy.hour24(hour12: $0, pm: draft.hour >= 12) })
    }
    private var period: Binding<Int> {
        Binding(get: { draft.hour >= 12 ? 1 : 0 },
                set: { draft.hour = AlarmPolicy.hour24(hour12: AlarmPolicy.hour12(draft.hour).hour, pm: $0 == 1) })
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            VStack(spacing: 4) {
                if let missed = alarms.missed {
                    banner(icon: "alarm", tint: .red,
                           text: "Missed \(missed.alarm.title) at \(AlarmPolicy.timeLabel(hour: missed.alarm.hour, minute: missed.alarm.minute)). The Mac was asleep or NotchFlow was closed.",
                           action: "OK") { alarms.dismissMissed() }
                } else if let snooze = alarms.snooze {
                    banner(icon: "zzz", tint: AlarmLiveActivity.amber,
                           text: "\(snooze.alarm.title) snoozed. Rings again at \(snooze.until.formatted(date: .omitted, time: .shortened)).",
                           action: "Cancel snooze") { alarms.cancelSnooze() }
                }
                HStack(alignment: .center, spacing: 16) {
                    HStack(spacing: 2) {
                        AlarmWheel(values: Array(1...12), format: { "\($0)" }, selection: hour12, accent: appearance.accentColor)
                            .frame(width: 46)
                        Text(":").font(.system(size: 20, weight: .semibold, design: .rounded)).foregroundStyle(.secondary)
                        AlarmWheel(values: Array(0...59), format: { String(format: "%02d", $0) }, selection: $draft.minute, accent: appearance.accentColor)
                            .frame(width: 46)
                        AlarmWheel(values: [0, 1], format: { $0 == 0 ? "AM" : "PM" }, selection: period, wraps: false, accent: appearance.accentColor)
                            .frame(width: 46)
                    }
                    .background {
                        RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.08)).frame(height: AlarmWheel.rowHeight)
                    }
                    VStack(alignment: .leading, spacing: 7) {
                        TimelineView(.periodic(from: .now, by: 30)) { context in
                            Text(ringsInText(now: context.date))
                                .font(.system(size: 11, weight: .semibold)).foregroundStyle(appearance.accentColor)
                                .lineLimit(1)
                        }
                        dayCircles
                        HStack(spacing: 6) {
                            TextField("Label", text: $draft.label)
                                .textFieldStyle(.plain).font(.system(size: 12))
                                .padding(.horizontal, 8).padding(.vertical, 4)
                                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
                                .onSubmit { draft.save() }
                            Menu {
                                ForEach(AlarmSound.allCases) { sound in
                                    Button(sound.title) {
                                        draft.sound = sound
                                        alarms.preview(sound)
                                    }
                                }
                            } label: {
                                Label(draft.sound.title, systemImage: "speaker.wave.2.fill")
                            }
                            .font(.caption).menuStyle(.borderlessButton).fixedSize()
                            .help("Sound. Gentle rise starts quiet and grows louder.")
                            Menu {
                                ForEach(AlarmPolicy.snoozeChoices, id: \.self) { minutes in
                                    Button("\(minutes) min") { draft.snoozeMinutes = minutes }
                                }
                            } label: {
                                Label("Snooze \(draft.snoozeMinutes) min", systemImage: "zzz")
                            }
                            .font(.caption).menuStyle(.borderlessButton).fixedSize()
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: .infinity)
            }
            if draft.showsAll {
                AllAlarmsDrawer(draft: draft)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(.smooth(duration: 0.25), value: draft.showsAll)
    }

    private func ringsInText(now: Date) -> String {
        var preview = draft.alarm
        preview.enabled = true
        guard let fire = AlarmPolicy.nextFire(preview, after: now) else { return AlarmPolicy.repeatLabel(draft.days) }
        return "Rings in \(AlarmPolicy.ringsInLabel(fire.timeIntervalSince(now))) · \(AlarmPolicy.repeatLabel(draft.days))"
    }

    private var dayCircles: some View {
        let letters = [2: "M", 3: "T", 4: "W", 5: "T", 6: "F", 7: "S", 1: "S"]
        let names = [2: "Monday", 3: "Tuesday", 4: "Wednesday", 5: "Thursday", 6: "Friday", 7: "Saturday", 1: "Sunday"]
        return HStack(spacing: 6) {
            ForEach(AlarmPolicy.weekOrder, id: \.self) { day in
                let on = draft.days.contains(day)
                Button {
                    if on { draft.days.remove(day) } else { draft.days.insert(day) }
                } label: {
                    Text(letters[day] ?? "")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(on ? Color.black : Color.white.opacity(0.8))
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(on ? appearance.accentColor : Color.white.opacity(0.08)))
                        .overlay(Circle().stroke(on ? Color.clear : Color.white.opacity(0.15), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .help(names[day] ?? "")
                .accessibilityLabel(names[day] ?? "")
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }

    private func banner(icon: String, tint: Color, text: String, action: String, perform: @escaping () -> Void) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon).font(.system(size: 10, weight: .semibold)).foregroundStyle(tint)
            Text(text).font(.system(size: 11)).lineLimit(1).minimumScaleFactor(0.85)
            Spacer(minLength: 4)
            Button(action, action: perform).font(.caption).buttonStyle(.plain).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
    }
}

/// A vertical wheel like the iPhone's time picker: the middle row is the
/// value. Hours and minutes wrap around; AM/PM doesn't.
struct AlarmWheel: View {
    static let rowHeight: CGFloat = 28
    private static let visibleRows = 3

    @EnvironmentObject private var vm: DynamicIslandViewModel
    let values: [Int]
    let format: (Int) -> String
    @Binding var selection: Int
    var wraps = true
    let accent: Color
    @State private var position: Int?
    @State private var token = UUID()

    private var cycles: Int { wraps ? 9 : 1 }

    private func index(for value: Int) -> Int {
        (cycles / 2) * values.count + (values.firstIndex(of: value) ?? 0)
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            LazyVStack(spacing: 0) {
                ForEach(0..<(values.count * cycles), id: \.self) { row in
                    let value = values[row % values.count]
                    Text(format(value))
                        .font(.system(size: 20, weight: value == selection ? .semibold : .regular, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(value == selection ? Color.white : Color.white.opacity(0.4))
                        .frame(maxWidth: .infinity)
                        .frame(height: Self.rowHeight)
                        .contentShape(Rectangle())
                        .onTapGesture { withAnimation(.smooth(duration: 0.2)) { position = row } }
                        .id(row)
                }
            }
            .scrollTargetLayout()
        }
        .contentMargins(.vertical, Self.rowHeight * CGFloat(Self.visibleRows - 1) / 2, for: .scrollContent)
        .scrollTargetBehavior(.viewAligned)
        .scrollPosition(id: $position, anchor: .center)
        .frame(height: Self.rowHeight * CGFloat(Self.visibleRows))
        .mask {
            LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.3),
                                   .init(color: .black, location: 0.7), .init(color: .clear, location: 1)],
                           startPoint: .top, endPoint: .bottom)
        }
        .onAppear { position = index(for: selection) }
        .onChange(of: position) { _, row in
            guard let row else { return }
            let value = values[row % values.count]
            if value != selection { selection = value }
        }
        .onChange(of: selection) { _, value in
            if let row = position, values[row % values.count] == value { return }
            position = index(for: value)
        }
        .onHover { vm.setScrollGestureSuppression($0, token: token) }
        .onDisappear { vm.setScrollGestureSuppression(false, token: token) }
        .accessibilityElement(children: .ignore)
        .accessibilityValue(format(selection))
        .accessibilityAdjustableAction { direction in
            guard let current = values.firstIndex(of: selection) else { return }
            let step: Int
            switch direction {
            case .increment: step = 1
            case .decrement: step = -1
            @unknown default: return
            }
            let next = wraps ? (current + step + values.count) % values.count : min(values.count - 1, max(0, current + step))
            selection = values[next]
        }
    }
}

/// Saved alarms, sliding in from the right. Click one to change it.
private struct AllAlarmsDrawer: View {
    @ObservedObject var draft: AlarmDraft
    @ObservedObject private var alarms = AlarmManager.shared
    @ObservedObject private var appearance = NotchAppearanceModel.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("All alarms").font(.system(size: 12, weight: .semibold))
                Spacer()
                Button("Done") { draft.showsAll = false }
                    .font(.system(size: 11, weight: .semibold)).buttonStyle(.plain).foregroundStyle(appearance.accentColor)
            }
            if alarms.alarms.isEmpty {
                Text("No alarms yet. Set a time and press Add alarm.")
                    .font(.caption2).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 3) {
                        ForEach(alarms.sorted) { alarm in row(alarm) }
                    }
                }
            }
        }
        .padding(8)
        .frame(width: 300)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color.black.opacity(0.94), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.12), lineWidth: 1))
    }

    private func row(_ alarm: Alarm) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 0) {
                Text(AlarmPolicy.timeLabel(hour: alarm.hour, minute: alarm.minute))
                    .font(.system(size: 15, weight: .semibold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(alarm.enabled ? Color.white : Color.secondary)
                Text("\(alarm.title) · \(AlarmPolicy.repeatLabel(alarm.days))")
                    .font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            Button { alarms.delete(alarm.id) } label: { Image(systemName: "trash") }
                .buttonStyle(.plain).font(.system(size: 10)).foregroundStyle(.secondary).help("Delete")
            Toggle("", isOn: Binding(get: { alarm.enabled }, set: { alarms.setEnabled(alarm.id, $0) }))
                .toggleStyle(.switch).controlSize(.mini).labelsHidden().tint(appearance.accentColor)
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(Color.white.opacity(draft.editingID == alarm.id ? 0.12 : 0.05), in: RoundedRectangle(cornerRadius: 7))
        .contentShape(Rectangle())
        .onTapGesture {
            draft.load(alarm)
            draft.showsAll = false
        }
        .help("Click to change this alarm")
        .contextMenu {
            Button("Edit") { draft.load(alarm); draft.showsAll = false }
            Button(alarm.enabled ? "Turn off" : "Turn on") { alarms.setEnabled(alarm.id, !alarm.enabled) }
            Divider()
            Button("Delete", role: .destructive) { alarms.delete(alarm.id) }
        }
    }
}

/// What a ringing alarm looks like in the open notch: the time, Snooze and
/// Stop, and a glance at the day ahead.
struct AlarmRingingCard: View {
    let alarm: Alarm
    @ObservedObject private var alarms = AlarmManager.shared
    @State private var pulse = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 14) {
                ZStack {
                    Circle().fill(AlarmLiveActivity.amber.opacity(pulse ? 0.3 : 0.15)).frame(width: 46, height: 46)
                    Image(systemName: "alarm.fill").font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(AlarmLiveActivity.amber)
                        .rotationEffect(.degrees(pulse ? 8 : -8))
                }
                VStack(alignment: .leading, spacing: 0) {
                    Text(AlarmPolicy.timeLabel(hour: alarm.hour, minute: alarm.minute))
                        .font(.system(size: 30, weight: .semibold, design: .rounded)).monospacedDigit()
                    Text(alarm.title).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 5) {
                    HStack(spacing: 8) {
                        Button { alarms.snoozeRinging() } label: {
                            Label("Snooze \(alarm.snoozeMinutes) min", systemImage: "zzz")
                                .font(.system(size: 12, weight: .semibold))
                                .padding(.horizontal, 14).padding(.vertical, 7)
                                .background(Color.white.opacity(0.1), in: Capsule())
                        }
                        .buttonStyle(.plain).keyboardShortcut(.space, modifiers: [])
                        Button { alarms.stop() } label: {
                            Label("Stop", systemImage: "stop.fill")
                                .font(.system(size: 12, weight: .semibold)).foregroundStyle(.black)
                                .padding(.horizontal, 16).padding(.vertical, 7)
                                .background(AlarmLiveActivity.amber, in: Capsule())
                        }
                        .buttonStyle(.plain).keyboardShortcut(.return, modifiers: [])
                    }
                    Button("Stop and start a Flow block") { alarms.stop(startFlow: true) }
                        .font(.caption2).buttonStyle(.plain).foregroundStyle(.secondary)
                }
            }
            glance
        }
        .onAppear { withAnimation(EnergyState.repeating(.easeInOut(duration: 0.5))) { pulse = true } }
    }

    /// The first meeting, todos due today and yesterday's focus, when known.
    private var glance: some View {
        let now = Date()
        let calendar = Calendar.current
        let meeting = CalendarManager.shared.events
            .filter { !$0.isAllDay && $0.end > now && calendar.isDateInToday($0.start) }
            .min { $0.start < $1.start }
        let progress = RemindersManager.shared.todayProgress
        let open = max(0, progress.total - progress.done)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: now) ?? now
        let focus = FocusHistoryPolicy.minutes(on: yesterday, in: FocusHistory.shared.records)
        return HStack(spacing: 6) {
            if let meeting {
                chip("calendar", "\(meeting.title) at \(meeting.start.formatted(date: .omitted, time: .shortened))")
            }
            if open > 0 { chip("checklist", open == 1 ? "1 todo due today" : "\(open) todos due today") }
            if focus >= 1 { chip("target", "Focus yesterday: \(FlowModePolicy.durationLabel(focus * 60))") }
            Spacer(minLength: 0)
        }
    }

    private func chip(_ icon: String, _ text: String) -> some View {
        Label(text, systemImage: icon)
            .font(.system(size: 10, weight: .medium)).lineLimit(1)
            .foregroundStyle(.white.opacity(0.75))
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Color.white.opacity(0.07), in: Capsule())
    }
}
