//
//  HabitStore.swift
//  Aranyak
//
//  CRUD + daily toggling for habits (GROW mode). Views observe habits
//  reactively via @Query; this store owns the mutations so save/error
//  handling lives in one place - mirroring NoteStore's role for notes.
//

import Foundation
import SwiftData
import os

@MainActor
@Observable
final class HabitStore {
    private let context: ModelContext
    private let logger = Logger(subsystem: "com.AMS.Aranyak", category: "HabitStore")

    init(context: ModelContext) {
        self.context = context
    }

    // MARK: - CRUD

    func create(name: String, icon: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        context.insert(Habit(name: trimmed, icon: icon))
        save()
    }

    func update(_ habit: Habit, name: String, icon: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        habit.name = trimmed
        habit.icon = icon
        save()
    }

    func archive(_ habit: Habit) {
        habit.archivedAt = .now
        save()
    }

    func delete(_ habit: Habit) {
        context.delete(habit)  // cascade removes its logs
        save()
    }

    // MARK: - Daily log

    /// Flips today's completion for the habit. Idempotent per day: toggling
    /// on twice can't create duplicate logs.
    func toggleToday(_ habit: Habit) {
        let today = Calendar.current.startOfDay(for: .now)
        if let existing = habit.logs.first(where: { $0.day == today }) {
            context.delete(existing)
        } else {
            context.insert(HabitLog(day: today, habit: habit))
        }
        save()
    }

    // MARK: - Agent tool

    enum CheckResult {
        case checked(String)
        case alreadyDone(String)
        case notFound
    }

    /// Agent tool: checks off today's completion for the habit whose name
    /// contains every word of `match`. Idempotent - never unchecks.
    func checkToday(matching match: String) -> CheckResult {
        let words = match.lowercased().split(separator: " ").map(String.init)
        guard !words.isEmpty else { return .notFound }
        let descriptor = FetchDescriptor<Habit>(sortBy: [SortDescriptor(\.createdAt)])
        let habits = ((try? context.fetch(descriptor)) ?? []).filter { !$0.isArchived }
        guard let habit = habits.first(where: { candidate in
            let name = candidate.name.lowercased()
            return words.allSatisfy { name.contains($0) }
        }) else { return .notFound }
        if habit.isDone() { return .alreadyDone(habit.name) }
        context.insert(HabitLog(day: .now, habit: habit))
        save()
        return .checked(habit.name)
    }

    // MARK: - ASK context

    /// A compact plain-text snapshot of active habits for the ASK prompt  - 
    /// name, today's status, and streak. Empty when there are no habits.
    func promptSnapshot() -> [String] {
        let descriptor = FetchDescriptor<Habit>(sortBy: [SortDescriptor(\.createdAt)])
        let habits = ((try? context.fetch(descriptor)) ?? []).filter { !$0.isArchived }
        return habits.map { habit in
            let status = habit.isDone() ? "done today" : "not done today"
            let streak = habit.streak
            let streakText = streak > 0 ? ", \(streak)-day streak" : ""
            return "\(habit.name): \(status)\(streakText)"
        }
    }

    // MARK: - Private

    private func save() {
        do {
            try context.save()
        } catch {
            logger.error("Failed to save habits: \(error.localizedDescription, privacy: .public)")
        }
    }
}
