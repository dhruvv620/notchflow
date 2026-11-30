// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 dhruvv620
import AppKit
import CoreAudio
import Darwin
import Foundation

/// Which processes are using the microphone and speakers right now (CoreAudio
/// process objects, macOS 14.2+). Needs no permission and reads no audio.
enum CallAudioMonitor {
    static func processes() -> [CallAudioPolicy.Process] {
        guard #available(macOS 14.2, *) else { return [] }
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            let input = uint32(id, kAudioProcessPropertyIsRunningInput) == 1
            guard input else { return nil }
            let output = uint32(id, kAudioProcessPropertyIsRunningOutput) == 1
            let pid = Int32(bitPattern: uint32(id, kAudioProcessPropertyPID) ?? 0)
            return CallAudioPolicy.Process(pid: pid, bundleID: string(id, kAudioProcessPropertyBundleID) ?? "",
                                           name: processName(pid), input: input, output: output)
        }
    }

    private static func uint32(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr ? value : nil
    }

    private static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    private static func processName(_ pid: Int32) -> String {
        guard pid > 0 else { return "" }
        if let name = NSRunningApplication(processIdentifier: pid)?.localizedName, !name.isEmpty { return name }
        // System processes (FaceTime's audio runs in one) aren't apps: read the
        // process name from the kernel.
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return "" }
        return withUnsafeBytes(of: info.kp_proc.p_comm) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
    }
}

/// Mutes the Mac's microphone (the default input device) for any call app.
/// Uses the device's mute switch when it has one, otherwise sets its input
/// volume to zero and puts it back afterwards.
@MainActor
final class SystemMicrophone: ObservableObject {
    static let shared = SystemMicrophone()
    @Published private(set) var isMuted = false
    /// Each channel's input volume before NotchFlow muted it (volume fallback only).
    private var savedVolumes: [AudioObjectPropertyElement: Float32] = [:]
    private var mutedByUs = false

    private init() { isMuted = readMuted() }

    func refresh() { isMuted = readMuted() }

    @discardableResult
    func setMuted(_ muted: Bool) -> Bool {
        guard let device = Self.defaultInput() else { return false }
        var ok = false
        // The mute switch, on the device or on each channel.
        for element in Self.elements(device, kAudioDevicePropertyMute) where Self.settable(device, kAudioDevicePropertyMute, element) {
            var value: UInt32 = muted ? 1 : 0
            if Self.set(device, kAudioDevicePropertyMute, element, &value) { ok = true }
        }
        // Otherwise the input volume: zero, and back to what it was.
        if !ok {
            for element in Self.elements(device, kAudioDevicePropertyVolumeScalar)
            where Self.settable(device, kAudioDevicePropertyVolumeScalar, element) {
                if muted {
                    if savedVolumes[element] == nil { savedVolumes[element] = Self.volume(device, element) ?? 1 }
                    var zero: Float32 = 0
                    if Self.set(device, kAudioDevicePropertyVolumeScalar, element, &zero) { ok = true }
                } else {
                    var restored = savedVolumes[element] ?? 1
                    if Self.set(device, kAudioDevicePropertyVolumeScalar, element, &restored) { ok = true }
                }
            }
            if ok && !muted { savedVolumes = [:] }
        }
        if ok { mutedByUs = muted }
        isMuted = readMuted()
        return ok
    }

    /// Puts the microphone back once no call needs it muted.
    func releaseIfMutedByUs() {
        guard mutedByUs else { return }
        setMuted(false)
    }

    private func readMuted() -> Bool {
        guard let device = Self.defaultInput() else { return false }
        for element in Self.elements(device, kAudioDevicePropertyMute) {
            if let mute: UInt32 = Self.get(device, kAudioDevicePropertyMute, element), mute == 1 { return true }
        }
        guard !savedVolumes.isEmpty else { return false }
        return Self.elements(device, kAudioDevicePropertyVolumeScalar).allSatisfy { (Self.volume(device, $0) ?? 1) < 0.01 }
    }

    /// The main element and each input channel that has the property.
    private static func elements(_ device: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> [AudioObjectPropertyElement] {
        var found: [AudioObjectPropertyElement] = []
        for element in AudioObjectPropertyElement(0)...AudioObjectPropertyElement(8) {
            var address = inputAddress(selector, element)
            if AudioObjectHasProperty(device, &address) { found.append(element) }
        }
        // A main control covers every channel; use it alone when there is one.
        return found.contains(kAudioObjectPropertyElementMain) ? [kAudioObjectPropertyElementMain] : found
    }

    private static func defaultInput() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr,
              device != 0 else { return nil }
        return device
    }

    private static func inputAddress(_ selector: AudioObjectPropertySelector,
                                     _ element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeInput, mElement: element)
    }

    private static func settable(_ device: AudioDeviceID, _ selector: AudioObjectPropertySelector,
                                 _ element: AudioObjectPropertyElement) -> Bool {
        var address = inputAddress(selector, element)
        guard AudioObjectHasProperty(device, &address) else { return false }
        var settable: DarwinBoolean = false
        return AudioObjectIsPropertySettable(device, &address, &settable) == noErr && settable.boolValue
    }

    private static func get<T>(_ device: AudioDeviceID, _ selector: AudioObjectPropertySelector,
                               _ element: AudioObjectPropertyElement) -> T? where T: BinaryInteger {
        var address = inputAddress(selector, element)
        guard AudioObjectHasProperty(device, &address) else { return nil }
        var value: T = 0
        var size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr ? value : nil
    }

    private static func volume(_ device: AudioDeviceID, _ element: AudioObjectPropertyElement) -> Float32? {
        var address = inputAddress(kAudioDevicePropertyVolumeScalar, element)
        guard AudioObjectHasProperty(device, &address) else { return nil }
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr ? value : nil
    }

    private static func set<T>(_ device: AudioDeviceID, _ selector: AudioObjectPropertySelector,
                               _ element: AudioObjectPropertyElement, _ value: inout T) -> Bool {
        var address = inputAddress(selector, element)
        let size = UInt32(MemoryLayout<T>.size)
        return AudioObjectSetPropertyData(device, &address, 0, nil, size, &value) == noErr
    }
}
