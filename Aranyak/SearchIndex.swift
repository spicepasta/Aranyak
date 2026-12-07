//
//  SearchIndex.swift
//  Aranyak
//
//  The retrieval store, backed by GRDB (SQLite). This is where note passages
//  and their embeddings now live - migrated OUT of SwiftData so the vector
//  math and keyword search run off the SwiftData main context, and so FTS5
//  (which SwiftData can't express) gives us real BM25 keyword ranking.
//
//  SwiftData remains the source of truth for note *content*; this index is a
//  shadow keyed by the note's stable UUID. NoteStore keeps the two in sync on
//  every write, and a launch backfill reconciles anything missing.
//
//  Thread-safe and Sendable: a GRDB DatabaseQueue serializes all access, and
//  every method is async, so MainActor callers never block on disk I/O.
//

import Foundation
import GRDB
import NaturalLanguage
import os

/// One indexed passage: which note it belongs to, its order, text, and vector.
struct IndexedChunk: Sendable {
    let noteID: UUID
    let order: Int
    let text: String
    let embedding: [Float]
}

final class SearchIndex: Sendable {
    private let dbQueue: DatabaseQueue

    /// In-memory cache of every indexed chunk, guarded by a lock (the class
    /// stays Sendable). Decoding all embeddings from SQLite on EVERY query
    /// was pure repeated work - notes rarely change mid-conversation. nil =
    /// cold; chunk-mutating writes invalidate; the next allChunks() re-reads.
    private let chunkCache = OSAllocatedUnfairLock<[IndexedChunk]?>(initialState: nil)

    private func invalidateChunkCache() {
        chunkCache.withLock { $0 = nil }
    }

    /// Opens (creating if needed) the index database at `url` and runs migrations.
    init(url: URL) throws {
        dbQueue = try DatabaseQueue(path: url.path)
        try Self.migrator.migrate(dbQueue)
    }

    private init(queue: DatabaseQueue) throws {
        dbQueue = queue
        try Self.migrator.migrate(dbQueue)
    }

    /// An in-memory index for previews and tests.
    static func inMemory() throws -> SearchIndex {
        try SearchIndex(queue: DatabaseQueue())
    }

