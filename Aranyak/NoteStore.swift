//
//  NoteStore.swift
//  Aranyak
//
//  The persistence seam for TELL-mode notes. Every create/update/delete goes
//  through here, which is also where the SearchIndex is kept in sync (chunk +
//  embed on write, drop on delete). Indexing writes are async because embedding
//  runs on the LocalModelRuntime actor and passages persist to GRDB.
//

import Foundation
import SwiftData
import os

@MainActor
@Observable
final class NoteStore {
    private let context: ModelContext
    private let runtime: LocalModelRuntime
    private let indexer: Indexer
    private let searchIndex: SearchIndex
    private let extractor = Extractor()
    private let logger = Logger(subsystem: "com.AMS.Aranyak", category: "NoteStore")

    /// UserDefaults flag marking that starter notes were seeded. Shared so a
    /// store reset (AranyakApp.resetLocalStores) can clear it and re-seed.
    static let didSeedDefaultsKey = "aranyak.didSeedStarterNotes"

    /// True while a full re-index is running (the embedding model changed).
    /// The UI can surface a quiet "updating your journal's memory" state.
    private(set) var isReindexing = false

    init(context: ModelContext, runtime: LocalModelRuntime, searchIndex: SearchIndex) {
        self.context = context
        self.runtime = runtime
        self.searchIndex = searchIndex
        self.indexer = Indexer(runtime: runtime, searchIndex: searchIndex)
    }

    // MARK: - Mutations

    /// Creates a note from composer text. Returns nil (and does nothing) for
    /// empty input. The title is optional; the UI derives one when absent.
    @discardableResult
    func create(title: String = "", body: String, tags: [String] = []) async -> Note? {
        let trimmedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBody.isEmpty else { return nil }

        let note = Note(
            title: title.trimmingCharacters(in: .whitespacesAndNewlines),
            body: trimmedBody,
            tags: Self.normalizeTags(tags)
        )
        context.insert(note)
        save()
        await indexer.index(id: note.id, title: note.title, body: note.body)
        enrichInBackground(note)
        return note
    }

    func update(_ note: Note, title: String, body: String, tags: [String]? = nil) async {
        note.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        note.body = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if let tags { note.tags = Self.normalizeTags(tags) }
        note.updatedAt = .now
        save()
        await indexer.index(id: note.id, title: note.title, body: note.body)
        enrichInBackground(note)
    }

