//
//  Note.swift
//  Aranyak
//
//  The persistent journal entry (TELL mode). SwiftData @Model — the single
//  source of truth for notes. Display-only values (title fallback, card
//  preview, relative timestamp) are computed so the stored data stays clean
//  and ready for indexing later.
//

import Foundation
import SwiftData

@Model
final class Note {
    /// Stable identifier kept independent of SwiftData's PersistentIdentifier
    /// so citations (ASK mode, later) can reference a note durably.
    @Attribute(.unique) var id: UUID
    var title: String
    var body: String
    var createdAt: Date
    var updatedAt: Date

    /// Extracted, UI-facing metadata (populated best-effort after save by the
    /// Extractor). One-word mood if clearly expressed; topical tags. nil/empty
    /// until extraction runs (or when generation isn't available).
    var mood: String?
    var tags: [String]

    // Embedded passages used to live here as a SwiftData relationship; they now
    // live in SearchIndex (GRDB), keyed by `id`, so vector math and FTS5 run
    // off the SwiftData context. Entities and chunk types also live there.

    init(
        id: UUID = UUID(),
        title: String = "",
        body: String,
        createdAt: Date = .now,
        updatedAt: Date = .now,
        mood: String? = nil,
        tags: [String] = []
    ) {
        self.id = id
        self.title = title
        self.body = body
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.mood = mood
        self.tags = tags
    }
}

// MARK: - Display helpers

extension Note {
    /// The title shown in the UI: the explicit title, or the first line of the
    /// body, or a neutral placeholder. Never empty.
    var displayTitle: String {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedTitle.isEmpty { return trimmedTitle }

        let firstLine = body
            .components(separatedBy: .newlines)
            .first?
            .trimmingCharacters(in: .whitespaces) ?? ""
        return firstLine.isEmpty ? "New Note" : String(firstLine.prefix(60))
    }

    /// The body text shown beneath the title on a card. When the title was
    /// derived from the body's first line, the preview is everything after it
    /// so the two don't repeat. May be empty (the card omits it then).
    var preview: String {
        let hasExplicitTitle = !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if hasExplicitTitle {
            return body.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let lines = body.components(separatedBy: .newlines)
        return lines.dropFirst()
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Relative, human timestamp for the card (e.g. "8:14 AM", "Yesterday").
    var displayTimestamp: String { NoteDateFormatter.relative(updatedAt) }
}

// MARK: - Starter content

extension Note {
    /// Sample entries seeded once on first launch so the app opens with the
    /// reflective tone the product is going for, rather than an empty grid.
    /// Removable once real onboarding exists.
    static func starterNotes() -> [Note] {
        [
            Note(
                title: "Morning Pages",
                body: "Woke up before the alarm today. The light through the window felt different, softer somehow. I sat with coffee and didn't reach for my phone for almost an hour. There's a kind of quiet in the early morning that the rest of the day never quite returns to.",
                createdAt: Date(timeIntervalSinceNow: -3_600),
                updatedAt: Date(timeIntervalSinceNow: -3_600)
            ),
            Note(
                title: "Trek Plan",
                body: "Pack list for the weekend: tent, water filter, two days of food, the small stove. Need to check the forecast on Friday and decide whether the rain shell is worth the extra weight. Trailhead is a two-hour drive — leave by six.",
                createdAt: Date(timeIntervalSinceNow: -86_400),
                updatedAt: Date(timeIntervalSinceNow: -86_400)
            ),
            Note(
                title: "Book Notes",
                body: "The idea that attention is the rarest and purest form of generosity stuck with me. To really attend to something — a person, a page, a problem — is to give it your time without expecting anything back. Most distraction is just attention spent carelessly.",
                createdAt: Date(timeIntervalSinceNow: -3 * 86_400),
                updatedAt: Date(timeIntervalSinceNow: -3 * 86_400)
            ),
            Note(
                title: "Recipe Idea",
                body: "Slow-roast tomatoes with garlic and thyme, blend into a soup with a splash of cream. Roast at 160°C for about ninety minutes until they collapse. Finish with torn basil and good olive oil. Bread on the side, obviously.",
                createdAt: Date(timeIntervalSinceNow: -5 * 86_400),
                updatedAt: Date(timeIntervalSinceNow: -5 * 86_400)
            ),
            Note(
                title: "Standup",
                body: "Shipped the search refactor. Blocked on the API key rotation until infra responds. Next up is the chat history persistence — should be straightforward once the schema is settled. Flagged the flaky test to the team.",
                createdAt: Date(timeIntervalSinceNow: -6 * 86_400),
                updatedAt: Date(timeIntervalSinceNow: -6 * 86_400)
            ),
            Note(
                title: "Random Thought",
                body: "What if the journal could talk back? Not advice, just reflection. A quieter kind of mirror — something that notices the patterns you can't see in yourself because you're too close to them. Less of a coach, more of a witness.",
                createdAt: Date(timeIntervalSinceNow: -8 * 86_400),
                updatedAt: Date(timeIntervalSinceNow: -8 * 86_400)
            )
        ]
    }
}
