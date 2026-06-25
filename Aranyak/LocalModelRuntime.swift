//
//  LocalModelRuntime.swift
//  Aranyak
//
//  The single seam for on-device model *compute* — distinct from
//  ModelCatalogManager, which owns what's downloaded on *disk*. This actor runs
//  embedding and generation off the main actor and tracks which phase the
//  device is in, so heavy models can later be loaded one at a time without
//  blocking the UI or racing each other.
//
//  Concurrency rule (the reason this is an actor): SwiftData models are not
//  Sendable and are bound to the main context. So this actor never sees a
//  `Note` or a `ModelContext` — only values cross the boundary (`String` in,
//  `[Float]` / `String` out). That decoupling is what makes a future model
//  swap safe: unloading a model touches actor state, never a write session.
//
//  Phase 0: the tenants are NLEmbedder (cheap) and Apple Foundation Models
//  (via the injected generate closure, which hops to the main actor where FM
//  runs). Phase 2 adds EmbeddingGemma / Gemma / WhisperKit as real loadable
//  tenants with lease-counted mutual exclusion.
//

import Foundation
import os

actor LocalModelRuntime {
    /// Generation is injected so the runtime stays ignorant of FoundationModels'
    /// main-actor isolation: the closure does the main-actor hop. The resolver
    /// itself lives in ModelCatalogManager.
    typealias Generate = @Sendable (_ prompt: String) async throws -> String
    typealias AvailabilityCheck = @Sendable () async -> Bool
    typealias LabelProvider = @Sendable () async -> String

    private let makeEmbedder: @Sendable () -> TextEmbedder
    private let generateImpl: Generate
    private let availabilityCheck: AvailabilityCheck
    private let engineLabelProvider: LabelProvider

    /// Built lazily on first embed and kept resident. Cheap for NLEmbedding;
    /// when this becomes EmbeddingGemma, loading moves behind a `swapping`
    /// transition (Phase 2).
    private var embedder: TextEmbedder?

    private(set) var phase: ModelPhase = .idle
    private let logger = Logger(subsystem: "com.AMS.Aranyak", category: "LocalModelRuntime")

    init(
        makeEmbedder: @escaping @Sendable () -> TextEmbedder,
        generate: @escaping Generate,
        isGenerationAvailable: @escaping AvailabilityCheck,
        engineLabel: @escaping LabelProvider
    ) {
        self.makeEmbedder = makeEmbedder
        self.generateImpl = generate
        self.availabilityCheck = isGenerationAvailable
        self.engineLabelProvider = engineLabel
    }

    // MARK: - Phase

    func enter(_ phase: ModelPhase) {
        guard self.phase != phase else { return }
        logger.debug("phase \(self.phase.rawValue, privacy: .public) -> \(phase.rawValue, privacy: .public)")
        self.phase = phase
    }

    // MARK: - Embedding (off the main actor)

    /// Stable identity of the active embedding model. Prepares the embedder on
    /// first call. The index is re-built whenever this changes (see
    /// NoteStore.reconcileIndex).
    func embeddingModelID() async -> String {
        await loadedEmbedder().modelID
    }

    /// L2-normalized embedding, or nil if the text can't be embedded.
    func embed(_ text: String, kind: EmbeddingKind = .document) async -> [Float]? {
        await loadedEmbedder().embed(text, kind: kind)
    }

    /// Batch embedding — one embedder load, reused across the batch. Returned
    /// in input order; an element is nil where that text couldn't be embedded.
    func embed(_ texts: [String], kind: EmbeddingKind = .document) async -> [[Float]?] {
        let embedder = await loadedEmbedder()
        var results: [[Float]?] = []
        results.reserveCapacity(texts.count)
        for text in texts {
            results.append(await embedder.embed(text, kind: kind))
        }
        return results
    }

    private func loadedEmbedder() async -> TextEmbedder {
        if let embedder { return embedder }
        let created = makeEmbedder()
        await created.prepare()
        embedder = created
        return created
    }

    // MARK: - Generation

    func generationIsAvailable() async -> Bool {
        await availabilityCheck()
    }

    /// Label of the engine that would generate right now.
    func currentEngineLabel() async -> String {
        await engineLabelProvider()
    }

    /// Generates an answer, marking the `chatting` phase for the duration.
    func generate(prompt: String) async throws -> String {
        enter(.chatting)
        defer { enter(.idle) }
        return try await generateImpl(prompt)
    }
}
