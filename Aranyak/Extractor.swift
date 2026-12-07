//
//  Extractor.swift
//  Aranyak
//
//  Pulls structured metadata out of a note after it's saved: entities (with a
//  disambiguating descriptor so "cousin Dave" and "Dave from school" stay
//  distinct), a one-word mood, topical tags, and a fact/reflection/event label
//  per passage.
//
//  Primary path is Foundation Models *guided generation* (@Generable), which
//  guarantees valid structured output - better suited to extraction than free
//  text, and it leaves the heavier Gemma engine free for answering. When FM
//  isn't available (e.g. the simulator, or an ineligible device), it falls back
//  to NLTagger named-entity recognition: person/place/organization names only,
//  no descriptor, no mood/tags - better than nothing, fully offline.
//

import Foundation
import FoundationModels
import NaturalLanguage
import os

/// The plain, Sendable result the pipeline persists.
struct ExtractedAnalysis: Sendable {
    var title: String?
    var mood: String?
    var tags: [String]
    var mentions: [SearchIndex.EntityMention]
    var chunkTypesByOrder: [Int: String]
}

// MARK: - Guided-generation schema

@Generable
enum GEntityType {
    case person, food, medication, place, organization, other
}

@Generable
enum GChunkKind {
    case fact, reflection, event
}

@Generable
struct GEntity {
    @Guide(description: "The name exactly as written, e.g. Dave, coffee, ibuprofen.")
    var name: String
    var type: GEntityType
    @Guide(description: "A short qualifier distinguishing same-named people or things, e.g. 'cousin', 'from school', 'coworker'. Empty string if there is none.")
    var descriptor: String
}

@Generable
struct GChunkLabel {
    @Guide(description: "The 0-based index of the passage being labeled.")
    var index: Int
    var kind: GChunkKind
}

@Generable
struct GNoteAnalysis {
    @Guide(description: "A short 2–4 word title summarizing the entry (e.g. 'Trek packing list', 'Morning reflection'). Empty string if unclear.")
    var title: String
    @Guide(description: "One lowercase word for the dominant mood if clearly expressed (e.g. anxious, calm, hopeful). Empty string if none.")
    var mood: String
    @Guide(description: "Up to 5 short lowercase topical tags.", .maximumCount(5))
    var tags: [String]
    var entities: [GEntity]
    var chunkLabels: [GChunkLabel]
}

// MARK: - Extractor

@MainActor
final class Extractor {
    private let logger = Logger(subsystem: "com.AMS.Aranyak", category: "Extractor")

    var isAvailable: Bool {
        if case .available = SystemLanguageModel.default.availability { return true }
        return false
    }

    func analyze(title: String, body: String, chunks: [String]) async -> ExtractedAnalysis? {
        let text = title.isEmpty ? body : "\(title)\n\(body)"
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }

        if isAvailable {
            do {
                return try await analyzeWithModel(text: text, chunks: chunks)
            } catch {
                logger.error("FM extraction failed: \(error.localizedDescription, privacy: .public); using NER fallback")
                return nerFallback(text: body)
            }
        }
        return nerFallback(text: body)
    }

    // MARK: - Foundation Models

    private func analyzeWithModel(text: String, chunks: [String]) async throws -> ExtractedAnalysis {
        let session = LanguageModelSession(
            instructions: """
            You extract structured metadata from a single personal journal entry. \
            Identify entities mentioned (people, foods, medications, places, \
            organizations) and give each a short descriptor that distinguishes \
            same-named ones (e.g. 'cousin' vs 'from school'). Classify each \
            numbered passage as fact, reflection, or event. Detect a one-word \
            mood and a few topical tags. Be conservative — never invent details \
            that aren't in the entry.
            """
        )

        var prompt = "Entry:\n\(text)\n\nPassages:\n"
        for (index, chunk) in chunks.enumerated() {
            prompt += "[\(index)] \(chunk)\n"
        }

        let response = try await session.respond(to: prompt, generating: GNoteAnalysis.self)
        let analysis = response.content

        let mentions = analysis.entities.map {
            SearchIndex.EntityMention(name: $0.name, type: Self.label($0.type), descriptor: $0.descriptor)
        }

        var typesByOrder: [Int: String] = [:]
        for label in analysis.chunkLabels where label.index >= 0 && label.index < chunks.count {
            typesByOrder[label.index] = Self.label(label.kind)
        }

        let mood = analysis.mood.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = analysis.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return ExtractedAnalysis(
            title: title.isEmpty ? nil : String(title.prefix(60)),
            mood: mood.isEmpty ? nil : mood,
            tags: analysis.tags,
            mentions: mentions,
            chunkTypesByOrder: typesByOrder
        )
    }

    private static func label(_ type: GEntityType) -> String {
        switch type {
        case .person: "person"
        case .food: "food"
        case .medication: "medication"
        case .place: "place"
        case .organization: "organization"
        case .other: "other"
        }
    }

    private static func label(_ kind: GChunkKind) -> String {
        switch kind {
        case .fact: "fact"
        case .reflection: "reflection"
        case .event: "event"
        }
    }

    // MARK: - NER fallback (offline)

    private func nerFallback(text: String) -> ExtractedAnalysis {
        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = text
        let options: NLTagger.Options = [.omitWhitespace, .omitPunctuation, .joinNames]

        var mentions: [SearchIndex.EntityMention] = []
        tagger.enumerateTags(
            in: text.startIndex..<text.endIndex,
            unit: .word,
            scheme: .nameType,
            options: options
        ) { tag, range in
            let type: String?
            switch tag {
            case .personalName: type = "person"
            case .placeName: type = "place"
            case .organizationName: type = "organization"
            default: type = nil
            }
            if let type {
                mentions.append(SearchIndex.EntityMention(name: String(text[range]), type: type, descriptor: ""))
            }
            return true
        }

        return ExtractedAnalysis(title: nil, mood: nil, tags: [], mentions: mentions, chunkTypesByOrder: [:])
    }
}
