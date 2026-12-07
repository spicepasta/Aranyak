//
//  TaskStore.swift
//  Aranyak
//
//  CRUD + completion for life tasks (TODAY view), mirroring HabitStore's
//  role. Views observe via @Query; mutations and the ASK prompt snapshot
//  live here.
//

import Foundation
import SwiftData
import os

@MainActor
@Observable
final class TaskStore {
    private let context: ModelContext
    private let logger = Logger(subsystem: "com.AMS.Aranyak", category: "TaskStore")

    init(context: ModelContext) {
        self.context = context
    }

    func create(title: String, area: String, due: Date?) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        context.insert(LifeTask(title: trimmed, area: area.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), due: due))
        save()
    }

    func toggleDone(_ task: LifeTask) {
        task.completedAt = task.isDone ? nil : .now
        save()
    }

    func delete(_ task: LifeTask) {
        context.delete(task)
        save()
    }

    /// Agent tool: completes the first open task whose title contains every
    /// word of `match` (case-insensitive). Returns its title, or nil.
    func completeTask(matching match: String) -> String? {
        let words = match.lowercased().split(separator: " ").map(String.init)
        guard !words.isEmpty else { return nil }
        let descriptor = FetchDescriptor<LifeTask>(sortBy: [SortDescriptor(\.createdAt)])
        let open = ((try? context.fetch(descriptor)) ?? []).filter { !$0.isDone }
        guard let task = open.first(where: { candidate in
            let title = candidate.title.lowercased()
            return words.allSatisfy { title.contains($0) }
        }) else { return nil }
        task.completedAt = .now
        save()
        return task.title
    }

    /// Open tasks for the ASK prompt - due-dated first, overdue flagged.
    func promptSnapshot(limit: Int = 10) -> [String] {
        let descriptor = FetchDescriptor<LifeTask>(sortBy: [SortDescriptor(\.createdAt)])
        let open = ((try? context.fetch(descriptor)) ?? [])
            .filter { !$0.isDone }
            .sorted { ($0.due ?? .distantFuture) < ($1.due ?? .distantFuture) }
        return open.prefix(limit).map { task in
            var parts = [task.title]
            if !task.area.isEmpty { parts.append("[\(task.area)]") }
            if let label = task.dueLabel { parts.append(task.isOverdue ? "OVERDUE (was due \(label))" : "due \(label)") }
            return parts.joined(separator: " ")
        }
    }

    private func save() {
        do {
            try context.save()
        } catch {
            logger.error("Failed to save tasks: \(error.localizedDescription, privacy: .public)")
        }
    }
}
