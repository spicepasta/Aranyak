//
//  TranscriptCleaner.swift
//  Aranyak
//
//  Optional formatting pass over a raw dictation transcript using Apple
//  Foundation Models: strips fillers (um/uh), false starts, and "scratch that"
//  self-corrections, and fixes punctuation — without changing the user's words
//  or meaning. Best-effort: returns the raw text unchanged when FM is
//  unavailable or anything fails.
//

import Foundation
import FoundationModels

@MainActor
enum TranscriptCleaner {
    static var isAvailable: Bool {
        if case .available = SystemLanguageModel.default.availability { return true }
        return false
    }

    static func clean(_ raw: String) async -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isAvailable, trimmed.count > 2 else { return trimmed }

        let session = LanguageModelSession(instructions: """
            You tidy up a dictated voice note. Remove filler words (um, uh, like, \
            you know), false starts, and self-corrections — when the speaker says \
            "scratch that" / "I mean" / "no wait", keep only the corrected version. \
            Fix punctuation and capitalization. Do NOT summarize, rephrase, or add \
            anything — preserve the user's exact words, meaning, and first-person \
            voice. Return only the cleaned note text.
            """)
        do {
            let options = GenerationOptions(temperature: 0.2, maximumResponseTokens: 1500)
            let response = try await session.respond(to: trimmed, options: options)
            let cleaned = response.content.trimmingCharacters(in: .whitespacesAndNewlines)
            return cleaned.isEmpty ? trimmed : cleaned
        } catch {
            return trimmed
        }
    }
}
