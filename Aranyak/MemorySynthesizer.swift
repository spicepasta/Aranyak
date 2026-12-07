//
//  MemorySynthesizer.swift
//  Aranyak
//
//  Memory v2: synthesizes ATOMIC FACTS about the user - small second-person
//  sentences typed as identity/person/place/preference/situation/goal  - 
//  instead of thread digests + a profile paragraph. Threads stay as invisible
//  clustering; each dirty thread regenerates only ITS facts (blast-radius
//  isolation), and a global pass distills identity facts from entities +
//  recent notes.
//
//  Backend order: OpenAI mini-class structured output when the cloud tier is
//  configured (better facts, still cents), falling back to FM guided
//  generation on-device. All synthesis is off the hot path - reconcileIndex,
//  post-save fire-and-forget, or the Settings button; never the reply path.
//

import Foundation
import FoundationModels
import os

// MARK: - FM guided-generation schema (fallback backend)

@Generable
struct GMemoryFact {
    @Guide(description: "One short, specific fact about the user in second person ('You…'). Under 20 words. Only what the material clearly supports.")
    var text: String
    @Guide(description: "One of: identity, person, place, preference, situation, goal")
    var kind: String
}

@Generable
struct GMemoryFacts {
    @Guide(description: "The distinct facts supported by the material. Fewer, better facts beat many weak ones.")
    var facts: [GMemoryFact]
}

// MARK: - Synthesizer

@MainActor
final class MemorySynthesizer {
    static let maxNotesPerThread = 12
    static let bodyCharLimit = 300
    static let maxFactsPerThread = 6
    static let maxGlobalFacts = 10

    static let validKinds: Set<String> = ["identity", "person", "place", "preference", "situation", "goal", "health"]

    private let logger = Logger(subsystem: "com.AMS.Aranyak", category: "MemorySynthesizer")

    /// Cloud (mini model) or FM - either backend makes synthesis available.
    var isAvailable: Bool {
        if OpenAICloudConfig.isConfigured { return true }
        if case .available = SystemLanguageModel.default.availability { return true }
        return false
    }

    struct Fact: Sendable {
        let text: String
        let kind: String
    }

    private static let threadInstructions = """
    You distil one ongoing thread of a person's life from their journal notes \
    into a few atomic facts about them. Each fact is one short second-person \
    sentence ("You're three weeks into quitting nicotine"). Classify each as: \
    identity (who they are), person (someone in their life), place, preference \
    (likes/values/constraints like being vegetarian), situation (a current \
    state), or goal. Be faithful — only what the notes clearly support; never \
    speculate.
    """

    private static let globalInstructions = """
    You distil stable facts about a person from the people and places they \
    mention most and their recent journal titles. Each fact is one short \
    second-person sentence. Prefer identity, person, place, and preference \
    facts — durable truths, not passing states. Be faithful; never speculate.
    """

    /// Facts for one thread, from its member notes.
    func threadFacts(
        threadTitle: String,
        notes: [(title: String, date: Date, body: String)]
    ) async -> [Fact] {
        guard isAvailable, !notes.isEmpty else { return [] }

        let dateFormatter = DateFormatter()
        dateFormatter.dateStyle = .medium
        dateFormatter.timeStyle = .none

        let noteLines = notes.map { note in
            let dateStr = dateFormatter.string(from: note.date)
            let title = note.title.isEmpty ? "" : "\(note.title) — "
            return "- \(dateStr): \(title)\(String(note.body.prefix(Self.bodyCharLimit)))"
        }.joined(separator: "\n")

        let prompt = """
        Thread: \(threadTitle)

        Notes from this thread:
        \(noteLines)

        Produce at most \(Self.maxFactsPerThread) facts.
        """
        return await generate(instructions: Self.threadInstructions, prompt: prompt, cap: Self.maxFactsPerThread)
    }

    /// Corpus-wide identity facts (replaces the profile paragraph build).
    func globalFacts(
        people: [String],
        places: [String],
        recentNoteTitles: [String]
    ) async -> [Fact] {
        guard isAvailable else { return [] }

        var parts: [String] = []
        if !people.isEmpty { parts.append("Key people mentioned: \(people.joined(separator: ", "))") }
        if !places.isEmpty { parts.append("Places mentioned: \(places.joined(separator: ", "))") }
        if !recentNoteTitles.isEmpty { parts.append("Recent journal titles: \(recentNoteTitles.joined(separator: ", "))") }
        guard !parts.isEmpty else { return [] }

        let prompt = parts.joined(separator: "\n\n") + "\n\nProduce at most \(Self.maxGlobalFacts) facts."
        return await generate(instructions: Self.globalInstructions, prompt: prompt, cap: Self.maxGlobalFacts)
    }

