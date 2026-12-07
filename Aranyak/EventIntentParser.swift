//
//  EventIntentParser.swift
//  Aranyak
//
//  Turns a natural-language scheduling request ("Add a 1:30 tennis slot for
//  an hour on my google calendar") into a concrete event via Foundation
//  Models guided generation. Mirrors Extractor's shape: availability gate,
//  own session, graceful nil on failure. The cheap heuristic prefilter keeps
//  the FM call off the path of ordinary questions.
//

import Foundation
import FoundationModels
import os

@Generable
struct GEventIntent {
    @Guide(description: "A short event title, e.g. 'Tennis' or 'Dentist'. Never empty.")
    var title: String
    @Guide(description: "The event date as YYYY-MM-DD, resolved relative to today. 'Tomorrow', 'Friday' etc. become concrete dates. If no day is given, use today if the time is still ahead, otherwise tomorrow.")
    var date: String
    @Guide(description: "Start time as 24-hour HH:MM. '1.30' or 'half past one' in an afternoon-activity context means 13:30.")
    var time: String
    @Guide(description: "Duration in minutes. 60 if unspecified.")
    var durationMinutes: Int
    @Guide(description: "Which calendar the user asked for, lowercase, e.g. 'google', 'work', 'icloud', 'outlook'. Empty string if they didn't specify.")
    var calendarHint: String
}

/// A concrete, validated scheduling request ready for EventKit.
struct ParsedEventIntent: Sendable {
    let title: String
    let start: Date
    let end: Date
    /// nil when the user didn't name a calendar (default calendar is used).
    let calendarHint: String?
}

@MainActor
final class EventIntentParser {
    private let logger = Logger(subsystem: "com.AMS.Aranyak", category: "EventIntentParser")

    var isAvailable: Bool {
        if case .available = SystemLanguageModel.default.availability { return true }
        return false
    }

    /// Cheap deterministic prefilter: does this message look like a request to
    /// put something on the calendar (vs. a question)? Only when this fires do
    /// we spend an FM call parsing it.
    static func looksLikeEventRequest(_ text: String) -> Bool {
        let q = text.lowercased()
        let actionCues = ["add ", "schedule ", "book ", "create ", "put ", "set up ", "block ", "plan "]
        let objectCues = ["calendar", "event", "slot", "meeting", "appointment", "session", "reminder"]
        return actionCues.contains(where: q.contains) && objectCues.contains(where: q.contains)
    }

    func parse(_ request: String) async -> ParsedEventIntent? {
        guard isAvailable else { return nil }

        let session = LanguageModelSession(
            instructions: """
            You convert one natural-language scheduling request into a \
            structured calendar event. Resolve relative dates against the \
            provided 'today'. Prefer sensible daytime interpretations of \
            ambiguous times (a '1.30 tennis slot' is 13:30). Never invent a \
            different activity than the one requested.
            """
        )

        let formatter = DateFormatter()
        formatter.dateFormat = "EEEE yyyy-MM-dd HH:mm"
        let prompt = "Today is \(formatter.string(from: .now)).\n\nRequest: \(request)"

        do {
            let response = try await session.respond(to: prompt, generating: GEventIntent.self)
            return Self.materialize(response.content)
        } catch {
            logger.error("Event intent parse failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// Validates the generated fields into concrete dates. nil when the date
    /// or time can't be parsed - the caller asks the user to rephrase.
    private static func materialize(_ intent: GEventIntent) -> ParsedEventIntent? {
        let title = intent.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        formatter.timeZone = .current
        guard let start = formatter.date(from: "\(intent.date) \(intent.time)") else { return nil }

        let minutes = intent.durationMinutes > 0 ? min(intent.durationMinutes, 24 * 60) : 60
        let hint = intent.calendarHint.trimmingCharacters(in: .whitespacesAndNewlines)

        return ParsedEventIntent(
            title: title,
            start: start,
            end: start.addingTimeInterval(TimeInterval(minutes * 60)),
            calendarHint: hint.isEmpty ? nil : hint.lowercased()
        )
    }
}
