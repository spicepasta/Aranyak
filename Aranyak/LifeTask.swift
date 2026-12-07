//
//  LifeTask.swift
//  Aranyak
//
//  A task in the life spine (TODAY view). Named LifeTask because `Task` is
//  Swift concurrency. Additive SwiftData model - lightweight migration.
//  `area` is a free-form label ("work", "uni", "wedding"…) that seeds the
//  future areas/projects hierarchy without committing to schema for it yet.
//

import Foundation
import SwiftData

@Model
final class LifeTask {
    @Attribute(.unique) var id: UUID
    var title: String
    var area: String
    var due: Date?
    var completedAt: Date?
    var createdAt: Date

    init(
        id: UUID = UUID(),
        title: String,
        area: String = "",
        due: Date? = nil,
        completedAt: Date? = nil,
        createdAt: Date = .now
    ) {
        self.id = id
        self.title = title
        self.area = area
        self.due = due
        self.completedAt = completedAt
        self.createdAt = createdAt
    }
}

extension LifeTask {
    var isDone: Bool { completedAt != nil }

    var isOverdue: Bool {
        guard let due, completedAt == nil else { return false }
        return due < Calendar.current.startOfDay(for: .now)
    }

    /// "Today", "Tomorrow", "Tue 14 Jul", or nil when no due date.
    var dueLabel: String? {
        guard let due else { return nil }
        let calendar = Calendar.current
        if calendar.isDateInToday(due) { return "Today" }
        if calendar.isDateInTomorrow(due) { return "Tomorrow" }
        let formatter = DateFormatter()
        formatter.dateFormat = "EEE d MMM"
        return formatter.string(from: due)
    }
}
