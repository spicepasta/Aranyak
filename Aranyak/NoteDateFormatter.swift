//
//  NoteDateFormatter.swift
//  Aranyak
//
//  Relative, human timestamps for note cards. Formatters are expensive to
//  build, so they're created once and reused.
//

import Foundation

enum NoteDateFormatter {
    private static let time = make("h:mm a")
    private static let weekday = make("EEE")
    private static let monthDay = make("MMM d")
    private static let monthDayYear = make("MMM d, yyyy")

    private static func make(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.dateFormat = format
        return formatter
    }

    /// "8:14 AM" today, "Yesterday", a weekday within the last week,
    /// "Jun 9" this year, or "Jun 9, 2025" otherwise.
    static func relative(_ date: Date, now: Date = .now) -> String {
        let calendar = Calendar.current

        if calendar.isDateInToday(date) { return time.string(from: date) }
        if calendar.isDateInYesterday(date) { return "Yesterday" }

        if let days = calendar.dateComponents([.day], from: date, to: now).day,
           (0..<7).contains(days) {
            return weekday.string(from: date)
        }

        if calendar.isDate(date, equalTo: now, toGranularity: .year) {
            return monthDay.string(from: date)
        }
        return monthDayYear.string(from: date)
    }
}
