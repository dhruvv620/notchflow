// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 dhruvv620

import Defaults
import Foundation
import SwiftUI

extension Defaults.Keys {
    /// The log of focus blocks: what you meant to finish and whether you did.
    static let focusLogData = Key<Data>("focusLogData", default: Data())
    /// The intention typed for the next (or current) focus block.
    static let focusIntentionDraft = Key<String>("focusIntentionDraft", default: "")
}

/// Intention and recap: one line before a focus block ("Finish the pricing
/// section"), then "Done?" when it ends. Pomodoro and Flow both report here.
@MainActor
final class FocusIntentions: ObservableObject {
    static let shared = FocusIntentions()

    @Published private(set) var entries: [FocusLogEntry] = []
    /// The intention for the next or current block.
    @Published var draft: String {
        didSet { if draft != oldValue { Defaults[.focusIntentionDraft] = draft } }
    }
    /// The block that just ended, waiting for "Done?".
    @Published private(set) var pendingID: UUID?
    @Published private(set) var aiRecap: String?
    @Published private(set) var aiRecapError: String?
    @Published private(set) var isWritingRecap = false

    private init() {
        draft = Defaults[.focusIntentionDraft]
        entries = (try? JSONDecoder().decode([FocusLogEntry].self, from: Defaults[.focusLogData])) ?? []
    }

    var pending: FocusLogEntry? { pendingID.flatMap { id in entries.first { $0.id == id } } }

    /// The closed notch asks for a few minutes after the block ends.
    @Published private(set) var showsRecapInClosedNotch = false
    private var recapWork: DispatchWorkItem?

    private func askInClosedNotch(for entry: FocusLogEntry) {
        recapWork?.cancel()
        let visible = FocusIntentionPolicy.recapVisible(endedAt: entry.endedAt, now: Date())
        showsRecapInClosedNotch = visible
        guard visible else { return }
        let work = DispatchWorkItem { [weak self] in
            withAnimation(.smooth(duration: 0.25)) { self?.showsRecapInClosedNotch = false }
        }
        recapWork = work
        let left = FocusIntentionPolicy.closedNotchAsks - Date().timeIntervalSince(entry.endedAt)
        DispatchQueue.main.asyncAfter(deadline: .now() + max(1, left), execute: work)
    }

    private func stopAsking() {
        recapWork?.cancel()
        recapWork = nil
        withAnimation(.smooth(duration: 0.25)) { showsRecapInClosedNotch = false }
    }

    var today: FocusDaySummary { FocusIntentionPolicy.summary(of: entries, on: Date()) }
    var week: FocusDaySummary { FocusIntentionPolicy.weekSummary(of: entries, now: Date()) }
    var recent: [FocusLogEntry] { Array(entries.suffix(30).reversed()) }

    /// A focus block ended. Logged only when an intention was set.
    func blockEnded(kind: FocusBlockKind, startedAt: Date, endedAt: Date = Date(), minutes: Double) {
        let intention = FocusIntentionPolicy.cleaned(draft)
        guard !intention.isEmpty, minutes.isFinite, minutes >= FocusIntentionPolicy.minimumMinutes else { return }
        let entry = FocusLogEntry(intention: intention, kind: kind, startedAt: startedAt, endedAt: endedAt,
                                  minutes: (minutes * 10).rounded() / 10)
        entries = FocusIntentionPolicy.appending(entry, to: entries, now: endedAt)
        withAnimation(.smooth(duration: 0.25)) { pendingID = entry.id }
        askInClosedNotch(for: entry)
        save()
    }

    func answer(_ outcome: FocusOutcome, for id: UUID? = nil) {
        guard let target = id ?? pendingID, let index = entries.firstIndex(where: { $0.id == target }) else { return }
        entries[index].outcome = outcome
        if target == pendingID {
            withAnimation(.smooth(duration: 0.25)) { pendingID = nil }
            stopAsking()
            // Done clears the line; Partly and No keep it for the next block.
            if !FocusIntentionPolicy.carriesOver(outcome), FocusIntentionPolicy.cleaned(draft) == entries[index].intention {
                draft = ""
            }
        }
        save()
    }

    /// "Not now": stop asking without answering.
    func skipRecap() {
        withAnimation(.smooth(duration: 0.25)) { pendingID = nil }
        stopAsking()
    }

    func delete(_ id: UUID) {
        entries.removeAll { $0.id == id }
        if pendingID == id {
            pendingID = nil
            stopAsking()
        }
        save()
    }

    var canWriteRecap: Bool { AIClient.isReady() && today.planned > 0 }

    func writeRecap() {
        guard !isWritingRecap, canWriteRecap else { return }
        isWritingRecap = true
        aiRecapError = nil
        let prompt = FocusIntentionPolicy.recapPrompt(entries: entries, on: Date())
        Task { @MainActor in
            defer { self.isWritingRecap = false }
            do {
                let text = try await AIClient.complete(system: FocusIntentionPolicy.recapSystemPrompt, user: prompt, maxTokens: 400)
                self.aiRecap = text.trimmingCharacters(in: .whitespacesAndNewlines)
            } catch {
                self.aiRecapError = error.localizedDescription
            }
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(entries) { Defaults[.focusLogData] = data }
    }
}
