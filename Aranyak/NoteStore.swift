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
    private let synthesizer = MemorySynthesizer()
    private let logger = Logger(subsystem: "com.AMS.Aranyak", category: "NoteStore")

    /// UserDefaults flag marking that starter notes were seeded. Shared so a
    /// store reset (AranyakApp.resetLocalStores) can clear it and re-seed.
    static let didSeedDefaultsKey = "aranyak.didSeedStarterNotes"

    /// True while a full re-index is running (the embedding model changed).
    private(set) var isReindexing = false

    /// True while the memory layer (thread clustering) is being built or rebuilt.
    /// The UI overlays a loading screen during this phase to prevent confusing
    /// "no threads yet" states while the initial pass is still running.
    private(set) var isBuildingMemory = false

    private static let threadingThreshold: Float = 0.55
    private static let threadingSecondaryThreshold: Float = 0.62
    private static let threadSummaryMinMembers = 2
    private static let threadSummaryPerLaunchCap = 8
    static let profileMinIntervalSeconds: TimeInterval = 10 * 60
    private static let profileMaxThreads = 12
    private static let profileMaxEntities = 12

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
        try? await searchIndex.removeNoteFromThreads(noteID: id)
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
        let notesByID = Dictionary(uniqueKeysWithValues: notes.map { ($0.id, $0) })
        let activeModelID = await runtime.embeddingModelID()
        let storedModelID: String? = (try? await searchIndex.storedEmbeddingModelID()) ?? nil

        if storedModelID == activeModelID {
            await indexer.indexPending(notes: notes)
        } else {
            logger.info("embedding model changed (\(storedModelID ?? "none", privacy: .public) -> \(activeModelID, privacy: .public)); re-indexing \(notes.count) notes")
            isReindexing = true
            await indexer.reindexAll(notes: notes)
            try? await searchIndex.setEmbeddingModelID(activeModelID)
            try? await searchIndex.clearTagEmbeddings()
            isReindexing = false
        }

        await enrichPending(notes: notes)
        await maybeConsolidateTags()

        isBuildingMemory = true
        let didRederive = await reconcileThreads(notes: notes)
        await summarizeDirtyThreads(notesByID: notesByID)
        await rebuildUserProfileIfNeeded(notesByID: notesByID, force: didRederive)
        isBuildingMemory = false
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

    /// Number of life-threads in the derived index, for the Settings profile.
    func threadCount() async -> Int {
        (try? await searchIndex.threadCount()) ?? 0
    }

    // MARK: - Thread clustering

    /// Assigns a note to one or two life-threads based on its embedding.
    /// Called from enrich (after indexing) and from reconcileThreads (backfill).
    /// No-ops if the note has no vectors yet.
    private func threadNote(_ note: Note) async {
        guard let vector = try? await searchIndex.noteVector(noteID: note.id) else { return }
        let titleHint = note.tags.first ?? ""
        try? await searchIndex.assignNote(
            noteID: note.id,
            vector: vector,
            titleHint: titleHint,
            threshold: Self.threadingThreshold,
            secondaryThreshold: Self.threadingSecondaryThreshold
        )
    }

    /// Fold-in: ensures all notes are threaded under the current memory scheme.
    /// If the stored scheme version is stale (or missing), wipes threads and
    /// re-derives the entire corpus. Otherwise only threads notes not yet seen.
    /// Returns true when a full re-derive occurred (signals profile needs rebuild).
    @discardableResult
    private func reconcileThreads(notes: [Note]) async -> Bool {
        let storedVersion = (try? await searchIndex.storedMemorySchemeVersion()) ?? nil
        if storedVersion != SearchIndex.currentMemorySchemeVersion {
            logger.info("memory scheme changed; re-threading \(notes.count) notes")
            try? await searchIndex.removeAllThreads()
            try? await searchIndex.clearUserProfile()
            for note in notes { await threadNote(note) }
            try? await searchIndex.setMemorySchemeVersion(SearchIndex.currentMemorySchemeVersion)
            return true
        } else {
            let alreadyThreaded = (try? await searchIndex.threadedNoteIDs()) ?? []
            let pending = notes.filter { !alreadyThreaded.contains($0.id) }
            if !pending.isEmpty {
                logger.info("threading \(pending.count) new/unthreaded notes")
                for note in pending { await threadNote(note) }
            }
            return false
        }
    }

    /// FM pass over dirty threads: writes a summary, stage, and cleaned title for
    /// each. Capped per launch so a large corpus doesn't block the loading screen.
    private func summarizeDirtyThreads(notesByID: [UUID: Note], cap: Int? = nil) async {
        guard synthesizer.isAvailable else { return }
        let limit = cap ?? Self.threadSummaryPerLaunchCap
        let dirty = (try? await searchIndex.dirtyThreads(minMembers: Self.threadSummaryMinMembers, limit: limit)) ?? []
        guard !dirty.isEmpty else { return }
        logger.info("summarizing \(dirty.count) dirty threads")

        let dateFormatter = DateFormatter()
        dateFormatter.dateStyle = .medium
        dateFormatter.timeStyle = .none

        for thread in dirty {
            let noteIDs = (try? await searchIndex.notesForThread(
                threadID: thread.id,
                limit: MemorySynthesizer.maxNotesPerThread
            )) ?? []

            let noteTuples = noteIDs
                .compactMap { notesByID[$0] }
                .sorted { $0.createdAt > $1.createdAt }
                .map { (title: $0.title, date: $0.createdAt, body: $0.body) }

            guard let digest = await synthesizer.summarize(
                threadTitle: thread.title,
                notes: noteTuples
            ) else { continue }

            try? await searchIndex.setThreadDigest(
                threadID: thread.id,
                title: digest.title,
                summary: digest.summary,
                stage: digest.stage
            )
        }
    }

    /// Rebuilds the distilled user profile from thread summaries + top entities.
    /// Throttled by `profileMinIntervalSeconds` unless `force` is true.
    private func rebuildUserProfileIfNeeded(notesByID: [UUID: Note], force: Bool) async {
        guard synthesizer.isAvailable else { return }
        if !force {
            if let builtAt = try? await searchIndex.userProfileBuiltAt() {
                if Date().timeIntervalSince(builtAt) < Self.profileMinIntervalSeconds { return }
            }
        }

        let threads = (try? await searchIndex.threadsWithSummaries(limit: Self.profileMaxThreads)) ?? []
        let threadTuples = threads.compactMap { t -> (title: String, summary: String, stage: String)? in
            guard let summary = t.summary, !summary.isEmpty else { return nil }
            return (title: t.title, summary: summary, stage: t.stage ?? "")
        }
        guard !threadTuples.isEmpty else { return }

        let people = ((try? await searchIndex.topEntities(types: ["person"], limit: Self.profileMaxEntities)) ?? []).map(\.name)
        let places = ((try? await searchIndex.topEntities(types: ["place"], limit: Self.profileMaxEntities)) ?? []).map(\.name)
        let recentTitles = notesByID.values
            .sorted { $0.createdAt > $1.createdAt }
            .prefix(10)
            .map { $0.displayTitle }

        guard let profile = await synthesizer.buildProfile(
            threads: threadTuples,
            people: people,
            places: places,
            recentNoteTitles: Array(recentTitles)
        ) else { return }

        try? await searchIndex.setUserProfile(profile)
        logger.info("user profile rebuilt (\(profile.count) chars)")
    }

    // MARK: - Public memory accessors

    func userProfile() async -> String? {
        (try? await searchIndex.storedUserProfile()) ?? nil
    }

    func activeThreadDigests(limit: Int = 12) async -> [(title: String, summary: String, stage: String)] {
        let threads = (try? await searchIndex.threadsWithSummaries(limit: limit)) ?? []
        return threads.compactMap { t in
            guard let summary = t.summary, !summary.isEmpty else { return nil }
            return (title: t.title, summary: summary, stage: t.stage ?? "")
        }
    }

    /// Manual entry point for the Settings "Rebuild memory" button.
    /// Runs the full synthesis pass behind the loading overlay.
    func rebuildMemoryNow() async {
        guard let notes = try? context.fetch(FetchDescriptor<Note>()) else { return }
        let notesByID = Dictionary(uniqueKeysWithValues: notes.map { ($0.id, $0) })
        isBuildingMemory = true
        // Re-thread any notes that slipped through, then summarize ALL dirty threads.
        await reconcileThreads(notes: notes)
        await summarizeDirtyThreads(notesByID: notesByID, cap: nil)
        await rebuildUserProfileIfNeeded(notesByID: notesByID, force: true)
        isBuildingMemory = false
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

        // Thread the note after tags are resolved (so titleHint can use a tag).
        if let note = try? context.fetch(FetchDescriptor<Note>()).first(where: { $0.id == id }) {
            await threadNote(note)
            // Fire-and-forget: summarize the note's dirty threads so a write → ask
            // loop sees updated summaries without needing a relaunch.
            Task { [weak self] in
                guard let self else { return }
                let threadIDs = (try? await searchIndex.threadIDs(forNote: id)) ?? []
                guard !threadIDs.isEmpty else { return }
                let allNotes = (try? context.fetch(FetchDescriptor<Note>())) ?? []
                let notesByID = Dictionary(uniqueKeysWithValues: allNotes.map { ($0.id, $0) })
                // Only summarize threads the note was placed into that are dirty
                // and meet the minimum member count.
                let dirty = (try? await searchIndex.dirtyThreads(
                    minMembers: Self.threadSummaryMinMembers,
                    limit: threadIDs.count
                )) ?? []
                let relevant = dirty.filter { threadIDs.contains($0.id) }
                for thread in relevant {
                    let noteIDsForThread = (try? await searchIndex.notesForThread(
                        threadID: thread.id,
                        limit: MemorySynthesizer.maxNotesPerThread
                    )) ?? []
                    let noteTuples = noteIDsForThread
                        .compactMap { notesByID[$0] }
                        .sorted { $0.createdAt > $1.createdAt }
                        .map { (title: $0.title, date: $0.createdAt, body: $0.body) }
                    guard let digest = await synthesizer.summarize(
                        threadTitle: thread.title,
                        notes: noteTuples
                    ) else { continue }
                    try? await searchIndex.setThreadDigest(
                        threadID: thread.id,
                        title: digest.title,
                        summary: digest.summary,
                        stage: digest.stage
                    )
                }
            }
        }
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
