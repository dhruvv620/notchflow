// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 dhruvv620

import Foundation

/// Rules for keyboard cleaning mode: which events are swallowed while the
/// keys are off, how long it lasts, and the countdown label.
enum KeyboardCleanPolicy {
    static let defaultSeconds: TimeInterval = 30
    static let choices: [TimeInterval] = [15, 30, 60]
    /// Never longer than this, whatever is asked: the keyboard must come back.
    static let maximumSeconds: TimeInterval = 120

    // CGEventType raw values (CoreGraphics), kept here so the rule is testable.
    static let keyDown: UInt32 = 10
    static let keyUp: UInt32 = 11
    static let flagsChanged: UInt32 = 12
    static let systemDefined: UInt32 = 14
    /// NSEvent subtype of system-defined events from the media, volume and
    /// brightness keys (NX_SUBTYPE_AUX_CONTROL_BUTTONS). Other subtypes, such
    /// as extra mouse buttons, are left alone.
    static let auxControlButtons: Int16 = 8

    static func duration(_ seconds: TimeInterval) -> TimeInterval {
        min(maximumSeconds, max(1, seconds))
    }

    /// True for events that come from the keyboard: keys, modifiers and the
    /// top-row media keys. Mouse and trackpad events always pass.
    static func blocks(eventType: UInt32, subtype: Int16?) -> Bool {
        switch eventType {
        case keyDown, keyUp, flagsChanged: return true
        case systemDefined: return subtype == auxControlButtons
        default: return false
        }
    }

    /// "0:24".
    static func countdown(_ remaining: TimeInterval) -> String {
        let seconds = max(0, Int(remaining.rounded(.up)))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}
