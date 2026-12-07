//
//  Models.swift
//  Aranyak
//
//  UI-side value types and constants. The persisted models live in their own
//  files: Note.swift, Conversation.swift, ChatMessage.swift. Indexed passages
//  live in SearchIndex (GRDB), not SwiftData.
//

import Foundation

// MARK: - Composer mode

enum ComposerMode: String, CaseIterable {
    case tell = "TELL"
    case grow = "TODAY"
    case ask = "ASK"
}

// MARK: - Notes (TELL mode)

enum NoteSortOrder: String, CaseIterable, Identifiable {
    case newest = "Newest first"
    case oldest = "Oldest first"
    case title = "Title (A–Z)"

    var id: String { rawValue }
}

// MARK: - Suggestion chips (empty chat state)

enum ChatSuggestion {
    static let all = [
        "How have I been feeling lately?",
        "What does my week look like?",
        "How are my habits going?"
    ]
}
