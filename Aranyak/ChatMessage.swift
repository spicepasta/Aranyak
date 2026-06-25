//
//  ChatMessage.swift
//  Aranyak
//
//  A single message in an ASK-mode conversation. Persisted via SwiftData and
//  cascade-deleted with its conversation.
//

import Foundation
import SwiftData

@Model
final class ChatMessage {
    @Attribute(.unique) var id: UUID
    var text: String
    var isUser: Bool
    var date: Date
    /// Notes this (assistant) message cited, in citation-number order.
    var citedNoteIDs: [UUID]
    /// Which engine produced this (assistant) reply — "Apple Foundation Models",
    /// a model name, or "Notes only". Optional so existing rows migrate cleanly.
    var engineLabel: String?
    var conversation: Conversation?

    init(
        id: UUID = UUID(),
        text: String,
        isUser: Bool,
        date: Date = .now,
        citedNoteIDs: [UUID] = [],
        engineLabel: String? = nil,
        conversation: Conversation? = nil
    ) {
        self.id = id
        self.text = text
        self.isUser = isUser
        self.date = date
        self.citedNoteIDs = citedNoteIDs
        self.engineLabel = engineLabel
        self.conversation = conversation
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "h:mm a"
        return formatter
    }()

    var timeString: String { Self.timeFormatter.string(from: date) }
}
