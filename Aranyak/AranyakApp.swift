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
    @State private var habitStore: HabitStore
    @State private var taskStore: TaskStore
    @State private var healthStore: HealthStore
    @State private var calendarManager: CalendarManager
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
            makeEmbedder: {
                // Resolved lazily at first embed (and after resetEmbedder), so
                // Settings changes take effect without a relaunch. The modelID
                // difference drives the full re-index on switch.
                if OpenAICloudConfig.isConfigured {
                    return OpenAIEmbedder()
                }
                return MLXEmbedder(downloadBase: ModelStorage.hubDownloadBase(), token: nil)
            },
            generate: { prompt in try await manager.generate(prompt: prompt) },
            generateStream: { prompt in await manager.generateStream(prompt: prompt) },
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

        let habits = HabitStore(context: context)
        let tasks = TaskStore(context: context)
        let health = HealthStore(context: context, runtime: runtime, searchIndex: searchIndex)
        let calendar = CalendarManager()

        _modelCatalog = State(initialValue: manager)
        _habitStore = State(initialValue: habits)
        _taskStore = State(initialValue: tasks)
        _healthStore = State(initialValue: health)
        _calendarManager = State(initialValue: calendar)
        _noteStore = State(initialValue: NoteStore(context: context, runtime: runtime, searchIndex: searchIndex))
        _chatStore = State(initialValue: ChatStore(
            context: context,
            retriever: Retriever(context: context, runtime: runtime, searchIndex: searchIndex),
            runtime: runtime,
            habitStore: habits,
            calendarManager: calendar,
            taskStore: tasks,
            healthStore: health
        ))
    }

    /// Opens the SwiftData store. Additive-optional schema changes (e.g.
    /// Conversation.summary) migrate automatically via SwiftData's implicit
    /// lightweight migration, which preserves existing notes. On a schema error,
    /// only the *derived* search index is deleted (it rebuilds from notes via
    /// reconcileIndex). The notes store (default.store*) is NEVER deleted - those
    /// are the user's memories and cannot be recreated from the index. If the
    /// store still fails after clearing the derived index, crash loudly; silent
    /// data loss is worse than a visible crash.
    ///
    /// Note: do NOT pass an explicit `migrationPlan` whose VersionedSchemas point
    /// at the live model types - every version would share the same checksum and
    /// SwiftData throws an uncatchable "Duplicate version checksums detected"
    /// NSException at init. Explicit plans are only needed for non-additive
    /// transforms, and each version must carry its own frozen model snapshot.
    private static func makeContainer() -> ModelContainer {
        func build() throws -> ModelContainer {
            let schema = Schema([Note.self, Conversation.self, ChatMessage.self, Habit.self, HabitLog.self, LifeTask.self, HealthReport.self])
            let config = ModelConfiguration(schema: schema)
            return try ModelContainer(for: schema, configurations: config)
        }
        do {
            return try build()
        } catch {
            logger.error("Store open failed; resetting derived index only (notes preserved): \(error.localizedDescription, privacy: .public)")
            resetDerivedIndex()
            do {
                return try build()
            } catch {
                fatalError("Aranyak could not open its data store even after clearing the derived index. Error: \(error)")
            }
        }
    }

    /// Deletes ONLY the rebuildable search index. The SwiftData notes store
    /// (default.store*) is never touched - it is the protected source of truth.
    /// The index is reconstructed from notes on next launch via reconcileIndex.
    private static func resetDerivedIndex() {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return }
        let files = ["search.sqlite", "search.sqlite-wal", "search.sqlite-shm"]
        for name in files {
            try? FileManager.default.removeItem(at: support.appendingPathComponent(name))
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(noteStore)
                .environment(chatStore)
                .environment(habitStore)
                .environment(taskStore)
                .environment(healthStore)
                .environment(calendarManager)
                .environment(modelCatalog)
        }
        .modelContainer(container)
    }
}