    /// Trims, lowercases, de-dupes manual tags.
    private static func normalizeTags(_ tags: [String]) -> [String] {
        var seen = Set<String>()
        return tags
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    func delete(_ note: Note) async {
        let id = note.id
        context.delete(note)
        save()
        await indexer.remove(id: id)
    }

    // MARK: - Seeding & backfill

    /// Inserts starter notes once, on a genuinely empty store, the first time
    /// the app launches. Idempotent.
    func seedStarterNotesIfNeeded() async {
        let key = Self.didSeedDefaultsKey
        guard !UserDefaults.standard.bool(forKey: key) else { return }

        let isEmpty = ((try? context.fetchCount(FetchDescriptor<Note>())) ?? 0) == 0
        if isEmpty {
            for note in Note.starterNotes() {
                context.insert(note)
            }
            save()
        }
        UserDefaults.standard.set(true, forKey: key)
    }

    /// Reconciles the index with the active embedding model on launch. If the
    /// model is unchanged, only unindexed notes are backfilled. If it changed
    /// (an app update that swapped embedders, or first run), the whole corpus is
    /// re-embedded — old vectors aren't comparable to the new model's. This is
    /// the "update indexing on install" mechanism.
    func reconcileIndex() async {
        guard let notes = try? context.fetch(FetchDescriptor<Note>()) else { return }
        let activeModelID = await runtime.embeddingModelID()
        let storedModelID: String? = (try? await searchIndex.storedEmbeddingModelID()) ?? nil

        if storedModelID == activeModelID {
            await indexer.indexPending(notes: notes)
        } else {
            logger.info("embedding model changed (\(storedModelID ?? "none", privacy: .public) -> \(activeModelID, privacy: .public)); re-indexing \(notes.count) notes")
            isReindexing = true
            await indexer.reindexAll(notes: notes)
            try? await searchIndex.setEmbeddingModelID(activeModelID)
            // Tag embeddings were made by the old model — clear so they recompute.
            try? await searchIndex.clearTagEmbeddings()
            isReindexing = false
        }

        await enrichPending(notes: notes)
        await maybeConsolidateTags()
    }

    /// Runs extraction on notes that have never been enriched — seeded starter
    /// notes and any notes that predate the extraction pipeline. Idempotent via
    /// the enrichment marker; sequential to bound concurrent model use.
    private func enrichPending(notes: [Note]) async {
        let enriched = (try? await searchIndex.enrichedNoteIDs()) ?? []
        for note in notes where !enriched.contains(note.id) {
            await enrich(note)
        }
    }

    /// Number of indexed passages, for the Settings profile stats.
    func passageCount() async -> Int {
        (try? await searchIndex.passageCount()) ?? 0
    }

    // MARK: - Extraction (best-effort, after save)

    /// Fire-and-forget wrapper for the write path: the note is already saved and
    /// indexed, so extraction backfills metadata without blocking the save/UI.
    private func enrichInBackground(_ note: Note) {
        Task { [weak self] in await self?.enrich(note) }
    }

    /// Structured extraction for one note: mood/tags → SwiftData, entities +
    /// chunk types → SearchIndex, then mark enriched. A failure or an
    /// unavailable model is non-fatal (best-effort). Re-runs on edit.
    private func enrich(_ note: Note) async {
        let id = note.id
        let title = note.title
        let body = note.body
        let chunkTexts = TextChunker.chunks(title: title, body: body).map(\.text)

        guard let analysis = await extractor.analyze(title: title, body: body, chunks: chunkTexts) else { return }

        // Only set tags when the note has none — never clobber the user's manual
        // tags (or earlier ones) on a content edit. Resolve proposed tags through
        // the controlled vocabulary so synonyms collapse.
        let resolvedTags = note.tags.isEmpty ? await resolveTags(analysis.tags) : nil

        // SwiftData writes — only if the note wasn't deleted meanwhile.
        if note.modelContext != nil {
            note.mood = analysis.mood
            if let resolvedTags { note.tags = resolvedTags }
            // Auto-title an untitled note with the FM-suggested title.
            if note.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               let suggested = analysis.title, !suggested.isEmpty {
                note.title = suggested
            }
            save()
        }

        try? await searchIndex.linkEntities(noteID: id, mentions: analysis.mentions)
        if !analysis.chunkTypesByOrder.isEmpty {
            try? await searchIndex.setChunkTypes(noteID: id, typesByOrder: analysis.chunkTypesByOrder)
        }
        try? await searchIndex.markEnriched(noteID: id)
    }

    /// Snap-threshold for resolving a proposed tag to an existing one on write.
    private static let tagSnapThreshold: Float = 0.9

    private func resolveTags(_ proposed: [String]) async -> [String] {
        guard !proposed.isEmpty else { return [] }
        let embeddings = await runtime.embed(proposed)
        let proposals = zip(proposed, embeddings).map { SearchIndex.TagProposal(name: $0.0, embedding: $0.1) }
        return (try? await searchIndex.resolveTags(proposals, snapThreshold: Self.tagSnapThreshold)) ?? proposed
    }

    // MARK: - Agentic tag consolidation

    private static let lastTagConsolidationKey = "aranyak.lastTagConsolidation"
    private static let tagConsolidationInterval: TimeInterval = 24 * 60 * 60

    /// Throttled (≤ once/day) consolidation pass — merges near-duplicate tags
    /// and prunes rare/stale ones, repointing every note's tags to match.
    private func maybeConsolidateTags() async {
        let now = Date()
        let last = UserDefaults.standard.double(forKey: Self.lastTagConsolidationKey)
        if last > 0, now.timeIntervalSince1970 - last < Self.tagConsolidationInterval { return }

        guard let tags = try? await searchIndex.allTags(), !tags.isEmpty else {
            UserDefaults.standard.set(now.timeIntervalSince1970, forKey: Self.lastTagConsolidationKey)
            return
        }
        let plan = TagManager.plan(tags: tags, now: now)
        if !plan.isEmpty {
            logger.info("tag consolidation: \(plan.merges.count) merges, \(plan.pruneIDs.count) prunes")
            try? await searchIndex.applyTagConsolidation(merges: plan.merges, pruneIDs: plan.pruneIDs)
            applyTagPlanToNotes(renames: plan.renames, pruned: Set(plan.prunedNames))
        }
        UserDefaults.standard.set(now.timeIntervalSince1970, forKey: Self.lastTagConsolidationKey)
    }

    /// Repoints `Note.tags` after consolidation: rename merged tags to canonical,
    /// drop pruned ones, de-dupe.
    private func applyTagPlanToNotes(renames: [TagRename], pruned: Set<String>) {
        guard !renames.isEmpty || !pruned.isEmpty else { return }
        let renameMap = Dictionary(renames.map { ($0.from, $0.to) }, uniquingKeysWith: { first, _ in first })
        guard let notes = try? context.fetch(FetchDescriptor<Note>()) else { return }

        var changed = false
        for note in notes {
            var seen = Set<String>()
            let updated = note.tags.compactMap { tag -> String? in
                pruned.contains(tag) ? nil : (renameMap[tag] ?? tag)
            }.filter { seen.insert($0).inserted }
            if updated != note.tags {
                note.tags = updated
                changed = true
            }
        }
        if changed { save() }
    }

    // MARK: - Private

    private func save() {
        do {
            try context.save()
        } catch {
            logger.error("Failed to save note context: \(error.localizedDescription, privacy: .public)")
        }
    }
}
