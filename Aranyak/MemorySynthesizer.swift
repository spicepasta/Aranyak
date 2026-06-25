//
//  MemorySynthesizer.swift
//  Aranyak
//
//  FM-powered synthesis of life-thread digests and the user profile.
//  Mirrors Extractor.swift: a @MainActor class with its own LanguageModelSession
//  and @Generable structs for guided structured output. All synthesis is
//  off the hot path — called from reconcileIndex (launch) or the manual
//  Settings button, never from the ASK reply path.
//
//  When FM is unavailable (simulator, ineligible device) every method
//  returns nil and the caller leaves existing data unchanged.
//

import Foundation
import FoundationModels
import os

// MARK: - Guided-generation schema

@Generable
enum GThreadStage {
    case activelyTracking
    case backgroundContext
    case resolved
}

@Generable
struct GThreadDigest {
    @Guide(description: "A 2-4 word label for this thread of the user's life, e.g. 'Quitting nicotine', 'Work project Atlas'.")
    var title: String
    @Guide(description: "Two sentences: what this thread is about and where it stands now. Address the user as 'you'. Be specific; never invent details not in the notes.")
    var summary: String
    var stage: GThreadStage
}

@Generable
struct GUserProfile {
    @Guide(description: "A compact profile of the user written in second person ('you'): who they are, what matters to them, key people and places, and what they're currently working through. Under 120 words. Only use what the material supports.")
    var profile: String
}

// MARK: - Synthesizer

@MainActor
final class MemorySynthesizer {
    static let maxNotesPerThread = 12
    static let bodyCharLimit = 300

    private let logger = Logger(subsystem: "com.AMS.Aranyak", category: "MemorySynthesizer")

    var isAvailable: Bool {
        if case .available = SystemLanguageModel.default.availability { return true }
        return false
    }

    struct ThreadDigest: Sendable {
        let title: String
        let summary: String
        let stage: String
    }

    /// Summarizes one dirty thread from its member notes. Returns nil when FM is
    /// unavailable or the model returns an empty response (leaves data unchanged).
    func summarize(
        threadTitle: String,
        notes: [(title: String, date: Date, body: String)]
    ) async -> ThreadDigest? {
        guard isAvailable else { return nil }
        guard !notes.isEmpty else { return nil }

        let session = LanguageModelSession(
            instructions: """
            You distil one ongoing thread of a person's life from their journal notes. \
            Decide whether they are actively tracking or working on it (actively tracking), \
            whether it's present but not their main focus (background context), or whether \
            it seems resolved or no longer mentioned (resolved). \
            Be faithful — only use what's in the notes; never invent details.
            """
        )

        let dateFormatter = DateFormatter()
        dateFormatter.dateStyle = .medium
        dateFormatter.timeStyle = .none

        var noteLines = notes.map { note in
            let dateStr = dateFormatter.string(from: note.date)
            let title = note.title.isEmpty ? "" : "\(note.title) — "
            let body = String(note.body.prefix(Self.bodyCharLimit))
            return "- \(dateStr): \(title)\(body)"
        }.joined(separator: "\n")

        let prompt = """
        Current thread title: \(threadTitle)

        Notes from this thread:
        \(noteLines)
        """

        do {
            let response = try await session.respond(to: prompt, generating: GThreadDigest.self)
            let digest = response.content
            let title = digest.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let summary = digest.summary.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !summary.isEmpty else { return nil }
            return ThreadDigest(
                title: title.isEmpty ? threadTitle : title,
                summary: summary,
                stage: Self.stageLabel(digest.stage)
            )
        } catch {
            logger.error("Thread summarization failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// Builds a distilled user profile from thread digests and entity mentions.
    /// Returns nil when FM is unavailable or the result is empty.
    func buildProfile(
        threads: [(title: String, summary: String, stage: String)],
        people: [String],
        places: [String],
        recentNoteTitles: [String]
    ) async -> String? {
        guard isAvailable else { return nil }

        let session = LanguageModelSession(
            instructions: """
            You write a short, accurate profile of a person from the distilled threads of their life \
            plus the people and places they mention. Stay faithful; don't speculate about anything \
            not supported by the material.
            """
        )

        var parts: [String] = []

        if !threads.isEmpty {
            let threadLines = threads.map { t in
                "\(t.title) (\(t.stage)): \(t.summary)"
            }.joined(separator: "\n")
            parts.append("Life threads:\n\(threadLines)")
        }

        if !people.isEmpty {
            parts.append("Key people mentioned: \(people.joined(separator: ", "))")
        }

        if !places.isEmpty {
            parts.append("Places mentioned: \(places.joined(separator: ", "))")
        }

        if !recentNoteTitles.isEmpty {
            parts.append("Recent journal titles: \(recentNoteTitles.joined(separator: ", "))")
        }

        guard !parts.isEmpty else { return nil }

        let prompt = parts.joined(separator: "\n\n")

        do {
            let response = try await session.respond(to: prompt, generating: GUserProfile.self)
            let profile = response.content.profile.trimmingCharacters(in: .whitespacesAndNewlines)
            return profile.isEmpty ? nil : profile
        } catch {
            logger.error("Profile build failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    // MARK: - Helpers

    private static func stageLabel(_ stage: GThreadStage) -> String {
        switch stage {
        case .activelyTracking: "actively tracking"
        case .backgroundContext: "background context"
        case .resolved: "resolved"
        }
    }
}
