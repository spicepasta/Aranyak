//
//  Habit.swift
//  Aranyak
//
//  Habit tracking (GROW mode). Two SwiftData models: the habit itself and a
//  per-day completion log. Additive to the schema - SwiftData's lightweight
//  migration creates the new tables without touching existing notes/chats.
//  Days are normalized to startOfDay so "done today" is a simple date match.
//

import Foundation
import SwiftData

@Model
final class Habit {
    /// Stable identifier, independent of SwiftData's PersistentIdentifier,
    /// so the ASK context and future features can reference habits durably.
    @Attribute(.unique) var id: UUID
    var name: String
    /// SF Symbol name shown on the habit row.
    var icon: String
    var createdAt: Date
    /// Soft delete: archived habits keep their history but leave the daily list.
    var archivedAt: Date?

    @Relationship(deleteRule: .cascade, inverse: \HabitLog.habit)
    var logs: [HabitLog]

    init(
        id: UUID = UUID(),
        name: String,
        icon: String = "leaf.fill",
        createdAt: Date = .now,
        archivedAt: Date? = nil,
        logs: [HabitLog] = []
    ) {
        self.id = id
        self.name = name
        self.icon = icon
        self.createdAt = createdAt
        self.archivedAt = archivedAt
        self.logs = logs
    }
}

@Model
final class HabitLog {
    @Attribute(.unique) var id: UUID
    /// The day this completion belongs to, normalized to startOfDay.
    var day: Date
    var habit: Habit?

    init(id: UUID = UUID(), day: Date, habit: Habit? = nil) {
        self.id = id
        self.day = Calendar.current.startOfDay(for: day)
        self.habit = habit
    }
}

// MARK: - Derived state

extension Habit {
    var isArchived: Bool { archivedAt != nil }

    /// Whether the habit was completed on the given day.
    func isDone(on day: Date = .now) -> Bool {
        let target = Calendar.current.startOfDay(for: day)
        return logs.contains { $0.day == target }
    }

    /// Consecutive completed days ending today (or yesterday, if today isn't
    /// logged yet - an unbroken streak shouldn't read as 0 mid-morning).
    var streak: Int {
        let calendar = Calendar.current
        let doneDays = Set(logs.map { calendar.startOfDay(for: $0.day) })
        guard !doneDays.isEmpty else { return 0 }

        var cursor = calendar.startOfDay(for: .now)
        if !doneDays.contains(cursor) {
            // Today not logged yet - a streak through yesterday still counts.
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: cursor) else { return 0 }
            cursor = yesterday
        }

        var count = 0
        while doneDays.contains(cursor) {
            count += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: cursor) else { break }
            cursor = previous
        }
        return count
    }

    /// Completion flags for the trailing 7 days (oldest first), for the
    /// week-dots strip on the habit row.
    var lastSevenDays: [Bool] {
        let calendar = Calendar.current
        let doneDays = Set(logs.map { calendar.startOfDay(for: $0.day) })
        let today = calendar.startOfDay(for: .now)
        return (0..<7).reversed().compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: -offset, to: today) else { return nil }
            return doneDays.contains(day)
        }
    }

    /// The SF Symbols offered in the habit editor.
    static let iconChoices = [
        "leaf.fill", "figure.run", "book.fill", "drop.fill", "moon.zzz.fill",
        "brain.head.profile", "fork.knife", "dumbbell.fill", "pencil",
        "sun.max.fill", "heart.fill", "wind"
    ]
}
