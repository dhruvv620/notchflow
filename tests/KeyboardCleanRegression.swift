// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 dhruvv620

import Foundation

@main
struct KeyboardCleanRegression {
    static func main() throws {
        func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
            if !condition() { throw NSError(domain: "KeyboardCleanRegression", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
        }
        typealias P = KeyboardCleanPolicy
        try require(P.blocks(eventType: P.keyDown, subtype: nil), "key down blocked")
        try require(P.blocks(eventType: P.keyUp, subtype: nil), "key up blocked")
        try require(P.blocks(eventType: P.flagsChanged, subtype: nil), "modifiers blocked")
        try require(P.blocks(eventType: P.systemDefined, subtype: 8), "media keys blocked")
        try require(!P.blocks(eventType: P.systemDefined, subtype: 7), "extra mouse buttons pass")
        try require(!P.blocks(eventType: P.systemDefined, subtype: nil), "unknown system events pass")
        for mouse: UInt32 in [1, 2, 3, 4, 5, 6, 7, 22, 25, 26, 27, 29, 30, 31] {
            try require(!P.blocks(eventType: mouse, subtype: nil), "mouse/trackpad event \(mouse) passes")
        }
        try require(P.duration(30) == 30 && P.duration(9999) == 120 && P.duration(0) == 1, "duration bounds")
        try require(P.countdown(30) == "0:30" && P.countdown(23.2) == "0:24" && P.countdown(-3) == "0:00" && P.countdown(61) == "1:01", "countdown")
        print("Keyboard cleaning checks passed")
    }
}
