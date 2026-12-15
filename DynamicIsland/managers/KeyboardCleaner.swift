// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 dhruvv620

import AppKit
import ApplicationServices
import CoreGraphics
import SwiftUI

/// Keyboard cleaning mode: every key (letters, modifiers, media and
/// brightness keys) is swallowed for a few seconds so you can wipe the
/// keyboard. The mouse and trackpad keep working, so the notch's button can
/// end it early. It always ends on its own: a timer stops it, and the event
/// tap lets keys through again once the time is up even if that timer is late.
@MainActor
final class KeyboardCleaner: ObservableObject {
    static let shared = KeyboardCleaner()

    @Published private(set) var endsAt: Date?
    @Published private(set) var duration: TimeInterval = KeyboardCleanPolicy.defaultSeconds
    /// Set when the keys couldn't be turned off because Accessibility is missing.
    @Published var needsPermission = false

    var isActive: Bool { endsAt != nil }

    private let tap = KeyboardBlockTap()
    private var endTimer: Timer?

    private init() {}

    func toggle(seconds: TimeInterval = KeyboardCleanPolicy.defaultSeconds) {
        if isActive { stop() } else { start(seconds: seconds) }
    }

    func start(seconds: TimeInterval = KeyboardCleanPolicy.defaultSeconds) {
        guard !isActive else { return }
        guard AXIsProcessTrusted() else {
            needsPermission = true
            AccessibilityPermissionStore.shared.requestAuthorizationPrompt()
            return
        }
        needsPermission = false
        let length = KeyboardCleanPolicy.duration(seconds)
        let end = Date().addingTimeInterval(length)
        guard tap.start(until: end) else {
            needsPermission = true
            return
        }
        duration = length
        endsAt = end
        endTimer?.invalidate()
        let timer = Timer(fire: end, interval: 0, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.stop() }
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        endTimer = timer
        NSSound(named: "Tink")?.play()
    }

    func stop() {
        guard isActive else { return }
        tap.stop()
        endTimer?.invalidate()
        endTimer = nil
        endsAt = nil
        NSSound(named: "Glass")?.play()
    }

    func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// The event tap itself. It runs on the main run loop.
private final class KeyboardBlockTap {
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var until: Date = .distantPast

    func start(until end: Date) -> Bool {
        stop()
        until = end
        let types: [UInt32] = [KeyboardCleanPolicy.keyDown, KeyboardCleanPolicy.keyUp,
                               KeyboardCleanPolicy.flagsChanged, KeyboardCleanPolicy.systemDefined]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1) }
        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else { return Unmanaged.passUnretained(event) }
            let tap = Unmanaged<KeyboardBlockTap>.fromOpaque(userInfo).takeUnretainedValue()
            return tap.handle(type: type, event: event)
        }
        for location in [CGEventTapLocation.cghidEventTap, .cgSessionEventTap] {
            if let created = CGEvent.tapCreate(tap: location, place: .headInsertEventTap, options: .defaultTap,
                                               eventsOfInterest: mask, callback: callback,
                                               userInfo: UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())) {
                eventTap = created
                break
            }
        }
        guard let eventTap else { return false }
        runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, eventTap, 0)
        if let runLoopSource { CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes) }
        CGEvent.tapEnable(tap: eventTap, enable: true)
        return true
    }

    func stop() {
        if let eventTap {
            CGEvent.tapEnable(tap: eventTap, enable: false)
            CFMachPortInvalidate(eventTap)
        }
        if let runLoopSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes) }
        eventTap = nil
        runLoopSource = nil
        until = .distantPast
    }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let eventTap, Date() < until { CGEvent.tapEnable(tap: eventTap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        // Past the end time the keys always work, even before the tap is removed.
        guard Date() < until else { return Unmanaged.passUnretained(event) }
        let subtype: Int16? = type.rawValue == KeyboardCleanPolicy.systemDefined
            ? NSEvent(cgEvent: event).map { Int16($0.subtype.rawValue) } : nil
        return KeyboardCleanPolicy.blocks(eventType: type.rawValue, subtype: subtype) ? nil : Unmanaged.passUnretained(event)
    }
}

/// The keyboard button in the open notch's header. Click to turn the keys off
/// for 30 seconds (hold for other lengths); while they're off it counts down,
/// and a click turns them back on.
struct KeyboardCleanButton: View {
    @ObservedObject private var cleaner = KeyboardCleaner.shared
    @ObservedObject private var appearance = NotchAppearanceModel.shared

    var body: some View {
        Menu {
            if cleaner.isActive {
                Button("Turn keys back on") { cleaner.stop() }
            } else {
                ForEach(KeyboardCleanPolicy.choices, id: \.self) { seconds in
                    Button("Clean keyboard for \(Int(seconds)) seconds") { cleaner.start(seconds: seconds) }
                }
            }
        } label: {
            Capsule()
                .fill(cleaner.isActive ? appearance.accentColor.opacity(0.35) : Color.white.opacity(0.055))
                .frame(width: 30, height: 30)
                .overlay {
                    if let end = cleaner.endsAt {
                        TimelineView(.periodic(from: .now, by: 0.5)) { context in
                            let remaining = end.timeIntervalSince(context.date)
                            ZStack {
                                Circle().stroke(Color.white.opacity(0.15), lineWidth: 2)
                                Circle().trim(from: 0, to: max(0, min(1, remaining / cleaner.duration)))
                                    .stroke(appearance.accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                                    .rotationEffect(.degrees(-90))
                                Text("\(max(0, Int(remaining.rounded(.up))))")
                                    .font(.system(size: 10, weight: .bold, design: .rounded)).monospacedDigit()
                                    .foregroundColor(appearance.accentColor)
                            }
                            .frame(width: 22, height: 22)
                        }
                    } else {
                        Image(systemName: "keyboard")
                            .foregroundColor(.white)
                            .imageScale(.medium)
                    }
                }
        } primaryAction: {
            cleaner.toggle()
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(cleaner.isActive
              ? "Keys are off for cleaning. Click to turn them back on."
              : "Clean keyboard: turns all keys off for 30 seconds. The mouse and trackpad still work. Hold for 15 or 60 seconds.")
        .accessibilityLabel(cleaner.isActive ? "Turn keys back on" : "Clean keyboard")
        .popover(isPresented: $cleaner.needsPermission, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Allow Accessibility").font(.headline)
                Text("To turn the keys off, NotchFlow needs Accessibility access in System Settings › Privacy & Security › Accessibility.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button("Open Accessibility settings") {
                    cleaner.openAccessibilitySettings()
                    cleaner.needsPermission = false
                }
            }
            .padding(14).frame(width: 260)
        }
    }
}

/// Keyboard cleaning in the closed notch: "Keys off" and the countdown.
/// A click opens the notch, where the button turns the keys back on.
struct KeyboardCleanLiveActivity: View {
    @ObservedObject private var cleaner = KeyboardCleaner.shared
    @ObservedObject private var appearance = NotchAppearanceModel.shared
    let isHovering: Bool

    var body: some View {
        ClosedNotchWings(isHovering: isHovering) {
            Image(systemName: "keyboard")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(appearance.accentColor)
            Text("Keys off")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(1)
        } trailing: {
            TimelineView(.periodic(from: .now, by: 0.5)) { context in
                Text(KeyboardCleanPolicy.countdown((cleaner.endsAt ?? context.date).timeIntervalSince(context.date)))
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(appearance.accentColor)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Keyboard is off for cleaning")
    }
}
