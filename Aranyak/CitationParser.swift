//
//  CitationParser.swift
//  Aranyak
//
//  Resolves the model's [n] citation markers to real notes. The model only
//  ever points by number; the app renders the real source. Markers are
//  renumbered into first-appearance order so the text and the source chips
//  line up, and any marker that doesn't map to a retrieved passage is dropped.
//

import Foundation

enum CitationParser {
    /// Returns the answer with citation markers renumbered (1, 2, 3… in order of
    /// appearance) and the cited note IDs in that same order.
    static func process(_ text: String, passages: [RetrievedPassage]) -> (text: String, citedNoteIDs: [UUID]) {
        guard let regex = try? NSRegularExpression(pattern: #"\[(\d+)\]"#) else {
            return (text, [])
        }

        let ns = text as NSString
        var originalToNew: [Int: Int] = [:]
        var orderedIDs: [UUID] = []
        var result = ""
        var cursor = 0

        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let fullRange = match.range
            result += ns.substring(with: NSRange(location: cursor, length: fullRange.location - cursor))
            cursor = fullRange.location + fullRange.length

            let original = Int(ns.substring(with: match.range(at: 1))) ?? -1
            guard original >= 1, original <= passages.count else {
                continue // drop a marker that points nowhere
            }

            let newNumber: Int
            if let existing = originalToNew[original] {
                newNumber = existing
            } else {
                newNumber = originalToNew.count + 1
                originalToNew[original] = newNumber
                orderedIDs.append(passages[original - 1].note.id)
            }
            result += "[\(newNumber)]"
        }

        result += ns.substring(with: NSRange(location: cursor, length: ns.length - cursor))
        return (result, orderedIDs)
    }
}
