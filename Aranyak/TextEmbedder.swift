//
//  TextEmbedder.swift
//  Aranyak
//
//  The embedding seam. Index and query MUST use the same embedder, so all
//  embedding goes through this protocol - and every embedder carries a stable
//  `modelID`. The index records which model produced its vectors; when the
//  active embedder's `modelID` no longer matches, the corpus is re-indexed
//  (see NoteStore.reconcileIndex). Vectors from different models aren't
//  comparable, so this is the safety that makes an embedding upgrade clean.
//
//  `embed` is async because a real embedding model (MLX bge) runs on an actor.
//  `kind` lets retrieval-trained models (bge/e5) apply a query instruction to
//  queries but not to documents - the asymmetry those models are trained for.
//

import Foundation
import NaturalLanguage

enum EmbeddingKind: Sendable {
    case query
    case document
}

protocol TextEmbedder {
    /// Stable identity of the model + version. Changing it triggers a re-index.
    var modelID: String { get }
    /// Vector length, or 0 if no model is available.
    var dimension: Int { get }
    /// One-time async setup (load / download model assets). Awaited before the
    /// first `embed`. Default: nothing to prepare.
    func prepare() async
    /// L2-normalized embedding, or nil if the text can't be embedded.
    func embed(_ text: String, kind: EmbeddingKind) async -> [Float]?
}

extension TextEmbedder {
    func prepare() async {}
    func embed(_ text: String) async -> [Float]? { await embed(text, kind: .document) }
}

/// Apple's sentence embedding: zero download, synchronous, but a compressed
/// similarity range. The base fallback when richer models aren't available.
final class NLEmbedder: TextEmbedder {
    private let embedding: NLEmbedding?
    let modelID = "nl-sentence-en-v1"
    let dimension: Int

    init() {
        let model = NLEmbedding.sentenceEmbedding(for: .english)
        self.embedding = model
        self.dimension = model?.dimension ?? 0
    }

    func embed(_ text: String, kind: EmbeddingKind) async -> [Float]? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let vector = embedding?.vector(for: trimmed) else { return nil }
        return VectorMath.normalized(vector.map(Float.init))
    }
}