    private static let healthInstructions = """
    You extract concrete health markers from an analysis of one medical \
    report. Each fact is one short second-person sentence carrying the marker \
    name, the value with units, whether it's low/normal/high when stated, and \
    the report's date — e.g. "Your vitamin D was 18 ng/mL (low) — blood \
    report, 13 Dec 2025". Only markers actually present in the analysis; \
    never infer diagnoses.
    """

    /// Health markers from a processed report's vision analysis. All results
    /// are forced to kind "health" regardless of what the model labels them.
    func healthFacts(reportName: String, reportDate: String, analysis: String) async -> [Fact] {
        guard isAvailable, !analysis.isEmpty else { return [] }
        let prompt = """
        Report: \(reportName), dated \(reportDate).

        Analysis:
        \(String(analysis.prefix(4_000)))

        Produce at most \(Self.maxGlobalFacts) marker facts.
        """
        let raw = await generate(instructions: Self.healthInstructions, prompt: prompt, cap: Self.maxGlobalFacts)
        return raw.map { Fact(text: $0.text, kind: "health") }
    }

    // MARK: - Backends

    private func generate(instructions: String, prompt: String, cap: Int) async -> [Fact] {
        if OpenAICloudConfig.isConfigured {
            if let facts = await cloudFacts(instructions: instructions, prompt: prompt) {
                return sanitize(facts, cap: cap)
            }
            // fall through to FM on cloud failure
        }
        return sanitize(await fmFacts(instructions: instructions, prompt: prompt), cap: cap)
    }

    private func sanitize(_ facts: [Fact], cap: Int) -> [Fact] {
        facts
            .map { Fact(text: $0.text.trimmingCharacters(in: .whitespacesAndNewlines),
                        kind: Self.validKinds.contains($0.kind.lowercased()) ? $0.kind.lowercased() : "situation") }
            .filter { !$0.text.isEmpty }
            .prefix(cap)
            .map { $0 }
    }

    /// OpenAI structured output (json_schema, strict) on the mini model.
    private func cloudFacts(instructions: String, prompt: String) async -> [Fact]? {
        guard let key = OpenAICloudConfig.apiKey, !key.isEmpty else { return nil }

        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/chat/completions")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 45
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let schema: [String: Any] = [
            "type": "object",
            "properties": [
                "facts": [
                    "type": "array",
                    "items": [
                        "type": "object",
                        "properties": [
                            "text": ["type": "string"],
                            "kind": ["type": "string", "enum": Array(Self.validKinds)]
                        ],
                        "required": ["text", "kind"],
                        "additionalProperties": false
                    ]
                ]
            ],
            "required": ["facts"],
            "additionalProperties": false
        ]
        let body: [String: Any] = [
            "model": OpenAICloudConfig.synthesisModel,
            "messages": [
                ["role": "system", "content": instructions],
                ["role": "user", "content": prompt]
            ],
            "response_format": [
                "type": "json_schema",
                "json_schema": ["name": "memory_facts", "strict": true, "schema": schema]
            ]
        ]

        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                logger.warning("Cloud fact synthesis failed with status \(http.statusCode)")
                return nil
            }
            struct Completion: Decodable {
                struct Choice: Decodable {
                    struct Message: Decodable { let content: String? }
                    let message: Message
                }
                let choices: [Choice]
            }
            struct Payload: Decodable {
                struct Item: Decodable { let text: String; let kind: String }
                let facts: [Item]
            }
            guard let content = try JSONDecoder().decode(Completion.self, from: data).choices.first?.message.content,
                  let payloadData = content.data(using: .utf8) else { return nil }
            let payload = try JSONDecoder().decode(Payload.self, from: payloadData)
            return payload.facts.map { Fact(text: $0.text, kind: $0.kind) }
        } catch {
            logger.warning("Cloud fact synthesis failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// FM guided generation - the on-device fallback backend.
    private func fmFacts(instructions: String, prompt: String) async -> [Fact] {
        guard case .available = SystemLanguageModel.default.availability else { return [] }
        let session = LanguageModelSession(instructions: instructions)
        do {
            let response = try await session.respond(to: prompt, generating: GMemoryFacts.self)
            return response.content.facts.map { Fact(text: $0.text, kind: $0.kind) }
        } catch {
            logger.error("FM fact synthesis failed: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }
}
