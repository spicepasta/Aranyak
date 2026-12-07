//
//  AgentTools.swift
//  Aranyak
//
//  The agent's action layer. Tools write to the typed stores  - 
//  the source of truth for structured life state - and read the journal for
//  narrative truth. The model decides when to act; every action returns a
//  compact result string the model weaves into its confirmation.
//
//  Deliberately NOT here: health-report images (consent-gated in ChatStore),
//  note creation (the journal is human-authored only - the bridge is the
//  agent OFFERING a task from a note, not writing notes).
//

import Foundation
import os

@MainActor
final class AgentToolbox {
    private let habitStore: HabitStore?
    private let taskStore: TaskStore?
    private let calendarManager: CalendarManager?
    private let retriever: Retriever
    private let logger = Logger(subsystem: "com.AMS.Aranyak", category: "AgentToolbox")

    init(
        retriever: Retriever,
        habitStore: HabitStore?,
        taskStore: TaskStore?,
        calendarManager: CalendarManager?
    ) {
        self.retriever = retriever
        self.habitStore = habitStore
        self.taskStore = taskStore
        self.calendarManager = calendarManager
    }

    // MARK: - Specs (OpenAI tools format)

    static let specs: [[String: Any]] = [
        tool("create_calendar_event",
             "Put an event on the user's calendar. Use when they ask to schedule/book/add something.",
             [
                "title": str("Short event title, e.g. 'Tennis'."),
                "start_iso": str("Start as ISO 8601 local date-time, e.g. 2026-07-08T13:30."),
                "duration_minutes": ["type": "integer", "description": "Duration in minutes; 60 if unspecified."],
                "calendar_hint": str("Calendar the user named, lowercase ('google', 'work', 'outlook'); empty if unspecified.")
             ],
             required: ["title", "start_iso", "duration_minutes", "calendar_hint"]),
        tool("create_task",
             "Add a task to the user's task list. Use when they ask to remember/track a to-do.",
             [
                "title": str("The task, imperatively, e.g. 'Book wedding venue call'."),
                "area": str("Life area if clear ('work', 'uni', 'wedding'…); empty otherwise."),
                "due_iso": str("Due date as YYYY-MM-DD, or empty when none given.")
             ],
             required: ["title", "area", "due_iso"]),
        tool("complete_task",
             "Mark one of the user's open tasks done, matched by title words.",
             ["title_match": str("Words identifying the task, e.g. 'venue call'.")],
             required: ["title_match"]),
        tool("log_habit",
             "Check off one of the user's habits for today, matched by name.",
             ["name_match": str("Words identifying the habit, e.g. 'morning walk'.")],
             required: ["name_match"]),
        tool("search_notes",
             "Search the user's journal for more context than what's already in the prompt. Use when a specific memory would materially improve the answer.",
             ["query": str("A compact search query over their journal.")],
             required: ["query"])
    ]

    private static func str(_ description: String) -> [String: Any] {
        ["type": "string", "description": description]
    }

    private static func tool(_ name: String, _ description: String, _ properties: [String: Any], required: [String]) -> [String: Any] {
        [
            "type": "function",
            "function": [
                "name": name,
                "description": description,
                "parameters": [
                    "type": "object",
                    "properties": properties,
                    "required": required,
                    "additionalProperties": false
                ] as [String: Any]
            ] as [String: Any]
        ]
    }

    // MARK: - Execution

    func execute(name: String, argumentsJSON: String) async -> String {
        let args = (try? JSONSerialization.jsonObject(with: Data(argumentsJSON.utf8))) as? [String: Any] ?? [:]
        logger.info("tool \(name, privacy: .public)")

        switch name {
        case "create_calendar_event":
            return await createEvent(args)
        case "create_task":
            return createTask(args)
        case "complete_task":
            return completeTask(args)
        case "log_habit":
            return logHabit(args)
        case "search_notes":
            return await searchNotes(args)
        default:
            return "Unknown tool."
        }
    }

    private func createEvent(_ args: [String: Any]) async -> String {
        guard let calendarManager else { return "Calendar unavailable." }
        guard calendarManager.isAuthorized else {
            return "Calendar not connected — the user must tap Connect calendar in TODAY first."
        }
        guard let title = args["title"] as? String,
              let startISO = args["start_iso"] as? String else { return "Missing title or start time." }

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm"
        formatter.timeZone = .current
        guard let start = formatter.date(from: String(startISO.prefix(16))) else {
            return "Could not parse start time '\(startISO)' — expected YYYY-MM-DDTHH:MM."
        }
        let minutes = max(args["duration_minutes"] as? Int ?? 60, 5)
        let hint = (args["calendar_hint"] as? String)?.trimmingCharacters(in: .whitespaces)

        guard let calendarName = await calendarManager.addEvent(
            title: title, start: start, end: start.addingTimeInterval(TimeInterval(minutes * 60)),
            notes: "Added by Aranyak", calendarHint: (hint?.isEmpty == false) ? hint : nil
        ) else { return "Saving the event failed." }
        Haptics.success()
        return "Event created: \(title), \(start.formatted(date: .abbreviated, time: .shortened)), on \(calendarName)."
    }

    private func createTask(_ args: [String: Any]) -> String {
        guard let taskStore else { return "Tasks unavailable." }
        guard let title = args["title"] as? String, !title.isEmpty else { return "Missing task title." }
        let area = args["area"] as? String ?? ""
        var due: Date?
        if let dueISO = args["due_iso"] as? String, !dueISO.isEmpty {
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd"
            due = formatter.date(from: dueISO)
        }
        taskStore.create(title: title, area: area, due: due)
        Haptics.success()
        return "Task created: \(title)\(due != nil ? ", due \(due!.formatted(date: .abbreviated, time: .omitted))" : "")."
    }

    private func completeTask(_ args: [String: Any]) -> String {
        guard let taskStore else { return "Tasks unavailable." }
        guard let match = args["title_match"] as? String, !match.isEmpty else { return "Missing task match." }
        guard let completed = taskStore.completeTask(matching: match) else {
            return "No open task matching '\(match)'."
        }
        Haptics.success()
        return "Task completed: \(completed)."
    }

    private func logHabit(_ args: [String: Any]) -> String {
        guard let habitStore else { return "Habits unavailable." }
        guard let match = args["name_match"] as? String, !match.isEmpty else { return "Missing habit match." }
        switch habitStore.checkToday(matching: match) {
        case .checked(let name):
            Haptics.success()
            return "Habit checked for today: \(name)."
        case .alreadyDone(let name):
            return "\(name) was already checked today."
        case .notFound:
            return "No habit matching '\(match)'."
        }
    }

    private func searchNotes(_ args: [String: Any]) async -> String {
        guard let query = args["query"] as? String, !query.isEmpty else { return "Missing query." }
        let passages = await retriever.retrieve(query, scope: .focused)
        guard !passages.isEmpty else { return "No journal entries matched." }
        let formatter = DateFormatter()
        formatter.dateFormat = "d MMM yyyy"
        return passages.prefix(4).map { passage in
            "\(passage.note.displayTitle) (\(formatter.string(from: passage.note.createdAt))): \(String(passage.snippet.prefix(240)))"
        }.joined(separator: "\n")
    }
}
