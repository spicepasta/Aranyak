//
//  CalendarManager.swift
//  Aranyak
//
//  EventKit seam for GROW mode and the ASK context. EventKit surfaces every
//  calendar account already configured on the device - iCloud, Google,
//  Exchange/Outlook (where Teams meetings live) - so "sync" is the OS's job,
//  not ours, and nothing leaves the device. Events are copied into plain
//  EventItem values at the EventKit boundary so views and prompt-building
//  never hold EKEvent references.
//

import Foundation
import EventKit
import os

/// A plain value snapshot of one calendar event.
struct EventItem: Identifiable, Sendable {
    let id: String
    let title: String
    let start: Date
    let end: Date
    let isAllDay: Bool
    let calendarName: String
    let location: String?
}

@MainActor
@Observable
final class CalendarManager {
    private let store = EKEventStore()
    private let logger = Logger(subsystem: "com.AMS.Aranyak", category: "CalendarManager")

    /// Days of upcoming events shown in GROW and offered to the ASK prompt.
    static let upcomingWindowDays = 7

    private(set) var authorization: EKAuthorizationStatus = EKEventStore.authorizationStatus(for: .event)
    private(set) var upcoming: [EventItem] = []

    var isAuthorized: Bool { authorization == .fullAccess }

    /// Requests full calendar access (iOS 17+ API) and refreshes on grant.
    func requestAccess() async {
        do {
            let granted = try await store.requestFullAccessToEvents()
            authorization = EKEventStore.authorizationStatus(for: .event)
            if granted { await refresh() }
        } catch {
            authorization = EKEventStore.authorizationStatus(for: .event)
            logger.error("Calendar access request failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Reloads the upcoming-events window from every calendar on the device.
    func refresh() async {
        guard isAuthorized else { return }
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: .now)
        guard let end = calendar.date(byAdding: .day, value: Self.upcomingWindowDays, to: start) else { return }

        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        let events = store.events(matching: predicate)
            .sorted { $0.startDate < $1.startDate }

        upcoming = events.map { event in
            EventItem(
                id: event.eventIdentifier ?? UUID().uuidString,
                title: event.title ?? "Untitled",
                start: event.startDate,
                end: event.endDate,
                isAllDay: event.isAllDay,
                calendarName: event.calendar?.title ?? "Calendar",
                location: event.location?.isEmpty == false ? event.location : nil
            )
        }
    }

    /// Creates an event, resolving `calendarHint` to a calendar of choice
    /// ("google", "work", "outlook", an account name…). Returns the name of
    /// the calendar written to, or nil on failure.
    @discardableResult
    func addEvent(title: String, start: Date, end: Date, notes: String? = nil, calendarHint: String? = nil) async -> String? {
        guard isAuthorized else { return nil }
        let event = EKEvent(eventStore: store)
        event.title = title
        event.startDate = start
        event.endDate = end
        event.notes = notes
        guard let calendar = resolveCalendar(hint: calendarHint) else { return nil }
        event.calendar = calendar
        do {
            try store.save(event, span: .thisEvent)
            await refresh()
            return calendarLabel(calendar)
        } catch {
            logger.error("Failed to save event: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// Matches the user's hint against calendar titles AND account/source
    /// names - "google" matches the Google/Gmail CalDAV source, "outlook"/
    /// "teams" the Exchange source, "work" a calendar named Work. Falls back
    /// to the default calendar when nothing matches or no hint was given.
    private func resolveCalendar(hint: String?) -> EKCalendar? {
        let writable = store.calendars(for: .event).filter { $0.allowsContentModifications }
        guard let hint, !hint.isEmpty else {
            return store.defaultCalendarForNewEvents ?? writable.first
        }
        let h = hint.lowercased()
        // Common aliases: what users say vs. what the source is called on-device.
        let aliases: [String: [String]] = [
            "google": ["google", "gmail"],
            "outlook": ["outlook", "exchange", "office"],
            "teams": ["outlook", "exchange", "office"],
            "icloud": ["icloud"],
            "apple": ["icloud"]
        ]
        let needles = aliases[h] ?? [h]

        let matched = writable.first { calendar in
            let title = calendar.title.lowercased()
            let source = calendar.source?.title.lowercased() ?? ""
            return needles.contains { title.contains($0) || source.contains($0) }
        }
        return matched ?? store.defaultCalendarForNewEvents ?? writable.first
    }

    /// "Personal (Google)" - calendar plus its account, for confirmations.
    private func calendarLabel(_ calendar: EKCalendar) -> String {
        guard let source = calendar.source?.title, !source.isEmpty,
              source.lowercased() != calendar.title.lowercased() else { return calendar.title }
        return "\(calendar.title) (\(source))"
    }

    // MARK: - ASK context

    /// Compact plain-text lines describing upcoming events for the prompt,
    /// e.g. "Tue 8 Jul 14:00–15:00: Design review (Work)". Empty when not
    /// authorized - the prompt block simply doesn't appear then.
    func promptSnapshot(limit: Int = 10) -> [String] {
        guard isAuthorized else { return [] }
        return upcoming.prefix(limit).map { event in
            if event.isAllDay {
                return "\(Self.dayFormatter.string(from: event.start)) (all day): \(event.title) (\(event.calendarName))"
            }
            let day = Self.dayFormatter.string(from: event.start)
            let from = Self.timeFormatter.string(from: event.start)
            let to = Self.timeFormatter.string(from: event.end)
            return "\(day) \(from)–\(to): \(event.title) (\(event.calendarName))"
        }
    }

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "EEE d MMM"
        return formatter
    }()

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        formatter.dateStyle = .none
        return formatter
    }()
}
