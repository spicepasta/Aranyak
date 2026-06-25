//
//  Retriever.swift
//  Aranyak
//
//  Hybrid retrieval over notes: brute-force vector similarity (max-pooled per
//  note) fused with FTS5 BM25 keyword ranking via Reciprocal Rank Fusion.
//  Passages and vectors come from SearchIndex (GRDB); SwiftData is only touched
//  to resolve note IDs back to `Note` objects for display/grounding.
//
//  Relevance is gated *relatively* (see RelevanceGate): a note grounds an
//  answer only if its similarity stands out from the corpus baseline for this
//  query. When nothing stands out, retrieval returns empty and the caller
//  answers from general knowledge.
//

import Foundation
import SwiftData

struct RetrievalResult: Identifiable {
    let note: Note
    let score: Double
    var id: UUID { note.id }
}

/// A retrieved note plus the specific passage that matched, for grounding.
struct RetrievedPassage: Identifiable {
    let note: Note
    let snippet: String
    let score: Double
    /// Cosine similarity of the best chunk to the query — used (relative to the
    /// corpus) to gate which notes are worth grounding on.
    let similarity: Float
    var id: UUID { note.id }
}

/// Profile + thread digests fetched from the memory index for a given query.
/// Passed through to GroundedPrompt as uncited background context.
struct MemoryContext: Sendable {
    let profile: String?
    let threads: [GroundedPrompt.ThreadLine]
}

@MainActor
final class Retriever {
    private let context: ModelContext
    private let runtime: LocalModelRuntime
    private let searchIndex: SearchIndex
    private let rrfK = 60.0

    init(context: ModelContext, runtime: LocalModelRuntime, searchIndex: SearchIndex) {
        self.context = context
        self.runtime = runtime
        self.searchIndex = searchIndex
    }

    /// Fetches the memory context for a reply: the user profile + relevant threads.
    /// Broad queries get the top threads by member count; focused queries get the
    /// threads the retrieved notes belong to (falling back to top threads if none).
    func memoryContext(forNotes noteIDs: [UUID], broad: Bool) async -> MemoryContext {
        let profile = (try? await searchIndex.storedUserProfile()) ?? nil

        let threadRecords: [SearchIndex.ThreadRecord]
        if broad {
            threadRecords = (try? await searchIndex.threadsWithSummaries(limit: GroundedPrompt.maxThreadLines)) ?? []
        } else {
            let focused = (try? await searchIndex.threadsForNotes(noteIDs: noteIDs)) ?? []
            threadRecords = focused.isEmpty
                ? ((try? await searchIndex.threadsWithSummaries(limit: 3)) ?? [])
                : focused
        }

        let threads = threadRecords.compactMap { t -> GroundedPrompt.ThreadLine? in
            guard let summary = t.summary, !summary.isEmpty else { return nil }
            return GroundedPrompt.ThreadLine(title: t.title, summary: summary, stage: t.stage ?? "")
        }

        return MemoryContext(profile: profile, threads: threads)
    }

    /// Convenience for the ASK harness / eval: titles of the most relevant notes.
    func topNoteTitles(for query: String, limit: Int = 5) async -> [String] {
        await search(query, limit: limit).map { $0.note.displayTitle }
    }

    func search(_ query: String, limit: Int = 5) async -> [RetrievalResult] {
        let (results, _) = await rank(query: query, limit: limit)
        return results.map { RetrievalResult(note: $0.note, score: $0.score) }
    }

