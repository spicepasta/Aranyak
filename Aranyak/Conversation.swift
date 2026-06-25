//
//  Conversation.swift
//  Aranyak
//
//  A persisted ASK-mode chat thread shown in the sidebar. Owns its messages
//  (cascade delete). Grouping by recency drives the sidebar sections.
//

import Foundation
import SwiftData

@Model
final class Conversation {
    @Attribute(.unique) var id: UUID
    var title: String
    var createdAt: Date
    var updatedAt: Date

    @Relationship(deleteRule: .cascade, inverse: \ChatMessage.conversation)
    var messages: [ChatMessage] = []

    /// Rolling summary of the conversation, updated after every assistant reply
    /// (fire-and-forget). When present, the prompt uses this + last 1-2 raw turns
    /// instead of the full history — keeps FM well within its 4K window.
    var summary: String?

    init(
        id: UUID = UUID(),
        title: String,
        createdAt: Date = .now,
        updatedAt: Date = .now,
        summary: String? = nil
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.summary = summary
    }

    /// A short title derived from the first user message.
    static func makeTitle(from message: String) -> String {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let firstLine = trimmed.components(separatedBy: .newlines).first ?? trimmed
        return firstLine.isEmpty ? "New Chat" : String(firstLine.prefix(40))
    }
}

// MARK: - Sidebar grouping

enum ConversationGroup: String, CaseIterable, Identifiable {
    case today = "Today"
    case yesterday = "Yesterday"
    case thisWeek = "This Week"
    case older = "Older"

    var id: String { rawValue }
}

extension Conversation {
    static func group(for date: Date, now: Date = .now) -> ConversationGroup {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return .today }
        if calendar.isDateInYesterday(date) { return .yesterday }
        if let days = calendar.dateComponents([.day], from: date, to: now).day, days < 7 {
            return .thisWeek
        }
        return .older
    }

    /// Groups conversations into ordered, non-empty sidebar sections, most
    /// recent first within each.
    static func grouped(_ conversations: [Conversation]) -> [(group: ConversationGroup, items: [Conversation])] {
        let sorted = conversations.sorted { $0.updatedAt > $1.updatedAt }
        return ConversationGroup.allCases.compactMap { group in
            let items = sorted.filter { Conversation.group(for: $0.updatedAt) == group }
            return items.isEmpty ? nil : (group, items)
        }
    }
}