    /// The on-disk location: Application Support/search.sqlite, excluded from
    /// iCloud backup (it's a rebuildable derivative of the notes).
    static func defaultURL() throws -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        var url = base.appendingPathComponent("search.sqlite")
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
        return url
    }

    // MARK: - Schema

    private static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1-chunks-fts") { db in
            try db.execute(sql: """
                CREATE TABLE chunk (
                    id INTEGER PRIMARY KEY,
                    note_id TEXT NOT NULL,
                    ord INTEGER NOT NULL,
                    text TEXT NOT NULL,
                    embedding BLOB NOT NULL
                );
                """)
            try db.execute(sql: "CREATE INDEX idx_chunk_note ON chunk(note_id);")

            // External-content FTS5 over chunk text, kept in sync by triggers.
            try db.execute(sql: """
                CREATE VIRTUAL TABLE chunk_fts USING fts5(
                    text,
                    content='chunk',
                    content_rowid='id'
                );
                """)
            try db.execute(sql: """
                CREATE TRIGGER chunk_ai AFTER INSERT ON chunk BEGIN
                    INSERT INTO chunk_fts(rowid, text) VALUES (new.id, new.text);
                END;
                """)
            try db.execute(sql: """
                CREATE TRIGGER chunk_ad AFTER DELETE ON chunk BEGIN
                    INSERT INTO chunk_fts(chunk_fts, rowid, text) VALUES('delete', old.id, old.text);
                END;
                """)
            try db.execute(sql: """
                CREATE TRIGGER chunk_au AFTER UPDATE ON chunk BEGIN
                    INSERT INTO chunk_fts(chunk_fts, rowid, text) VALUES('delete', old.id, old.text);
                    INSERT INTO chunk_fts(rowid, text) VALUES (new.id, new.text);
                END;
                """)
        }
        migrator.registerMigration("v2-index-meta") { db in
            // Key/value store for index-level metadata - notably the embedding
            // model that produced the current vectors.
            try db.execute(sql: """
                CREATE TABLE index_meta (
                    key TEXT PRIMARY KEY,
                    value TEXT NOT NULL
                );
                """)
        }
        migrator.registerMigration("v3-entities") { db in
            // Per-chunk classification (fact / reflection / event), nullable
            // until extraction runs.
            try db.execute(sql: "ALTER TABLE chunk ADD COLUMN chunk_type TEXT")

            // Extracted entities. Identity is (name, type, descriptor) compared
            // case-insensitively, so "Dave (cousin)" and "Dave (from school)"
            // are distinct rows - the disambiguation requirement.
            try db.execute(sql: """
                CREATE TABLE entity (
                    id INTEGER PRIMARY KEY,
                    name TEXT NOT NULL,
                    type TEXT NOT NULL,
                    descriptor TEXT NOT NULL DEFAULT ''
                );
                """)
            try db.execute(sql: "CREATE UNIQUE INDEX uq_entity ON entity(lower(name), type, lower(descriptor));")

            // Which notes mention which entities (many-to-many).
            try db.execute(sql: """
                CREATE TABLE note_entity (
                    note_id TEXT NOT NULL,
                    entity_id INTEGER NOT NULL,
                    PRIMARY KEY (note_id, entity_id)
                );
                """)
            try db.execute(sql: "CREATE INDEX idx_note_entity_entity ON note_entity(entity_id);")
        }
        migrator.registerMigration("v4-enrichment") { db in
            // Tracks which notes have had extraction run, so the backfill is
            // idempotent and a note with genuinely no entities isn't re-processed
            // on every launch.
            try db.execute(sql: """
                CREATE TABLE note_enrichment (
                    note_id TEXT PRIMARY KEY
                );
                """)
        }
        migrator.registerMigration("v5-tags") { db in
            // The controlled tag vocabulary. `norm` (lowercased name) is the
            // exact-match key; `embedding` powers synonym snapping; `uses` and
            // `updated_at` drive the agentic consolidation/prune pass.
            try db.execute(sql: """
                CREATE TABLE tag (
                    id INTEGER PRIMARY KEY,
                    name TEXT NOT NULL,
                    norm TEXT NOT NULL UNIQUE,
                    embedding BLOB,
                    uses INTEGER NOT NULL DEFAULT 0,
                    updated_at REAL NOT NULL DEFAULT 0
                );
                """)
        }
        migrator.registerMigration("v6-threads") { db in
            // Life-thread tables. `thread` holds one cluster (centroid = the
            // incremental normalized mean of member note vectors). `note_thread`
            // links notes to their threads (many-to-many, so a note can belong
            // to two related threads). `dirty` flags threads whose LLM summary
            // needs updating - the summarizer pass (Phase B) reads this.
            try db.execute(sql: """
                CREATE TABLE thread (
                    id TEXT PRIMARY KEY,
                    title TEXT NOT NULL DEFAULT '',
                    centroid BLOB NOT NULL,
                    member_count INTEGER NOT NULL DEFAULT 0,
                    summary TEXT,
                    stage TEXT,
                    dirty INTEGER NOT NULL DEFAULT 1,
                    created_at REAL NOT NULL,
                    updated_at REAL NOT NULL
                );
                """)
            try db.execute(sql: """
                CREATE TABLE note_thread (
                    note_id TEXT NOT NULL,
                    thread_id TEXT NOT NULL,
                    PRIMARY KEY (note_id, thread_id)
                );
                """)
            try db.execute(sql: "CREATE INDEX idx_note_thread_thread ON note_thread(thread_id);")
        }
        migrator.registerMigration("v7-memory-facts") { db in
            // Atomic memory facts (memory v2). One short second-person fact per
            // row, individually retrievable, deduped, and forgettable.
            // `suppressed = 1` rows are tombstones: hidden from every read AND
            // they block near-duplicate re-entry forever (the embedding stays
            // so the upsert gate can match rewordings).
            try db.execute(sql: """
                CREATE TABLE memory_fact (
                    id TEXT PRIMARY KEY,
                    text TEXT NOT NULL,
                    kind TEXT NOT NULL,
                    source TEXT NOT NULL,
                    source_id TEXT,
                    embedding BLOB,
                    confidence REAL NOT NULL DEFAULT 0.8,
                    created_at REAL NOT NULL,
                    updated_at REAL NOT NULL,
                    suppressed INTEGER NOT NULL DEFAULT 0
                );
                """)
            try db.execute(sql: "CREATE INDEX idx_memory_fact_source ON memory_fact(source, source_id);")
        }
        return migrator
    }

    // MARK: - Enrichment tracking

    func markEnriched(noteID: UUID) async throws {
        try await dbQueue.write { db in
            try db.execute(
                sql: "INSERT OR IGNORE INTO note_enrichment (note_id) VALUES (?)",
                arguments: [noteID.uuidString]
            )
        }
    }

    func enrichedNoteIDs() async throws -> Set<UUID> {
        try await dbQueue.read { db in
            let rows = try Row.fetchAll(db, sql: "SELECT note_id FROM note_enrichment")
            return Set(rows.compactMap { UUID(uuidString: $0["note_id"]) })
        }
    }

    // MARK: - Index metadata (embedding model stamp + memory scheme version)

    private static let embeddingModelKey = "embedding_model_id"
    private static let memorySchemeVersionKey = "memory_scheme_version"

    /// The current memory scheme version. Bump this whenever the thread
    /// clustering algorithm or schema changes in a way that requires old notes
    /// to be re-threaded from scratch. (2 = memory v2: atomic facts replace
    /// the profile paragraph + thread digests.)
    static let currentMemorySchemeVersion = 2

    func storedEmbeddingModelID() async throws -> String? {
        try await dbQueue.read { db in
            try String.fetchOne(
                db,
                sql: "SELECT value FROM index_meta WHERE key = ?",
                arguments: [Self.embeddingModelKey]
            )
        }
    }

    func setEmbeddingModelID(_ id: String) async throws {
        try await dbQueue.write { db in
            try db.execute(
                sql: "INSERT OR REPLACE INTO index_meta (key, value) VALUES (?, ?)",
                arguments: [Self.embeddingModelKey, id]
            )
        }
    }

    func storedMemorySchemeVersion() async throws -> Int? {
        try await dbQueue.read { db in
            guard let value = try String.fetchOne(
                db,
                sql: "SELECT value FROM index_meta WHERE key = ?",
                arguments: [Self.memorySchemeVersionKey]
            ) else { return nil }
            return Int(value)
        }
    }

    func setMemorySchemeVersion(_ version: Int) async throws {
        try await dbQueue.write { db in
            try db.execute(
                sql: "INSERT OR REPLACE INTO index_meta (key, value) VALUES (?, ?)",
                arguments: [Self.memorySchemeVersionKey, String(version)]
            )
        }
    }

    /// Drops every passage - used before a full re-index when the embedding
    /// model changes (old vectors aren't comparable to new ones). Entities and
    /// links are independent of the embedding model, so they're left intact.
    func removeAllChunks() async throws {
        try await dbQueue.write { db in
            try db.execute(sql: "DELETE FROM chunk")
        }
        invalidateChunkCache()
    }

    // MARK: - Extraction results (entities, chunk types)

    /// An extracted mention to resolve + link. Identity is (name, type,
    /// descriptor), case-insensitive.
    struct EntityMention: Sendable {
        let name: String
        let type: String
        let descriptor: String
    }

    /// Resolves each mention to an entity (find-or-create) and links it to the
    /// note, replacing the note's previous links. Distinct descriptors for the
    /// same name produce distinct entities (e.g. cousin Dave vs Dave from school).
    func linkEntities(noteID: UUID, mentions: [EntityMention]) async throws {
        let key = noteID.uuidString
        try await dbQueue.write { db in
            try db.execute(sql: "DELETE FROM note_entity WHERE note_id = ?", arguments: [key])
            for mention in mentions {
                let name = mention.name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { continue }
                let type = mention.type
                let descriptor = mention.descriptor.trimmingCharacters(in: .whitespacesAndNewlines)

                let existingID = try Int64.fetchOne(db, sql: """
                    SELECT id FROM entity
                    WHERE lower(name) = ? AND type = ? AND lower(descriptor) = ?
                    """, arguments: [name.lowercased(), type, descriptor.lowercased()])

                let entityID: Int64
                if let existingID {
                    entityID = existingID
                } else {
                    try db.execute(
                        sql: "INSERT INTO entity (name, type, descriptor) VALUES (?, ?, ?)",
                        arguments: [name, type, descriptor]
                    )
                    entityID = db.lastInsertedRowID
                }
                try db.execute(
                    sql: "INSERT OR IGNORE INTO note_entity (note_id, entity_id) VALUES (?, ?)",
                    arguments: [key, entityID]
                )
            }
        }
    }

    /// Sets the classification for a note's chunks, addressed by their order.
    func setChunkTypes(noteID: UUID, typesByOrder: [Int: String]) async throws {
        let key = noteID.uuidString
        try await dbQueue.write { db in
            for (order, type) in typesByOrder {
                try db.execute(
                    sql: "UPDATE chunk SET chunk_type = ? WHERE note_id = ? AND ord = ?",
                    arguments: [type, key, order]
                )
            }
        }
    }

    /// Note IDs linked to an entity whose name matches (case-insensitive) - the
    /// hook a retrieval pre-filter will use (query mentions "coffee" → these notes).
    func noteIDs(forEntityName name: String) async throws -> Set<UUID> {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return [] }
        return try await dbQueue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT DISTINCT ne.note_id AS note_id
                FROM note_entity ne
                JOIN entity e ON e.id = ne.entity_id
                WHERE lower(e.name) = ?
                """, arguments: [trimmed])
            return Set(rows.compactMap { UUID(uuidString: $0["note_id"]) })
        }
    }

    // MARK: - Writes

    /// Replaces all chunks for a note (delete-then-insert), so re-indexing an
    /// edited note never leaves stale passages behind.
    func replaceChunks(noteID: UUID, chunks: [(order: Int, text: String, embedding: [Float])]) async throws {
        let key = noteID.uuidString
        try await dbQueue.write { db in
            try db.execute(sql: "DELETE FROM chunk WHERE note_id = ?", arguments: [key])
            for chunk in chunks {
                try db.execute(
                    sql: "INSERT INTO chunk (note_id, ord, text, embedding) VALUES (?, ?, ?, ?)",
                    arguments: [key, chunk.order, chunk.text, Self.encode(chunk.embedding)]
                )
            }
        }
        invalidateChunkCache()
    }

    func deleteChunks(noteID: UUID) async throws {
        let key = noteID.uuidString
        try await dbQueue.write { db in
            try db.execute(sql: "DELETE FROM chunk WHERE note_id = ?", arguments: [key])
            try db.execute(sql: "DELETE FROM note_entity WHERE note_id = ?", arguments: [key])
            try db.execute(sql: "DELETE FROM note_enrichment WHERE note_id = ?", arguments: [key])
        }
        invalidateChunkCache()
    }

    // MARK: - Reads

    /// Note IDs that already have at least one indexed chunk - used by the
    /// launch backfill to find notes that still need indexing.
    func indexedNoteIDs() async throws -> Set<UUID> {
        try await dbQueue.read { db in
            let rows = try Row.fetchAll(db, sql: "SELECT DISTINCT note_id FROM chunk")
            return Set(rows.compactMap { UUID(uuidString: $0["note_id"]) })
        }
    }

    func passageCount() async throws -> Int {
        try await dbQueue.read { db in
            try Int.fetchOne(db, sql: "SELECT count(*) FROM chunk") ?? 0
        }
    }

    /// All chunks, for in-memory vector ranking + snippet selection. Served
    /// from the chunk cache between writes; cold reads hit SQLite once. Past
    /// ~10k vectors this is where an ANN index (sqlite-vec) slots in.
    func allChunks() async throws -> [IndexedChunk] {
        if let cached = chunkCache.withLock({ $0 }) { return cached }
        let chunks: [IndexedChunk] = try await dbQueue.read { db in
            let rows = try Row.fetchAll(db, sql: "SELECT note_id, ord, text, embedding FROM chunk")
            return rows.compactMap { row in
                guard let id = UUID(uuidString: row["note_id"]) else { return nil }
                let data: Data = row["embedding"]
                return IndexedChunk(noteID: id, order: row["ord"], text: row["text"], embedding: Self.decode(data))
            }
        }
        chunkCache.withLock { $0 = chunks }
        return chunks
    }

    /// FTS5 keyword ranking: note IDs best-first by bm25 (lower = better),
    /// de-duplicated to the best-scoring chunk per note.
    func keywordRankedNoteIDs(query: String, limit: Int) async throws -> [UUID] {
        guard let match = Self.ftsQuery(query) else { return [] }
        return try await dbQueue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT c.note_id AS note_id, MIN(bm25(chunk_fts)) AS rank
                FROM chunk_fts
                JOIN chunk c ON c.id = chunk_fts.rowid
                WHERE chunk_fts MATCH ?
                GROUP BY c.note_id
                ORDER BY rank ASC
                LIMIT ?
                """, arguments: [match, limit])
            return rows.compactMap { UUID(uuidString: $0["note_id"]) }
        }
    }

    // MARK: - Tags (controlled vocabulary)

    /// A tag proposed by extraction, with its embedding for synonym snapping.
    struct TagProposal: Sendable {
        let name: String
        let embedding: [Float]?
    }

    /// A canonical tag row.
    struct TagRecord: Sendable, Identifiable {
        let id: Int64
        let name: String
        let norm: String
        let embedding: [Float]?
        let uses: Int
        let updatedAt: Date
    }

    /// One consolidation step: fold `dropIDs` into `keepID`.
    struct TagMerge: Sendable {
        let keepID: Int64
        let dropIDs: [Int64]
        let addedUses: Int
    }

    /// Resolves proposed tags to canonical names: exact normalized match →
    /// reuse; else snap to the nearest existing tag with cosine ≥ threshold;
    /// else create. Bumps `uses`. Returns the canonical names (deduped, in order).
    func resolveTags(_ proposals: [TagProposal], snapThreshold: Float) async throws -> [String] {
        let now = Date().timeIntervalSince1970
        return try await dbQueue.write { db -> [String] in
            struct Existing { let id: Int64; let name: String; let norm: String; let embedding: [Float]? }
            var existing = try Row.fetchAll(db, sql: "SELECT id, name, norm, embedding FROM tag").map { row -> Existing in
                let data: Data? = row["embedding"]
                return Existing(id: row["id"], name: row["name"], norm: row["norm"], embedding: data.map { Self.decode($0) })
            }
            var byNorm = Dictionary(existing.map { ($0.norm, $0) }, uniquingKeysWith: { first, _ in first })

            var canonical: [String] = []
            for proposal in proposals {
                let name = proposal.name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { continue }
                let norm = name.lowercased()

                if let hit = byNorm[norm] {
                    try db.execute(sql: "UPDATE tag SET uses = uses + 1, updated_at = ? WHERE id = ?", arguments: [now, hit.id])
                    if hit.embedding == nil, let embedding = proposal.embedding {
                        try db.execute(sql: "UPDATE tag SET embedding = ? WHERE id = ?", arguments: [Self.encode(embedding), hit.id])
                    }
                    canonical.append(hit.name)
                    continue
                }

                if let embedding = proposal.embedding {
                    var best: (name: String, id: Int64, score: Float)?
                    for candidate in existing {
                        guard let candidateEmbedding = candidate.embedding, candidateEmbedding.count == embedding.count else { continue }
                        let score = VectorMath.dot(embedding, candidateEmbedding)
                        if best == nil || score > best!.score { best = (candidate.name, candidate.id, score) }
                    }
                    if let best, best.score >= snapThreshold {
                        try db.execute(sql: "UPDATE tag SET uses = uses + 1, updated_at = ? WHERE id = ?", arguments: [now, best.id])
                        canonical.append(best.name)
                        continue
                    }
                }

                try db.execute(
                    sql: "INSERT INTO tag (name, norm, embedding, uses, updated_at) VALUES (?, ?, ?, 1, ?)",
                    arguments: [name, norm, proposal.embedding.map { Self.encode($0) }, now]
                )
                let inserted = Existing(id: db.lastInsertedRowID, name: name, norm: norm, embedding: proposal.embedding)
                existing.append(inserted)
                byNorm[norm] = inserted
                canonical.append(name)
            }

            // De-dupe preserving order.
            var seen = Set<String>()
            return canonical.filter { seen.insert($0).inserted }
        }
    }

    func allTags() async throws -> [TagRecord] {
        try await dbQueue.read { db in
            try Row.fetchAll(db, sql: "SELECT id, name, norm, embedding, uses, updated_at FROM tag").map { row in
                let data: Data? = row["embedding"]
                return TagRecord(
                    id: row["id"],
                    name: row["name"],
                    norm: row["norm"],
                    embedding: data.map { Self.decode($0) },
                    uses: row["uses"],
                    updatedAt: Date(timeIntervalSince1970: row["updated_at"])
                )
            }
        }
    }

    /// Applies the agentic plan: fold merged tags into their canonical, then
    /// delete pruned tags.
    func applyTagConsolidation(merges: [TagMerge], pruneIDs: [Int64]) async throws {
        guard !merges.isEmpty || !pruneIDs.isEmpty else { return }
        try await dbQueue.write { db in
            for merge in merges {
                if merge.addedUses > 0 {
                    try db.execute(sql: "UPDATE tag SET uses = uses + ? WHERE id = ?", arguments: [merge.addedUses, merge.keepID])
                }
                for dropID in merge.dropIDs {
                    try db.execute(sql: "DELETE FROM tag WHERE id = ?", arguments: [dropID])
                }
            }
            for id in pruneIDs {
                try db.execute(sql: "DELETE FROM tag WHERE id = ?", arguments: [id])
            }
        }
    }

    /// Clears tag embeddings - called when the embedding model changes, since
    /// vectors from different models aren't comparable. They recompute on next use.
    func clearTagEmbeddings() async throws {
        try await dbQueue.write { db in
            try db.execute(sql: "UPDATE tag SET embedding = NULL")
        }
    }

    // MARK: - Thread clustering (life-threads)

    struct ThreadRecord: Sendable, Identifiable {
        let id: UUID
        let title: String
        let centroid: [Float]
        let memberCount: Int
        let summary: String?
        let stage: String?
        let dirty: Bool
        let updatedAt: Date
    }

    /// Returns the average L2-normalized embedding of all chunks for a note,
    /// or nil if the note has no chunks yet.
    func noteVector(noteID: UUID) async throws -> [Float]? {
        let key = noteID.uuidString
        let embeddings = try await dbQueue.read { db -> [[Float]] in
            let rows = try Row.fetchAll(db, sql: "SELECT embedding FROM chunk WHERE note_id = ?", arguments: [key])
            return rows.map { Self.decode($0["embedding"] as Data) }
        }
        guard !embeddings.isEmpty else { return nil }
        guard embeddings.count > 1 else { return embeddings[0] }

        let dim = embeddings[0].count
        var mean = [Float](repeating: 0, count: dim)
        for vec in embeddings {
            guard vec.count == dim else { continue }
            for i in 0..<dim { mean[i] += vec[i] }
        }
        let n = Float(embeddings.count)
        for i in 0..<dim { mean[i] /= n }
        return VectorMath.normalized(mean)
    }

    /// Assigns a note to one or two life-threads via incremental cosine clustering.
    /// All reads + writes happen in a single serialized write transaction.
    /// Returns the number of threads the note was linked to.
    @discardableResult
    func assignNote(
        noteID: UUID,
        vector: [Float],
        titleHint: String,
        threshold: Float,
        secondaryThreshold: Float
    ) async throws -> Int {
        let key = noteID.uuidString
        let now = Date().timeIntervalSince1970

        return try await dbQueue.write { db -> Int in
            // Clear prior memberships so a re-thread on edit is clean.
            try db.execute(sql: "DELETE FROM note_thread WHERE note_id = ?", arguments: [key])

            // Load all existing threads to find the closest centroid.
            struct Candidate { let id: String; let centroid: [Float]; let count: Int }
            let candidates = try Row.fetchAll(db, sql: "SELECT id, centroid, member_count FROM thread").compactMap { row -> Candidate? in
                let data: Data = row["centroid"]
                let centroid = Self.decode(data)
                guard centroid.count == vector.count else { return nil }
                return Candidate(id: row["id"], centroid: centroid, count: row["member_count"])
            }

            // Sort by cosine score descending (dot == cosine for L2-normalized).
            let scored = candidates
                .map { (candidate: $0, score: VectorMath.dot(vector, $0.centroid)) }
                .sorted { $0.score > $1.score }

            var linked: [String] = []

            // Primary: link to closest thread at or above threshold.
            if let best = scored.first, best.score >= threshold {
                let tid = best.candidate.id
                let newCount = best.candidate.count + 1
                let newCentroid = Self.encode(
                    VectorMath.normalized(
                        zip(best.candidate.centroid, vector).map { ($0.0 * Float(best.candidate.count) + $0.1) / Float(newCount) }
                    )
                )
                try db.execute(
                    sql: "UPDATE thread SET centroid = ?, member_count = ?, dirty = 1, updated_at = ? WHERE id = ?",
                    arguments: [newCentroid, newCount, now, tid]
                )
                try db.execute(
                    sql: "INSERT OR IGNORE INTO note_thread (note_id, thread_id) VALUES (?, ?)",
                    arguments: [key, tid]
                )
                linked.append(tid)

                // Secondary: also link a second thread if its score clears the higher bar.
                if let second = scored.dropFirst().first, second.score >= secondaryThreshold, second.candidate.id != tid {
                    let sid = second.candidate.id
                    let sCount = second.candidate.count + 1
                    let sCentroid = Self.encode(
                        VectorMath.normalized(
                            zip(second.candidate.centroid, vector).map { ($0.0 * Float(second.candidate.count) + $0.1) / Float(sCount) }
                        )
                    )
                    try db.execute(
                        sql: "UPDATE thread SET centroid = ?, member_count = ?, dirty = 1, updated_at = ? WHERE id = ?",
                        arguments: [sCentroid, sCount, now, sid]
                    )
                    try db.execute(
                        sql: "INSERT OR IGNORE INTO note_thread (note_id, thread_id) VALUES (?, ?)",
                        arguments: [key, sid]
                    )
                    linked.append(sid)
                }
            } else {
                // No close enough thread - start a new one.
                let tid = UUID().uuidString
                try db.execute(
                    sql: "INSERT INTO thread (id, title, centroid, member_count, dirty, created_at, updated_at) VALUES (?, ?, ?, 1, 1, ?, ?)",
                    arguments: [tid, titleHint, Self.encode(vector), now, now]
                )
                try db.execute(
                    sql: "INSERT OR IGNORE INTO note_thread (note_id, thread_id) VALUES (?, ?)",
                    arguments: [key, tid]
                )
                linked.append(tid)
            }

            return linked.count
        }
    }

    /// Removes a deleted note from all its threads, decrements member counts,
    /// and prunes now-empty threads.
    func removeNoteFromThreads(noteID: UUID) async throws {
        let key = noteID.uuidString
        try await dbQueue.write { db in
            let threadIDs = try String.fetchAll(
                db,
                sql: "SELECT thread_id FROM note_thread WHERE note_id = ?",
                arguments: [key]
            )
            try db.execute(sql: "DELETE FROM note_thread WHERE note_id = ?", arguments: [key])
            for tid in threadIDs {
                try db.execute(
                    sql: "UPDATE thread SET member_count = member_count - 1 WHERE id = ?",
                    arguments: [tid]
                )
            }
            try db.execute(sql: "DELETE FROM thread WHERE member_count <= 0")
        }
    }

    /// Note IDs that already belong to at least one thread (used by reconcileIndex
    /// to skip notes that are already threaded).
    func threadedNoteIDs() async throws -> Set<UUID> {
        try await dbQueue.read { db in
            let rows = try Row.fetchAll(db, sql: "SELECT DISTINCT note_id FROM note_thread")
            return Set(rows.compactMap { UUID(uuidString: $0["note_id"]) })
        }
    }

    func threadCount() async throws -> Int {
        try await dbQueue.read { db in
            try Int.fetchOne(db, sql: "SELECT count(*) FROM thread") ?? 0
        }
    }

    /// Wipes all thread data - called when the memory scheme version changes
    /// so notes are re-clustered from scratch with the new algorithm.
    func removeAllThreads() async throws {
        try await dbQueue.write { db in
            try db.execute(sql: "DELETE FROM note_thread")
            try db.execute(sql: "DELETE FROM thread")
        }
    }

    // MARK: - Thread digests (Phase B)

    /// Threads that need FM summarization: dirty, with enough members to judge intent.
    func dirtyThreads(minMembers: Int, limit: Int) async throws -> [ThreadRecord] {
        try await dbQueue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT id, title, centroid, member_count, summary, stage, dirty, updated_at
                FROM thread
                WHERE dirty = 1 AND member_count >= ?
                ORDER BY member_count DESC, updated_at DESC
                LIMIT ?
                """, arguments: [minMembers, limit])
            return rows.compactMap { Self.decodeThread($0) }
        }
    }

    /// Note IDs that are members of a given thread, capped to avoid huge FM prompts.
    func notesForThread(threadID: UUID, limit: Int) async throws -> [UUID] {
        try await dbQueue.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: "SELECT note_id FROM note_thread WHERE thread_id = ? LIMIT ?",
                arguments: [threadID.uuidString, limit]
            )
            return rows.compactMap { UUID(uuidString: $0["note_id"]) }
        }
    }

    /// Writes the FM-generated digest back and clears dirty. Only updates the title
    /// when the model returned a non-empty one (keeps the tag-hint title otherwise).
    func setThreadDigest(threadID: UUID, title: String, summary: String, stage: String) async throws {
        let now = Date().timeIntervalSince1970
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        try await dbQueue.write { db in
            if trimmedTitle.isEmpty {
                try db.execute(
                    sql: "UPDATE thread SET summary = ?, stage = ?, dirty = 0, updated_at = ? WHERE id = ?",
                    arguments: [summary, stage, now, threadID.uuidString]
                )
            } else {
                try db.execute(
                    sql: "UPDATE thread SET title = ?, summary = ?, stage = ?, dirty = 0, updated_at = ? WHERE id = ?",
                    arguments: [trimmedTitle, summary, stage, now, threadID.uuidString]
                )
            }
        }
    }

    /// Threads that already have a summary - used to build the user profile and
    /// to populate the prompt memory block.
    func threadsWithSummaries(limit: Int) async throws -> [ThreadRecord] {
        try await dbQueue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT id, title, centroid, member_count, summary, stage, dirty, updated_at
                FROM thread
                WHERE summary IS NOT NULL AND summary <> ''
                ORDER BY member_count DESC, updated_at DESC
                LIMIT ?
                """, arguments: [limit])
            return rows.compactMap { Self.decodeThread($0) }
        }
    }

    /// Threads that the given notes belong to and that already have summaries.
    /// Used for focused-scope prompt wiring (threads of the retrieved notes).
    func threadsForNotes(noteIDs: [UUID]) async throws -> [ThreadRecord] {
        guard !noteIDs.isEmpty else { return [] }
        let keys = noteIDs.map { $0.uuidString }
        let placeholders = keys.map { _ in "?" }.joined(separator: ", ")
        return try await dbQueue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT DISTINCT t.id, t.title, t.centroid, t.member_count,
                       t.summary, t.stage, t.dirty, t.updated_at
                FROM thread t
                JOIN note_thread nt ON nt.thread_id = t.id
                WHERE nt.note_id IN (\(placeholders))
                  AND t.summary IS NOT NULL AND t.summary <> ''
                ORDER BY t.member_count DESC, t.updated_at DESC
                """, arguments: StatementArguments(keys))
            return rows.compactMap { Self.decodeThread($0) }
        }
    }

    /// Thread IDs for a single note - used by the post-save fire-and-forget
    /// summarizer to know which threads to re-summarize after a note is enriched.
    func threadIDs(forNote noteID: UUID) async throws -> [UUID] {
        try await dbQueue.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: "SELECT thread_id FROM note_thread WHERE note_id = ?",
                arguments: [noteID.uuidString]
            )
            return rows.compactMap { UUID(uuidString: $0["thread_id"]) }
        }
    }

    // MARK: - User profile (Phase B)

    private static let userProfileKey = "user_profile"
    private static let userProfileBuiltAtKey = "user_profile_built_at"

    func storedUserProfile() async throws -> String? {
        try await dbQueue.read { db in
            try String.fetchOne(
                db,
                sql: "SELECT value FROM index_meta WHERE key = ?",
                arguments: [Self.userProfileKey]
            )
        }
    }

    /// Writes the profile text and records the build timestamp atomically.
    func setUserProfile(_ text: String) async throws {
        let now = String(Date().timeIntervalSince1970)
        try await dbQueue.write { db in
            try db.execute(
                sql: "INSERT OR REPLACE INTO index_meta (key, value) VALUES (?, ?)",
                arguments: [Self.userProfileKey, text]
            )
            try db.execute(
                sql: "INSERT OR REPLACE INTO index_meta (key, value) VALUES (?, ?)",
                arguments: [Self.userProfileBuiltAtKey, now]
            )
        }
    }

    func userProfileBuiltAt() async throws -> Date? {
        let raw = try await dbQueue.read { db in
            try String.fetchOne(
                db,
                sql: "SELECT value FROM index_meta WHERE key = ?",
                arguments: [Self.userProfileBuiltAtKey]
            )
        }
        guard let raw, let epoch = TimeInterval(raw) else { return nil }
        return Date(timeIntervalSince1970: epoch)
    }

    func clearUserProfile() async throws {
        try await dbQueue.write { db in
            try db.execute(
                sql: "DELETE FROM index_meta WHERE key IN (?, ?)",
                arguments: [Self.userProfileKey, Self.userProfileBuiltAtKey]
            )
        }
    }

    // Throttle stamp for the global fact pass (memory v2).
    private static let globalFactsBuiltAtKey = "global_facts_built_at"

    func globalFactsBuiltAt() async throws -> Date? {
        let raw = try await dbQueue.read { db in
            try String.fetchOne(
                db,
                sql: "SELECT value FROM index_meta WHERE key = ?",
                arguments: [Self.globalFactsBuiltAtKey]
            )
        }
        guard let raw, let epoch = TimeInterval(raw) else { return nil }
        return Date(timeIntervalSince1970: epoch)
    }

    func setGlobalFactsBuiltAt() async throws {
        let now = String(Date().timeIntervalSince1970)
        try await dbQueue.write { db in
            try db.execute(
                sql: "INSERT OR REPLACE INTO index_meta (key, value) VALUES (?, ?)",
                arguments: [Self.globalFactsBuiltAtKey, now]
            )
        }
    }

    /// Most-mentioned entities of the given types - used to seed the profile
    /// with key people and places from the corpus.
    func topEntities(types: [String], limit: Int) async throws -> [(name: String, type: String, count: Int)] {
        guard !types.isEmpty else { return [] }
        let placeholders = types.map { _ in "?" }.joined(separator: ", ")
        return try await dbQueue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT e.name, e.type, COUNT(*) AS mention_count
                FROM note_entity ne
                JOIN entity e ON e.id = ne.entity_id
                WHERE e.type IN (\(placeholders))
                GROUP BY e.id
                ORDER BY mention_count DESC
                LIMIT ?
                """, arguments: StatementArguments(types + [limit]))
            return rows.map { (name: $0["name"], type: $0["type"], count: $0["mention_count"]) }
        }
    }

    // MARK: - Memory facts (memory v2)

    /// One atomic memory fact. `embedding` is nil when the embedder failed at
    /// write time - such facts surface only via the identity core, never by
    /// vector match.
    struct FactRecord: Sendable, Identifiable {
        let id: UUID
        let text: String
        let kind: String
        let source: String
        let sourceID: UUID?
        let embedding: [Float]?
        let updatedAt: Date
    }

    /// Kinds that never decay and always ride in the identity core.
    static let identityCoreKinds = ["identity", "preference"]
    /// Gate thresholds: a candidate this close to a tombstone is dropped; this
    /// close to a live fact updates it in place instead of inserting.
    static let factTombstoneThreshold: Float = 0.85
    static let factDedupThreshold: Float = 0.88
    static let maxLiveFacts = 200

    /// One candidate fact for the upsert gate.
    struct FactCandidate: Sendable {
        let text: String
        let kind: String
        let source: String       // "thread" | "global" | "declared"
        let sourceID: UUID?      // owning thread when source == "thread"
    }

    /// The upsert gate (one transaction). Per candidate, in order:
    ///  1. tombstone match  → drop (forgets win forever)
    ///  2. live dedup match → update that row in place (stable id)
    ///  3. insert
    /// Then, for each thread that contributed candidates, live facts of that
    /// thread NOT matched/inserted this round are deleted - a thread owns its
    /// facts and re-synthesis replaces them. Finally the live-cap evicts the
    /// oldest non-identity facts.
    func upsertFacts(_ candidates: [FactCandidate], embeddings: [[Float]?]) async throws {
        guard !candidates.isEmpty else { return }
        try await dbQueue.write { db in
            struct Existing {
                let id: String
                let suppressed: Bool
                let embedding: [Float]?
            }
            let rows = try Row.fetchAll(db, sql: "SELECT id, suppressed, embedding FROM memory_fact")
            let existing = rows.map { row -> Existing in
                let data: Data? = row["embedding"]
                return Existing(id: row["id"], suppressed: (row["suppressed"] as Int) == 1, embedding: data.map { Self.decode($0) })
            }

            let now = Date().timeIntervalSince1970
            var touchedIDs: Set<String> = []
            var threadIDs: Set<String> = []

            for (index, candidate) in candidates.enumerated() {
                let text = candidate.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                if candidate.source == "thread", let tid = candidate.sourceID { threadIDs.insert(tid.uuidString) }

                let vector = index < embeddings.count ? embeddings[index] : nil

                var bestLive: (id: String, score: Float)?
                var hitTombstone = false
                if let vector {
                    for row in existing {
                        guard let other = row.embedding else { continue }
                        let score = VectorMath.dot(vector, other)
                        if row.suppressed {
                            if score >= Self.factTombstoneThreshold { hitTombstone = true; break }
                        } else if score >= Self.factDedupThreshold {
                            if bestLive == nil || score > bestLive!.score { bestLive = (row.id, score) }
                        }
                    }
                }
                if hitTombstone { continue }

                if let hit = bestLive {
                    try db.execute(
                        sql: "UPDATE memory_fact SET text = ?, kind = ?, source = ?, source_id = ?, updated_at = ? WHERE id = ?",
                        arguments: [text, candidate.kind, candidate.source, candidate.sourceID?.uuidString, now, hit.id]
                    )
                    touchedIDs.insert(hit.id)
                } else {
                    let id = UUID().uuidString
                    try db.execute(
                        sql: """
                        INSERT INTO memory_fact (id, text, kind, source, source_id, embedding, confidence, created_at, updated_at, suppressed)
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 0)
                        """,
                        arguments: [id, text, candidate.kind, candidate.source, candidate.sourceID?.uuidString,
                                    vector.map { Self.encode($0) }, candidate.source == "declared" ? 1.0 : 0.8, now, now]
                    )
                    touchedIDs.insert(id)
                }
            }

            // Thread ownership: re-synthesis replaces a thread's unmatched facts.
            for threadID in threadIDs {
                let placeholders = touchedIDs.map { _ in "?" }.joined(separator: ", ")
                let sql = touchedIDs.isEmpty
                    ? "DELETE FROM memory_fact WHERE source = 'thread' AND source_id = ? AND suppressed = 0"
                    : "DELETE FROM memory_fact WHERE source = 'thread' AND source_id = ? AND suppressed = 0 AND id NOT IN (\(placeholders))"
                try db.execute(sql: sql, arguments: StatementArguments([threadID] + Array(touchedIDs)))
            }

            // Live cap: evict oldest non-identity facts beyond the ceiling.
            let liveCount = try Int.fetchOne(db, sql: "SELECT count(*) FROM memory_fact WHERE suppressed = 0") ?? 0
            if liveCount > Self.maxLiveFacts {
                let kindPlaceholders = Self.identityCoreKinds.map { _ in "?" }.joined(separator: ", ")
                try db.execute(sql: """
                    DELETE FROM memory_fact WHERE id IN (
                        SELECT id FROM memory_fact
                        WHERE suppressed = 0 AND kind NOT IN (\(kindPlaceholders)) AND source <> 'declared'
                        ORDER BY updated_at ASC
                        LIMIT ?
                    )
                    """, arguments: StatementArguments(Self.identityCoreKinds + [liveCount - Self.maxLiveFacts]))
            }
        }
    }

    /// The prompt's memory: the identity core (always on) + top-K facts by
    /// vector match against the query. Pure read - nothing here touches a model.
    func relevantFacts(queryVector: [Float]?, k: Int) async throws -> [FactRecord] {
        let all = try await liveFacts(limit: Self.maxLiveFacts)

        let corePlaceholder = Set(Self.identityCoreKinds)
        let core = all
            .filter { corePlaceholder.contains($0.kind) }
            .sorted { $0.updatedAt > $1.updatedAt }
            .prefix(5)

        guard let queryVector else {
            let recent = all.filter { fact in !core.contains(where: { $0.id == fact.id }) }
                .sorted { $0.updatedAt > $1.updatedAt }
                .prefix(k)
            return Array(core) + Array(recent)
        }

        let matched = all
            .filter { fact in !core.contains(where: { $0.id == fact.id }) }
            .compactMap { fact -> (FactRecord, Float)? in
                guard let embedding = fact.embedding else { return nil }
                return (fact, VectorMath.dot(queryVector, embedding))
            }
            .sorted { $0.1 > $1.1 }
            .prefix(k)
            .map(\.0)

        return Array(core) + matched
    }

    /// All live facts, newest first - the Settings "What Aranyak knows" list.
    func liveFacts(limit: Int) async throws -> [FactRecord] {
        try await dbQueue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT id, text, kind, source, source_id, embedding, updated_at
                FROM memory_fact WHERE suppressed = 0
                ORDER BY updated_at DESC LIMIT ?
                """, arguments: [limit])
            return rows.compactMap { row -> FactRecord? in
                guard let id = UUID(uuidString: row["id"]) else { return nil }
                let data: Data? = row["embedding"]
                let sourceID: String? = row["source_id"]
                return FactRecord(
                    id: id, text: row["text"], kind: row["kind"], source: row["source"],
                    sourceID: sourceID.flatMap(UUID.init(uuidString:)),
                    embedding: data.map { Self.decode($0) },
                    updatedAt: Date(timeIntervalSince1970: row["updated_at"])
                )
            }
        }
    }

    func liveFactCount() async throws -> Int {
        try await dbQueue.read { db in
            try Int.fetchOne(db, sql: "SELECT count(*) FROM memory_fact WHERE suppressed = 0") ?? 0
        }
    }

    /// "Forget this": tombstones the fact. It disappears from every read and
    /// its embedding blocks near-duplicate re-entry forever.
    func suppressFact(id: UUID) async throws {
        try await dbQueue.write { db in
            try db.execute(
                sql: "UPDATE memory_fact SET suppressed = 1, updated_at = ? WHERE id = ?",
                arguments: [Date().timeIntervalSince1970, id.uuidString]
            )
        }
    }

    /// Scheme rederive: drop live facts, KEEP tombstones - forgets survive.
    func clearLiveFacts() async throws {
        try await dbQueue.write { db in
            try db.execute(sql: "DELETE FROM memory_fact WHERE suppressed = 0")
        }
    }

    /// Full destructive reset (Settings "Reset memory"): tombstones included.
    func wipeAllFacts() async throws {
        try await dbQueue.write { db in
            try db.execute(sql: "DELETE FROM memory_fact")
        }
    }

    /// Clears a thread's dirty flag after its facts were synthesized (the
    /// digest write is gone in memory v2; this is the replacement).
    func markThreadClean(threadID: UUID) async throws {
        try await dbQueue.write { db in
            try db.execute(
                sql: "UPDATE thread SET dirty = 0, updated_at = ? WHERE id = ?",
                arguments: [Date().timeIntervalSince1970, threadID.uuidString]
            )
        }
    }

    // MARK: - Private thread decoder

    private static func decodeThread(_ row: Row) -> ThreadRecord? {
        guard let id = UUID(uuidString: row["id"]) else { return nil }
        let data: Data = row["centroid"]
        return ThreadRecord(
            id: id,
            title: row["title"],
            centroid: decode(data),
            memberCount: row["member_count"],
            summary: row["summary"],
            stage: row["stage"],
            dirty: (row["dirty"] as Int) != 0,
            updatedAt: Date(timeIntervalSince1970: row["updated_at"])
        )
    }

    // MARK: - Encoding

    private static func encode(_ vector: [Float]) -> Data {
        vector.withUnsafeBytes { Data($0) }
    }

    private static func decode(_ data: Data) -> [Float] {
        let count = data.count / MemoryLayout<Float>.stride
        guard count > 0 else { return [] }
        return data.withUnsafeBytes { raw -> [Float] in
            guard let base = raw.bindMemory(to: Float.self).baseAddress else { return [] }
            return Array(UnsafeBufferPointer(start: base, count: count))
        }
    }

    /// Turns a free-text query into a safe FTS5 MATCH expression: word tokens,
    /// each quoted (so punctuation can't inject FTS operators), OR-joined for
    /// recall - vector similarity + RRF re-rank for precision afterwards.
    private static func ftsQuery(_ query: String) -> String? {
        let lowered = query.lowercased()
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = lowered
        var terms: [String] = []
        tokenizer.enumerateTokens(in: lowered.startIndex..<lowered.endIndex) { range, _ in
            let token = lowered[range].trimmingCharacters(in: .whitespaces)
            if !token.isEmpty { terms.append("\"\(token)\"") }
            return true
        }
        guard !terms.isEmpty else { return nil }
        return terms.joined(separator: " OR ")
    }
}