    /// Notes + their best-matching passage, scoped to the question.
    ///
    /// - `.focused`: relative-relevance gated and capped at `maxPassages`, so a
    ///   specific question grounds only on the few on-topic notes (and unrelated
    ///   notes cited earlier in the conversation don't leak back in).
    /// - `.broad`: one passage from every note (up to `maxBroadNotes`), NOT
    ///   gated, with shorter snippets — wide coverage so the model can
    ///   synthesize across the whole journal. An empty result (in either scope)
    ///   means nothing was retrievable — the caller answers generally.
    func retrieve(_ query: String, scope: QueryScope) async -> [RetrievedPassage] {
        switch scope {
        case .focused:
            let (results, corpusSimilarities) = await rank(
                query: query, limit: GroundedPrompt.maxPassages,
                snippetLimit: GroundedPrompt.snippetCharacterLimit
            )
            let threshold = RelevanceGate.threshold(forSimilarities: corpusSimilarities)
            // No vector signal: fall back to the keyword-fused order rather than
            // gating everything out.
            let kept = corpusSimilarities.isEmpty
                ? results
                : results.filter { $0.similarity >= threshold }
            return kept.map {
                RetrievedPassage(note: $0.note, snippet: $0.snippet, score: $0.score, similarity: $0.similarity)
            }

        case .broad:
            let (results, _) = await rank(
                query: query, limit: GroundedPrompt.maxBroadNotes,
                snippetLimit: GroundedPrompt.broadSnippetCharacterLimit
            )
            return results.map {
                RetrievedPassage(note: $0.note, snippet: $0.snippet, score: $0.score, similarity: $0.similarity)
            }
        }
    }

    // MARK: - Ranking

    private struct Ranked {
        let note: Note
        let score: Double
        let snippet: String
        let similarity: Float
    }

    private struct Aggregate {
        var bestSimilarity: Float
        var bestSnippet: String
    }

    /// Returns the fused, ordered results plus every candidate note's best
    /// similarity (the corpus distribution the relevance gate needs).
    private func rank(query: String, limit: Int, snippetLimit: Int = GroundedPrompt.snippetCharacterLimit) async -> (results: [Ranked], corpusSimilarities: [Float]) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ([], []) }

        let queryVector = await runtime.embed(trimmed, kind: .query)
        let chunks = (try? await searchIndex.allChunks()) ?? []
        guard !chunks.isEmpty else { return ([], []) }

        // Pull extra keyword candidates so RRF has more to fuse than we return.
        let keywordOrder = (try? await searchIndex.keywordRankedNoteIDs(
            query: trimmed, limit: max(limit * 4, 20)
        )) ?? []

        // Max-pool similarity per note, and remember the best snippet.
        var aggregates: [UUID: Aggregate] = [:]
        for chunk in chunks {
            let similarity = queryVector.map { VectorMath.dot($0, chunk.embedding) } ?? -.greatestFiniteMagnitude
            if let existing = aggregates[chunk.noteID] {
                if similarity > existing.bestSimilarity {
                    aggregates[chunk.noteID] = Aggregate(bestSimilarity: similarity, bestSnippet: chunk.text)
                }
            } else {
                aggregates[chunk.noteID] = Aggregate(bestSimilarity: similarity, bestSnippet: chunk.text)
            }
        }

        let vectorOrder: [UUID] = queryVector == nil
            ? []
            : aggregates.sorted { $0.value.bestSimilarity > $1.value.bestSimilarity }.map(\.key)
        guard !vectorOrder.isEmpty || !keywordOrder.isEmpty else { return ([], []) }

        let fused = reciprocalRankFusion([vectorOrder, keywordOrder])

        let notes = (try? context.fetch(FetchDescriptor<Note>())) ?? []
        let notesByID = Dictionary(uniqueKeysWithValues: notes.map { ($0.id, $0) })

        var results: [Ranked] = []
        for entry in fused.prefix(limit) {
            guard let note = notesByID[entry.id], let aggregate = aggregates[entry.id] else { continue }
            let similarity = aggregate.bestSimilarity.isFinite ? aggregate.bestSimilarity : 0
            results.append(Ranked(
                note: note,
                score: entry.score,
                snippet: String(aggregate.bestSnippet.prefix(snippetLimit)),
                similarity: similarity
            ))
        }

        let corpusSimilarities = queryVector == nil ? [] : aggregates.values.map(\.bestSimilarity)
        return (results, corpusSimilarities)
    }

    // MARK: - Reciprocal Rank Fusion

    private struct Fused { let id: UUID; let score: Double }

    private func reciprocalRankFusion(_ rankings: [[UUID]]) -> [Fused] {
        var scores: [UUID: Double] = [:]
        for ranking in rankings {
            for (index, id) in ranking.enumerated() {
                scores[id, default: 0] += 1.0 / (rrfK + Double(index + 1))
            }
        }
        return scores
            .map { Fused(id: $0.key, score: $0.value) }
            .sorted { $0.score > $1.score }
    }
}
