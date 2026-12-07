//
//  Indexer.swift
//  Aranyak
//
//  Keeps the SearchIndex in sync with notes: chunk + embed on write, drop on
//  delete. Embedding runs on the LocalModelRuntime actor (off the main actor);
//  the passages are written to SearchIndex (GRDB, off the SwiftData context).
//  Only values cross actor boundaries - never a `Note` or a `ModelContext`.
//

import Foundation
import SwiftData
import os

@MainActor
final class Indexer {
    private let runtime: LocalModelRuntime
    private let searchIndex: SearchIndex
    private let logger = Logger(subsystem: "com.AMS.Aranyak", category: "Indexer")

    init(runtime: LocalModelRuntime, searchIndex: SearchIndex) {
        self.runtime = runtime
        self.searchIndex = searchIndex
    }

    /// (Re)builds the passage index for a single note. Reads note content on the
    /// main actor, embeds off it, writes passages to the index.
    func index(id: UUID, title: String, body: String) async {
        let chunks = TextChunker.chunks(title: title, body: body)
        guard !chunks.isEmpty else {
            try? await searchIndex.deleteChunks(noteID: id)
            return
        }

        let vectors = await runtime.embed(chunks.map(\.text))
        var rows: [(order: Int, text: String, embedding: [Float])] = []
        for (chunk, vector) in zip(chunks, vectors) {
            guard let vector else { continue }
            rows.append((order: chunk.order, text: chunk.text, embedding: vector))
        }

        do {
            try await searchIndex.replaceChunks(noteID: id, chunks: rows)
        } catch {
            logger.error("Index write failed for note \(id, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    func remove(id: UUID) async {
        try? await searchIndex.deleteChunks(noteID: id)
    }

    /// Indexes notes that aren't in the index yet - backfills first launch after
    /// the migration off SwiftData, and any note created before indexing existed.
    func indexPending(notes: [Note]) async {
        let indexed = (try? await searchIndex.indexedNoteIDs()) ?? []
        for note in notes where !indexed.contains(note.id) {
            await index(id: note.id, title: note.title, body: note.body)
        }
    }

    /// Drops the whole index and rebuilds it from scratch - used when the
    /// embedding model changes (old vectors aren't comparable to new ones).
    func reindexAll(notes: [Note]) async {
        try? await searchIndex.removeAllChunks()
        for note in notes {
            await index(id: note.id, title: note.title, body: note.body)
        }
    }
}
