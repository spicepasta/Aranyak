//
//  AranyakApp.swift
//  Aranyak
//
//  Created by Akshat Srivastava on 07/06/26.
//

import SwiftUI
import SwiftData
import os

@main
struct AranyakApp: App {
    private let container: ModelContainer
    @State private var noteStore: NoteStore
    @State private var chatStore: ChatStore
    @State private var modelCatalog: ModelCatalogManager

    private static let logger = Logger(subsystem: "com.AMS.Aranyak", category: "AranyakApp")

    init() {
        let container = Self.makeContainer()
        self.container = container

        let context = container.mainContext
        let manager = ModelCatalogManager()

        // The compute seam: embedding runs on this actor; generation is
        // delegated back to the catalog manager (which hops to the main
        // actor where Foundation Models is isolated).
        let runtime = LocalModelRuntime(
            makeEmbedder: { MLXEmbedder(downloadBase: ModelStorage.hubDownloadBase(), token: nil) },
            generate: { prompt in try await manager.generate(prompt: prompt) },
            isGenerationAvailable: { await manager.isGenerationAvailable },
                engineLabel: { await manager.activeEngineLabel() }
        )

        // The retrieval store: passages + vectors + FTS5, off the SwiftData
        // context. SwiftData owns note content; this is its derived shadow.
        let searchIndex: SearchIndex
        do {
            searchIndex = try SearchIndex(url: SearchIndex.defaultURL())
        } catch {
            fatalError("Failed to create the Aranyak search index: \(error)")
        }

        _modelCatalog = State(initialValue: manager)
        _noteStore = State(initialValue: NoteStore(context: context, runtime: runtime, searchIndex: searchIndex))
        _chatStore = State(initialValue: ChatStore(
            context: context,
            retriever: Retriever(context: context, runtime: runtime, searchIndex: searchIndex),
            runtime: runtime
        ))
    }

    /// Opens the SwiftData store, self-healing past an incompatible on-disk
    /// schema. Pre-1.0 the local store is a disposable cache — notes re-seed and
    /// the index rebuilds — so an incompatible schema (an attribute added in a
    /// past build, passages moved to SearchIndex) resets the store instead of
    /// crashing on launch. Replace with a versioned SchemaMigrationPlan before
    /// there is real user data to preserve. See ROADMAP / migration-safety.
    private static func makeContainer() -> ModelContainer {
        func build() throws -> ModelContainer {
            try ModelContainer(for: Note.self, Conversation.self, ChatMessage.self)
        }
        do {
            return try build()
        } catch {
            logger.error("Store open failed; resetting local store: \(error.localizedDescription, privacy: .public)")
            resetLocalStores()
            do {
                return try build()
            } catch {
                fatalError("Failed to create the Aranyak data store after reset: \(error)")
            }
        }
    }

    /// Deletes the SwiftData store and the derived search index together, so a
    /// reset rebuilds both from seed rather than leaving the index pointing at
    /// note IDs that no longer exist.
    private static func resetLocalStores() {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return }
        let files = [
            "default.store", "default.store-wal", "default.store-shm",
            "search.sqlite", "search.sqlite-wal", "search.sqlite-shm"
        ]
        for name in files {
            try? FileManager.default.removeItem(at: support.appendingPathComponent(name))
        }
        // Re-seed starter notes on the now-empty store (the flag outlives the
        // store, so without this a reset leaves an empty app).
        UserDefaults.standard.removeObject(forKey: NoteStore.didSeedDefaultsKey)
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(noteStore)
                .environment(chatStore)
                .environment(modelCatalog)
        }
        .modelContainer(container)
    }
}
